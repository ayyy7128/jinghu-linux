#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
OVERLAY="$REPO_ROOT/rootfs-overlay"
TARGET="${1:-/}"
DESKTOP_USER="${DESKTOP_USER:-jinghu}"

echo "[jinghu-linux] Installing rootfs overlay to: $TARGET"

install -d -m 0755 -o root -g root \
  "$TARGET/etc/bluetooth" \
  "$TARGET/etc/modprobe.d" \
  "$TARGET/etc/modules-load.d" \
  "$TARGET/etc/pipewire/pipewire.conf.d" \
  "$TARGET/etc/wireplumber/wireplumber.conf.d" \
  "$TARGET/etc/sddm.conf.d" \
  "$TARGET/etc/udev/rules.d" \
  "$TARGET/etc/systemd/system" \
  "$TARGET/usr/lib/systemd/system-shutdown" \
  "$TARGET/usr/local/bin"
install -d -m 0750 -o root -g root "$TARGET/etc/sudoers.d"

install_file() {
  local src="$1" dst="$2" mode="$3"
  install -D -m "$mode" -o root -g root "$src" "$dst"
}

while IFS= read -r -d '' f; do
  rel="${f#"$OVERLAY/"}"
  mode="0644"
  case "$rel" in
    etc/sudoers.d/*) mode="0440" ;;
    usr/local/bin/*|usr/lib/systemd/system-shutdown/*) mode="0755" ;;
  esac
  install_file "$f" "$TARGET/$rel" "$mode"
done < <(find "$OVERLAY/etc" "$OVERLAY/usr" -type f -print0)

if [ -d "$TARGET/home/$DESKTOP_USER" ]; then
  install -d -m 0755 "$TARGET/home/$DESKTOP_USER/.config/niri/dms"
  while IFS= read -r -d '' f; do
    rel="${f#"$OVERLAY/skel/"}"
    install -D -m 0644 "$f" "$TARGET/home/$DESKTOP_USER/$rel"
  done < <(find "$OVERLAY/skel" -type f -print0)
  if [ "$TARGET" = "/" ] && id "$DESKTOP_USER" >/dev/null 2>&1; then
    chown -R "$DESKTOP_USER:$DESKTOP_USER" "$TARGET/home/$DESKTOP_USER/.config"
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
