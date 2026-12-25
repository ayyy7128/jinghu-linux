#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
OVERLAY="$REPO_ROOT/rootfs-overlay"
TARGET="${1:-/}"
DESKTOP_USER="${DESKTOP_USER:-jinghu}"

echo "[jinghu-linux] Installing rootfs overlay to: $TARGET"

install -d "$TARGET/etc/bluetooth" \
  "$TARGET/etc/modprobe.d" \
  "$TARGET/etc/modules-load.d" \
  "$TARGET/etc/pipewire/pipewire.conf.d" \
  "$TARGET/etc/wireplumber/wireplumber.conf.d" \
  "$TARGET/etc/sddm.conf.d" \
  "$TARGET/etc/sudoers.d" \
  "$TARGET/etc/udev/rules.d" \
  "$TARGET/etc/systemd/system" \
  "$TARGET/usr/lib/systemd/system-shutdown" \
  "$TARGET/usr/local/bin"

cp -a "$OVERLAY/etc/." "$TARGET/etc/"
cp -a "$OVERLAY/usr/." "$TARGET/usr/"

chmod 0755 "$TARGET/usr/local/bin/"* "$TARGET/usr/lib/systemd/system-shutdown/99-jinghu-reboot.shutdown"
chmod 0440 "$TARGET/etc/sudoers.d/10-jinghu-wheel"
chmod 0644 "$TARGET/etc/systemd/system/jinghu-"*.service

if [ -d "$TARGET/home/$DESKTOP_USER" ]; then
  install -d "$TARGET/home/$DESKTOP_USER/.config/niri"
  cp -a "$OVERLAY/skel/.config/niri/config.kdl" "$TARGET/home/$DESKTOP_USER/.config/niri/config.kdl"
  if [ "$TARGET" = "/" ] && id "$DESKTOP_USER" >/dev/null 2>&1; then
    chown -R "$DESKTOP_USER:$DESKTOP_USER" "$TARGET/home/$DESKTOP_USER/.config/niri"
  fi
fi

if [ "$TARGET" = "/" ]; then
  # Mask unsupported S3 sleep targets (use backlight toggle via jinghu-pwrkey instead)
  systemctl mask sleep.target suspend.target hibernate.target hybrid-sleep.target
  systemctl daemon-reload
  systemctl enable \
    jinghu-bringup.service \
    jinghu-gpu-load.service \
    jinghu-touchd.service \
    jinghu-audio-init.service \
    jinghu-bt-uart.service \
    jinghu-bt-bridge.service \
    jinghu-pwrkey.service \
    bluetooth.service \
    NetworkManager.service \
    sshd.service \
    sddm.service || true
  udevadm control --reload-rules || true
  echo "[jinghu-linux] Overlay installed and systemd services enabled."
else
  echo "[jinghu-linux] Overlay copied to $TARGET. Enable services inside chroot or on first boot."
fi
