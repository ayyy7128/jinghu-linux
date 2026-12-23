#!/usr/bin/env python3
r"""
Build jinghu Linux ARM64 6.18.21 Kernel by ayyy (VA_BITS=48, Dijun-BBG, Desktop Linux features).
  - Source baseline: /home/ayyy/dijun_kbuild/kernel618 (NEVER modified)
  - Isolated work  : /home/ayyy/jinghu_linux_k618
  - Build out      : /home/ayyy/jinghu_linux_k618_out
  - Exported Image : F:\WOA\jinghu_linux\out\linux_esp\LINUX\Image (+ LINUX\Image compat copy)
"""
import hashlib
import subprocess
import sys
from pathlib import Path

sys.stdout.reconfigure(encoding="utf-8", errors="replace")

OUT_ESP = Path(r"F:\WOA\jinghu_linux\out\linux_esp\LINUX")
OUT_ESP_LINUX = Path(r"F:\WOA\jinghu_linux\out\linux_esp\LINUX")
OUT_ESP.mkdir(parents=True, exist_ok=True)
OUT_ESP_LINUX.mkdir(parents=True, exist_ok=True)

WSL_SCRIPT = r"""
set -e
set -o pipefail

SRC_BASE="/home/ayyy/dijun_kbuild/kernel618"
WORK="/home/ayyy/jinghu_linux_k618"
OUT="/home/ayyy/jinghu_linux_k618_out"
REPO_K="/mnt/f/WOA/jinghu_linux/kernel/xiaomi-dijun-kernel"
FRAG="/mnt/f/WOA/jinghu_linux/kernel/jinghu-linux.config"
WIN_OUT="/mnt/f/WOA/jinghu_linux/out/linux_esp/LINUX"
WIN_OUT_LINUX="/mnt/f/WOA/jinghu_linux/out/linux_esp/LINUX"

if [ ! -d "$WORK/.git" ]; then
  echo "[1/5] Cloning isolated kernel worktree $WORK from $SRC_BASE..."
  rm -rf "$WORK"
  git clone --local "$SRC_BASE" "$WORK"
fi

cd "$WORK"
echo "[2/5] Applying Dijun-BBG (4-LUN UFS Ring-0 brick guard) patches if not applied..."
if [ ! -f drivers/android/dijun_opt4_engine.c ]; then
  git apply "$REPO_K/patches/10-xring-opt/0002-xring-bbg-and-wakelock-guards.patch"
  git apply "$REPO_K/patches/10-xring-opt/0006-bbg-lock-by-stable-sdev-lun.patch"
  echo "[OK] Applied Dijun-BBG patches"
else
  echo "[OK] Dijun-BBG already applied"
fi

echo "[2b/5] Applying jinghu Linux hardware identity patches (cpuinfo model name + DT DMI fallback)..."
python3 - <<'PY'
from pathlib import Path

# 1. arch/arm64/kernel/cpuinfo.c: expose "model name" on 64-bit ARM64 for desktop system monitors (dgop/DMS)
cpuinfo_path = Path("/home/ayyy/jinghu_linux_k618/arch/arm64/kernel/cpuinfo.c")
cpuinfo_src = cpuinfo_path.read_text(encoding="utf-8")
if "jinghu_cpuinfo_model_v1" not in cpuinfo_src:
    if "#include <linux/of.h>" not in cpuinfo_src:
        cpuinfo_src = cpuinfo_src.replace(
            "#include <linux/init.h>\n",
            "#include <linux/init.h>\n#include <linux/of.h>\n",
            1,
        )
    old_block = (
        '\tseq_printf(m, "processor\\t: %d\\n", cpu);\n'
        '\tif (compat)\n'
        '\t\tseq_printf(m, "model name\\t: ARMv8 Processor rev %d (%s)\\n",\n'
        '\t\t\t   MIDR_REVISION(midr), COMPAT_ELF_PLATFORM);'
    )
    new_block = (
        '\tseq_printf(m, "processor\\t: %d\\n", cpu);\n'
        '\tif (compat) {\n'
        '\t\tseq_printf(m, "model name\\t: ARMv8 Processor rev %d (%s)\\n",\n'
        '\t\t\t   MIDR_REVISION(midr), COMPAT_ELF_PLATFORM);\n'
        '\t} else {\n'
        '\t\t/* jinghu_cpuinfo_model_v1 */\n'
        '\t\tif (of_machine_is_compatible("XiaoMi,Xring_o1-o80-pad"))\n'
        '\t\t\tseq_puts(m, "model name\\t: Xiaomi XRING O1\\n");\n'
        '\t\telse\n'
        '\t\t\tseq_printf(m, "model name\\t: ARMv9 Processor rev %d\\n", MIDR_REVISION(midr));\n'
        '\t}'
    )
    assert old_block in cpuinfo_src, "cpuinfo.c anchor not found"
    cpuinfo_path.write_text(cpuinfo_src.replace(old_block, new_block, 1), encoding="utf-8")
    print("[OK] Patched arch/arm64/kernel/cpuinfo.c")
else:
    print("[OK] arch/arm64/kernel/cpuinfo.c already patched")

# 2. drivers/firmware/dmi_scan.c: DT-backed DMI sysfs fallback when booted via raw FDT (no SMBIOS)
dmi_path = Path("/home/ayyy/jinghu_linux_k618/drivers/firmware/dmi_scan.c")
dmi_src = dmi_path.read_text(encoding="utf-8")
if "jinghu_dt_dmi_v1" not in dmi_src:
    if "#include <linux/of.h>" not in dmi_src:
        dmi_src = dmi_src.replace(
            "#include <linux/init.h>\n",
            "#include <linux/init.h>\n#include <linux/of.h>\n",
            1,
        )
    old_walk_early = (
        "static int __init dmi_walk_early(void (*decode)(const struct dmi_header *,\n"
        "\t\tvoid *))\n"
        "{\n"
        "\tu8 *buf;\n"
        "\tu32 orig_dmi_len = dmi_len;\n"
    )
    new_walk_early = (
        "static int __init dmi_walk_early(void (*decode)(const struct dmi_header *,\n"
        "\t\tvoid *))\n"
        "{\n"
        "\tu8 *buf;\n"
        "\tu32 orig_dmi_len = dmi_len;\n\n"
        "\tif (!dmi_base || !orig_dmi_len)\n"
        "\t\treturn -ENXIO;\n"
    )
    assert old_walk_early in dmi_src, "dmi_walk_early anchor not found"
    dmi_src = dmi_src.replace(old_walk_early, new_walk_early, 1)

    old_err = (
        " error:\n"
        '\tpr_info("DMI not present or invalid.\\n");\n'
        "}"
    )
    new_err = (
        " error:\n"
        "\t/* jinghu_dt_dmi_v1: populate read-only DMI identifiers from DT on raw FDT boot */\n"
        '\tif (IS_ENABLED(CONFIG_OF) && of_machine_is_compatible("XiaoMi,Xring_o1-o80-pad")) {\n'
        '\t\tdmi_ident[DMI_BIOS_VENDOR] = "ayyy (Silicium UEFI)";\n'
        '\t\tdmi_ident[DMI_BIOS_VERSION] = "v80-jinghu-linux";\n'
        '\t\tdmi_ident[DMI_BIOS_DATE] = "12/23/2026";\n'
        '\t\tdmi_ident[DMI_SYS_VENDOR] = "Xiaomi";\n'
        '\t\tdmi_ident[DMI_PRODUCT_NAME] = "Xiaomi Pad 7 Ultra";\n'
        '\t\tdmi_ident[DMI_PRODUCT_VERSION] = "jinghu (O80)";\n'
        '\t\tdmi_ident[DMI_PRODUCT_FAMILY] = "Xiaomi Pad";\n'
        '\t\tdmi_ident[DMI_BOARD_VENDOR] = "Xiaomi";\n'
        '\t\tdmi_ident[DMI_BOARD_NAME] = "jinghu (XRING O1)";\n'
        '\t\tdmi_ident[DMI_BOARD_VERSION] = "O80";\n'
        '\t\tdmi_ident[DMI_CHASSIS_VENDOR] = "Xiaomi";\n'
        '\t\tdmi_ident[DMI_CHASSIS_TYPE] = "30";\n'
        "\t\tdmi_format_ids(dmi_ids_string, sizeof(dmi_ids_string));\n"
        '\t\tpr_info("DMI (DT): %s\\n", dmi_ids_string);\n'
        "\t\tdmi_available = 1;\n"
        "\t\treturn;\n"
        "\t}\n"
        '\tpr_info("DMI not present or invalid.\\n");\n'
        "}"
    )
    assert old_err in dmi_src, "dmi_scan_machine error anchor not found"
    dmi_src = dmi_src.replace(old_err, new_err, 1)

    old_init = (
        "\tif (!dmi_available)\n"
        "\t\treturn 0;\n\n"
        "\t/*\n"
        "\t * Set up dmi directory at /sys/firmware/dmi."
    )
    new_init = (
        "\tif (!dmi_available || !dmi_base || !dmi_len)\n"
        "\t\treturn 0;\n\n"
        "\t/*\n"
        "\t * Set up dmi directory at /sys/firmware/dmi."
    )
    assert old_init in dmi_src, "dmi_init anchor not found"
    dmi_src = dmi_src.replace(old_init, new_init, 1)

    old_walk = (
        "\tif (!dmi_available)\n"
        "\t\treturn -ENXIO;\n\n"
        "\tbuf = dmi_remap(dmi_base, dmi_len);"
    )
    new_walk = (
        "\tif (!dmi_available || !dmi_base || !dmi_len)\n"
        "\t\treturn -ENXIO;\n\n"
        "\tbuf = dmi_remap(dmi_base, dmi_len);"
    )
    assert old_walk in dmi_src, "dmi_walk anchor not found"
    dmi_src = dmi_src.replace(old_walk, new_walk, 1)

    dmi_path.write_text(dmi_src, encoding="utf-8")
    print("[OK] Patched drivers/firmware/dmi_scan.c")
else:
    print("[OK] drivers/firmware/dmi_scan.c already patched")

# 2b. Guard dmi_check_system(NULL) / dmi_first_match(NULL) — xring_i2c.ko calls dmi_check_system(NULL)
dmi_src = dmi_path.read_text(encoding="utf-8")
if "jinghu_dmi_null_guard_v1" not in dmi_src:
    old_chk = "int dmi_check_system(const struct dmi_system_id *list)\n{\n\tint count = 0;\n\tconst struct dmi_system_id *d;\n\n\tfor (d = list; !dmi_is_end_of_table(d); d++)"
    new_chk = "int dmi_check_system(const struct dmi_system_id *list)\n{\n\tint count = 0;\n\tconst struct dmi_system_id *d;\n\n\t/* jinghu_dmi_null_guard_v1 */\n\tif (!list)\n\t\treturn 0;\n\n\tfor (d = list; !dmi_is_end_of_table(d); d++)"
    assert old_chk in dmi_src, "dmi_check_system anchor not found"
    dmi_src = dmi_src.replace(old_chk, new_chk, 1)

    old_fm = "const struct dmi_system_id *dmi_first_match(const struct dmi_system_id *list)\n{\n\tconst struct dmi_system_id *d;\n\n\tfor (d = list; !dmi_is_end_of_table(d); d++)"
    new_fm = "const struct dmi_system_id *dmi_first_match(const struct dmi_system_id *list)\n{\n\tconst struct dmi_system_id *d;\n\n\tif (!list)\n\t\treturn NULL;\n\n\tfor (d = list; !dmi_is_end_of_table(d); d++)"
    assert old_fm in dmi_src, "dmi_first_match anchor not found"
    dmi_src = dmi_src.replace(old_fm, new_fm, 1)

    dmi_path.write_text(dmi_src, encoding="utf-8")
    print("[OK] Patched dmi_check_system/dmi_first_match NULL guard in drivers/firmware/dmi_scan.c")
else:
    print("[OK] dmi_check_system NULL guard already present")
PY

echo "[3/5] Merging jinghu-linux kernel config..."
mkdir -p "$OUT"
cp -f "$REPO_K/configs/6.18/dijun-os4.0.5.0.config" "$OUT/.config"
KCONFIG_CONFIG="$OUT/.config" scripts/kconfig/merge_config.sh -m -O "$OUT" \
  "$OUT/.config" \
  "$REPO_K/configs/6.18/fragments/k1-bbml2-docker-podman.config" \
  "$FRAG"

# Enable Dijun-BBG config if present
echo "CONFIG_XRING_BBG=y" >> "$OUT/.config"

make O="$OUT" ARCH=arm64 LLVM=1 LLVM_IAS=1 LOCALVERSION= olddefconfig

echo "[INFO] Verifying key jinghu Linux kernel options:"
grep -E "^CONFIG_(LOCALVERSION|DMI|DMIID|CFG80211|NTFS3_FS|ARM64_VA_BITS|ARM64_4K_PAGES|DEVTMPFS|USER_NS|PID_NS|SYSVIPC|DRM_SIMPLEDRM|DRM_PANTHOR|MODVERSIONS|HZ)=" "$OUT/.config" || true

echo "[4/5] Compiling Image & in-tree modules (-j$(nproc))..."
touch "$WORK/protected_module_names_list"
make O="$OUT" ARCH=arm64 LLVM=1 LLVM_IAS=1 LOCALVERSION= KBUILD_BUILD_USER=ayyy KBUILD_BUILD_HOST=jinghu-linux -j"$(nproc)" Image modules
echo "[INFO] Built kernel release: $(cat "$OUT/include/config/kernel.release")"

echo "[5/5] Exporting Image & cmdline.txt to $WIN_OUT_LINUX and $WIN_OUT..."
mkdir -p "$WIN_OUT" "$WIN_OUT_LINUX"
cp -f "$OUT/arch/arm64/boot/Image" "$WIN_OUT_LINUX/Image"
cp -f "$OUT/arch/arm64/boot/Image" "$WIN_OUT/Image"
cp -f "$OUT/.config" "/mnt/f/WOA/jinghu_linux/out/jinghu-linux-6.18.21-ayyy.config"
cat > "$WIN_OUT_LINUX/cmdline.txt" <<'EOF'
kasan=off nokaslr panic=5 root=LABEL=LINUX rootwait rw console=tty0 loglevel=7 ignore_loglevel printk.devkmsg=on log_buf_len=2M clk_ignore_unused pd_ignore_unused loop.max_part=7 disable_dma32=on fw_devlink.strict=0 pstore.compress=none dfxswitch=000011111110110010000100000000100 hwid.hwid_value=0x90000 hwid.project=0x2 hwid.project_name=jinghu hwid.hwc=CN hwid.hwlevel=MP hwid.hwversion=2.9.0
EOF
cp -f "$WIN_OUT_LINUX/cmdline.txt" "$WIN_OUT/cmdline.txt"
ls -lh "$WIN_OUT_LINUX/Image" "$WIN_OUT_LINUX/cmdline.txt" "$WIN_OUT/Image"
"""

def main():
    res = subprocess.run(["wsl", "-e", "bash", "-lc", WSL_SCRIPT])
    if res.returncode != 0:
        sys.exit(res.returncode)
    img = OUT_ESP_LINUX / "Image"
    if img.exists():
        h = hashlib.sha256(img.read_bytes()).hexdigest()
        print(f"[SHA256] Image: {h} ({img.stat().st_size} B)")

if __name__ == "__main__":
    main()
