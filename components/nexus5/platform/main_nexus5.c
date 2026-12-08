/*
 * Linux entry point for the Nexus 5 port.
 *
 * app_main() is kern's normal startup (main/main.c).  On ESP-IDF it runs
 * in the FreeRTOS app task and the LVGL port owns the timer task.  Here we
 * call it once and then run the LVGL timer loop on the main thread.
 */
#include <stdio.h>
#include <stdlib.h>
#include <sys/mman.h>
#include <sys/prctl.h>
#include <sys/stat.h>
#include <unistd.h>
#include <string.h>
#ifdef KERN_CAMERA_IN_PROCESS
#include "kern_camera.h"
#endif
#ifdef KERN_BARE_INIT
#include "bare_init.h"
#endif

#include "esp_lvgl_port.h"
#include "esp_log.h"
#include "lvgl.h"
#include "sealed_store.h"
#include "sim_flash.h"
#include "sim_nvs.h"
#include "sim_sdcard.h"

void app_main(void);

static void copy_bootstrap_file(const char *src, const char *dst) {
  FILE *in = fopen(src, "rb");
  FILE *out;
  uint8_t buf[8192];
  size_t n;
  if (!in)
    return;
  out = fopen(dst, "wb");
  if (!out) {
    fclose(in);
    return;
  }
  while ((n = fread(buf, 1, sizeof(buf), in)) > 0)
    fwrite(buf, 1, n, out);
  fclose(out);
  fclose(in);
  chmod(dst, 0600);
}

static void prepare_tmpfs_paths(void) {
  mkdir("/data/kern", 0700);
  mkdir("/data/kern/nvs", 0700);
  mkdir("/data/kern/flash", 0700);
  mkdir("/data/kern/sd", 0700);
  /* Boot-image identity eagerly (words derivation + sealed store). */
  kern_image_identity(NULL, NULL);
  if (kern_sealed_store_active()) {
    /* Sealed store: live state in volatile /run until PIN unlock
     * populates it; bootstrap files copied so derivation inputs are
     * stable across the redirect. */
    mkdir("/run", 0755);
    mkdir("/run/kern", 0700);
    mkdir("/run/kern/nvs", 0700);
    mkdir("/run/kern/flash", 0700);
    copy_bootstrap_file("/data/kern/nvs/efuse_hmac.key",
                        "/run/kern/nvs/efuse_hmac.key");
    copy_bootstrap_file("/data/kern/nvs/urandom.seed",
                        "/run/kern/nvs/urandom.seed");
    /* eFuse state + KEY4 material: keep the simulator's burned-block
     * state identical inside the bundle and after a future unenroll.
     * (The sealed bundle, not KEY4, is the encryption layer while
     * sealed; session_lock skips the plaintext-NVS migration.) */
    copy_bootstrap_file("/data/kern/nvs/efuse.sim",
                        "/run/kern/nvs/efuse.sim");
    copy_bootstrap_file("/data/kern/nvs/efuse_hmac_key4.key",
                        "/run/kern/nvs/efuse_hmac_key4.key");
    sim_nvs_set_data_dir("/run/kern/nvs");
    sim_flash_set_data_dir("/run/kern/flash");
    fprintf(stderr, "kern: sealed store active (state in /run until PIN unlock)\n");
  } else {
    sim_nvs_set_data_dir("/data/kern/nvs");
    sim_flash_set_data_dir("/data/kern/flash");
  }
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

  for (;;) {
#ifdef KERN_CAMERA_IN_PROCESS
    kern_camera_log_poll_dump();
#endif
    if (!lvgl_port_lock(0))
      continue;
    uint32_t wait = lv_timer_handler();
    lvgl_port_unlock();
    if (wait > 33)
      wait = 33;
    usleep((wait ? wait : 1) * 1000);
  }
}
