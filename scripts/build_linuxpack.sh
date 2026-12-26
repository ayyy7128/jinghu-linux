#!/usr/bin/env bash
# 构建符合 O1 多系统部署工具 RELEASE_SPEC.md (o1_linuxpack_v1 / full_image) 规范的 Linux 全合一桌面单包
# 用法（Linux/WSL root）：
#   sudo ./scripts/build_linuxpack.sh <version> <ArchLinuxARM.tar.gz> <modules.tar.gz> <esp_dir> <userspace_dir> <out_dir>
set -euo pipefail

VERSION="${1:-0.2.0-pre.1}"
ALARM_TAR="${2:?need ArchLinuxARM-aarch64-latest.tar.gz}"
MOD_TAR="${3:?need modules tar.gz}"
ESP_DIR="${4:?need esp/LINUX dir}"
USER_DIR="${5:?need userspace binaries dir}"
OUT_DIR="${6:?need output staging dir}"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
DMS_TAR="${DMS_TARBALL:-$REPO_ROOT/prebuilt/dms-full-arm64-v1.6.3.tar.gz}"
WORK="$(mktemp -d /tmp/jinghu_pack.XXXXXX)"
MNT="$WORK/mnt"

cleanup() {
  umount -lf "$MNT/dev" "$MNT/proc" "$MNT/sys" "$MNT" 2>/dev/null || true
  rm -rf "$WORK"
}
trap cleanup EXIT

if [ ! -e /proc/sys/fs/binfmt_misc/qemu-aarch64 ] && [ -x /usr/bin/qemu-aarch64-static ]; then
  echo ':qemu-aarch64:M::\x7fELF\x02\x01\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x02\x00\xb7\x00:\xff\xff\xff\xff\xff\xff\xff\x00\xff\xff\xff\xff\xff\xff\xff\xff\xfe\xff\xff\xff:/usr/bin/qemu-aarch64-static:OCF' > /proc/sys/fs/binfmt_misc/register
fi

mkdir -p "$MNT" "$OUT_DIR/esp/LINUX"
truncate -s 8G "$WORK/rootfs.img"
mkfs.ext4 -q -b 4096 -L LINUX "$WORK/rootfs.img"
mount -o loop "$WORK/rootfs.img" "$MNT"
bsdtar -xpf "$ALARM_TAR" -C "$MNT"
[ -x /usr/bin/qemu-aarch64-static ] && cp /usr/bin/qemu-aarch64-static "$MNT/usr/bin/"

echo 'Server = https://mirrors.tuna.tsinghua.edu.cn/archlinuxarm/$arch/$repo' > "$MNT/etc/pacman.d/mirrorlist"
grep -q '^DisableSandbox' "$MNT/etc/pacman.conf" || sed -i '/^\[options\]/a DisableSandbox' "$MNT/etc/pacman.conf"
rm -f "$MNT/etc/resolv.conf" && cp /etc/resolv.conf "$MNT/etc/resolv.conf"

mount --bind /dev "$MNT/dev"
mount -t proc proc "$MNT/proc"
mount -t sysfs sys "$MNT/sys"

chroot "$MNT" /bin/bash -c 'pacman-key --init && pacman-key --populate archlinuxarm'
mkdir -p "$MNT/tmp/jinghu-linux"
cp -r --no-preserve=mode,ownership "$REPO_ROOT/rootfs-overlay" "$REPO_ROOT/scripts" "$MNT/tmp/jinghu-linux/"
chmod 0755 "$MNT/tmp/jinghu-linux/scripts/"*.sh
if [ -f "$DMS_TAR" ]; then
  cp -f "$DMS_TAR" "$MNT/tmp/jinghu-linux/dms-full-arm64.tar.gz"
fi
tar -xzf "$MOD_TAR" --no-same-owner -C "$MNT"
install -d -m 0755 -o root -g root "$MNT/usr/local/bin"
for bin in "$USER_DIR"/*; do
  [ -f "$bin" ] && install -m 0755 -o root -g root "$bin" "$MNT/usr/local/bin/$(basename "$bin")"
done

chroot "$MNT" /bin/bash -c 'DMS_TARBALL=/tmp/jinghu-linux/dms-full-arm64.tar.gz /tmp/jinghu-linux/scripts/setup-desktop.sh'
chroot "$MNT" /bin/bash -c 'depmod -a 6.18.21-jinghu-linux-ayyy || true'
chroot "$MNT" /bin/bash -c 'pacman -Rns --noconfirm linux-aarch64 linux-firmware 2>/dev/null || true'
rm -rf "$MNT/var/cache/pacman/pkg/"* "$MNT/var/log/pacman.log"

# Verify rootfs permissions are clean (no WSL DrvFs 0777/1000:1000 pollution)
chmod 0755 "$MNT/etc" "$MNT/usr" "$MNT/usr/local" "$MNT/usr/local/bin" "$MNT/etc/systemd" "$MNT/etc/systemd/system"
chown root:root "$MNT/etc" "$MNT/usr" "$MNT/usr/local" "$MNT/usr/local/bin" "$MNT/etc/systemd" "$MNT/etc/systemd/system"
chmod 0750 "$MNT/etc/sudoers.d" && chown root:root "$MNT/etc/sudoers.d"
chmod 0440 "$MNT/etc/sudoers.d/10-jinghu-wheel" && chown root:root "$MNT/etc/sudoers.d/10-jinghu-wheel"

sed -i '/^DisableSandbox$/d' "$MNT/etc/pacman.conf"
rm -rf "$MNT/tmp/jinghu-linux" "$MNT/usr/bin/qemu-aarch64-static"

# Terminate any lingering processes inside chroot (e.g. gpg-agent from pacman-key) before strict unmount
for p in /proc/[0-9]*; do
  pid="${p#/proc/}"
  rootlink="$(readlink "$p/root" 2>/dev/null || true)"
  if [ "$rootlink" = "$MNT" ]; then
    kill -9 "$pid" 2>/dev/null || true
  fi
done
sleep 1
sync
umount "$MNT/dev"
umount "$MNT/proc"
umount "$MNT/sys"
umount "$MNT"
sync

e2fsck -f -y "$WORK/rootfs.img" || [ $? -le 1 ]
resize2fs -M "$WORK/rootfs.img"
e2fsck -f -n "$WORK/rootfs.img"
mount -o loop,ro "$WORK/rootfs.img" "$MNT"
test -x "$MNT/usr/local/bin/dms"
test -f "$MNT/home/jinghu/.config/niri/dms/colors.kdl"
umount "$MNT"
zstd -19 -T0 "$WORK/rootfs.img" -o "$OUT_DIR/rootfs.img.zst"

cp -f "$ESP_DIR/Image" "$ESP_DIR/initramfs.img" "$ESP_DIR/cmdline.txt" "$OUT_DIR/esp/LINUX/"
sed -i 's/\r$//' "$OUT_DIR/esp/LINUX/cmdline.txt"

cat > "$OUT_DIR/manifest.json" <<EOF
{
  "schema": "o1_linuxpack_v1",
  "device": "jinghu",
  "kernel": "6.18.21-jinghu-linux-ayyy",
  "version": "${VERSION}",
  "mode": "full_image",
  "esp": {
    "Image": "esp/LINUX/Image",
    "initramfs.img": "esp/LINUX/initramfs.img",
    "cmdline.txt": "esp/LINUX/cmdline.txt"
  },
  "rootfs": {
    "image": "rootfs.img.zst"
  },
  "firmware": {
    "sources": ["/vendor/firmware", "/odm/firmware"],
    "dest": "/lib/firmware"
  },
  "systemd": {
    "enable": [
      "jinghu-bringup.service",
      "jinghu-gpu-load.service",
      "jinghu-touchd.service",
      "jinghu-audio-init.service",
      "jinghu-bt-uart.service",
      "jinghu-bt-bridge.service",
      "jinghu-pwrkey.service",
      "bluetooth.service",
      "NetworkManager.service",
      "sshd.service",
      "sddm.service"
    ],
    "mask": [
      "sleep.target",
      "suspend.target",
      "hibernate.target",
      "hybrid-sleep.target"
    ]
  }
}
EOF
echo "[jinghu-linux] Staging directory ready: $OUT_DIR"
