#!/usr/bin/env bash
set -euo pipefail
WORK=/home/ayyy/jinghu_linux_touch_work
KOUT=/home/ayyy/jinghu_linux_k618_out
export LOCALVERSION=""

python3 - << 'PY'
from pathlib import Path
p = Path("/home/ayyy/jinghu_linux_touch_work/goodix_ts_core.c")
s = p.read_text()

if "goodix_core_data->sync_mode = DIFF_AUTO_SYNC;" in s:
    s = s.replace("goodix_core_data->sync_mode = DIFF_AUTO_SYNC;", "goodix_core_data->sync_mode = NO_SYNC;", 1)

old_resume = """\tif (!core_data->enable_touch_raw)
\t\tgoodix_htc_enable(0);"""
new_resume = """\tif (!core_data->enable_touch_raw) {
\t\tgoodix_htc_enable(0);
\t\tgoodix_htc_set_active_scan_rate(120);
\t}"""
if old_resume in s:
    s = s.replace(old_resume, new_resume, 1)

old_init = """\tgoodix_core_data->enable_touch_raw = 0;
\tgoodix_htc_enable(0);"""
new_init = """\tgoodix_core_data->enable_touch_raw = 0;
\tgoodix_htc_enable(0);
\tgoodix_htc_set_active_scan_rate(120);"""
if old_init in s:
    s = s.replace(old_init, new_init, 1)

p.write_text(s)
print("PATCHED goodix_ts_core.c OK")
PY

make -C "$KOUT" M="$WORK" ARCH=arm64 LLVM=1 LOCALVERSION= clean || true
rm -f "$WORK/goodix_core.signed.ko" "$WORK/xiaomi_touch_jinghu.signed.ko"
K2WS=/home/ayyy/jinghu_linux_k2ws
make -C "$KOUT" M="$WORK" ARCH=arm64 LLVM=1 LOCALVERSION= \
  KERNEL_SRC="$K2WS/common" \
  CONFIG_TOUCHSCREEN_GOODIX_BRL_9916R=m \
  CONFIG_TOUCHSCREEN_XIAOMI_TOUCHFEATURE_O80=m \
  EXTRA_CFLAGS="-Wno-error -I$K2WS/xring-modules/include -I$K2WS/xring-uapi -I$K2WS/include -I$K2WS/platform/O1 -I$K2WS/xring_dt_inc -I$WORK -I$WORK/xiaomi" \
  KBUILD_MODPOST_WARN=1 \
  -j$(nproc) modules
llvm-strip --strip-debug "$WORK/goodix_core.ko" -o "$WORK/goodix_core.signed.ko"
"$KOUT/scripts/sign-file" sha1 "$KOUT/certs/signing_key.pem" "$KOUT/certs/signing_key.x509" "$WORK/goodix_core.signed.ko"
llvm-strip --strip-debug "$WORK/xiaomi_touch_jinghu.ko" -o "$WORK/xiaomi_touch_jinghu.signed.ko"
"$KOUT/scripts/sign-file" sha1 "$KOUT/certs/signing_key.pem" "$KOUT/certs/signing_key.x509" "$WORK/xiaomi_touch_jinghu.signed.ko"
cp "$WORK/goodix_core.signed.ko" /mnt/f/WOA/jinghu_linux/goodix_core.ko
cp "$WORK/goodix_core.signed.ko" /mnt/f/WOA/jinghu_linux/out/goodix_core.ko
cp "$WORK/xiaomi_touch_jinghu.signed.ko" /mnt/f/WOA/jinghu_linux/out/xiaomi_touch_jinghu.ko
ls -la "$WORK/goodix_core.signed.ko" "$WORK/xiaomi_touch_jinghu.signed.ko"
modinfo "$WORK/goodix_core.signed.ko" "$WORK/xiaomi_touch_jinghu.signed.ko" | grep -E "filename|vermagic|signer"
