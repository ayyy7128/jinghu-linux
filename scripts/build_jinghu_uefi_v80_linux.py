#!/usr/bin/env python3
r"""
Build Xiaomi Pad 7 Ultra (jinghu / XRING O1) UEFI v80 Multi-Boot + Linux Image (by ayyy).
  - Source baseline: /home/ayyy/silicium_jinghu_v79_multiboot (NEVER modified)
  - Isolated work  : /home/ayyy/silicium_jinghu_v80_linux
  - Output dir     : F:\WOA\jinghu_linux\out\
"""
import hashlib
import subprocess
import sys
from pathlib import Path

sys.stdout.reconfigure(encoding="utf-8", errors="replace")

OUT_DIR = Path(r"F:\WOA\jinghu_linux\out")
OUT_DIR.mkdir(parents=True, exist_ok=True)

WSL_BUILD_SCRIPT = r"""
set -e
set -o pipefail

SRC_TREE="/home/ayyy/silicium_jinghu_v79_multiboot"
WORK="/home/ayyy/silicium_jinghu_v80_linux"
LINUX_UEFI="/mnt/f/WOA/jinghu_linux/uefi"
OUT="/mnt/f/WOA/jinghu_linux/out"

if [ ! -d "$SRC_TREE/Mu_Basecore" ]; then
  echo "FATAL: Missing baseline WSL tree $SRC_TREE" >&2
  exit 1
fi

echo "[1/5] Preparing isolated WSL build tree $WORK from $SRC_TREE..."
rm -rf "$WORK"
mkdir -p "$WORK"
rsync -a --exclude='Build/' --exclude='.git/' "$SRC_TREE/" "$WORK/"

echo "[2/5] Installing O1LinuxBoot application..."
APP_DIR="$WORK/Silicon/Xring/O1Pkg/Applications/O1LinuxBoot"
mkdir -p "$APP_DIR"
cp -f "$LINUX_UEFI/O1LinuxBoot/O1LinuxBoot.c" "$APP_DIR/"
cp -f "$LINUX_UEFI/O1LinuxBoot/O1LinuxBoot.inf" "$APP_DIR/"
cp -f "$WORK/Silicon/Xring/O1Pkg/Applications/O1AndroidBoot/O1LinuxJump.S" "$APP_DIR/"

echo "[3/5] Patching O1Pkg.dec, O1MultiBootMenuLib, jinghu.dsc, jinghu.fdf..."
python3 - <<'PY'
from pathlib import Path

root = Path('/home/ayyy/silicium_jinghu_v80_linux')

# 1. O1Pkg.dec
dec = root / 'Silicon/Xring/O1Pkg/O1Pkg.dec'
txt = dec.read_text(encoding='utf-8')
guid_line = '  gO1LinuxBootFileGuid           = { 0x8B2E4D19, 0x5C73, 0x4A91, { 0xB6, 0x04, 0x3F, 0x9A, 0x2E, 0x1C, 0x7D, 0x02 } }\n'
if 'gO1LinuxBootFileGuid' not in txt:
    anchor = '  gO1AndroidBootFileGuid'
    idx = txt.index(anchor)
    eol = txt.index('\n', idx) + 1
    txt = txt[:eol] + guid_line + txt[eol:]
    dec.write_text(txt, encoding='utf-8')
    print('[OK] Patched O1Pkg.dec')

# 2. O1MultiBootMenuLib.inf
minf = root / 'Silicon/Xring/O1Pkg/Library/O1MultiBootMenuLib/O1MultiBootMenuLib.inf'
txt = minf.read_text(encoding='utf-8')
if 'gO1LinuxBootFileGuid' not in txt:
    txt = txt.replace('  gO1AndroidBootFileGuid\n', '  gO1AndroidBootFileGuid\n  gO1LinuxBootFileGuid\n', 1)
    minf.write_text(txt, encoding='utf-8')
    print('[OK] Patched O1MultiBootMenuLib.inf')

# 3. O1MultiBootMenuLib.c (3 -> 4 items: add Linux ARM64)
mc = root / 'Silicon/Xring/O1Pkg/Library/O1MultiBootMenuLib/O1MultiBootMenuLib.c'
txt = mc.read_text(encoding='utf-8')
assert 'MENU_ITEM_COUNT        3U' in txt, 'MENU_ITEM_COUNT anchor missing'
txt = txt.replace(
    '"XIAOMI PAD 7 ULTRA - MULTI BOOT"',
    '"XIAOMI PAD 7 ULTRA - MULTI BOOT (BY AYYY)"',
    1
)
txt = txt.replace(
    'extern EFI_GUID gO1AndroidBootFileGuid;\n',
    'extern EFI_GUID gO1AndroidBootFileGuid;\nextern EFI_GUID gO1LinuxBootFileGuid;\n',
    1
)
txt = txt.replace('#define MENU_ITEM_COUNT        3U', '#define MENU_ITEM_COUNT        4U', 1)
txt = txt.replace(
    '    "2. ANDROID HYPEROS (SLOT _A)",\n    "3. POWER OFF"',
    '    "2. ANDROID HYPEROS (SLOT _A)",\n    "3. LINUX",\n    "4. POWER OFF"',
    1
)
txt = txt.replace(
    'ItemH     = (CardH * 18U) / 100U;',
    'ItemH     = (CardH * 13U) / 100U;',
    1
)
txt = txt.replace(
    'ItemGap   = (CardH * 4U) / 100U;',
    'ItemGap   = (CardH * 3U) / 100U;',
    1
)
old_else = '''        } else if (Selected == 2) {
          DrawMenuScreen (Gop, Selected, FALSE, 0, "SHUTTING DOWN...");'''
new_else = '''        } else if (Selected == 2) {
          DrawMenuScreen (Gop, Selected, FALSE, 0, "LOADING LINUX...");
          gBS->Stall (150000);
          (VOID)LaunchFvApplication (&gO1LinuxBootFileGuid);
          AutoActive = FALSE;
          ClearedBg  = FALSE;
          NeedRedraw = TRUE;
          continue;
        } else if (Selected == 3) {
          DrawMenuScreen (Gop, Selected, FALSE, 0, "SHUTTING DOWN...");'''
assert old_else in txt, 'Selected == 2 anchor missing'
txt = txt.replace(old_else, new_else, 1)
# Also allow key '4' if digit keys are handled
txt = txt.replace("Key.UnicodeChar == L'3'", "Key.UnicodeChar == L'3' || Key.UnicodeChar == L'4'")
mc.write_text(txt, encoding='utf-8')
print('[OK] Patched O1MultiBootMenuLib.c')

# 4. jinghu.dsc and Include/Extra.inc
for fname in ['Platforms/Xiaomi/jinghuPkg/jinghu.dsc', 'Platforms/Xiaomi/jinghuPkg/Include/Extra.inc']:
    p = root / fname
    t = p.read_text(encoding='utf-8')
    if 'O1LinuxBoot.inf' not in t:
        if fname.endswith('.dsc'):
            anchor = 'O1Pkg/Applications/O1AndroidBoot/O1AndroidBoot.inf'
            assert anchor in t, f'anchor missing in {fname}'
            t = t.replace(anchor, anchor + '\n  O1Pkg/Applications/O1LinuxBoot/O1LinuxBoot.inf', 1)
        else:
            anchor = 'INF O1Pkg/Applications/O1AndroidBoot/O1AndroidBoot.inf'
            assert anchor in t, f'anchor missing in {fname}'
            t = t.replace(anchor, anchor + '\n  INF O1Pkg/Applications/O1LinuxBoot/O1LinuxBoot.inf', 1)
        p.write_text(t, encoding='utf-8')
        print(f'[OK] Patched {fname}')
PY

echo "[4/5] Building jinghu UEFI v80 (Linux Multi-Boot) with CLANGDWARF..."
cd "$WORK"
export WORKSPACE="$WORK"
export EDK_TOOLS_PATH="$WORKSPACE/Mu_Basecore/BaseTools"
export PACKAGES_PATH="$WORKSPACE:$WORKSPACE/Mu_Basecore:$WORKSPACE/Silicon/Xring:$WORKSPACE/Silicon/Silicium:$WORKSPACE/Common/Mu:$WORKSPACE/Common/Mu_OEM_Sample:$WORKSPACE/Platforms:$WORKSPACE/Platforms/Xiaomi"
export PATH="$EDK_TOOLS_PATH/BinWrappers/PosixLike:$EDK_TOOLS_PATH/Source/c/bin:$PATH"
export PYTHON_COMMAND=python3
export CLANG_BIN=/usr/bin/
export CLANG_HOST_BIN=/usr/bin/

build -p Platforms/Xiaomi/jinghuPkg/jinghu.dsc -a AARCH64 -t CLANGDWARF -b DEBUG \
  -D ENABLE_SECUREBOOT=0 -D FD_BASE=0x100000000 -D FD_SIZE=0x400000 -D FD_BLOCKS=0x400 \
  2>&1 | tee /tmp/jinghu_build_v80_linux.log | tail -40

echo "[5/5] Packing Mu-jinghu-v80-linux.img..."
FD="$WORK/Build/jinghuPkg/DEBUG_CLANGDWARF/FV/SILICIUM_UEFI.fd"
EFI="$WORK/Build/jinghuPkg/DEBUG_CLANGDWARF/AARCH64/O1LinuxBoot.efi"
BDSEFI="$WORK/Build/jinghuPkg/DEBUG_CLANGDWARF/AARCH64/BdsDxe.efi"
KERNEL="/tmp/jinghu_v80_linux_kernel"
IMG="/tmp/Mu-jinghu-v80-linux.img"

test -f "$FD" && test -f "$EFI" && test -f "$BDSEFI"
cat BootShim/BootShim.bin "$FD" > "$KERNEL"
python3 Resources/Scripts/mkbootimg.py --kernel "$KERNEL" -o "$IMG" --header_version 4
python3 - "$KERNEL" "$IMG" <<'PY'
import os, sys
kernel, image = sys.argv[1], sys.argv[2]
ks = os.path.getsize(kernel)
size = 4096 + ((ks + 4095) // 4096) * 4096
with open(image, "r+b") as f:
    f.truncate(size)
print(f"kernel={ks} image={os.path.getsize(image)} target={size}")
PY

cp -f "$IMG" "$OUT/Mu-jinghu-v80-linux.img"
cp -f "$IMG" "$OUT/Mu-jinghu-v80-linux.img"
cp -f "$FD"  "$OUT/SILICIUM_UEFI-jinghu-v80-linux.fd"
cp -f "$EFI" "$OUT/O1LinuxBoot-jinghu-v80-linux.efi"
cp -f "$BDSEFI" "$OUT/BdsDxe-jinghu-v80-linux.efi"
ls -lh "$OUT/Mu-jinghu-v80-linux.img" "$OUT/SILICIUM_UEFI-jinghu-v80-linux.fd" "$OUT/O1LinuxBoot-jinghu-v80-linux.efi"
"""

def main():
    res = subprocess.run(["wsl", "-e", "bash", "-lc", WSL_BUILD_SCRIPT])
    if res.returncode != 0:
        sys.exit(res.returncode)
    for name in ["Mu-jinghu-v80-linux.img", "SILICIUM_UEFI-jinghu-v80-linux.fd", "O1LinuxBoot-jinghu-v80-linux.efi"]:
        p = OUT_DIR / name
        if p.exists():
            h = hashlib.sha256(p.read_bytes()).hexdigest()
            print(f"[SHA256] {name}: {h} ({p.stat().st_size} B)")

if __name__ == "__main__":
    main()
