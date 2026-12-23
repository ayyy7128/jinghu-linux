#!/usr/bin/env python3
r"""
Build ARM64 static initramfs.img for jinghu Linux by ayyy (with 37 XRING O1 early .ko):
  - Mounts /proc, /sys, /dev (devtmpfs)
  - Starts background XRING WDT feeder (0x0EC00C00C <- 0x76 + /dev/watchdog0)
  - Loads 37 XRING O1 foundation/UFS/WDT/USB .ko in exact topological order via finit_module()
  - Supports BOTH:
      (a) Direct partition / external USB-C SSD: scans PARTNAME=linux (fallback linux) or ext4/btrfs rootfs
      (b) Plan 3 loopback: scans /sys/class/block/sd*/uevent for PARTNAME=win,
          fail-closed mounts ntfs3 (NO force!) -> /host_win, attaches
          /host_win/Linux/linux.img (fallback /host_win/Linux/linux.img) to /dev/loop0 -> /newroot
  - Switches root cleanly to /sbin/init (systemd), keeping /mnt/win_host mounted
  - Output: F:\WOA\jinghu_linux\out\linux_esp\LINUX\initramfs.img (+ LINUX\ compat copy)
"""
import hashlib
import subprocess
import sys
from pathlib import Path

sys.stdout.reconfigure(encoding="utf-8", errors="replace")

OUT_IMG = Path(r"F:\WOA\jinghu_linux\out\linux_esp\LINUX\initramfs.img")
OUT_IMG_COMPAT = Path(r"F:\WOA\jinghu_linux\out\linux_esp\LINUX\initramfs.img")
OUT_IMG.parent.mkdir(parents=True, exist_ok=True)
OUT_IMG_COMPAT.parent.mkdir(parents=True, exist_ok=True)

EARLY_MODS = [
    "securelib", "hwid", "xr_ffa-module", "xrsp_driver",
    "xr-spmi-controller", "xr-pmic-spmi", "xr_bootup_stage1", "xr_dfx", "dmd",
    "xr_timestamp", "miev", "dw_wdt", "xr_hwspinlock", "xr_vote_mng",
    "xr_pm_comm", "xr_doze", "xr-clk", "xr_ip_reset", "mitee", "flowctrl",
    "xr_pmic", "pinctrl-xr", "xring_axi_dmac", "xring_i2c", "xr_regulator",
    "xring_smmu", "xr_mem_s1", "fbe", "xr_rpmb", "xr_ufs",
    "redriver", "xring_usb_reset", "xring_usb_repeater", "xring_usb_phy",
    "xring-dwc3", "xring-xhci-hcd", "xring_usb",
]

INIT_C = r"""
#define _GNU_SOURCE
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <linux/loop.h>
#include <linux/reboot.h>
#include <signal.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/klog.h>
#include <sys/mman.h>
#include <sys/mount.h>
#include <sys/reboot.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <unistd.h>

static int g_kmsg_fd = -1;
static pid_t g_wdt_pid = -1;

static void klog(const char *fmt, ...) {
    char buf[512];
    va_list ap;
    va_start(ap, fmt);
    int n = vsnprintf(buf, sizeof(buf), fmt, ap);
    va_end(ap);
    if (n <= 0) return;
    if (n >= (int)sizeof(buf)) n = (int)sizeof(buf) - 1;
    (void)write(STDOUT_FILENO, buf, (size_t)n);
    if (g_kmsg_fd >= 0) {
        (void)write(g_kmsg_fd, buf, (size_t)n);
    }
}

static void feed_wdt_once(void) {
    int fd = open("/dev/watchdog0", O_WRONLY);
    if (fd >= 0) {
        ssize_t r = write(fd, "\0", 1);
        (void)r;
        close(fd);
        return;
    }
    fd = open("/dev/mem", O_RDWR | O_SYNC);
    if (fd >= 0) {
        void *map = mmap(NULL, 4096, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0x0EC00C000ULL);
        if (map != MAP_FAILED) {
            *(volatile unsigned int *)((char *)map + 0x0C) = 0x76U;
            munmap(map, 4096);
        }
        close(fd);
    }
}

static void start_wdt_feeder(void) {
    pid_t pid = fork();
    if (pid == 0) {
        for (;;) {
            feed_wdt_once();
            sleep(5);
        }
    }
    if (pid > 0) {
        g_wdt_pid = pid;
    }
}

static void stop_wdt_feeder(void) {
    if (g_wdt_pid > 0) {
        kill(g_wdt_pid, SIGTERM);
        waitpid(g_wdt_pid, NULL, 0);
        g_wdt_pid = -1;
    }
}

static void load_early_module(const char *name) {
    char path[256];
    snprintf(path, sizeof(path), "/lib/modules/%s.ko", name);
    int fd = open(path, O_RDONLY | O_CLOEXEC);
    if (fd < 0) {
        klog("[jinghu-linux] skip missing %s\n", path);
        return;
    }
    long rc = syscall(SYS_finit_module, fd, "", 0);
    int err = errno;
    close(fd);
    if (rc == 0) {
        klog("[jinghu-linux] loaded %s.ko\n", name);
    } else if (err != EEXIST) {
        klog("[jinghu-linux] WARN %s.ko rc=%ld errno=%d (%s)\n", name, rc, err, strerror(err));
    }
}

static int find_block_by_partname(const char *target, char *out_dev, size_t out_sz) {
    DIR *dir = opendir("/sys/class/block");
    if (!dir) return -1;
    struct dirent *ent;
    while ((ent = readdir(dir)) != NULL) {
        if (ent->d_name[0] == '.') continue;
        char uevent_path[300];
        snprintf(uevent_path, sizeof(uevent_path), "/sys/class/block/%s/uevent", ent->d_name);
        FILE *f = fopen(uevent_path, "r");
        if (!f) continue;
        char line[256];
        int matched = 0;
        while (fgets(line, sizeof(line), f)) {
            if (strncmp(line, "PARTNAME=", 9) == 0) {
                char *val = line + 9;
                val[strcspn(val, "\r\n")] = '\0';
                if (strcasecmp(val, target) == 0) {
                    matched = 1;
                    break;
                }
            }
        }
        fclose(f);
        if (matched) {
            snprintf(out_dev, out_sz, "/dev/%s", ent->d_name);
            closedir(dir);
            return 0;
        }
    }
    closedir(dir);
    return -1;
}

static void dump_kmsg_to_esp(void) {
    char esp_dev[128];
    if (find_block_by_partname("esp", esp_dev, sizeof(esp_dev)) != 0) {
        klog("[jinghu-linux] dump_kmsg_to_esp: PARTNAME=esp not found\n");
        return;
    }
    mkdir("/esp_log", 0755);
    if (mount(esp_dev, "/esp_log", "vfat", 0, NULL) != 0) {
        klog("[jinghu-linux] dump_kmsg_to_esp: mount(%s vfat) failed errno=%d\n", esp_dev, errno);
        return;
    }
    mkdir("/esp_log/LINUX", 0755);
    int fd = open("/esp_log/LINUX/early_boot.log", O_WRONLY | O_CREAT | O_TRUNC, 0644);
    if (fd >= 0) {
        char *kbuf = malloc(512 * 1024);
        if (kbuf) {
            int n = klogctl(3, kbuf, 512 * 1024);
            if (n > 0) {
                (void)write(fd, kbuf, (size_t)n);
            }
            free(kbuf);
        }
        const char *hdr = "\n=== /proc/modules ===\n";
        (void)write(fd, hdr, strlen(hdr));
        int mfd = open("/proc/modules", O_RDONLY);
        if (mfd >= 0) {
            char mbuf[4096];
            ssize_t r;
            while ((r = read(mfd, mbuf, sizeof(mbuf))) > 0) {
                (void)write(fd, mbuf, (size_t)r);
            }
            close(mfd);
        }
        fsync(fd);
        close(fd);
    }
    sync();
    umount("/esp_log");
}

static int try_mount_direct_root(const char *dev) {
    const char *fstypes[] = { "ext4", "btrfs", NULL };
    for (int i = 0; fstypes[i]; i++) {
        if (mount(dev, "/newroot", fstypes[i], 0, NULL) == 0) {
            if (access("/newroot/sbin/init", X_OK) == 0 ||
                access("/newroot/usr/lib/systemd/systemd", X_OK) == 0) {
                klog("[jinghu-linux] Mounted direct rootfs: %s (%s)\n", dev, fstypes[i]);
                return 0;
            }
            umount("/newroot");
        }
    }
    return -1;
}

static int try_mount_win_loop_root(const char *win_dev) {
    /* Fail-closed NTFS3 mount: NEVER pass force on dirty NTFS! */
    if (mount(win_dev, "/host_win", "ntfs3", MS_NOATIME, NULL) != 0) {
        klog("[jinghu-linux] ntfs3 mount %s failed errno=%d (%s) (if dirty, boot Win11 once for chkdsk)\n",
             win_dev, errno, strerror(errno));
        return -1;
    }
    const char *img_paths[] = {
        "/host_win/Linux/linux.img",
        "/host_win/linux/linux.img",
        "/host_win/linux.img",
        "/host_win/Linux/linux.img",
        "/host_win/linux/linux.img",
        "/host_win/linux.img",
        NULL
    };
    const char *found = NULL;
    for (int i = 0; img_paths[i]; i++) {
        if (access(img_paths[i], R_OK | W_OK) == 0) {
            found = img_paths[i];
            break;
        }
    }
    if (!found) {
        klog("[jinghu-linux] Mounted %s at /host_win, but Linux/linux.img or Linux/linux.img not found!\n", win_dev);
        umount("/host_win");
        return -1;
    }

    int img_fd = open(found, O_RDWR);
    if (img_fd < 0) {
        klog("[jinghu-linux] open(%s) failed errno=%d\n", found, errno);
        umount("/host_win");
        return -1;
    }

    int loop_fd = open("/dev/loop0", O_RDWR);
    if (loop_fd < 0) {
        klog("[jinghu-linux] open(/dev/loop0) failed errno=%d\n", errno);
        close(img_fd);
        umount("/host_win");
        return -1;
    }

    if (ioctl(loop_fd, LOOP_SET_FD, img_fd) < 0) {
        klog("[jinghu-linux] LOOP_SET_FD failed errno=%d\n", errno);
        close(loop_fd);
        close(img_fd);
        umount("/host_win");
        return -1;
    }

    struct loop_info64 li;
    memset(&li, 0, sizeof(li));
    strncpy((char *)li.lo_file_name, found, LO_NAME_SIZE - 1);
    (void)ioctl(loop_fd, LOOP_SET_STATUS64, &li);
    close(loop_fd);
    close(img_fd);

    if (mount("/dev/loop0", "/newroot", "ext4", 0, NULL) != 0) {
        klog("[jinghu-linux] mount(/dev/loop0 ext4) failed errno=%d\n", errno);
        umount("/host_win");
        return -1;
    }
    if (access("/newroot/sbin/init", X_OK) != 0 &&
        access("/newroot/usr/lib/systemd/systemd", X_OK) != 0) {
        klog("[jinghu-linux] /dev/loop0 mounted but no /sbin/init found\n");
        umount("/newroot");
        umount("/host_win");
        return -1;
    }
    klog("[jinghu-linux] SUCCESS: loop-mounted %s -> /dev/loop0 -> /newroot\n", found);
    return 0;
}

int main(int argc, char **argv) {
    (void)argc;
    (void)argv;
    mkdir("/proc", 0755);
    mkdir("/sys", 0755);
    mkdir("/dev", 0755);
    mkdir("/host_win", 0755);
    mkdir("/newroot", 0755);

    mount("proc", "/proc", "proc", 0, NULL);
    mount("sysfs", "/sys", "sysfs", 0, NULL);
    mount("devtmpfs", "/dev", "devtmpfs", 0, NULL);

    g_kmsg_fd = open("/dev/kmsg", O_WRONLY);
    klog("\n[jinghu-linux] === jinghu Linux 6.18.21 (by ayyy) early init starting ===\n");
    start_wdt_feeder();

    static const char *early_mods[] = {
        EARLY_MODS_LIST
        NULL
    };
    for (int i = 0; early_mods[i]; i++) {
        load_early_module(early_mods[i]);
    }
    klog("[jinghu-linux] Early XRING O1 modules loaded; waiting for UFS/USB block devices...\n");

    int mounted = 0;
    int used_win_loop = 0;
    char dev_buf[128];

    for (int attempt = 0; attempt < 15 && !mounted; attempt++) {
        /* Priority 1: dedicated PARTNAME=linux (or legacy linux) partition if present */
        if ((find_block_by_partname("linux", dev_buf, sizeof(dev_buf)) == 0 ||
             find_block_by_partname("linux", dev_buf, sizeof(dev_buf)) == 0) &&
            access(dev_buf, R_OK) == 0 && try_mount_direct_root(dev_buf) == 0) {
            mounted = 1;
            break;
        }
        /* Priority 2: Plan-3 loopback linux.img / linux.img on PARTNAME=win NTFS */
        if (find_block_by_partname("win", dev_buf, sizeof(dev_buf)) == 0 &&
            access(dev_buf, R_OK) == 0 && try_mount_win_loop_root(dev_buf) == 0) {
            mounted = 1;
            used_win_loop = 1;
            break;
        }
        /* Priority 3: external USB-C SSD partitions */
        const char *ext_devs[] = { "/dev/sde1", "/dev/sde2", "/dev/sdf1", "/dev/nvme0n1p1", NULL };
        for (int i = 0; ext_devs[i]; i++) {
            if (access(ext_devs[i], R_OK) == 0 && try_mount_direct_root(ext_devs[i]) == 0) {
                mounted = 1;
                break;
            }
        }
        if (!mounted) {
            if (attempt % 5 == 0) {
                klog("[jinghu-linux] Waiting for UFS linux.img/linux.img or USB SSD (%ds)...\n", attempt);
            }
            sleep(1);
        }
    }

    if (!mounted) {
        klog("[jinghu-linux] FATAL: Linux rootfs not found! Dumping /sys/class/block:\n");
        DIR *bd = opendir("/sys/class/block");
        if (bd) {
            struct dirent *be;
            while ((be = readdir(bd)) != NULL) {
                if (be->d_name[0] != '.') {
                    klog("[jinghu-linux]   block: %s\n", be->d_name);
                }
            }
            closedir(bd);
        }
        klog("[jinghu-linux] Triggering clean warm-reboot for pstore capture...\n");
        dump_kmsg_to_esp();
        stop_wdt_feeder();
        sync();
        sleep(2);
        reboot(LINUX_REBOOT_CMD_RESTART);
        for (;;) sleep(10);
    }

    if (used_win_loop) {
        mkdir("/newroot/mnt", 0755);
        mkdir("/newroot/mnt/win_host", 0755);
        mount("/host_win", "/newroot/mnt/win_host", NULL, MS_MOVE, NULL);
    }

    mount("/dev", "/newroot/dev", NULL, MS_MOVE, NULL);
    mount("/proc", "/newroot/proc", NULL, MS_MOVE, NULL);
    mount("/sys", "/newroot/sys", NULL, MS_MOVE, NULL);

    if (chdir("/newroot") == 0 && mount(".", "/", NULL, MS_MOVE, NULL) == 0 && chroot(".") == 0) {
        int cr = chdir("/");
        (void)cr;
        klog("[jinghu-linux] Handing off to /sbin/init (systemd)...\n");
        stop_wdt_feeder();
        if (g_kmsg_fd >= 0) close(g_kmsg_fd);
        char *init_argv[] = { "/sbin/init", NULL };
        execv("/sbin/init", init_argv);
        char *sd_argv[] = { "/usr/lib/systemd/systemd", NULL };
        execv("/usr/lib/systemd/systemd", sd_argv);
    }

    klog("[jinghu-linux] FATAL: exec /sbin/init failed errno=%d\n", errno);
    for (;;) sleep(10);
    return 1;
}
"""

def main():
    mods_list_c = ", ".join(f'"{m}"' for m in EARLY_MODS) + ","
    src = INIT_C.replace("EARLY_MODS_LIST", mods_list_c)
    work_c = Path(r"F:\WOA\jinghu_linux\rootfs\early_init.c")
    work_c.write_text(src, encoding="utf-8")

    copy_lines = "\n".join(
        f'cp -f "$MODDIR/extra/xring/{m}.ko" "$TMP/lib/modules/"'
        for m in EARLY_MODS
    )
    cmd = f"""
set -e
KVER=$(cat /home/ayyy/jinghu_linux_k618_out/include/config/kernel.release)
MODDIR="/home/ayyy/jinghu_linux_rootfs_stage/usr/lib/modules/$KVER"
TMP=$(mktemp -d)
trap "rm -rf $TMP" EXIT
mkdir -p "$TMP/proc" "$TMP/sys" "$TMP/dev" "$TMP/host_win" "$TMP/newroot" "$TMP/lib/modules"
aarch64-linux-gnu-gcc -O2 -static -Wall /mnt/f/WOA/jinghu_linux/rootfs/early_init.c -o "$TMP/init"
chmod +x "$TMP/init"
{copy_lines}
echo "[INFO] Packed $(ls "$TMP/lib/modules"/*.ko | wc -l) early .ko modules into initramfs"
mkdir -p /mnt/f/WOA/jinghu_linux/out/linux_esp/LINUX /mnt/f/WOA/jinghu_linux/out/linux_esp/LINUX
(cd "$TMP" && find . | cpio -H newc -o | gzip -9) > /mnt/f/WOA/jinghu_linux/out/linux_esp/LINUX/initramfs.img
cp -f /mnt/f/WOA/jinghu_linux/out/linux_esp/LINUX/initramfs.img /mnt/f/WOA/jinghu_linux/out/linux_esp/LINUX/initramfs.img
ls -lh /mnt/f/WOA/jinghu_linux/out/linux_esp/LINUX/initramfs.img /mnt/f/WOA/jinghu_linux/out/linux_esp/LINUX/initramfs.img
"""
    res = subprocess.run(["wsl", "-e", "bash", "-lc", cmd])
    if res.returncode != 0:
        sys.exit(res.returncode)
    h = hashlib.sha256(OUT_IMG.read_bytes()).hexdigest()
    print(f"[SHA256] initramfs.img: {h} ({OUT_IMG.stat().st_size} B)")

if __name__ == "__main__":
    main()
