/*
 * REDONE RO01 (Allwinner H616) native input translator for LineageOS 18.1 ATV
 * 1) Translates sunxi-rc-recv EV_MSC/MSC_SCAN (0x01fe01XX / 0x00fe01XX)
 *    from customer_ir_fe01.kl into standard Linux EV_KEY events via /dev/uinput.
 * 2) Native IR Virtual Mouse Mode: pressing the IR MOUSE button (code 0x00)
 *    toggles mouse mode so D-pad arrows move the native Android cursor (EV_REL)
 *    and OK/SELECT clicks (BTN_LEFT) with zero extra RAM and zero Air Mouse conflict.
 * 3) Translates BTN_RIGHT (273) from AliTV Remote V1 Airmouse (0c45:51f4)
 *    into standard KEY_BACK (158) so the Back button works in all ATV apps.
 */
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <linux/input.h>
#include <linux/uinput.h>
#include <poll.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <unistd.h>

#define MAX_DEVS 16
#define DEV_TYPE_IR       1
#define DEV_TYPE_AIRMOUSE 2

typedef struct {
    int fd;
    int type;
    char path[64];
} watched_dev_t;

static watched_dev_t g_devs[MAX_DEVS];
static int g_num_devs = 0;

/* Native IR Virtual Mouse state */
static int g_mouse_mode = 0;
static int g_mouse_dx = 0;
static int g_mouse_dy = 0;
static int g_mouse_ticks = 0;

static const int g_supported_keys[] = {
    KEY_BACK, KEY_MENU, KEY_SELECT, KEY_DOWN, KEY_UP, KEY_HOMEPAGE,
    KEY_LEFT, KEY_RIGHT, KEY_VOLUMEUP, KEY_VOLUMEDOWN, KEY_POWER,
    KEY_0, KEY_1, KEY_2, KEY_3, KEY_4, KEY_5, KEY_6, KEY_7, KEY_8, KEY_9,
    KEY_MUTE, KEY_PREVIOUSSONG, KEY_NEXTSONG, KEY_BACKSPACE, KEY_INFO,
    KEY_ZOOMIN, KEY_ZOOMOUT, KEY_SETUP, 204 /* ALL_APPS */,
    BTN_LEFT
};

static int map_fe01_code(uint8_t code) {
    switch (code) {
        case 25:  return KEY_BACK;          /* 0x19 BACK */
        case 76:  return KEY_MENU;          /* 0x4c MENU */
        case 19:  return KEY_SELECT;        /* 0x13 DPAD_CENTER */
        case 26:  return KEY_DOWN;          /* 0x1a DPAD_DOWN */
        case 22:  return KEY_UP;            /* 0x16 DPAD_UP */
        case 17:  return KEY_HOMEPAGE;      /* 0x11 HOME */
        case 81:  return KEY_LEFT;          /* 0x51 DPAD_LEFT */
        case 80:  return KEY_RIGHT;         /* 0x50 DPAD_RIGHT */
        case 24:  return KEY_VOLUMEUP;      /* 0x18 VOLUME_UP */
        case 16:  return KEY_VOLUMEDOWN;    /* 0x10 VOLUME_DOWN */
        case 64:  return KEY_POWER;         /* 0x40 POWER */
        case 65:  return KEY_MUTE;          /* 0x41 VOLUME_MUTE */
        case 1:   return KEY_0;             /* 0x01 0 */
        case 78:  return KEY_1;             /* 0x4e 1 */
        case 13:  return KEY_2;             /* 0x0d 2 */
        case 12:  return KEY_3;             /* 0x0c 3 */
        case 74:  return KEY_4;             /* 0x4a 4 */
        case 9:   return KEY_5;             /* 0x09 5 */
        case 8:   return KEY_6;             /* 0x08 6 */
        case 70:  return KEY_7;             /* 0x46 7 */
        case 5:   return KEY_8;             /* 0x05 8 */
        case 4:   return KEY_9;             /* 0x04 9 */
        case 75:  return KEY_PREVIOUSSONG;  /* 0x4b MEDIA_PREVIOUS */
        case 79:  return KEY_NEXTSONG;      /* 0x4f MEDIA_NEXT */
        case 66:  return KEY_BACKSPACE;     /* 0x42 DEL */
        case 35:  return KEY_INFO;          /* 0x23 INFO */
        case 33:  return KEY_ZOOMIN;        /* 0x21 ZOOM_IN */
        case 34:  return KEY_ZOOMOUT;       /* 0x22 ZOOM_OUT */
        case 67:  return KEY_SETUP;         /* 0x43 SET -> SETTINGS */
        case 15:  return 204;               /* 0x0f APPS -> ALL_APPS */
        default:  return -1;
    }
}

static int setup_uinput(void) {
    int fd = open("/dev/uinput", O_WRONLY | O_NONBLOCK);
    if (fd < 0) fd = open("/dev/input/uinput", O_WRONLY | O_NONBLOCK);
    if (fd < 0) {
        perror("open uinput");
        return -1;
    }

    ioctl(fd, UI_SET_EVBIT, EV_KEY);
    ioctl(fd, UI_SET_EVBIT, EV_REL);
    ioctl(fd, UI_SET_EVBIT, EV_SYN);
    ioctl(fd, UI_SET_RELBIT, REL_X);
    ioctl(fd, UI_SET_RELBIT, REL_Y);

    size_t n = sizeof(g_supported_keys) / sizeof(g_supported_keys[0]);
    for (size_t i = 0; i < n; i++) {
        ioctl(fd, UI_SET_KEYBIT, g_supported_keys[i]);
    }

    struct uinput_user_dev udev;
    memset(&udev, 0, sizeof(udev));
    snprintf(udev.name, UINPUT_MAX_NAME_SIZE, "ro01-ir-remote");
    udev.id.bustype = BUS_VIRTUAL;
    udev.id.vendor  = 0x1f3a;
    udev.id.product = 0xfe01;
    udev.id.version = 1;

    if (write(fd, &udev, sizeof(udev)) < 0) {
        perror("write uinput_user_dev");
        close(fd);
        return -1;
    }
    if (ioctl(fd, UI_DEV_CREATE) < 0) {
        perror("UI_DEV_CREATE");
        close(fd);
        return -1;
    }
    return fd;
}

static void emit_key(int ufd, int keycode, int value) {
    struct input_event ev;
    memset(&ev, 0, sizeof(ev));
    ev.type  = EV_KEY;
    ev.code  = (uint16_t)keycode;
    ev.value = value;
    (void)write(ufd, &ev, sizeof(ev));

    memset(&ev, 0, sizeof(ev));
    ev.type  = EV_SYN;
    ev.code  = SYN_REPORT;
    ev.value = 0;
    (void)write(ufd, &ev, sizeof(ev));
}

static void emit_rel(int ufd, int dx, int dy) {
    struct input_event ev;
    if (dx != 0) {
        memset(&ev, 0, sizeof(ev));
        ev.type  = EV_REL;
        ev.code  = REL_X;
        ev.value = dx;
        (void)write(ufd, &ev, sizeof(ev));
    }
    if (dy != 0) {
        memset(&ev, 0, sizeof(ev));
        ev.type  = EV_REL;
        ev.code  = REL_Y;
        ev.value = dy;
        (void)write(ufd, &ev, sizeof(ev));
    }
    memset(&ev, 0, sizeof(ev));
    ev.type  = EV_SYN;
    ev.code  = SYN_REPORT;
    ev.value = 0;
    (void)write(ufd, &ev, sizeof(ev));
}

static int already_watched(const char *path) {
    for (int i = 0; i < g_num_devs; i++) {
        if (strcmp(g_devs[i].path, path) == 0) return 1;
    }
    return 0;
}

static void scan_devices(void) {
    DIR *dir = opendir("/dev/input");
    if (!dir) return;

    struct dirent *ent;
    while ((ent = readdir(dir)) != NULL && g_num_devs < MAX_DEVS) {
        if (strncmp(ent->d_name, "event", 5) != 0) continue;
        char path[64];
        snprintf(path, sizeof(path), "/dev/input/%s", ent->d_name);
        if (already_watched(path)) continue;

        int fd = open(path, O_RDONLY | O_NONBLOCK);
        if (fd < 0) continue;

        char name[128] = {0};
        struct input_id id;
        memset(&id, 0, sizeof(id));
        ioctl(fd, EVIOCGNAME(sizeof(name) - 1), name);
        ioctl(fd, EVIOCGID, &id);

        int type = 0;
        if (strcmp(name, "sunxi-ir") == 0) {
            type = DEV_TYPE_IR;
        } else if (id.vendor == 0x0c45 && id.product == 0x51f4) {
            type = DEV_TYPE_AIRMOUSE;
        }

        if (type != 0) {
            g_devs[g_num_devs].fd = fd;
            g_devs[g_num_devs].type = type;
            snprintf(g_devs[g_num_devs].path, sizeof(g_devs[g_num_devs].path), "%s", path);
            g_num_devs++;
        } else {
            close(fd);
        }
    }
    closedir(dir);
}

static void remove_dev(int idx) {
    close(g_devs[idx].fd);
    for (int i = idx; i < g_num_devs - 1; i++) {
        g_devs[i] = g_devs[i + 1];
    }
    g_num_devs--;
}

static void handle_ir_mouse(int ufd, uint8_t code, uint8_t press) {
    if (code == 22) { /* UP */
        g_mouse_dy = press ? -1 : 0;
        g_mouse_ticks = 0;
        if (press) emit_rel(ufd, 0, -14);
        return;
    }
    if (code == 26) { /* DOWN */
        g_mouse_dy = press ? 1 : 0;
        g_mouse_ticks = 0;
        if (press) emit_rel(ufd, 0, 14);
        return;
    }
    if (code == 81) { /* LEFT */
        g_mouse_dx = press ? -1 : 0;
        g_mouse_ticks = 0;
        if (press) emit_rel(ufd, -14, 0);
        return;
    }
    if (code == 80) { /* RIGHT */
        g_mouse_dx = press ? 1 : 0;
        g_mouse_ticks = 0;
        if (press) emit_rel(ufd, 14, 0);
        return;
    }
    if (code == 19) { /* OK -> Left Click */
        emit_key(ufd, BTN_LEFT, press ? 1 : 0);
        return;
    }
    /* All other keys (BACK, HOME, VOLUME, POWER, etc.) pass through normally */
    int k = map_fe01_code(code);
    if (k > 0) emit_key(ufd, k, press ? 1 : 0);
}

int main(void) {
    int ufd = -1;
    for (int retry = 0; retry < 30 && ufd < 0; retry++) {
        ufd = setup_uinput();
        if (ufd < 0) sleep(1);
    }
    if (ufd < 0) return 1;

    scan_devices();

    while (1) {
        struct pollfd pfds[MAX_DEVS];
        for (int i = 0; i < g_num_devs; i++) {
            pfds[i].fd = g_devs[i].fd;
            pfds[i].events = POLLIN;
            pfds[i].revents = 0;
        }

        int moving = (g_mouse_mode && (g_mouse_dx != 0 || g_mouse_dy != 0));
        int timeout_ms = moving ? 25 : 2000;
        int rc = poll(pfds, g_num_devs, timeout_ms);
        if (rc < 0) {
            if (errno == EINTR) continue;
            sleep(1);
            continue;
        }
        if (rc == 0) {
            if (moving) {
                g_mouse_ticks++;
                int step = (g_mouse_ticks < 6) ? 10 : (g_mouse_ticks < 16 ? 18 : 26);
                emit_rel(ufd, g_mouse_dx * step, g_mouse_dy * step);
            } else {
                scan_devices();
            }
            continue;
        }

        for (int i = g_num_devs - 1; i >= 0; i--) {
            if (pfds[i].revents & (POLLERR | POLLHUP | POLLNVAL)) {
                remove_dev(i);
                continue;
            }
            if (!(pfds[i].revents & POLLIN)) continue;

            struct input_event ev;
            ssize_t n;
            while ((n = read(g_devs[i].fd, &ev, sizeof(ev))) == (ssize_t)sizeof(ev)) {
                if (g_devs[i].type == DEV_TYPE_IR) {
                    if (ev.type == EV_MSC && ev.code == MSC_SCAN) {
                        uint32_t raw = (uint32_t)ev.value;
                        uint8_t press = (raw >> 24) & 0xFF;
                        uint16_t addr = (raw >> 8) & 0xFFFF;
                        uint8_t code  = raw & 0xFF;
                        if (addr == 0xfe01 && (press == 0 || press == 1)) {
                            if (code == 0) {
                                /* IR MOUSE toggle key */
                                if (press == 1) {
                                    g_mouse_mode = !g_mouse_mode;
                                    g_mouse_dx = 0;
                                    g_mouse_dy = 0;
                                    g_mouse_ticks = 0;
                                    /* Nudge 1px so Android wakes and shows the cursor immediately */
                                    if (g_mouse_mode) {
                                        emit_rel(ufd, 1, 0);
                                        emit_rel(ufd, -1, 0);
                                    }
                                }
                            } else if (g_mouse_mode) {
                                handle_ir_mouse(ufd, code, press);
                            } else {
                                int k = map_fe01_code(code);
                                if (k > 0) emit_key(ufd, k, press ? 1 : 0);
                            }
                        }
                    }
                } else if (g_devs[i].type == DEV_TYPE_AIRMOUSE) {
                    if (ev.type == EV_KEY && ev.code == BTN_RIGHT && (ev.value == 0 || ev.value == 1)) {
                        emit_key(ufd, KEY_BACK, ev.value);
                    }
                }
            }
            if (n < 0 && errno != EAGAIN && errno != EWOULDBLOCK) {
                remove_dev(i);
            }
        }
    }
    return 0;
}
