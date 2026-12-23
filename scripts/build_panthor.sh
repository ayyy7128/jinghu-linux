#!/usr/bin/env bash
set -euo pipefail
WORK=/home/ayyy/jinghu_linux_panthor_work
KSRC=/home/ayyy/jinghu_linux_k618
KOUT=/home/ayyy/jinghu_linux_k618_out
export LOCALVERSION=""

rm -rf "$WORK"
mkdir -p "$WORK"
cp -a "$KSRC/drivers/gpu/drm/panthor/." "$WORK/"

python3 - << 'PY'
from pathlib import Path
work = Path("/home/ayyy/jinghu_linux_panthor_work")

# 1. panthor_drv.c: add arm,mali-midgard
p = work / "panthor_drv.c"
s = p.read_text()
old = '\t{ .compatible = "arm,mali-valhall-csf" },'
new = old + '\n\t{ .compatible = "arm,mali-midgard" },'
assert old in s, "drv.c match failed"
p.write_text(s.replace(old, new, 1))

# 2. panthor_fw.c: optional lowercase "job" then fallback "JOB" (no -ENXIO dmesg spam)
p = work / "panthor_fw.c"
s = p.read_text()
old = '\tirq = platform_get_irq_byname(to_platform_device(ptdev->base.dev), "job");'
new = (
    '\tirq = platform_get_irq_byname_optional(to_platform_device(ptdev->base.dev), "job");\n'
    '\tif (irq <= 0)\n'
    '\t\tirq = platform_get_irq_byname(to_platform_device(ptdev->base.dev), "JOB");'
)
assert old in s, "fw.c match failed"
p.write_text(s.replace(old, new, 1))

# 3. panthor_mmu.c: optional lowercase "mmu" then fallback "MMU"
p = work / "panthor_mmu.c"
s = p.read_text()
old = '\tirq = platform_get_irq_byname(to_platform_device(ptdev->base.dev), "mmu");'
new = (
    '\tirq = platform_get_irq_byname_optional(to_platform_device(ptdev->base.dev), "mmu");\n'
    '\tif (irq <= 0)\n'
    '\t\tirq = platform_get_irq_byname(to_platform_device(ptdev->base.dev), "MMU");'
)
assert old in s, "mmu.c match failed"
p.write_text(s.replace(old, new, 1))

# 4. panthor_gpu.c: optional lowercase "gpu" then fallback "GPU"
p = work / "panthor_gpu.c"
s = p.read_text()
old = '\tirq = platform_get_irq_byname(to_platform_device(ptdev->base.dev), "gpu");'
new = (
    '\tirq = platform_get_irq_byname_optional(to_platform_device(ptdev->base.dev), "gpu");\n'
    '\tif (irq < 0)\n'
    '\t\tirq = platform_get_irq_byname(to_platform_device(ptdev->base.dev), "GPU");'
)
assert old in s, "gpu.c match failed"
p.write_text(s.replace(old, new, 1))

# 5b. panthor_device.c: make core clock optional for XRING O1 (managed by xr_gpufreq)
#     and forbid runtime autosuspend (50ms suspend/reset triggers XRING O1 hardware reset)
p = work / "panthor_device.c"
s = p.read_text()
old = '\tptdev->clks.core = devm_clk_get(ptdev->base.dev, NULL);'
new = '\tptdev->clks.core = devm_clk_get_optional(ptdev->base.dev, NULL);'
assert old in s, "device.c clk match failed"
s = s.replace(old, new, 1)
old_pm = '\tpm_runtime_set_autosuspend_delay(ptdev->base.dev, 50);\n\tpm_runtime_use_autosuspend(ptdev->base.dev);'
new_pm = '\tpm_runtime_forbid(ptdev->base.dev);\n\tpm_runtime_set_autosuspend_delay(ptdev->base.dev, 50);\n\tpm_runtime_use_autosuspend(ptdev->base.dev);'
assert old_pm in s, "device.c pm_runtime match failed"
p.write_text(s.replace(old_pm, new_pm, 1))

# 5. panthor_devfreq.c: support gpu-supply (XRING O1 gpu_subsys/vdd_gpu)
p = work / "panthor_devfreq.c"
s = p.read_text()
if "#include <linux/of.h>" not in s:
    s = "#include <linux/of.h>\n" + s
old = """\tret = devm_pm_opp_set_regulators(dev, reg_names);
\tif (ret) {
\t\tif (ret != -EPROBE_DEFER)
\t\t\tDRM_DEV_ERROR(dev, "Couldn't set OPP regulators\\n");

\t\treturn ret;
\t}"""
new = """\tif (of_property_present(dev->of_node, "gpu-supply")) {
\t\tret = devm_regulator_get_enable_optional(dev, "gpu");
\t\tif (ret && ret != -ENODEV) {
\t\t\tif (ret != -EPROBE_DEFER)
\t\t\t\tDRM_DEV_ERROR(dev, "Couldn't retrieve/enable gpu supply\\n");
\t\t\treturn ret;
\t\t}
\t} else {
\t\tret = devm_pm_opp_set_regulators(dev, reg_names);
\t\tif (ret) {
\t\t\tif (ret != -EPROBE_DEFER)
\t\t\t\tDRM_DEV_ERROR(dev, "Couldn't set OPP regulators\\n");

\t\t\treturn ret;
\t\t}
\t}"""
assert old in s, "devfreq.c match failed"
old_opp = """\tcur_freq = clk_get_rate(ptdev->clks.core);"""
new_opp = """\tif (!ptdev->clks.core) {
\t\tptdev->current_frequency = 334230000;
\t\tptdev->fast_rate = 334230000;
\t\tDRM_DEV_INFO(dev, "No core clk in DT, skipping devfreq (using xr_gpufreq)\\n");
\t\treturn 0;
\t}
\tcur_freq = clk_get_rate(ptdev->clks.core);"""
assert old_opp in s, "devfreq.c cur_freq match failed"
s = s.replace(old_opp, new_opp, 1)
p.write_text(s.replace(old, new, 1))
print("PATCHED ALL 5 FILES OK")
PY

make -C "$KOUT" M="$WORK" ARCH=arm64 LLVM=1 LOCALVERSION= -j$(nproc) modules
llvm-strip --strip-debug "$WORK/panthor.ko" -o "$WORK/panthor.signed.ko"
"$KOUT/scripts/sign-file" sha1 "$KOUT/certs/signing_key.pem" "$KOUT/certs/signing_key.x509" "$WORK/panthor.signed.ko"
ls -la "$WORK/panthor.signed.ko"
modinfo "$WORK/panthor.signed.ko" | grep -E "filename|vermagic|alias|signer"
cp "$WORK/panthor.signed.ko" /mnt/f/WOA/jinghu_linux/panthor.ko
