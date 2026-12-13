/*
 * Linux entry point for the Nexus 5 port.
 *
 * app_main() is kern's normal startup (main/main.c).  On ESP-IDF it runs
 * in the FreeRTOS app task and the LVGL port owns the timer task.  Here we
 * call it once and then run the LVGL timer loop on the main thread.
 */
#include <stdio.h>
#include <stdlib.h>
#include <fcntl.h>
#include <sys/mman.h>
#include <sys/prctl.h>
#include <sys/stat.h>
#include <unistd.h>
#include <string.h>
#include <stdbool.h>
#include <linux/input.h>
#include <poll.h>
#ifdef KERN_CAMERA_IN_PROCESS
#include "kern_camera.h"
#endif
#ifdef KERN_BARE_INIT
#include "bare_init.h"
#endif

#include "esp_lvgl_port.h"
#include "esp_log.h"
#include "lvgl.h"
#include "sim_flash.h"
#include "sim_nvs.h"
#include "sim_sdcard.h"

void app_main(void);

/* Kern UI entry points used by the physical power-button handler. */
extern void session_screensaver_toggle(void);
extern bool session_screensaver_active(void);
extern void session_activity(void);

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
  /* Bare experiment: kern is PID 1.  Mount proc/sysfs/devtmpfs, bridge
   * /dev/graphics/fb0 and fork the serial shell *before* app_main()
   * creates threads.  Never returns to a shell/exit path: if app_main
   * somehow returned, the LVGL loop below keeps PID 1 alive (exiting
   * PID 1 would panic the kernel; a serial `reboot` is the way out). */
  if (getpid() == 1)
    bare_init_setup();
#endif
  prepare_tmpfs_paths();

  app_main();

  /* Physical power button: poll the PMIC power-key evdev node each
   * iteration and toggle the screensaver (blank/wake), matching the
   * usual phone power-button behavior.  Nothing else consumes
   * KEY_POWER (LVGL's keypad map has no entry for it, and kern pages
   * have no key-event handling), so without this the device is
   * blind to its power button. */
  /* qpnp_pon (the PMIC power key) is event0; gpio-keys (volume
   * rocker) is event2 and only joins the wake poll set below. */
  int power_fd = open("/dev/input/event0", O_RDONLY | O_NONBLOCK | O_CLOEXEC);
  int vol_fd = open("/dev/input/event2", O_RDONLY | O_NONBLOCK | O_CLOEXEC);
  int touch_fd = open("/dev/input/event1", O_RDONLY | O_NONBLOCK | O_CLOEXEC);
  int bl_fd = open("/sys/class/backlight/lm3630/brightness",
                   O_RDONLY | O_NONBLOCK | O_CLOEXEC);
  int dark_counter = 0;
  bool screen_dark = false;
  for (;;) {
#ifdef KERN_CAMERA_IN_PROCESS
    kern_camera_log_poll_dump();
#endif
    if (power_fd >= 0) {
      struct input_event ev;
      while (read(power_fd, &ev, sizeof(ev)) == (ssize_t)sizeof(ev)) {
        if (ev.type == EV_KEY && ev.code == KEY_POWER && ev.value == 1) {
          int klog = open("/dev/kmsg", O_WRONLY | O_CLOEXEC);
          if (klog >= 0) {
            dprintf(klog, "kern-nexus: power button pressed (screensaver=%d)\n",
                    session_screensaver_active() ? 1 : 0);
            close(klog);
          }
          session_activity();
          lvgl_port_lock(0);
          session_screensaver_toggle();
          lvgl_port_unlock();
        }
      }
    }
    if (!lvgl_port_lock(0))
      continue;
    uint32_t wait = lv_timer_handler();
    lvgl_port_unlock();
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
    /* Interruptible sleep: wake instantly on touch/power input
     * (Krux polls its input fds with the same timeout instead of
     * blind sleeping, so wake-from-screensaver stays immediate
     * even in the 200 ms dark tier). */
    {
      struct pollfd pfds[3];
      nfds_t nf = 0;
      if (power_fd >= 0) {
        pfds[nf].fd = power_fd;
        pfds[nf].events = POLLIN;
        pfds[nf].revents = 0;
        nf++;
      }
      if (touch_fd >= 0) {
        pfds[nf].fd = touch_fd;
        pfds[nf].events = POLLIN;
        pfds[nf].revents = 0;
        nf++;
      }
      if (vol_fd >= 0) {
        pfds[nf].fd = vol_fd;
        pfds[nf].events = POLLIN;
        pfds[nf].revents = 0;
        nf++;
      }
      if (nf > 0)
        poll(pfds, nf, (int)wait);
      else
        usleep(wait * 1000);
    }
  }
}
