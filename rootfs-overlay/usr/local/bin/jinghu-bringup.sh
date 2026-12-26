#!/bin/bash
set +e

LOGDIR=/var/log/jinghu
WINLOG=/mnt/win_host/Linux/logs
ESPMNT=/mnt/esp_log
ESPLOG=/mnt/esp_log/LINUX/logs
mkdir -p "$LOGDIR" "$ESPMNT"
if mountpoint -q /mnt/win_host 2>/dev/null; then
    mkdir -p "$WINLOG"
fi

ESP_DEV=$(awk -F= '/^PARTNAME=esp$/{print FILENAME}' /sys/class/block/*/uevent 2>/dev/null | head -n1 | sed 's|/sys/class/block/||;s|/uevent||')
if [ -n "$ESP_DEV" ]; then
    mount -t vfat "/dev/$ESP_DEV" "$ESPMNT" 2>/dev/null && mkdir -p "$ESPLOG"
fi

mirror_logs() {
    if [ -d "$WINLOG" ]; then
        cp -f "$LOGDIR"/* "$WINLOG/" 2>/dev/null
    fi
    if [ -d "$ESPLOG" ]; then
        cp -f "$LOGDIR"/* "$ESPLOG/" 2>/dev/null
    fi
    sync
}

setup_usb_ncm() {
    mount -t configfs none /sys/kernel/config 2>/dev/null
    local g=/sys/kernel/config/usb_gadget/jinghu_linux
    if [ -f "$g/UDC" ] && [ -n "$(cat "$g/UDC" 2>/dev/null)" ]; then
        echo "[usb-ncm] already bound to $(cat "$g/UDC")" >> "$LOGDIR/usb_gadget.log"
        return 0
    fi

    local udc=""
    local i=0
    for i in $(seq 1 25); do
        udc=$(ls /sys/class/udc 2>/dev/null | head -n 1)
        [ -n "$udc" ] && break
        sleep 0.5
    done
    echo "[usb-ncm] UDC=${udc:-none} (wait_iter=${i})" >> "$LOGDIR/usb_gadget.log"
    [ -z "$udc" ] && return 1

    mkdir -p "$g"
    echo 0x1d6b > "$g/idVendor"
    echo 0x0104 > "$g/idProduct"
    echo 0x0100 > "$g/bcdDevice"
    echo 0x0200 > "$g/bcdUSB"
    mkdir -p "$g/strings/0x409"
    echo "jinghu-linux-01" > "$g/strings/0x409/serialnumber"
    echo "Xiaomi-Jinghu" > "$g/strings/0x409/manufacturer"
    echo "Jinghu Linux ARM64 (by ayyy)" > "$g/strings/0x409/product"
    mkdir -p "$g/configs/c.1/strings/0x409"
    echo "NCM" > "$g/configs/c.1/strings/0x409/configuration"
    echo 250 > "$g/configs/c.1/MaxPower"
    mkdir -p "$g/functions/ncm.usb0"
    ln -sf "$g/functions/ncm.usb0" "$g/configs/c.1/"
    echo "$udc" > "$g/UDC" 2>> "$LOGDIR/usb_gadget.log"
    sleep 1
    ip link set usb0 up 2>> "$LOGDIR/usb_gadget.log"
    ip addr replace 172.16.42.1/24 dev usb0 2>> "$LOGDIR/usb_gadget.log"
    echo "[usb-ncm] usb0 configured (172.16.42.1/24)" >> "$LOGDIR/usb_gadget.log"
    return 0
}

date -u > "$LOGDIR/boot_timestamp.txt"
uname -a > "$LOGDIR/uname.txt"
cat /proc/cmdline > "$LOGDIR/cmdline.txt"
: > "$LOGDIR/modprobe.log"
: > "$LOGDIR/usb_gadget.log"

# 1. Bring up Type-C TCPC/PD first so USB-C gadget/host & DP-Alt work
for m in external_tcpc subpmic_sc6601a subpmic_sc6601a_cid subpmic_sc6601a_driver \
         tcpc_sc660x tcpc_sc2150 fsa4480-i2c; do
    echo "=== modprobe $m ===" >> "$LOGDIR/modprobe.log"
    modprobe "$m" >> "$LOGDIR/modprobe.log" 2>&1
    echo "rc=$?" >> "$LOGDIR/modprobe.log"
done

# 1.5 Ensure conninfra.cfg sets pre_cal_mode=2 so MT6639 BT skips blocking pre-cal
if [ -d /lib/firmware ]; then
    if [ -f /lib/firmware/conninfra.cfg ]; then
        if ! grep -q '^pre_cal_mode=' /lib/firmware/conninfra.cfg 2>/dev/null; then
            printf '\npre_cal_mode=2\n' >> /lib/firmware/conninfra.cfg
        fi
    else
        printf 'co_clock_flag=1\npre_cal_mode=2\n' > /lib/firmware/conninfra.cfg
    fi
fi

# 2. Bring up Display, GPU, Wi-Fi 7, BT, Keyboard (gives TCPC ~2s to populate dwc3 UDC)
for m in drm_display_helper xring-drm \
         pcie_xring connfem conninfra shub_conn_ipc_if wmt_chrdev_wifi_connac3 \
         wlan_page_pool wlan_drv_gen4m_eap_6639 btmtk_uart_unify \
         xiaomi_keyboard_driver nanosic_driver; do
    echo "=== modprobe $m ===" >> "$LOGDIR/modprobe.log"
    modprobe "$m" >> "$LOGDIR/modprobe.log" 2>&1
    echo "rc=$?" >> "$LOGDIR/modprobe.log"
done

# 3. Bind USB NCM now that UDC is ready (with retry loop)
ls -la /sys/class/udc /sys/class/typec > "$LOGDIR/udc.txt" 2>&1
setup_usb_ncm
mirror_logs

# 3.5 Start MT6639 BT UART launcher BEFORE Wi-Fi power-on so connv3 pre-cal runs cleanly
if [ -c /dev/ttyXR0 ] && [ -x /usr/local/bin/uart_launcher ]; then
    systemctl start jinghu-bt-uart.service 2>/dev/null || true
    sleep 2
fi

# 4. Activate MT6639 Wi-Fi 7 (push NVRAM then write "1" to /dev/wmtWifi)
sleep 1
if [ -e /dev/wmtWifi ]; then
    echo "=== activating /dev/wmtWifi ===" > "$LOGDIR/wifi_bringup.log"
    if [ ! -f /lib/firmware/WIFI ] && [ ! -f /mnt/vendor/nvdata/APCFG/APRDEB/WIFI ]; then
        NV_DEV=$(awk -F= '/^PARTNAME=nvdata$/{print FILENAME}' /sys/class/block/*/uevent 2>/dev/null | head -n1 | sed 's|/sys/class/block/||;s|/uevent||')
        if [ -n "$NV_DEV" ]; then
            mkdir -p /mnt/nvdata_ro /lib/firmware
            if mount -t ext4 -o ro,noload "/dev/$NV_DEV" /mnt/nvdata_ro 2>> "$LOGDIR/wifi_bringup.log"; then
                if [ -f /mnt/nvdata_ro/APCFG/APRDEB/WIFI ]; then
                    cp -f /mnt/nvdata_ro/APCFG/APRDEB/WIFI /lib/firmware/WIFI
                    chmod 0644 /lib/firmware/WIFI
                    echo "[wifi] extracted NVRAM from /dev/$NV_DEV -> /lib/firmware/WIFI" >> "$LOGDIR/wifi_bringup.log"
                fi
                umount /mnt/nvdata_ro 2>/dev/null || true
            fi
        fi
    fi
    for nv in /mnt/vendor/nvdata/APCFG/APRDEB/WIFI /lib/firmware/WIFI; do
        if [ -f "$nv" ]; then
            /usr/local/bin/wmt_nvram_push "$nv" /dev/wmtWifi >> "$LOGDIR/wifi_bringup.log" 2>&1
            break
        fi
    done
    printf "1" > /dev/wmtWifi 2>> "$LOGDIR/wifi_bringup.log"
    echo "wmtWifi_rc=$?" >> "$LOGDIR/wifi_bringup.log"
    sleep 3
fi

# 5. Bring up Goodix GT9916R touchscreen + pen (o80 / jinghu)
for m in xiaomi_touch_jinghu goodix_core; do
    echo "=== modprobe $m ===" >> "$LOGDIR/modprobe.log"
    modprobe "$m" >> "$LOGDIR/modprobe.log" 2>&1
    echo "rc=$?" >> "$LOGDIR/modprobe.log"
done
sleep 1
[ -w /sys/class/touch/touch_dev/enable_touch_raw ] && echo 0 > /sys/class/touch/touch_dev/enable_touch_raw; sleep 0.1; [ -w /sys/devices/platform/goodix_ts.0/debug_log ] && echo 120Hz > /sys/devices/platform/goodix_ts.0/debug_log


# 6. Retry USB NCM if UDC appeared late
setup_usb_ncm

# 7. Optional hook on ESP for quick live iterations
if [ -x /mnt/esp_log/LINUX/post-bringup.sh ]; then
    /mnt/esp_log/LINUX/post-bringup.sh >> "$LOGDIR/post_bringup.log" 2>&1
fi

# 8. Launch live DRM KMS test on /dev/dri/card0 if no display manager took over
if [ -e /dev/dri/card0 ] && ! systemctl is-enabled sddm >/dev/null 2>&1 && ! pgrep -x "sddm|weston|labwc|kwin_wayland|sway|cage|gamescope" >/dev/null 2>&1; then
    /usr/local/bin/jinghu_kms_test /dev/dri/card0 > "$LOGDIR/kms_test.log" 2>&1 &
    sleep 2
fi

dmesg > "$LOGDIR/boot_after_mods.dmesg.txt"
lsmod > "$LOGDIR/lsmod.txt"
ip a > "$LOGDIR/ip.txt" 2>&1
ls -la /sys/class/udc /sys/class/typec >> "$LOGDIR/udc.txt" 2>&1
ls -la /dev/dri /dev/mali* /dev/wmtWifi /dev/input/event* /dev/hidraw* > "$LOGDIR/devs.txt" 2>&1
cat /proc/bus/input/devices > "$LOGDIR/input_devices.txt" 2>&1
mirror_logs
