#!/usr/bin/env bash
# 一键安装小米平板 7 Ultra (jinghu) 完整 Arch Linux ARM 桌面环境 (Niri + DMS + Panthor GPU)
# 用法：在目标系统（或 chroot）内以 root 执行：sudo ./scripts/setup-desktop.sh
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
DESKTOP_USER="${DESKTOP_USER:-jinghu}"
DESKTOP_PASS="${DESKTOP_PASS:-123456}"

echo "[jinghu-linux] 1/5 安装桌面、GPU、音频、蓝牙与网络软件包..."
pacman -Syu --noconfirm --needed \
  mesa vulkan-panfrost \
  niri sddm xwayland-satellite quickshell \
  squeekboard foot fuzzel mako waybar grim slurp wl-clipboard \
  pipewire pipewire-pulse pipewire-alsa wireplumber alsa-utils \
  bluez bluez-utils networkmanager wireless-regdb upower brightnessctl \
  xdg-desktop-portal-gtk xdg-desktop-portal-gnome polkit-gnome qt6-wayland \
  noto-fonts noto-fonts-cjk firefox \
  sudo python openssh usbutils pciutils nano

echo "[jinghu-linux] 2/5 安装 DankMaterialShell (DMS) ARM64..."
if ! command -v dms >/dev/null 2>&1; then
  TMP_DMS="$(mktemp -d)"
  DMS_VERSION="${DMS_VERSION:-v1.6.3}"
  DMS_SRC="${DMS_TARBALL:-}"
  if [ -n "$DMS_SRC" ] && [ -f "$DMS_SRC" ]; then
    cp -f "$DMS_SRC" "$TMP_DMS/dms-full-arm64.tar.gz"
  elif curl -fL --retry 3 -o "$TMP_DMS/dms-full-arm64.tar.gz" \
      "https://github.com/AvengeMedia/DankMaterialShell/releases/download/${DMS_VERSION}/dms-full-arm64.tar.gz"; then
    :
  else
    echo "[jinghu-linux] 警告：DMS 下载失败，将回退到 waybar + mako，联网后可手动安装 dms"
    rm -f "$TMP_DMS/dms-full-arm64.tar.gz"
  fi
  if [ -f "$TMP_DMS/dms-full-arm64.tar.gz" ]; then
    tar -xzf "$TMP_DMS/dms-full-arm64.tar.gz" -C "$TMP_DMS"
    DMS_BIN="$(find "$TMP_DMS" -type f -name 'dms' | head -n1)"
    if [ -n "$DMS_BIN" ]; then
      install -m 0755 -o root -g root "$DMS_BIN" /usr/local/bin/dms
      echo "[jinghu-linux] 已安装 /usr/local/bin/dms"
    fi
  fi
  rm -rf "$TMP_DMS"
fi

echo "[jinghu-linux] 3/5 初始化系统语言、时区与主机名..."
echo "jinghu-linux" > /etc/hostname
ln -sf /usr/share/zoneinfo/Asia/Shanghai /etc/localtime
sed -i 's/^#en_US.UTF-8 UTF-8/en_US.UTF-8 UTF-8/' /etc/locale.gen
sed -i 's/^#zh_CN.UTF-8 UTF-8/zh_CN.UTF-8 UTF-8/' /etc/locale.gen
locale-gen || true
echo "LANG=zh_CN.UTF-8" > /etc/locale.conf

echo "[jinghu-linux] 4/5 创建默认桌面用户 ($DESKTOP_USER)..."
if ! id "$DESKTOP_USER" >/dev/null 2>&1; then
  useradd -m -G wheel,video,audio,input,render -s /bin/bash "$DESKTOP_USER"
fi
echo "${DESKTOP_USER}:${DESKTOP_PASS}" | chpasswd

echo "[jinghu-linux] 5/5 应用 rootfs-overlay 并启用开机服务..."
DESKTOP_USER="$DESKTOP_USER" "$SCRIPT_DIR/install-overlay.sh" /

echo "[jinghu-linux] 完成！重启后将自动登录 $DESKTOP_USER 进入 Niri + DMS 桌面（默认密码：$DESKTOP_PASS）。"
