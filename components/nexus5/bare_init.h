#pragma once

/* Bare-metal experiment: kern itself is PID 1 on a bare kernel (no TWRP,
 * no userspace).  Enabled with -DKERN_BARE_INIT=ON; inert otherwise.
 *
 * bare_init_setup() runs at the very start of main() when getpid()==1:
 * it mounts proc/sysfs/devtmpfs (mount(2) syscalls from kern itself — no
 * userspace tools exist), prepares the /dev/graphics/fb0 path the BSP
 * expects, installs auto-reaping, and forks the serial shell child
 * *before* any threads exist (forking later, from multi-threaded kern,
 * would be unsafe).  The parent then continues into the normal app.
 *
 * Per-transport shell children (bare_shell_one) are small native
 * command loops spawned/respawned by the PID 1 supervisor on
 * /dev/ttyHSL0 — deliberately not a fork+exec of busybox/tinybox yet.
 */

#ifdef KERN_BARE_INIT

/* PID 1 setup.  Returns 0 on (best-effort) success; failures are logged
 * to kmsg/serial and setup continues — a missing mount must not stop the
 * boot from reaching the shell, which is the recovery path. */
int bare_init_setup(void);

/* Fork kern as a child of the PID 1 supervisor (called once from main()
 * right after bare_init_setup(), while still single-threaded and before
 * any secret is loaded).  The parent stays PID 1 with only setup memory
 * (no secrets), waits for kern, kills/reaps remaining children, waits a
 * short grace period for deferred frees, then calls poweroff -> the
 * kernel's wipe-reboot path.  When the kern child exits, its whole
 * address space is released through exit_mm() and INIT_ON_FREE zeroes
 * its pages before the warm reset.
 *
 * Child (kern): returns 0 and continues normal startup.
 * Parent: never returns.
 * Fork failure: logs and returns -1; caller continues as before with
 * kern as PID 1 (bsp_pmic_power_off falls back to the direct reboot). */
int bare_supervisor_start(void);

/* If running as the forked kern child, exit(0) so the PID 1 supervisor
 * performs the poweroff/wipe reboot after kern's pages are freed.  Returns
 * without exiting when no supervisor is active (fork failed fallback, or
 * non-bare builds); callers then use the direct reboot path. */
void bare_supervisor_poweroff_if_child(void);

/* Serial command loop.  Runs in the forked child; never returns. */
/* One-transport native shell loop ("uart" or "acm"); never returns. */
int bare_shell_one(const char *which);

/* Firmware servant: answers the kernel's sysfs firmware requests
 * (/sys/class/firmware/<name>/{loading,data}) from /lib/firmware, the
 * job ueventd does under TWRP/Android.  Without it, request_firmware()
 * waits out the full 60 s uevent timeout in a bare boot — long enough
 * to blow camd's stream-on ACK deadline and kill the camera child.
 * Runs in its own forked child; never returns. */
int bare_fw_main(void);

/* Runtime secure wipe of the persist partition backing /data (see
 * bare_init.c).  Returns 0 ok, 1 = ramfs persist (nothing to wipe),
 * -1 failure (BCB request left asserted for the boot-time retry). */
int bare_wipe_persist_partition(void);

/* Filesystem check of the persist partition (Check Flash flow).
 * Returns fsck exit status (0 clean, 1 corrected) or -1 unavailable. */
int bare_check_persist_fsck(void);

#endif /* KERN_BARE_INIT */
