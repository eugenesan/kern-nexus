/*
 * reboot-bootloader: restart into the bootloader (fastboot) via
 * LINUX_REBOOT_CMD_RESTART2.
 *
 * Busybox reboot cannot do this: without -f it signals PID 1 (the
 * bare kern binary, which ignores SIGUSR2), and with -f it issues a
 * plain RB_AUTOBOOT with no command string, landing in Android.
 * The bare kernel also has no /dev/mem (CONFIG_DEVKMEM off), so
 * register pokes are out.  The kernel's MSM restart handler does
 * understand a command string ("bootloader" writes the fastboot
 * magic to the IMEM restart-reason register), so issue the syscall
 * directly.  An optional argument is passed through as the restart
 * command ("recovery", "edl", ...).
 */
#include <errno.h>
#include <linux/reboot.h>
#include <stdio.h>
#include <string.h>
#include <sys/syscall.h>
#include <unistd.h>

int main(int argc, char **argv) {
  const char *cmd = argc > 1 ? argv[1] : "bootloader";
  long rc;

  sync();
  rc = syscall(SYS_reboot, LINUX_REBOOT_MAGIC1, LINUX_REBOOT_MAGIC2,
               LINUX_REBOOT_CMD_RESTART2, cmd);
  fprintf(stderr, "reboot-bootloader: syscall failed: %s\n",
          strerror(errno));
  return rc != 0;
}
