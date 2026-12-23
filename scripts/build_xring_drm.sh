#!/usr/bin/env bash
set -euo pipefail
STAGE=${STAGE:-/home/ayyy/jinghu_linux_mods_ayyy/stage/k6/dpu}
KSRC=/home/ayyy/jinghu_linux_k618
KOUT=/home/ayyy/jinghu_linux_k618_out
SYMVERS=${SYMVERS:-/home/ayyy/jinghu_linux_mods_ayyy/vendor-modules.symvers}
export LOCALVERSION=""

python3 - "$STAGE" << 'PY'
import sys
from pathlib import Path
stage = Path(sys.argv[1])

# 1. Fix dksm_iommu.c: never cast foreign dmabuf (like panthor drm_gem_object) to xr_heap_buffer_header
p = stage / "dksm/iommu/dksm_iommu.c"
s = p.read_text()
if "jinghu_prime_fix_v1" not in s:
    old = """\tif (dma_buf) {
\t\tafbc_header_page_count = xr_dmabuf_get_headersize(dma_buf);
\t\tif (afbc_header_page_count > 0)  {
\t\t\tis_scramble_en = true;
\t\t} else {
\t\t\tis_scramble_en = false;
\t\t\tif (afbc_header_page_count < 0)
\t\t\t\tDPU_ERROR("get afbc header error!");
\t\t}
\t}"""
    new = """\t/* jinghu_prime_fix_v1: only call xr_dmabuf_get_headersize on xring dma-heap buffers;
\t * foreign DRM PRIME dmabufs (e.g. panthor) store drm_gem_object in dmabuf->priv. */
\tif (dma_buf && format_info->is_afbc && dma_buf->exp_name &&
\t    (!strncmp(dma_buf->exp_name, "system", 6) ||
\t     !strncmp(dma_buf->exp_name, "xring", 5) ||
\t     !strncmp(dma_buf->exp_name, "cma", 3) ||
\t     !strncmp(dma_buf->exp_name, "sga", 3) ||
\t     !strncmp(dma_buf->exp_name, "cga", 3) ||
\t     !strncmp(dma_buf->exp_name, "cpa", 3) ||
\t     !strncmp(dma_buf->exp_name, "carveout", 8))) {
\t\tafbc_header_page_count = xr_dmabuf_get_headersize(dma_buf);
\t\tif (afbc_header_page_count > 0)  {
\t\t\tis_scramble_en = true;
\t\t} else {
\t\t\tis_scramble_en = false;
\t\t\tif (afbc_header_page_count < 0)
\t\t\t\tDPU_ERROR("get afbc header error!");
\t\t}
\t} else {
\t\tis_scramble_en = false;
\t}"""
    assert old in s, "dksm_iommu.c patch anchor not found"
    p.write_text(s.replace(old, new, 1))
    print("PATCHED dksm_iommu.c OK")
else:
    print("dksm_iommu.c already patched")

# 2. Fix dpu_plane.c: advertise ONLY DRM_FORMAT_MOD_LINEAR (disable AFBC so Mesa Panthor uses LINEAR)
p2 = stage / "dpu_plane.c"
s2 = p2.read_text()
if "jinghu_linear_only_v1" not in s2:
    import re
    s2_new, n1 = re.subn(
        r'static const u64 plane_format_modifiers\[\] = \{.*?\};',
        '/* jinghu_linear_only_v1: expose LINEAR only until AFBC layout matches Mesa Panthor */\nstatic const u64 plane_format_modifiers[] = {\n\tDRM_FORMAT_MOD_LINEAR,\n\tDRM_FORMAT_MOD_INVALID\n};',
        s2, count=1, flags=re.S
    )
    assert n1 == 1, "plane_format_modifiers anchor not found"
    old_fn = """bool dpu_plane_format_mod_supported(struct drm_plane *plane,
\tuint32_t format, uint64_t modifier)
{
\treturn dpu_format_is_afbc_supported(FMT_MODULE_RCH, format, modifier);
}"""
    new_fn = """bool dpu_plane_format_mod_supported(struct drm_plane *plane,
\tuint32_t format, uint64_t modifier)
{
\tif (modifier != DRM_FORMAT_MOD_LINEAR)
\t\treturn false;
\treturn dpu_format_is_afbc_supported(FMT_MODULE_RCH, format, modifier);
}"""
    assert old_fn in s2_new, "dpu_plane_format_mod_supported anchor not found"
    s2_new = s2_new.replace(old_fn, new_fn, 1)
    p2.write_text(s2_new)
    print("PATCHED dpu_plane.c (LINEAR-only) OK")
else:
    print("dpu_plane.c already patched (LINEAR-only)")

# 3. Fix dpu_gem.c: clone dpu_gem_obj->sgt for PRIME export of dumb buffers (Mesa kmsro!)
#    and align dumb pitch to 64 bytes for Mali-G925 LINEAR scanout.
p3 = stage / "dpu_gem.c"
s3 = p3.read_text()
if "jinghu_kmsro_export_fix_v1" not in s3:
    old_sgt = """\tret = dma_get_sgtable(gem_obj->dev->dev, sgt, dpu_gem_obj->vaddr,
\t\t\tdpu_gem_obj->paddr, gem_obj->size);"""
    new_sgt = """\t/* jinghu_kmsro_export_fix_v1: dumb buffers store scattered pages in dpu_gem_obj->sgt
\t * with vaddr=NULL, paddr=0; clone into a fresh sg_table for PRIME export (Mesa kmsro). */
\tif (dpu_gem_obj->is_dumb_buf && dpu_gem_obj->sgt) {
\t\tstruct scatterlist *src_sg, *dst_sg;
\t\tunsigned int i;

\t\tret = sg_alloc_table(sgt, dpu_gem_obj->sgt->orig_nents, GFP_KERNEL);
\t\tif (ret)
\t\t\tgoto error;

\t\tdst_sg = sgt->sgl;
\t\tfor_each_sgtable_sg(dpu_gem_obj->sgt, src_sg, i) {
\t\t\tsg_set_page(dst_sg, sg_page(src_sg), src_sg->length, src_sg->offset);
\t\t\tdst_sg = sg_next(dst_sg);
\t\t}
\t\treturn sgt;
\t}

\tif (!dpu_gem_obj->vaddr) {
\t\tret = -EINVAL;
\t\tgoto error;
\t}

\tret = dma_get_sgtable(gem_obj->dev->dev, sgt, dpu_gem_obj->vaddr,
\t\t\tdpu_gem_obj->paddr, gem_obj->size);"""
    assert old_sgt in s3, "dpu_gem_get_sg_table anchor not found"
    s3 = s3.replace(old_sgt, new_sgt, 1)

    old_pitch = """\t/* hardware limitation: pitch must be 16-byte aligned */
\targs->pitch = ALIGN(args->pitch, 4);"""
    new_pitch = """\t/* hardware limitation: align pitch to 64 bytes for DPU + Mali-G925 LINEAR */
\targs->pitch = ALIGN(args->pitch, 64);"""
    assert old_pitch in s3, "dpu_gem_dumb_create pitch anchor not found"
    s3 = s3.replace(old_pitch, new_pitch, 1)
    p3.write_text(s3)
    print("PATCHED dpu_gem.c (kmsro PRIME export + 64B pitch) OK")
else:
    print("dpu_gem.c already patched (kmsro PRIME export)")

# 4. Fix dpu_gem_mmap() refcount/vm_ops bugs:
#    - For imported dmabuf: clear vm_ops/vm_private_data first and only drop ref AFTER dma_buf_mmap succeeds
#    - On dpu_gem_sg_buf_map error: do not call drm_gem_vm_close(vma) because drm_gem_mmap_obj() already puts ref
s3 = p3.read_text()
if "jinghu_mmap_ref_fix_v1" not in s3:
    old_mmap = """\tif (gem_obj->import_attach) {
\t\t/* Drop the reference drm_gem_mmap_obj() acquired.*/
\t\tdrm_gem_object_put(gem_obj);
\t\tvma->vm_private_data = NULL;

\t\treturn dma_buf_mmap(gem_obj->dma_buf, vma, vma->vm_pgoff);
\t}

\tvm_flags_clear(vma, VM_PFNMAP);

\tret = dpu_gem_sg_buf_map(dpu_gem_obj->sgt, vma);
\tif (ret) {
\t\tdrm_gem_vm_close(vma);
\t\tDPU_ERROR("failed to mmap cma memory\\n");
\t}"""
    new_mmap = """\t/* jinghu_mmap_ref_fix_v1: match mainline drm_gem_shmem_mmap refcount/vm_ops handling */
\tif (gem_obj->import_attach) {
\t\tvma->vm_private_data = NULL;
\t\tvma->vm_ops = NULL;
\t\tret = dma_buf_mmap(gem_obj->dma_buf, vma, vma->vm_pgoff);
\t\tif (!ret)
\t\t\tdrm_gem_object_put(gem_obj);
\t\treturn ret;
\t}

\tvm_flags_clear(vma, VM_PFNMAP);

\tret = dpu_gem_sg_buf_map(dpu_gem_obj->sgt, vma);
\tif (ret)
\t\tDPU_ERROR("failed to mmap cma memory\\n");"""
    assert old_mmap in s3, "dpu_gem_mmap anchor not found"
    p3.write_text(s3.replace(old_mmap, new_mmap, 1))
    print("PATCHED dpu_gem.c (dpu_gem_mmap refcount fix) OK")
else:
    print("dpu_gem.c already patched (dpu_gem_mmap refcount fix)")

# 5. Fix flicker / tearing in xring-drm:
#    (a) dpu_kms.c: wait for standard Linux DRM explicit in_fence + implicit dma_resv
#        (Mali-G925 / Panthor GPU render fences) BEFORE dma_sync_sg_for_device & scanout.
#    (b) dpu_crtc.c + dpu_kms.c: do NOT send vblank/page_flip event prematurely inside
#        dpu_crtc_atomic_flush() (before post_commit/cfg_ready); send new_crtc_state->event inside
#        dpu_kms_wait_for_hw_cfg_done() after hardware cfg_done & drm_crtc_handle_vblank().
#    (c) dpu_kms.c: silence __is_connector_state_changed DPU_WARN -> DPU_DEBUG.
p4 = stage / "dpu_kms.c"
s4 = p4.read_text()
if "jinghu_sync_flicker_fix_v2" not in s4:
    if "#include <linux/dma-fence.h>" not in s4:
        inc_old = "#include <linux/kernel.h>\n"
        inc_new = "#include <linux/kernel.h>\n#include <linux/dma-fence.h>\n#include <linux/dma-resv.h>\n"
        assert inc_old in s4, "dpu_kms.c include anchor not found"
        s4 = s4.replace(inc_old, inc_new, 1)

    old_wait = """\tfor_each_new_plane_in_state(state, plane, new_plane_state, i) {
\t\tdpu_plane_state = to_dpu_plane_state(new_plane_state);

\t\tif (new_plane_state->fb) {
\t\t\tgem_obj = to_dpu_gem_obj(new_plane_state->fb->obj[0]);
\t\t\tif (gem_obj && gem_obj->is_dumb_buf && gem_obj->sgt)
\t\t\t\tdma_sync_sg_for_device(state->dev->dev, gem_obj->sgt->sgl,
\t\t\t\t\t\tgem_obj->sgt->nents, DMA_TO_DEVICE);
\t\t}

\t\tif (!dpu_plane_state->fence)
\t\t\tcontinue;

\t\tWARN_ON(!new_plane_state->fb);

\t\tret = dpu_acquire_fence_wait(dpu_plane_state->fence, DPU_ACQUIRE_FENCE_TIMEOUT_MS);
\t\tif (ret < 0) {
\t\t\tdpu_kms_fence_force_signal(new_plane_state->crtc, true);
\t\t}
\t}"""
    new_wait = """\t/* jinghu_sync_flicker_fix_v2: wait on standard DRM in-fence & dma_resv write fences
\t * (Panthor/Mali-G925 GPU rendering) BEFORE cache sync & DPU scanout. */
\tfor_each_new_plane_in_state(state, plane, new_plane_state, i) {
\t\tdpu_plane_state = to_dpu_plane_state(new_plane_state);

\t\tif (new_plane_state->fence) {
\t\t\tlong fret = dma_fence_wait_timeout(new_plane_state->fence, false,
\t\t\t\t\tmsecs_to_jiffies(DPU_ACQUIRE_FENCE_TIMEOUT_MS));
\t\t\tif (fret <= 0)
\t\t\t\tDPU_WARN("wait plane in_fence timeout/err: %ld\\n", fret);
\t\t\tdma_fence_put(new_plane_state->fence);
\t\t\tnew_plane_state->fence = NULL;
\t\t} else if (new_plane_state->fb && new_plane_state->fb->obj[0] &&
\t\t\t   new_plane_state->fb->obj[0]->resv) {
\t\t\tlong rret = dma_resv_wait_timeout(new_plane_state->fb->obj[0]->resv,
\t\t\t\t\tDMA_RESV_USAGE_WRITE, false,
\t\t\t\t\tmsecs_to_jiffies(DPU_ACQUIRE_FENCE_TIMEOUT_MS));
\t\t\tif (rret <= 0)
\t\t\t\tDPU_WARN("wait fb dma_resv timeout/err: %ld\\n", rret);
\t\t}

\t\tif (dpu_plane_state->fence) {
\t\t\tWARN_ON(!new_plane_state->fb);
\t\t\tret = dpu_acquire_fence_wait(dpu_plane_state->fence, DPU_ACQUIRE_FENCE_TIMEOUT_MS);
\t\t\tif (ret < 0)
\t\t\t\tdpu_kms_fence_force_signal(new_plane_state->crtc, true);
\t\t}

\t\tif (new_plane_state->fb && new_plane_state->fb->obj[0]) {
\t\t\tgem_obj = to_dpu_gem_obj(new_plane_state->fb->obj[0]);
\t\t\tif (gem_obj && gem_obj->is_dumb_buf && gem_obj->sgt)
\t\t\t\tdma_sync_sg_for_device(state->dev->dev, gem_obj->sgt->sgl,
\t\t\t\t\t\tgem_obj->sgt->nents, DMA_TO_DEVICE);
\t\t}
\t}"""
    if old_wait in s4:
        s4 = s4.replace(old_wait, new_wait, 1)
    else:
        assert "wait plane in_fence timeout/err" in s4, "dpu_kms_wait_for_fences anchor not found"

    old_cstate = "\t\tdpu_crtc_state = to_dpu_crtc_state(crtc->state);\n\n\t\tdpu_hw_cfg_done_timeout_get("
    new_cstate = "\t\tdpu_crtc_state = to_dpu_crtc_state(new_crtc_state);\n\n\t\tdpu_hw_cfg_done_timeout_get("
    if old_cstate in s4:
        s4 = s4.replace(old_cstate, new_cstate, 1)

    old_vbl = """\t\tdrm_crtc_handle_vblank(crtc);
\t}
}"""
    new_vbl = """\t\tdrm_crtc_handle_vblank(crtc);

\t\t/* jinghu_sync_flicker_fix_v2: deliver new_crtc_state->event ONLY after hw cfg_done
\t\t * (never read crtc->state->event after drm_atomic_helper_commit_hw_done!). */
\t\t{
\t\t\tunsigned long eflags;
\t\t\tspin_lock_irqsave(&crtc->dev->event_lock, eflags);
\t\t\tif (new_crtc_state && new_crtc_state->event) {
\t\t\t\tdrm_crtc_send_vblank_event(crtc, new_crtc_state->event);
\t\t\t\tnew_crtc_state->event = NULL;
\t\t\t}
\t\t\tspin_unlock_irqrestore(&crtc->dev->event_lock, eflags);
\t\t}
\t}
}"""
    if old_vbl in s4:
        s4 = s4.replace(old_vbl, new_vbl, 1)
    else:
        old_v1_ev = """\t\t\tif (crtc->state->event) {
\t\t\t\tdrm_crtc_send_vblank_event(crtc, crtc->state->event);
\t\t\t\tcrtc->state->event = NULL;
\t\t\t}"""
        new_v2_ev = """\t\t\tif (new_crtc_state && new_crtc_state->event) {
\t\t\t\tdrm_crtc_send_vblank_event(crtc, new_crtc_state->event);
\t\t\t\tnew_crtc_state->event = NULL;
\t\t\t}"""
        assert old_v1_ev in s4, "dpu_kms_wait_for_hw_cfg_done vblank anchor not found"
        s4 = s4.replace(old_v1_ev, new_v2_ev, 1)
        s4 = s4.replace("jinghu_sync_flicker_fix_v1", "jinghu_sync_flicker_fix_v2")

    old_warn = '\t\tDPU_WARN("NULL PTR. %pK %pK\\n", old_state, new_state);'
    new_warn = '\t\tDPU_DEBUG("NULL PTR. %pK %pK\\n", old_state, new_state);'
    if old_warn in s4:
        s4 = s4.replace(old_warn, new_warn, 1)

    p4.write_text(s4)
    print("PATCHED dpu_kms.c (GPU fence wait + new_crtc_state event fix + quiet warn) OK")
else:
    print("dpu_kms.c already patched (sync flicker fix v2)")

p5 = stage / "dpu_crtc.c"
s5 = p5.read_text()
if "jinghu_sync_flicker_fix_v2" not in s5:
    old_flush = """\tspin_lock_irqsave(&crtc->dev->event_lock, flags);
\tif (crtc->state->event) {
\t\tdrm_crtc_send_vblank_event(crtc, crtc->state->event);
\t\tcrtc->state->event = NULL;
\t}
\tspin_unlock_irqrestore(&crtc->dev->event_lock, flags);"""
    new_flush = """\t/* jinghu_sync_flicker_fix_v2: defer vblank event delivery until dpu_kms_wait_for_hw_cfg_done()
\t * for active CRTCs so compositors do not reuse scanout buffers before DPU latches the frame. */
\t{
\t\tstruct drm_crtc_state *new_crtc_state = drm_atomic_get_new_crtc_state(state, crtc);
\t\tspin_lock_irqsave(&crtc->dev->event_lock, flags);
\t\tif (new_crtc_state && new_crtc_state->event && !new_crtc_state->active) {
\t\t\tdrm_crtc_send_vblank_event(crtc, new_crtc_state->event);
\t\t\tnew_crtc_state->event = NULL;
\t\t}
\t\tspin_unlock_irqrestore(&crtc->dev->event_lock, flags);
\t}"""
    if old_flush in s5:
        s5 = s5.replace(old_flush, new_flush, 1)
    else:
        old_v1_flush = """\t/* jinghu_sync_flicker_fix_v1: defer vblank event delivery until dpu_kms_wait_for_hw_cfg_done()
\t * for active CRTCs so compositors do not reuse scanout buffers before DPU latches the frame. */
\tspin_lock_irqsave(&crtc->dev->event_lock, flags);
\tif (crtc->state->event && !crtc->state->active) {
\t\tdrm_crtc_send_vblank_event(crtc, crtc->state->event);
\t\tcrtc->state->event = NULL;
\t}
\tspin_unlock_irqrestore(&crtc->dev->event_lock, flags);"""
        assert old_v1_flush in s5, "dpu_crtc_atomic_flush anchor not found"
        s5 = s5.replace(old_v1_flush, new_flush, 1)
    p5.write_text(s5)
    print("PATCHED dpu_crtc.c (defer vblank event on active CRTC v2) OK")
else:
    print("dpu_crtc.c already patched (sync flicker fix v2)")

# 5d. Fix dpu_drv.c: wait_for_hw_cfg_done() MUST run BEFORE drm_atomic_helper_commit_hw_done()
#     and drm_atomic_helper_cleanup_planes() so new_crtc_state->event is already delivered &
#     cleared before commit_hw_done() (eliminates per-frame WARN_ON(new_crtc_state->event))
#     and old plane FBs/HW blocks are only released after hardware latches the new frame.
p_drv = stage / "dpu_drv.c"
s_drv = p_drv.read_text()
if "jinghu_commit_order_fix_v1" not in s_drv:
    old_tail = """\tdpu_kms->funcs->post_commit(dpu_kms, old_state);

\tdrm_atomic_helper_commit_hw_done(old_state);

\tdrm_atomic_helper_cleanup_planes(drm_dev, old_state);

\ttrace_dpu_drm_atomic_commit_tail("before wait cfg done");

\tdpu_kms->funcs->wait_for_hw_cfg_done(dpu_kms, old_state);

\tdpu_kms->funcs->finish(dpu_kms, old_state);"""
    new_tail = """\tdpu_kms->funcs->post_commit(dpu_kms, old_state);

\t/* jinghu_commit_order_fix_v1: wait for hw cfg_done and deliver vblank event BEFORE
\t * commit_hw_done() & cleanup_planes() so event is NULL at commit_hw_done() and old
\t * scanout buffers stay pinned until DPU latches the new frame. */
\ttrace_dpu_drm_atomic_commit_tail("before wait cfg done");

\tdpu_kms->funcs->wait_for_hw_cfg_done(dpu_kms, old_state);

\tdrm_atomic_helper_commit_hw_done(old_state);

\tdrm_atomic_helper_cleanup_planes(drm_dev, old_state);

\tdpu_kms->funcs->finish(dpu_kms, old_state);"""
    assert old_tail in s_drv, "dpu_drv.c commit_tail anchor not found"
    p_drv.write_text(s_drv.replace(old_tail, new_tail, 1))
    print("PATCHED dpu_drv.c (wait_for_hw_cfg_done before commit_hw_done) OK")
else:
    print("dpu_drv.c already patched (commit order fix v1)")

# 6. Fix 10x physical display size bug (2950x1974 -> 295x197 mm) and attach valid EDID v1.4
#    so Wayland compositors / DMS Settings display real monitor identity & DPI.
p6 = stage / "dsi/dsi_panel.c"
s6 = p6.read_text()
if "jinghu_panel_phys_mm_v1" not in s6:
    old_mm = """\tdrm_mode->width_mm = panel_info->physical_info.width_mm;
\tdrm_mode->height_mm = panel_info->physical_info.height_mm;"""
    new_mm = """\t/* jinghu_panel_phys_mm_v1: DT stores physical size in 0.1 mm units (2950x1974 -> 295x197 mm) */
\tdrm_mode->width_mm = (panel_info->physical_info.width_mm + 5) / 10;
\tdrm_mode->height_mm = (panel_info->physical_info.height_mm + 5) / 10;"""
    assert old_mm in s6, "dsi_panel.c physical_info anchor not found"
    p6.write_text(s6.replace(old_mm, new_mm, 1))
    print("PATCHED dsi/dsi_panel.c (0.1mm -> mm fix) OK")
else:
    print("dsi/dsi_panel.c already patched")

p7 = stage / "dsi/dsi_connector.c"
s7 = p7.read_text()
if "jinghu_panel_edid_v1" not in s7:
    if "#include <drm/drm_edid.h>" not in s7:
        inc_anchor = "#include <drm/drm_vblank.h>\n"
        assert inc_anchor in s7, "dsi_connector.c include anchor not found"
        s7 = s7.replace(inc_anchor, inc_anchor + "#include <drm/drm_edid.h>\n", 1)

    edid_helper = """
/* jinghu_panel_edid_v1: expose Xiaomi Pad 7 Ultra EDID & exact mm size to Wayland/DMS */
static void dsi_connector_update_edid_and_size(struct drm_connector *connector,
\t\tstruct dsi_display *display)
{
\tu32 width_mm = display ? (display->display_info.width_mm + 5) / 10 : 295;
\tu32 height_mm = display ? (display->display_info.height_mm + 5) / 10 : 197;
\tu8 edid[128] = {
\t\t0x00, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x00, /* Header */
\t\t0x61, 0xA9,                                     /* Manufacturer: XMI (Xiaomi) */
\t\t0x80, 0x00,                                     /* Product code: O80 */
\t\t0x01, 0x00, 0x00, 0x00,                         /* Serial */
\t\t0x01, 0x23,                                     /* Week 1, Year 2025 */
\t\t0x01, 0x04,                                     /* EDID 1.4 */
\t\t0xB0,                                           /* Digital, 10-bit color */
\t\t0x1E, 0x14,                                     /* 30 x 20 cm */
\t\t0x78,                                           /* Gamma 2.2 */
\t\t0x0A,                                           /* RGB 4:4:4 + Preferred timing */
\t\t0xEE, 0x91, 0xA3, 0x54, 0x4C, 0x99, 0x26, 0x0F, 0x50, 0x54, /* Chromaticity */
\t\t0x00, 0x00, 0x00,                               /* Established timings */
\t\t0x01, 0x01, 0x01, 0x01, 0x01, 0x01, 0x01, 0x01, /* Standard timings 1-4 */
\t\t0x01, 0x01, 0x01, 0x01, 0x01, 0x01, 0x01, 0x01, /* Standard timings 5-8 */
\t\t/* DTD1: 3200x2136 (exact 295x197 mm) */
\t\t0xAD, 0xAB, 0x80, 0xA0, 0xC0, 0x58, 0x2C, 0x80,
\t\t0x30, 0x20, 0x35, 0x00, 0x27, 0xC5, 0x10, 0x00, 0x00, 0x18,
\t\t/* Descriptor 2: Monitor Name = "Pad 7 Ultra" */
\t\t0x00, 0x00, 0x00, 0xFC, 0x00,
\t\t'P', 'a', 'd', ' ', '7', ' ', 'U', 'l', 't', 'r', 'a', '\\n', ' ',
\t\t/* Descriptor 3: Monitor Serial = "JINGHU-O80" */
\t\t0x00, 0x00, 0x00, 0xFF, 0x00,
\t\t'J', 'I', 'N', 'G', 'H', 'U', '-', 'O', '8', '0', '\\n', ' ', ' ',
\t\t/* Descriptor 4: Dummy */
\t\t0x00, 0x00, 0x00, 0x10, 0x00,
\t\t0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
\t\t0x00, 0x00                                      /* Ext count + Checksum */
\t};
\tconst struct drm_edid *drm_edid;
\tu8 sum = 0;
\tint i;

\tif (!width_mm || !height_mm) {
\t\twidth_mm = 295;
\t\theight_mm = 197;
\t}
\tedid[21] = (u8)((width_mm + 5) / 10);
\tedid[22] = (u8)((height_mm + 5) / 10);
\tedid[66] = (u8)(width_mm & 0xFF);
\tedid[67] = (u8)(height_mm & 0xFF);
\tedid[68] = (u8)(((width_mm >> 8) & 0x0F) << 4 | ((height_mm >> 8) & 0x0F));
\tfor (i = 0; i < 127; i++)
\t\tsum += edid[i];
\tedid[127] = (u8)(0 - sum);

\tdrm_edid = drm_edid_alloc(edid, sizeof(edid));
\tif (drm_edid) {
\t\tdrm_edid_connector_update(connector, drm_edid);
\t\tdrm_edid_free(drm_edid);
\t}
\tconnector->display_info.width_mm = width_mm;
\tconnector->display_info.height_mm = height_mm;
}

static int dsi_connector_get_modes(struct drm_connector *connector)"""

    old_gm_sig = "static int dsi_connector_get_modes(struct drm_connector *connector)"
    assert old_gm_sig in s7, "dsi_connector_get_modes sig anchor not found"
    s7 = s7.replace(old_gm_sig, edid_helper, 1)

    old_gm_ret = '\tDSI_DEBUG("get %d modes\\n", mode_count);\n\n\treturn mode_count;'
    new_gm_ret = '\tdsi_connector_update_edid_and_size(connector, dsi_connector->display);\n\n\tDSI_DEBUG("get %d modes\\n", mode_count);\n\n\treturn mode_count;'
    assert old_gm_ret in s7, "dsi_connector_get_modes return anchor not found"
    s7 = s7.replace(old_gm_ret, new_gm_ret, 1)

    old_det = """\tconnector->display_info.width_mm = display->display_info.width_mm;
\tconnector->display_info.height_mm = display->display_info.height_mm;"""
    new_det = """\tdsi_connector_update_edid_and_size(connector, display);"""
    assert old_det in s7, "dsi_connector_detect_ctx anchor not found"
    s7 = s7.replace(old_det, new_det, 1)
    p7.write_text(s7)
    print("PATCHED dsi/dsi_connector.c (synthetic EDID + 295x197mm) OK")
else:
    print("dsi/dsi_connector.c already patched")
PY

EXTRA_CFLAGS="\
-I/home/ayyy/jinghu_linux_mods_repo/xring-modules/include/display \
-I/home/ayyy/jinghu_linux_mods_repo/xring-modules/include/ \
-Wno-missing-prototypes \
-DPRODUCT_TYPE_ASIC \
-DMI_DISPLAY_MODIFY \
-I/home/ayyy/jinghu_linux_mods_repo/xring-modules/include/dt-bindings/xring/platform-specific/common/ddr/include \
-I/home/ayyy/jinghu_linux_mods_repo/xring-modules/drivers/tee/mitee/mitee/tee \
-I/home/ayyy/jinghu_linux_k2ws/xring_dt_inc \
-I/home/ayyy/jinghu_linux_k2ws/xring-uapi \
-I/home/ayyy/jinghu_linux_k2ws/xring-modules/include \
-I/home/ayyy/jinghu_linux_k2ws/platform/O1 \
-I/home/ayyy/jinghu_linux_k2ws/include \
-I/home/ayyy/jinghu_linux_k2ws/xring-uapi/display \
-I/home/ayyy/jinghu_linux_k2ws/xring-modules/include/display \
-I/home/ayyy/jinghu_linux_k2ws/platform/O1/common/ddr/include \
-DCONFIG_DRM_XRING_MODULE=1 \
-DCONFIG_XRING_DOZE=1 \
-DCONFIG_XRING_CLK_MEDIADVFS=1 \
-DCONFIG_SWITCH_FSA4480=1 \
-DCONFIG_XRING_MITEE_SUPPORT_MODULE=1"

make -C "$KOUT" M="$STAGE" ARCH=arm64 LLVM=1 LOCALVERSION= \
    CONFIG_DRM_XRING=m \
    DRV_SRC="$STAGE" \
    HW_SRC="$STAGE/dpu_hw" \
    XRING_TOP=/home/ayyy/jinghu_linux_mods_repo \
    TARGET_PRODUCT=franklin_asic \
    KBUILD_EXTRA_SYMBOLS="$SYMVERS" \
    EXTRA_CFLAGS="$EXTRA_CFLAGS" \
    -j$(nproc) modules

llvm-strip --strip-debug "$STAGE/xring-drm.ko" -o "$STAGE/xring-drm.signed.ko"
"$KOUT/scripts/sign-file" sha1 "$KOUT/certs/signing_key.pem" "$KOUT/certs/signing_key.x509" "$STAGE/xring-drm.signed.ko"
ls -la "$STAGE/xring-drm.signed.ko"
modinfo "$STAGE/xring-drm.signed.ko" | grep -E "filename|vermagic|signer"
cp "$STAGE/xring-drm.signed.ko" /mnt/f/WOA/jinghu_linux/xring-drm.ko
