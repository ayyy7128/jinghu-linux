#define _GNU_SOURCE
#include <drm/drm.h>
#include <drm/drm_fourcc.h>
#include <drm/drm_mode.h>
#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <unistd.h>

static int drm_ioctl(int fd, unsigned long req, void *arg) {
    int r;
    do {
        r = ioctl(fd, req, arg);
    } while (r == -1 && (errno == EINTR || errno == EAGAIN));
    return r;
}

static uint32_t find_prop_id(int fd, uint32_t obj_id, uint32_t obj_type, const char *name) {
    struct drm_mode_obj_get_properties props;
    memset(&props, 0, sizeof(props));
    props.obj_id = obj_id;
    props.obj_type = obj_type;
    if (drm_ioctl(fd, DRM_IOCTL_MODE_OBJ_GETPROPERTIES, &props) != 0 || props.count_props == 0)
        return 0;
    uint32_t *ids = calloc(props.count_props, sizeof(uint32_t));
    uint64_t *vals = calloc(props.count_props, sizeof(uint64_t));
    props.props_ptr = (uint64_t)(uintptr_t)ids;
    props.prop_values_ptr = (uint64_t)(uintptr_t)vals;
    uint32_t found = 0;
    if (drm_ioctl(fd, DRM_IOCTL_MODE_OBJ_GETPROPERTIES, &props) == 0) {
        for (uint32_t i = 0; i < props.count_props; i++) {
            struct drm_mode_get_property p;
            memset(&p, 0, sizeof(p));
            p.prop_id = ids[i];
            if (drm_ioctl(fd, DRM_IOCTL_MODE_GETPROPERTY, &p) == 0) {
                if (strcmp(p.name, name) == 0) {
                    found = ids[i];
                    break;
                }
            }
        }
    }
    free(ids);
    free(vals);
    return found;
}

static void fill_pattern(uint32_t *px, uint32_t w, uint32_t h, uint32_t stride_px) {
    for (uint32_t y = 0; y < h; y++) {
        uint32_t *row = px + (size_t)y * stride_px;
        for (uint32_t x = 0; x < w; x++) {
            uint32_t band = (x * 8) / w;
            uint32_t c;
            switch (band) {
                case 0: c = 0xFF1B2838; break; /* Steam Navy */
                case 1: c = 0xFF1A9FFF; break; /* Steam Blue */
                case 2: c = 0xFF66C0F4; break; /* Steam Sky */
                case 3: c = 0xFF2ECC71; break; /* Green OK */
                case 4: c = 0xFFF1C40F; break; /* Yellow */
                case 5: c = 0xFFE67E22; break; /* Orange */
                case 6: c = 0xFFE74C3C; break; /* Red */
                default: c = 0xFFECF0F1; break; /* White */
            }
            if ((y < 120) || (y >= h - 120)) c = 0xFF171A21;
            if (((x / 160) + (y / 160)) % 2 == 0 && y >= h/2 - 120 && y < h/2 + 120) {
                c = 0xFF66C0F4;
            }
            row[x] = c;
        }
    }
}

int main(int argc, char **argv) {
    const char *dev = (argc > 1) ? argv[1] : "/dev/dri/card0";
    int fd = open(dev, O_RDWR | O_CLOEXEC);
    if (fd < 0) {
        perror("open card0");
        return 1;
    }
    struct drm_set_client_cap cap_u = { .capability = DRM_CLIENT_CAP_UNIVERSAL_PLANES, .value = 1 };
    struct drm_set_client_cap cap_a = { .capability = DRM_CLIENT_CAP_ATOMIC, .value = 1 };
    drm_ioctl(fd, DRM_IOCTL_SET_CLIENT_CAP, &cap_u);
    int atomic_ok = (drm_ioctl(fd, DRM_IOCTL_SET_CLIENT_CAP, &cap_a) == 0);
    printf("[kms] opened %s atomic_cap=%d\n", dev, atomic_ok);

    struct drm_mode_card_res res;
    memset(&res, 0, sizeof(res));
    if (drm_ioctl(fd, DRM_IOCTL_MODE_GETRESOURCES, &res) != 0) {
        perror("GETRESOURCES");
        return 1;
    }
    printf("[kms] crtcs=%u connectors=%u encoders=%u fbs=%u\n",
           res.count_crtcs, res.count_connectors, res.count_encoders, res.count_fbs);
    if (res.count_crtcs == 0 || res.count_connectors == 0) {
        return 1;
    }
    uint32_t *crtcs = calloc(res.count_crtcs, 4);
    uint32_t *conns = calloc(res.count_connectors, 4);
    uint32_t *encs  = calloc(res.count_encoders ? res.count_encoders : 1, 4);
    uint32_t *fbs   = calloc(res.count_fbs ? res.count_fbs : 1, 4);
    res.crtc_id_ptr = (uint64_t)(uintptr_t)crtcs;
    res.connector_id_ptr = (uint64_t)(uintptr_t)conns;
    res.encoder_id_ptr = (uint64_t)(uintptr_t)encs;
    res.fb_id_ptr = (uint64_t)(uintptr_t)fbs;
    if (drm_ioctl(fd, DRM_IOCTL_MODE_GETRESOURCES, &res) != 0) {
        perror("GETRESOURCES2");
        return 1;
    }

    uint32_t chosen_conn = 0;
    struct drm_mode_modeinfo chosen_mode;
    memset(&chosen_mode, 0, sizeof(chosen_mode));

    for (uint32_t i = 0; i < res.count_connectors; i++) {
        struct drm_mode_get_connector c;
        memset(&c, 0, sizeof(c));
        c.connector_id = conns[i];
        if (drm_ioctl(fd, DRM_IOCTL_MODE_GETCONNECTOR, &c) != 0) continue;
        printf("[kms] conn[%u] id=%u type=%u connection=%u modes=%u enc=%u\n",
               i, c.connector_id, c.connector_type, c.connection, c.count_modes, c.encoder_id);
        if (c.count_modes == 0) continue;
        struct drm_mode_modeinfo *modes = calloc(c.count_modes, sizeof(*modes));
        uint32_t *c_props = calloc(c.count_props ? c.count_props : 1, 4);
        uint64_t *c_pvals = calloc(c.count_props ? c.count_props : 1, 8);
        uint32_t *c_encs  = calloc(c.count_encoders ? c.count_encoders : 1, 4);
        c.modes_ptr = (uint64_t)(uintptr_t)modes;
        c.props_ptr = (uint64_t)(uintptr_t)c_props;
        c.prop_values_ptr = (uint64_t)(uintptr_t)c_pvals;
        c.encoders_ptr = (uint64_t)(uintptr_t)c_encs;
        if (drm_ioctl(fd, DRM_IOCTL_MODE_GETCONNECTOR, &c) == 0) {
            for (uint32_t m = 0; m < c.count_modes; m++) {
                printf("[kms]   mode[%u]: %ux%u@%u (%s)\n",
                       m, modes[m].hdisplay, modes[m].vdisplay, modes[m].vrefresh, modes[m].name);
            }
            if (!chosen_conn && (c.connection == 1 || c.connector_type == DRM_MODE_CONNECTOR_DSI)) {
                chosen_conn = c.connector_id;
                chosen_mode = modes[0];
            }
        }
        free(modes); free(c_props); free(c_pvals); free(c_encs);
    }

    if (!chosen_conn) {
        fprintf(stderr, "[kms] No connected/DSI connector with modes found\n");
        return 1;
    }
    uint32_t chosen_crtc = crtcs[0];
    printf("[kms] Selected conn=%u crtc=%u mode=%ux%u@%u\n",
           chosen_conn, chosen_crtc, chosen_mode.hdisplay, chosen_mode.vdisplay, chosen_mode.vrefresh);

    struct drm_mode_create_dumb creq;
    memset(&creq, 0, sizeof(creq));
    creq.width = chosen_mode.hdisplay;
    creq.height = chosen_mode.vdisplay;
    creq.bpp = 32;
    if (drm_ioctl(fd, DRM_IOCTL_MODE_CREATE_DUMB, &creq) != 0) {
        perror("CREATE_DUMB");
        return 1;
    }
    printf("[kms] dumb handle=%u pitch=%u size=%llu\n", creq.handle, creq.pitch, (unsigned long long)creq.size);

    struct drm_mode_fb_cmd2 fb2;
    memset(&fb2, 0, sizeof(fb2));
    fb2.width = chosen_mode.hdisplay;
    fb2.height = chosen_mode.vdisplay;
    fb2.pixel_format = DRM_FORMAT_XRGB8888;
    fb2.handles[0] = creq.handle;
    fb2.pitches[0] = creq.pitch;
    if (drm_ioctl(fd, DRM_IOCTL_MODE_ADDFB2, &fb2) != 0) {
        perror("ADDFB2 XRGB8888");
        fb2.pixel_format = DRM_FORMAT_ARGB8888;
        if (drm_ioctl(fd, DRM_IOCTL_MODE_ADDFB2, &fb2) != 0) {
            perror("ADDFB2 ARGB8888");
            return 1;
        }
    }
    printf("[kms] fb_id=%u\n", fb2.fb_id);

    struct drm_mode_map_dumb mreq;
    memset(&mreq, 0, sizeof(mreq));
    mreq.handle = creq.handle;
    if (drm_ioctl(fd, DRM_IOCTL_MODE_MAP_DUMB, &mreq) != 0) {
        perror("MAP_DUMB");
        return 1;
    }
    void *map = mmap(0, creq.size, PROT_READ | PROT_WRITE, MAP_SHARED, fd, mreq.offset);
    if (map == MAP_FAILED) {
        perror("mmap dumb");
        return 1;
    }
    fill_pattern((uint32_t *)map, chosen_mode.hdisplay, chosen_mode.vdisplay, creq.pitch / 4);
    msync(map, creq.size, MS_SYNC);

    /* Try legacy SetCrtc first */
    struct drm_mode_crtc sc;
    memset(&sc, 0, sizeof(sc));
    sc.crtc_id = chosen_crtc;
    sc.fb_id = fb2.fb_id;
    sc.set_connectors_ptr = (uint64_t)(uintptr_t)&chosen_conn;
    sc.count_connectors = 1;
    sc.mode_valid = 1;
    sc.mode = chosen_mode;
    if (drm_ioctl(fd, DRM_IOCTL_MODE_SETCRTC, &sc) == 0) {
        printf("[kms] SETCRTC SUCCESS! Holding framebuffer...\n");
        fflush(stdout);
        for (;;) sleep(30);
    }
    perror("[kms] SETCRTC failed, trying atomic commit");

    /* Atomic commit fallback */
    struct drm_mode_get_plane_res pres;
    memset(&pres, 0, sizeof(pres));
    drm_ioctl(fd, DRM_IOCTL_MODE_GETPLANERESOURCES, &pres);
    uint32_t *planes = calloc(pres.count_planes ? pres.count_planes : 1, 4);
    pres.plane_id_ptr = (uint64_t)(uintptr_t)planes;
    drm_ioctl(fd, DRM_IOCTL_MODE_GETPLANERESOURCES, &pres);
    uint32_t primary_plane = 0;
    for (uint32_t i = 0; i < pres.count_planes; i++) {
        struct drm_mode_get_plane gp;
        memset(&gp, 0, sizeof(gp));
        gp.plane_id = planes[i];
        if (drm_ioctl(fd, DRM_IOCTL_MODE_GETPLANE, &gp) == 0 && (gp.possible_crtcs & 1)) {
            uint32_t tp_id = find_prop_id(fd, planes[i], DRM_MODE_OBJECT_PLANE, "type");
            printf("[kms] plane[%u] id=%u possible_crtcs=0x%x type_prop=%u\n", i, planes[i], gp.possible_crtcs, tp_id);
            if (!primary_plane) primary_plane = planes[i];
        }
    }

    struct drm_mode_create_blob blob;
    memset(&blob, 0, sizeof(blob));
    blob.data = (uint64_t)(uintptr_t)&chosen_mode;
    blob.length = sizeof(chosen_mode);
    if (drm_ioctl(fd, DRM_IOCTL_MODE_CREATEPROPBLOB, &blob) != 0) {
        perror("CREATEPROPBLOB");
        return 1;
    }

    uint32_t objs[3] = { chosen_conn, chosen_crtc, primary_plane };
    uint32_t cnts[3] = { 1, 2, 10 };
    uint32_t pids[13] = {
        find_prop_id(fd, chosen_conn, DRM_MODE_OBJECT_CONNECTOR, "CRTC_ID"),
        find_prop_id(fd, chosen_crtc, DRM_MODE_OBJECT_CRTC, "ACTIVE"),
        find_prop_id(fd, chosen_crtc, DRM_MODE_OBJECT_CRTC, "MODE_ID"),
        find_prop_id(fd, primary_plane, DRM_MODE_OBJECT_PLANE, "FB_ID"),
        find_prop_id(fd, primary_plane, DRM_MODE_OBJECT_PLANE, "CRTC_ID"),
        find_prop_id(fd, primary_plane, DRM_MODE_OBJECT_PLANE, "SRC_X"),
        find_prop_id(fd, primary_plane, DRM_MODE_OBJECT_PLANE, "SRC_Y"),
        find_prop_id(fd, primary_plane, DRM_MODE_OBJECT_PLANE, "SRC_W"),
        find_prop_id(fd, primary_plane, DRM_MODE_OBJECT_PLANE, "SRC_H"),
        find_prop_id(fd, primary_plane, DRM_MODE_OBJECT_PLANE, "CRTC_X"),
        find_prop_id(fd, primary_plane, DRM_MODE_OBJECT_PLANE, "CRTC_Y"),
        find_prop_id(fd, primary_plane, DRM_MODE_OBJECT_PLANE, "CRTC_W"),
        find_prop_id(fd, primary_plane, DRM_MODE_OBJECT_PLANE, "CRTC_H"),
    };
    uint64_t pvals[13] = {
        chosen_crtc,
        1,
        blob.blob_id,
        fb2.fb_id,
        chosen_crtc,
        0,
        0,
        ((uint64_t)chosen_mode.hdisplay) << 16,
        ((uint64_t)chosen_mode.vdisplay) << 16,
        0,
        0,
        chosen_mode.hdisplay,
        chosen_mode.vdisplay,
    };

    struct drm_mode_atomic req;
    memset(&req, 0, sizeof(req));
    req.flags = DRM_MODE_ATOMIC_ALLOW_MODESET;
    req.count_objs = 3;
    req.objs_ptr = (uint64_t)(uintptr_t)objs;
    req.count_props_ptr = (uint64_t)(uintptr_t)cnts;
    req.props_ptr = (uint64_t)(uintptr_t)pids;
    req.prop_values_ptr = (uint64_t)(uintptr_t)pvals;
    if (drm_ioctl(fd, DRM_IOCTL_MODE_ATOMIC, &req) != 0) {
        perror("[kms] ATOMIC COMMIT failed");
        return 1;
    }
    printf("[kms] ATOMIC COMMIT SUCCESS! Holding framebuffer...\n");
    fflush(stdout);
    for (;;) sleep(30);
}
