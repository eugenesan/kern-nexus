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
 * The shell child (bare_shell_main) is a small native command loop on
 * /dev/ttyHSL0 — deliberately not a fork+exec of busybox/tinybox yet.
 */

#ifdef KERN_BARE_INIT

/* PID 1 setup.  Returns 0 on (best-effort) success; failures are logged
 * to kmsg/serial and setup continues — a missing mount must not stop the
 * boot from reaching the shell, which is the recovery path. */
int bare_init_setup(void);

/* Serial command loop.  Runs in the forked child; never returns. */
int bare_shell_main(void);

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
