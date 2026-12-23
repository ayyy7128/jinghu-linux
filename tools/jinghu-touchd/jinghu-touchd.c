/*
 * jinghu-touchd: Lightweight THP-to-uinput Multi-Touch Daemon for Xiaomi Pad 7 Ultra (GT7997F)
 * Reads 120Hz raw capacitance frames from /dev/xiaomi-touch via mmap + POLLPRI,
 * performs adaptive baseline tracking, multi-touch peak & sub-pixel centroid extraction,
 * slot tracking, and emits standard Linux MT-B events via /dev/uinput.
 */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <math.h>
#include <poll.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <time.h>
#include <unistd.h>
#include <linux/input.h>
#include <linux/uinput.h>

#define MAX_SLOTS       10
#define MAX_CELLS       4096
#define SCREEN_W        3200
#define SCREEN_H        2136
#define RAW_BYTE_OFF    186
#define CALIB_FRAMES    15

typedef struct {
    uint16_t x_resolution, y_resolution, rx_num, tx_num;
    uint8_t super_resolution_factor, frame_data_page_size, frame_data_buf_size;
    uint8_t raw_data_page_size, raw_data_buf_size;
    uint8_t lockdown_info[8];
    char config_file_name[64], driver_version[64], fw_version[64];
    uint8_t temp_change_value;
} hardware_param_t;

struct tp_frame {
    long time_ns;
    unsigned long frame_cnt;
    int fod_pressed;
    int fod_trackingId;
    uint8_t thp_frame[9100];
};

struct candidate {
    float col;
    float row;
    float peak;
    float mass;
};

struct slot_state {
    int active;
    int confirmed;
    int seen_frames;
    int tracking_id;
    float col;
    float row;
    float filt_x;
    float filt_y;
    int out_x;
    int out_y;
    int pressure;
    int missing_frames;
};

struct config {
    int rows;
    int cols;
    int swap_xy;
    int invert_x;
    int invert_y;
    int polarity;        /* 0 = auto, 1 = base-raw, -1 = raw-base */
    float down_thresh;
    float cont_thresh;
    float cluster_thresh;
    int debug;
};

static volatile sig_atomic_t g_running = 1;
static void on_sig(int sig) { (void)sig; g_running = 0; }

static void set_enable_touch_raw(int val) {
    int fd = open("/sys/class/touch/touch_dev/enable_touch_raw", O_WRONLY);
    if (fd >= 0) {
        const char *s = val ? "1\n" : "0\n";
        ssize_t n = write(fd, s, 2);
        (void)n;
        close(fd);
    }
}

static void load_config(struct config *cfg, const char *path) {
    FILE *f = fopen(path, "r");
    if (!f) return;
    char line[128];
    while (fgets(line, sizeof(line), f)) {
        char key[64];
        float val;
        if (line[0] == '#' || line[0] == '\n') continue;
        if (sscanf(line, " %63[^= ] = %f", key, &val) == 2) {
            if (!strcmp(key, "rows")) cfg->rows = (int)val;
            else if (!strcmp(key, "cols")) cfg->cols = (int)val;
            else if (!strcmp(key, "swap_xy")) cfg->swap_xy = (int)val;
            else if (!strcmp(key, "invert_x")) cfg->invert_x = (int)val;
            else if (!strcmp(key, "invert_y")) cfg->invert_y = (int)val;
            else if (!strcmp(key, "polarity")) cfg->polarity = (int)val;
            else if (!strcmp(key, "down_thresh")) cfg->down_thresh = val;
            else if (!strcmp(key, "cont_thresh")) cfg->cont_thresh = val;
            else if (!strcmp(key, "cluster_thresh")) cfg->cluster_thresh = val;
            else if (!strcmp(key, "debug")) cfg->debug = (int)val;
        }
    }
    fclose(f);
}

static int setup_uinput(void) {
    int ufd = open("/dev/uinput", O_WRONLY | O_NONBLOCK);
    if (ufd < 0) {
        perror("open /dev/uinput");
        return -1;
    }
    ioctl(ufd, UI_SET_EVBIT, EV_KEY);
    ioctl(ufd, UI_SET_EVBIT, EV_ABS);
    ioctl(ufd, UI_SET_EVBIT, EV_SYN);
    ioctl(ufd, UI_SET_KEYBIT, BTN_TOUCH);
    ioctl(ufd, UI_SET_PROPBIT, INPUT_PROP_DIRECT);

    struct uinput_abs_setup abs_setups[] = {
        { .code = ABS_X,              .absinfo = { .minimum = 0, .maximum = SCREEN_W - 1 } },
        { .code = ABS_Y,              .absinfo = { .minimum = 0, .maximum = SCREEN_H - 1 } },
        { .code = ABS_MT_SLOT,        .absinfo = { .minimum = 0, .maximum = MAX_SLOTS - 1 } },
        { .code = ABS_MT_TRACKING_ID, .absinfo = { .minimum = 0, .maximum = 65535 } },
        { .code = ABS_MT_POSITION_X,  .absinfo = { .minimum = 0, .maximum = SCREEN_W - 1 } },
        { .code = ABS_MT_POSITION_Y,  .absinfo = { .minimum = 0, .maximum = SCREEN_H - 1 } },
        { .code = ABS_MT_TOUCH_MAJOR, .absinfo = { .minimum = 0, .maximum = 255 } },
        { .code = ABS_MT_PRESSURE,    .absinfo = { .minimum = 0, .maximum = 255 } },
    };
    for (size_t i = 0; i < sizeof(abs_setups) / sizeof(abs_setups[0]); i++) {
        ioctl(ufd, UI_SET_ABSBIT, abs_setups[i].code);
        ioctl(ufd, UI_ABS_SETUP, &abs_setups[i]);
    }

    struct uinput_setup usetup;
    memset(&usetup, 0, sizeof(usetup));
    snprintf(usetup.name, UINPUT_MAX_NAME_SIZE, "jinghu-goodix-touch");
    usetup.id.bustype = BUS_SPI;
    usetup.id.vendor  = 0x27c6;
    usetup.id.product = 0x7997;
    usetup.id.version = 1;
    if (ioctl(ufd, UI_DEV_SETUP, &usetup) < 0 || ioctl(ufd, UI_DEV_CREATE) < 0) {
        perror("uinput create");
        close(ufd);
        return -1;
    }
    return ufd;
}

static inline void emit(int fd, uint16_t type, uint16_t code, int32_t val) {
    struct input_event ev;
    memset(&ev, 0, sizeof(ev));
    ev.type = type;
    ev.code = code;
    ev.value = val;
    ssize_t n = write(fd, &ev, sizeof(ev));
    (void)n;
}

static int cmp_cand(const void *a, const void *b) {
    const struct candidate *ca = (const struct candidate *)a;
    const struct candidate *cb = (const struct candidate *)b;
    return (cb->peak > ca->peak) - (cb->peak < ca->peak);
}

static int cmp_float(const void *a, const void *b) {
    float fa = *(const float *)a;
    float fb = *(const float *)b;
    return (fa > fb) - (fa < fb);
}

static void map_to_screen(const struct config *cfg, float col, float row, float *sx, float *sy) {
    float nx = col / (float)(cfg->cols - 1);
    float ny = row / (float)(cfg->rows - 1);
    if (cfg->swap_xy) {
        float tmp = nx; nx = ny; ny = tmp;
    }
    if (cfg->invert_x) nx = 1.0f - nx;
    if (cfg->invert_y) ny = 1.0f - ny;
    if (nx < 0.0f) nx = 0.0f;
    if (nx > 1.0f) nx = 1.0f;
    if (ny < 0.0f) ny = 0.0f;
    if (ny > 1.0f) ny = 1.0f;
    *sx = nx * (float)(SCREEN_W - 1);
    *sy = ny * (float)(SCREEN_H - 1);
}

int main(int argc, char **argv) {
    struct config cfg = {
        .rows = 51,
        .cols = 76,
        .swap_xy = 0,
        .invert_x = 0,
        .invert_y = 0,
        .polarity = 1,
        .down_thresh = 160.0f,
        .cont_thresh = 90.0f,
        .cluster_thresh = 45.0f,
        .debug = 0,
    };

    load_config(&cfg, "/etc/jinghu-touchd.conf");
    for (int i = 1; i < argc; i++) {
        if (!strcmp(argv[i], "--debug")) cfg.debug = 1;
        else if (!strcmp(argv[i], "--swap-xy")) cfg.swap_xy = 1;
        else if (!strcmp(argv[i], "--invert-x")) cfg.invert_x = 1;
        else if (!strcmp(argv[i], "--invert-y")) cfg.invert_y = 1;
    }

    signal(SIGINT, on_sig);
    signal(SIGTERM, on_sig);

    int fd = open("/dev/xiaomi-touch", O_RDWR);
    if (fd < 0) {
        perror("open /dev/xiaomi-touch");
        return 1;
    }
    if (ioctl(fd, _IO(0x54, 3), 0) < 0) {
        perror("SELECT_TOUCH_ID");
        return 1;
    }
    hardware_param_t hw = {0};
    if (ioctl(fd, _IOR(0x54, 1, hardware_param_t), &hw) < 0) {
        perror("HARDWARE_PARAM_CMD");
        return 1;
    }
    if (ioctl(fd, _IO(0x54, 2), 1) < 0) {
        perror("SELECT_MMAP_CMD");
        return 1;
    }
    size_t slot_sz = hw.frame_data_page_size * 4096UL;
    size_t map_sz = slot_sz * hw.frame_data_buf_size;
    uint8_t *base_ptr = mmap(NULL, map_sz, PROT_READ, MAP_SHARED, fd, 0);
    if (base_ptr == MAP_FAILED) {
        perror("mmap");
        return 1;
    }

    int ufd = setup_uinput();
    if (ufd < 0) return 1;

    int ncells = cfg.rows * cfg.cols;
    if (ncells > MAX_CELLS) {
        fprintf(stderr, "Matrix too large: %d\n", ncells);
        return 1;
    }

    fprintf(stderr, "jinghu-touchd: hw=%ux%u tx=%u rx=%u grid=%dx%d swap=%d invX=%d invY=%d\n",
            hw.x_resolution, hw.y_resolution, hw.tx_num, hw.rx_num,
            cfg.rows, cfg.cols, cfg.swap_xy, cfg.invert_x, cfg.invert_y);

    set_enable_touch_raw(1);

    static float baseline[MAX_CELLS];
    static float diff[MAX_CELLS];
    int calib_cnt = 0;
    int neg_frames = 0;
    struct slot_state slots[MAX_SLOTS];
    memset(slots, 0, sizeof(slots));
    int next_tid = 1;
    int prev_touching = 0;
    uint64_t dbg_cnt = 0;

    struct pollfd pfd = { .fd = fd, .events = POLLPRI };
    int idle_timeouts = 0;
    while (g_running) {
        int pr = poll(&pfd, 1, 500);
        if (pr == 0) {
            if (++idle_timeouts >= 2) {
                idle_timeouts = 0;
                FILE *rf = fopen("/sys/class/touch/touch_dev/enable_touch_raw", "r");
                int raw_en = 1;
                if (rf) {
                    if (fscanf(rf, "%d", &raw_en) != 1) raw_en = 1;
                    fclose(rf);
                }
                if (raw_en == 0) {
                    fprintf(stderr, "jinghu-touchd: enable_touch_raw reset to 0 (unblank/resume?), re-enabling\n");
                    set_enable_touch_raw(1);
                    calib_cnt = 0;
                    neg_frames = 0;
                }
            }
            continue;
        }
        if (pr < 0) continue;
        idle_timeouts = 0;

        int idx;
        while ((idx = ioctl(fd, _IO(0x54, 4), 0)) >= 0) {
            struct tp_frame *fr = (struct tp_frame *)(base_ptr + idx * slot_sz);
            const int16_t *raw = (const int16_t *)(fr->thp_frame + RAW_BYTE_OFF);

            if (calib_cnt < CALIB_FRAMES) {
                for (int i = 0; i < ncells; i++) {
                    if (calib_cnt == 0) baseline[i] = (float)raw[i];
                    else baseline[i] += (float)raw[i];
                }
                calib_cnt++;
                if (calib_cnt == CALIB_FRAMES) {
                    for (int i = 0; i < ncells; i++) baseline[i] /= (float)CALIB_FRAMES;
                    /* Quick layout heuristic log */
                    double d_row51 = 0, d_row76 = 0;
                    for (int r = 0; r < 51; r++)
                        for (int c = 0; c < 75; c++)
                            d_row51 += fabs(baseline[r * 76 + c + 1] - baseline[r * 76 + c]);
                    for (int r = 0; r < 76; r++)
                        for (int c = 0; c < 50; c++)
                            d_row76 += fabs(baseline[r * 51 + c + 1] - baseline[r * 51 + c]);
                    fprintf(stderr, "jinghu-touchd: calibrated (%d frames). row-diff 51x76=%.1f 76x51=%.1f\n",
                            CALIB_FRAMES, d_row51 / (51 * 75), d_row76 / (76 * 50));
                }
                continue;
            }

            float max_pos = 0.0f, max_neg = 0.0f;
            for (int i = 0; i < ncells; i++) {
                float d = baseline[i] - (float)raw[i];
                diff[i] = d;
            }

            if (cfg.polarity < 0) {
                for (int i = 0; i < ncells; i++) diff[i] = -diff[i];
            }

            /* Row-median common-mode noise rejection (removes charger/OLED row banding) */
            int rows = cfg.rows, cols = cfg.cols;
            float row_buf[128];
            for (int r = 0; r < rows; r++) {
                float *rp = &diff[r * cols];
                memcpy(row_buf, rp, (size_t)cols * sizeof(float));
                qsort(row_buf, (size_t)cols, sizeof(float), cmp_float);
                float med = row_buf[cols / 2];
                for (int c = 0; c < cols; c++) {
                    float v = rp[c] - med;
                    rp[c] = v;
                    if (v > max_pos) max_pos = v;
                    if (-v > max_neg) max_neg = -v;
                }
            }

            /* Baseline tracking when idle or recovering from negative drift */
            if (max_pos < cfg.cont_thresh * 0.7f) {
                float alpha = (max_neg > cfg.down_thresh) ? 0.15f : 0.02f;
                if (max_neg > cfg.down_thresh) neg_frames++;
                else neg_frames = 0;
                if (neg_frames > 30) alpha = 0.35f;
                for (int i = 0; i < ncells; i++) {
                    baseline[i] += alpha * ((float)raw[i] - baseline[i]);
                }
            } else {
                neg_frames = 0;
            }

            /* Find local maxima */
            struct candidate cands[32];
            int ncands = 0;
            for (int r = 0; r < rows; r++) {
                for (int c = 0; c < cols; c++) {
                    float v = diff[r * cols + c];
                    if (v < cfg.cont_thresh) continue;

                    /* Check 8-neighborhood peak */
                    int is_peak = 1;
                    for (int dr = -1; dr <= 1 && is_peak; dr++) {
                        int nr = r + dr;
                        if (nr < 0 || nr >= rows) continue;
                        for (int dc = -1; dc <= 1; dc++) {
                            int nc = c + dc;
                            if ((dr == 0 && dc == 0) || nc < 0 || nc >= cols) continue;
                            float nv = diff[nr * cols + nc];
                            if (nv > v || (nv == v && (nr < r || (nr == r && nc < c)))) {
                                is_peak = 0;
                                break;
                            }
                        }
                    }
                    if (!is_peak) continue;

                    /* Hysteresis: require down_thresh unless near an active slot */
                    int near_active = 0;
                    if (v < cfg.down_thresh) {
                        for (int s = 0; s < MAX_SLOTS; s++) {
                            if (!slots[s].active) continue;
                            float ddr = slots[s].row - (float)r;
                            float ddc = slots[s].col - (float)c;
                            if (ddr * ddr + ddc * ddc < 16.0f) {
                                near_active = 1;
                                break;
                            }
                        }
                        if (!near_active) continue;
                    }

                    /* Weighted 5x5 centroid around peak */
                    float wsum = 0.0f, rsum = 0.0f, csum = 0.0f;
                    for (int dr = -2; dr <= 2; dr++) {
                        int nr = r + dr;
                        if (nr < 0 || nr >= rows) continue;
                        for (int dc = -2; dc <= 2; dc++) {
                            int nc = c + dc;
                            if (nc < 0 || nc >= cols) continue;
                            float nv = diff[nr * cols + nc];
                            if (nv > cfg.cluster_thresh) {
                                wsum += nv;
                                rsum += nv * (float)nr;
                                csum += nv * (float)nc;
                            }
                        }
                    }
                    if (wsum > 0.0f && ncands < 32) {
                        cands[ncands].row = rsum / wsum;
                        cands[ncands].col = csum / wsum;
                        cands[ncands].peak = v;
                        cands[ncands].mass = wsum;
                        ncands++;
                    }
                }
            }

            /* Sort by peak descending and merge peaks closer than 2.2 cells */
            qsort(cands, ncands, sizeof(cands[0]), cmp_cand);
            struct candidate pts[MAX_SLOTS];
            int npts = 0;
            for (int i = 0; i < ncands && npts < MAX_SLOTS; i++) {
                int dup = 0;
                for (int j = 0; j < npts; j++) {
                    float dr = cands[i].row - pts[j].row;
                    float dc = cands[i].col - pts[j].col;
                    if (dr * dr + dc * dc < 5.0f) { dup = 1; break; }
                }
                if (!dup) pts[npts++] = cands[i];
            }

            /* Match candidates to active slots (greedy nearest neighbor) */
            int pt_used[MAX_SLOTS] = {0};
            int slot_matched[MAX_SLOTS] = {0};
            for (int iter = 0; iter < MAX_SLOTS; iter++) {
                int best_s = -1, best_p = -1;
                float best_d2 = 64.0f; /* max 8 cells jump per 8ms frame */
                for (int s = 0; s < MAX_SLOTS; s++) {
                    if (!slots[s].active || slot_matched[s]) continue;
                    for (int p = 0; p < npts; p++) {
                        if (pt_used[p]) continue;
                        float dr = slots[s].row - pts[p].row;
                        float dc = slots[s].col - pts[p].col;
                        float d2 = dr * dr + dc * dc;
                        if (d2 < best_d2) {
                            best_d2 = d2;
                            best_s = s;
                            best_p = p;
                        }
                    }
                }
                if (best_s < 0) break;
                slot_matched[best_s] = 1;
                pt_used[best_p] = 1;
                slots[best_s].row = pts[best_p].row;
                slots[best_s].col = pts[best_p].col;
                slots[best_s].missing_frames = 0;
                slots[best_s].seen_frames++;
                if (!slots[best_s].confirmed && slots[best_s].seen_frames >= 2)
                    slots[best_s].confirmed = 1;
                float sx, sy;
                map_to_screen(&cfg, pts[best_p].col, pts[best_p].row, &sx, &sy);
                float dist = hypotf(sx - slots[best_s].filt_x, sy - slots[best_s].filt_y);
                /* Adaptive smoothing: tight when stationary, instant when moving */
                float alpha = (dist > 24.0f) ? 0.85f : (dist > 6.0f ? 0.50f : 0.25f);
                slots[best_s].filt_x += alpha * (sx - slots[best_s].filt_x);
                slots[best_s].filt_y += alpha * (sy - slots[best_s].filt_y);
                slots[best_s].out_x = (int)(slots[best_s].filt_x + 0.5f);
                slots[best_s].out_y = (int)(slots[best_s].filt_y + 0.5f);
                int pr_val = (int)(pts[best_p].peak / 4.0f);
                if (pr_val > 255) pr_val = 255;
                if (pr_val < 10) pr_val = 10;
                slots[best_s].pressure = pr_val;
            }

            /* Release unmatched slots (1-frame debounce) */
            int changed = 0;
            for (int s = 0; s < MAX_SLOTS; s++) {
                if (slots[s].active && !slot_matched[s]) {
                    slots[s].missing_frames++;
                    if (!slots[s].confirmed || slots[s].missing_frames >= 2) {
                        int was_confirmed = slots[s].confirmed;
                        slots[s].active = 0;
                        slots[s].confirmed = 0;
                        slots[s].seen_frames = 0;
                        if (was_confirmed) {
                            emit(ufd, EV_ABS, ABS_MT_SLOT, s);
                            emit(ufd, EV_ABS, ABS_MT_TRACKING_ID, -1);
                            changed = 1;
                        }
                    }
                }
            }

            /* Allocate new slots for unmatched points */
            for (int p = 0; p < npts; p++) {
                if (pt_used[p]) continue;
                for (int s = 0; s < MAX_SLOTS; s++) {
                    if (!slots[s].active) {
                        slots[s].active = 1;
                        slots[s].confirmed = 0;
                        slots[s].seen_frames = 1;
                        slots[s].tracking_id = next_tid++;
                        if (next_tid > 65000) next_tid = 1;
                        slots[s].row = pts[p].row;
                        slots[s].col = pts[p].col;
                        slots[s].missing_frames = 0;
                        float sx, sy;
                        map_to_screen(&cfg, pts[p].col, pts[p].row, &sx, &sy);
                        slots[s].filt_x = sx;
                        slots[s].filt_y = sy;
                        slots[s].out_x = (int)(sx + 0.5f);
                        slots[s].out_y = (int)(sy + 0.5f);
                        int pr_val = (int)(pts[p].peak / 4.0f);
                        if (pr_val > 255) pr_val = 255;
                        if (pr_val < 10) pr_val = 10;
                        slots[s].pressure = pr_val;
                        slot_matched[s] = 1;
                        break;
                    }
                }
            }

            /* Emit confirmed active slots */
            int active_cnt = 0;
            int primary_x = -1, primary_y = -1;
            for (int s = 0; s < MAX_SLOTS; s++) {
                if (!slots[s].active || !slots[s].confirmed) continue;
                active_cnt++;
                if (primary_x < 0) {
                    primary_x = slots[s].out_x;
                    primary_y = slots[s].out_y;
                }
                emit(ufd, EV_ABS, ABS_MT_SLOT, s);
                emit(ufd, EV_ABS, ABS_MT_TRACKING_ID, slots[s].tracking_id);
                emit(ufd, EV_ABS, ABS_MT_POSITION_X, slots[s].out_x);
                emit(ufd, EV_ABS, ABS_MT_POSITION_Y, slots[s].out_y);
                emit(ufd, EV_ABS, ABS_MT_TOUCH_MAJOR, 20);
                emit(ufd, EV_ABS, ABS_MT_PRESSURE, slots[s].pressure);
                changed = 1;
            }

            if (active_cnt > 0 && !prev_touching) {
                emit(ufd, EV_KEY, BTN_TOUCH, 1);
                prev_touching = 1;
                changed = 1;
            } else if (active_cnt == 0 && prev_touching) {
                emit(ufd, EV_KEY, BTN_TOUCH, 0);
                prev_touching = 0;
                changed = 1;
            }

            if (active_cnt > 0 && primary_x >= 0) {
                emit(ufd, EV_ABS, ABS_X, primary_x);
                emit(ufd, EV_ABS, ABS_Y, primary_y);
            }

            if (changed) {
                emit(ufd, EV_SYN, SYN_REPORT, 0);
            }

            if (cfg.debug && (active_cnt > 0 || (++dbg_cnt % 120 == 0))) {
                fprintf(stderr, "f#%lu active=%d max+=%.0f max-=%.0f",
                        fr->frame_cnt, active_cnt, max_pos, max_neg);
                for (int s = 0; s < MAX_SLOTS; s++) {
                    if (slots[s].active)
                        fprintf(stderr, " [s%d:(r=%.1f,c=%.1f)->(%d,%d)]",
                                s, slots[s].row, slots[s].col, slots[s].out_x, slots[s].out_y);
                }
                fprintf(stderr, "\n");
            }
        }
    }

    set_enable_touch_raw(0);
    ioctl(ufd, UI_DEV_DESTROY);
    close(ufd);
    munmap(base_ptr, map_sz);
    close(fd);
    return 0;
}

