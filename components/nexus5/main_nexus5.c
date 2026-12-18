/*
 * Linux entry point for the Nexus 5 port.
 *
 * app_main() is kern's normal startup (main/main.c).  On ESP-IDF it runs
 * in the FreeRTOS app task and the LVGL port owns the timer task.  Here we
 * call it once and then run the LVGL timer loop on the main thread.
 */
#include <fcntl.h>
#include <linux/input.h>
#include <poll.h>
#include <time.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/prctl.h>
#include <sys/stat.h>
#include <unistd.h>
#ifdef KERN_CAMERA_IN_PROCESS
#include "kern_camera.h"
#endif
#ifdef KERN_BARE_INIT
#include "bare_init.h"
#endif

#include "esp_log.h"
#include "esp_lvgl_port.h"
#include "lvgl.h"
#include "sim_flash.h"
#include "sim_nvs.h"
#include "sim_sdcard.h"

void app_main(void);

/* Kern UI entry points used by the physical power-button handler. */
extern void session_screensaver_toggle(void);
extern bool session_screensaver_active(void);
extern bool screensaver_is_active(void);
extern void session_activity(void);
extern void session_lock_now(void);

/* Open an evdev node by device-name substring (6.16/7.3 enumeration
 * order differs from 3.4); fall back to the historic hardcoded node.
 * Returns fd or -1. */
static int open_input_by_name(const char *substr, const char *fallback) {
  for (int i = 0; i < 16; i++) {
    char namepath[96];
    snprintf(namepath, sizeof(namepath),
             "/sys/class/input/event%d/device/name", i);
    FILE *f = fopen(namepath, "r");
    if (!f)
      continue;
    char name[64] = {0};
    int hit = (fscanf(f, "%63s", name) == 1 && strstr(name, substr));
    fclose(f);
    if (!hit)
      continue;
    char path[64];
    snprintf(path, sizeof(path), "/dev/input/event%d", i);
    return open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC);
  }
  return open(fallback, O_RDONLY | O_NONBLOCK | O_CLOEXEC);
}

static int64_t monotonic_ms(void) {
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return (int64_t)ts.tv_sec * 1000 + ts.tv_nsec / 1000000;
}

/* Discard queued events on our private input fds.  LVGL's evdev
 * reads its own fds; ours are only poll-wake sources, and leaving
 * copies queued makes poll() return instantly forever (busy spin)
 * and would falsely cancel a pending delayed engage (stale taps
 * from before the power press). */
static void drain_fd(int fd) {
  char buf[256];
  while (fd >= 0 && read(fd, buf, sizeof(buf)) > 0)
    ;
}

/* Arm the kernel RAM-wipe dead man's switch.  Called only when kern
 * actually starts: in bare boots this runs after the Vol+ gate in
 * bare_init_setup() (a gate timeout never reaches here); in TWRP
 * context it runs when the user starts kern.  Best-effort: the
 * sysfs knob is absent on no-wipe kernels. */
static void wipe_arm(void) {
  FILE *f = fopen("/sys/kernel/wipe/arm", "w");
  if (f) {
    fputc('1', f);
    fclose(f);
  }
}

static void prepare_tmpfs_paths(void) {
  wipe_arm();
  mkdir("/data/kern", 0700);
  mkdir("/data/kern/nvs", 0700);
  mkdir("/data/kern/flash", 0700);
  mkdir("/data/kern/sd", 0700);
  sim_nvs_set_data_dir("/data/kern/nvs");
  sim_flash_set_data_dir("/data/kern/flash");
  sim_sdcard_set_data_dir("/data/kern/sd");
}

int main(int argc, char **argv) {
#ifdef KERN_CAMERA_IN_PROCESS
  /* Camera child mode: exec'd by kern_camera_launch().  Do this before
   * any kern/NVS/LVGL setup so the child runs camd from a clean image. */
  if (argc > 1 && strcmp(argv[1], "--camd") == 0)
    return kern_camera_run_child();
#else
  (void)argc;
  (void)argv;
#endif

  umask(077);
  (void)mlockall(MCL_CURRENT | MCL_FUTURE);
  (void)prctl(PR_SET_DUMPABLE, 0, 0, 0, 0);
#ifdef KERN_BARE_INIT
  /* Bare boot: PID 1 setup mounts proc/sysfs/devtmpfs, bridges
   * /dev/graphics/fb0 and forks the serial shell before any threads
   * exist.  Then fork kern as a child while the PID 1 parent stays a
   * secret-free supervisor: kern's exit frees and INIT_ON_FREE-zeroes
   * its memory before the supervisor requests poweroff (wipe reboot).
   * Parent never returns; fork failure falls back to kern as PID 1.
   * (When kern is PID 1 it must never exit: exiting PID 1 panics the
   * kernel before exit_mm(); a serial `reboot`/poweroff is the way out.) */
  if (getpid() == 1) {
    bare_init_setup();
    (void)bare_supervisor_start();
  }
#endif
  prepare_tmpfs_paths();

  app_main();

  /* Physical power button: poll the PMIC power-key evdev node each
   * iteration and toggle the screensaver (blank/wake), matching the
   * usual phone power-button behavior.  Nothing else consumes
   * KEY_POWER (LVGL's keypad map has no entry for it, and kern pages
   * have no key-event handling), so without this the device is
   * blind to its power button.  Engage is delayed 400 ms: a second
   * press inside that window locks the device from any screen
   * (most pages have a Back button top-left, not the power menu, so
   * without this there is no emergency lock/power-off access from
   * deep pages).  Dismiss (wake) stays immediate. */
  /* qpnp_pon (the PMIC power key) is event0; gpio-keys (volume
   * rocker) is event2 and only joins the wake poll set below.
   * Mainline enumerates the same nodes today, but discover by name
   * so ordering changes don't break the power button. */
  int power_fd = open_input_by_name("pm8941_pwrkey", "/dev/input/event0");
  int vol_fd = open_input_by_name("gpio-keys", "/dev/input/event2");
  int touch_fd = open_input_by_name("Synaptics", "/dev/input/event1");
  int bl_fd = open("/sys/class/backlight/lm3630/brightness",
                   O_RDONLY | O_NONBLOCK | O_CLOEXEC);
  if (bl_fd < 0)
    bl_fd = open("/sys/class/backlight/lcd-backlight/brightness",
                 O_RDONLY | O_NONBLOCK | O_CLOEXEC);
  int dark_counter = 0;
  bool screen_dark = false;
  int64_t pending_power_deadline_ms = 0; /* delayed-engage deadline, 0=none */
  for (;;) {
#ifdef KERN_CAMERA_IN_PROCESS
    kern_camera_log_poll_dump();
#endif
    if (power_fd >= 0) {
      struct input_event ev;
      while (read(power_fd, &ev, sizeof(ev)) == (ssize_t)sizeof(ev)) {
        if (ev.type == EV_KEY && ev.code == KEY_POWER && ev.value == 1) {
          int64_t now_ms = monotonic_ms();
          int klog = open("/dev/kmsg", O_WRONLY | O_CLOEXEC);
          if (klog >= 0) {
            dprintf(klog, "kern-nexus: power button pressed (screensaver=%d)\n",
                    session_screensaver_active() ? 1 : 0);
            close(klog);
          }
          session_activity();
          lvgl_port_lock(0);
          if (screensaver_is_active()) {
            /* Wake immediately; cancel any pending delayed engage. */
            pending_power_deadline_ms = 0;
            session_screensaver_toggle();
          } else if (pending_power_deadline_ms &&
                     now_ms < pending_power_deadline_ms) {
            /* Double press within 500 ms: lock from any screen
             * (most pages have a Back button, not the power menu). */
            pending_power_deadline_ms = 0;
            int klog2 = open("/dev/kmsg", O_WRONLY | O_CLOEXEC);
            if (klog2 >= 0) {
              dprintf(klog2,
                      "kern-nexus: power button double-press: locking\n");
              close(klog2);
            }
            session_lock_now();
          } else {
            /* First press: arm the delayed engage so a rapid second
             * press can lock instead (no screensaver flash).  Drain
             * stale touch/volume queues first so only genuinely new
             * touches cancel the pending engage. */
            drain_fd(touch_fd);
            drain_fd(vol_fd);
            pending_power_deadline_ms = now_ms + 400;
          }
          lvgl_port_unlock();
        }
      }
    }
    if (!lvgl_port_lock(0))
      continue;
    uint32_t wait = lv_timer_handler();
    lvgl_port_unlock();
    /* Fire a pending delayed screensaver engage whose window elapsed
     * with no second press (and no intervening touch). */
    if (pending_power_deadline_ms &&
        monotonic_ms() >= pending_power_deadline_ms) {
      pending_power_deadline_ms = 0;
      lvgl_port_lock(0);
      if (!screensaver_is_active())
        session_screensaver_toggle();
      lvgl_port_unlock();
    }
    /* Sleep policy (Krux lesson, krux 4167deb1 "poll keys at 30ms,
     * 200ms when the screen is dark"): lv_timer_handler returns
     * 0..1 ms when a timer is constantly due, which would spin this
     * loop at ~1 kHz.  Floor the sleep at 10 ms normally, and sleep
     * 200 ms while the screen is dark (screensaver overlay active
     * or backlight off); the power poll above rides the same
     * iteration either way.  Dark state rechecked periodically. */
    if ((++dark_counter % 20) == 0) {
      screen_dark = session_screensaver_active();
      if (!screen_dark && bl_fd >= 0) {
        char buf[16];
        if (lseek(bl_fd, 0, SEEK_SET) >= 0 &&
            read(bl_fd, buf, sizeof(buf) - 1) > 0)
          screen_dark = (atoi(buf) == 0);
      }
    }
    if (screen_dark)
      wait = 200;
    else if (wait < 10)
      wait = 10;
    else if (wait > 33)
      wait = 33;
    /* Wake in time to fire a pending delayed engage. */
    if (pending_power_deadline_ms) {
      int64_t remain = pending_power_deadline_ms - monotonic_ms();
      if (remain < 0)
        remain = 0;
      if (remain < (int64_t)wait)
        wait = (uint32_t)remain;
    }
    /* Interruptible sleep: wake instantly on touch/power input
     * (Krux polls its input fds with the same timeout instead of
     * blind sleeping, so wake-from-screensaver stays immediate
     * even in the 200 ms dark tier). */
    {
      struct pollfd pfds[3];
      nfds_t nf = 0;
      int touch_idx = -1;
      int vol_idx = -1;
      if (power_fd >= 0) {
        pfds[nf].fd = power_fd;
        pfds[nf].events = POLLIN;
        pfds[nf].revents = 0;
        nf++;
      }
      if (touch_fd >= 0) {
        touch_idx = (int)nf;
        pfds[nf].fd = touch_fd;
        pfds[nf].events = POLLIN;
        pfds[nf].revents = 0;
        nf++;
      }
      if (vol_fd >= 0) {
        vol_idx = (int)nf;
        pfds[nf].fd = vol_fd;
        pfds[nf].events = POLLIN;
        pfds[nf].revents = 0;
        nf++;
      }
      if (nf > 0) {
        poll(pfds, nf, (int)wait);
        /* Touch cancels a pending delayed engage: the user is
         * actively using the device, not pressing power.  Drain
         * our copies either way so poll does not spin on stale
         * queued events (LVGL evdev has its own fds). */
        if (touch_idx >= 0 && (pfds[touch_idx].revents & POLLIN)) {
          drain_fd(touch_fd);
          pending_power_deadline_ms = 0;
        }
        if (vol_idx >= 0 && (pfds[vol_idx].revents & POLLIN))
          drain_fd(vol_fd);
      } else
        usleep(wait * 1000);
    }
  }
}
