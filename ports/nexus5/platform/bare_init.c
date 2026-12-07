/*
 * Bare-init experiment support: kern as PID 1, no userspace.
 *
 * Everything here is plain syscalls from the kern binary itself (it is
 * root, PID 1): mount(2) for proc/sysfs/devtmpfs, mkdir/symlink for the
 * paths the BSP expects, fork(2) for the serial shell child.  There is
 * no /bin/mount, no udev, no init scripts — the kernel cmdline already
 * routes console to ttyHSL0, and this code logs every step to kmsg so a
 * hang is visible on serial and identifies its exact stage.
 *
 * Compiled only with KERN_BARE_INIT=ON.  The shipped TWRP-context build
 * never calls any of this (getpid() != 1 there, and the macro is off).
 */
#ifdef KERN_BARE_INIT

#include "bare_init.h"

#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <linux/reboot.h>
#include <signal.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mount.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <termios.h>
#include <unistd.h>

static void bare_log(const char *fmt, ...) {
  char buf[256];
  va_list ap;
  va_start(ap, fmt);
  vsnprintf(buf, sizeof(buf), fmt, ap);
  va_end(ap);

  int fd = open("/dev/kmsg", O_WRONLY | O_CLOEXEC);
  if (fd >= 0) {
    dprintf(fd, "kern-nexus bare: %s\n", buf);
    close(fd);
  } else {
    dprintf(STDERR_FILENO, "kern-nexus bare: %s\n", buf);
  }
}

static void bare_mount(const char *src, const char *target, const char *type) {
  if (mount(src, target, type, 0, NULL) == 0) {
    bare_log("mounted %s on %s", type, target);
  } else if (errno == EBUSY) {
    bare_log("%s already mounted on %s", type, target);
  } else {
    bare_log("MOUNT FAILED %s on %s: %s", type, target, strerror(errno));
  }
}

static int bare_restart(const char *reason) {
  /* LINUX_REBOOT_CMD_RESTART2 carries the reason string the MSM restart
   * driver understands ("bootloader", "recovery", ...).  NULL = plain
   * restart, which boots the boot partition (Android when the bare
   * image lives in recovery). */
  long rc = syscall(SYS_reboot, LINUX_REBOOT_MAGIC1, LINUX_REBOOT_MAGIC2,
                    LINUX_REBOOT_CMD_RESTART2, reason);
  return (int)rc;
}

static void shell_write_all(int fd, const char *s) {
  size_t len = strlen(s);
  while (len > 0) {
    ssize_t n = write(fd, s, len);
    if (n <= 0) {
      if (errno == EINTR)
        continue;
      return;
    }
    s += n;
    len -= (size_t)n;
  }
}

static void shell_print(int fd, const char *fmt, ...) {
  char buf[512];
  va_list ap;
  va_start(ap, fmt);
  vsnprintf(buf, sizeof(buf), fmt, ap);
  va_end(ap);
  shell_write_all(fd, buf);
}

static void shell_help(int fd) {
  shell_write_all(fd,
                  "commands:\r\n"
                  "  help                 this list\r\n"
                  "  version              kern version / build mode\r\n"
                  "  status               uptime, load, key device nodes\r\n"
                  "  ls [path]            list a directory (default /dev)\r\n"
                  "  reboot [bootloader|recovery|android]\r\n"
                  "                       restart (default: bootloader)\r\n"
                  "  poweroff             power off (no-wipe kernels only;\r\n"
                  "                       a wipe kernel takes the wipe path)\r\n"
                  "  exit                 refused: this shell must not die\r\n");
}

static void shell_status(int fd) {
  char buf[128];
  int f = open("/proc/uptime", O_RDONLY | O_CLOEXEC);
  if (f >= 0) {
    ssize_t n = read(f, buf, sizeof(buf) - 1);
    close(f);
    if (n > 0) {
      buf[n] = '\0';
      shell_print(fd, "uptime: %s", buf);
      if (buf[n - 1] != '\n')
        shell_write_all(fd, "\r\n");
    }
  }
  const char *nodes[] = {"/dev/fb0", "/dev/graphics/fb0", "/dev/input/event1",
                         "/dev/input/event2", "/dev/ttyHSL0", "/dev/bcm2079x",
                         "/dev/video0", "/dev/kmsg", "/dev/urandom", NULL};
  for (int i = 0; nodes[i]; i++) {
    struct stat st;
    shell_print(fd, "  %-22s %s\r\n", nodes[i],
                stat(nodes[i], &st) == 0 ? "present" : "MISSING");
  }
}

static void shell_ls(int fd, const char *path) {
  DIR *d = opendir(path);
  if (!d) {
    shell_print(fd, "ls: %s: %s\r\n", path, strerror(errno));
    return;
  }
  struct dirent *e;
  int count = 0;
  shell_print(fd, "%s:\r\n", path);
  while ((e = readdir(d)) != NULL && count < 64) {
    shell_print(fd, "  %s\r\n", e->d_name);
    count++;
  }
  closedir(d);
}

static void shell_dispatch(int fd, char *line) {
  /* Tokenise a copy: first word is the command, rest is its argument. */
  char *save = NULL;
  char *cmd = strtok_r(line, " \t", &save);
  if (!cmd)
    return;
  char *arg = strtok_r(NULL, "\r\n", &save);
  while (arg && (*arg == ' ' || *arg == '\t'))
    arg++;

  if (strcmp(cmd, "help") == 0) {
    shell_help(fd);
  } else if (strcmp(cmd, "version") == 0) {
    shell_write_all(fd, "kern-nexus bare-init POC (kern as PID 1, native shell)\r\n");
#ifdef KERN_CAMERA_IN_PROCESS
    shell_write_all(fd, "  camera: in-process camd linked in\r\n");
#else
    shell_write_all(fd, "  camera: external /opt/kern/camd (bare build needs in-process)\r\n");
#endif
  } else if (strcmp(cmd, "status") == 0) {
    shell_status(fd);
  } else if (strcmp(cmd, "ls") == 0) {
    shell_ls(fd, (arg && *arg) ? arg : "/dev");
  } else if (strcmp(cmd, "reboot") == 0) {
    const char *reason = "bootloader";
    if (arg && *arg) {
      if (strcmp(arg, "android") == 0 || strcmp(arg, "boot") == 0)
        reason = NULL;
      else if (strcmp(arg, "recovery") == 0)
        reason = "recovery";
      else if (strcmp(arg, "bootloader") == 0)
        reason = "bootloader";
      else {
        shell_print(fd, "reboot: unknown target '%s' (bootloader|recovery|android)\r\n", arg);
        return;
      }
    }
    shell_print(fd, "rebooting (%s)...\r\n", reason ? reason : "android (boot partition)");
    sync();
    if (bare_restart(reason) != 0)
      shell_print(fd, "reboot failed: %s (kern continues)\r\n", strerror(errno));
  } else if (strcmp(cmd, "poweroff") == 0) {
    shell_write_all(fd, "powering off...\r\n");
    sync();
    if (syscall(SYS_reboot, LINUX_REBOOT_MAGIC1, LINUX_REBOOT_MAGIC2,
                LINUX_REBOOT_CMD_POWER_OFF, NULL) != 0)
      shell_print(fd, "poweroff failed: %s (kern continues)\r\n", strerror(errno));
  } else if (strcmp(cmd, "exit") == 0 || strcmp(cmd, "quit") == 0) {
    shell_write_all(fd, "exit refused: the bare shell must stay alive; use reboot/poweroff\r\n");
  } else {
    shell_print(fd, "%s: unknown command (try help)\r\n", cmd);
  }
}

/* Open the serial device without ever blocking on carrier: a blocking
 * tty open waits for DCD unless CLOCAL is set, and nothing in a bare
 * boot sets it (TWRP/Android init does that for its console; we have no
 * init).  Open O_NONBLOCK, then set CLOCAL|CREAD|CS8 at 115200 ourselves
 * and clear O_NONBLOCK.  Canonical mode + echo stay as the tty defaults,
 * so typed lines arrive line-buffered with local echo. */
static int open_serial(void) {
  int fd = open("/dev/ttyHSL0", O_RDWR | O_NONBLOCK | O_CLOEXEC);
  const char *name = "/dev/ttyHSL0";
  if (fd < 0) {
    fd = open("/dev/console", O_RDWR | O_NONBLOCK | O_CLOEXEC);
    name = "/dev/console";
  }
  if (fd < 0)
    return -1;

  struct termios tio;
  if (tcgetattr(fd, &tio) == 0) {
    tio.c_cflag |= (CLOCAL | CREAD | CS8);
    tio.c_cflag &= ~(PARENB | CSTOPB);
    cfsetispeed(&tio, B115200);
    cfsetospeed(&tio, B115200);
    tcsetattr(fd, TCSANOW, &tio);
  }
  int flags = fcntl(fd, F_GETFL);
  if (flags >= 0)
    fcntl(fd, F_SETFL, flags & ~O_NONBLOCK);
  bare_log("serial shell opened %s (fd %d)", name, fd);
  return fd;
}

int bare_shell_main(void) {
  for (;;) {
    int fd = open_serial();
    if (fd < 0) {
      sleep(2);
      continue;
    }
    bare_log("serial shell starting on ttyHSL0 (pid %d)", (int)getpid());
    shell_write_all(fd, "\r\nkern-nexus bare shell — type 'help'\r\n");

    char line[160];
    size_t len = 0;
    int dead = 0;
    shell_write_all(fd, "bare-sh> ");
    while (!dead) {
      char c;
      ssize_t n = read(fd, &c, 1);
      if (n < 0) {
        if (errno == EINTR)
          continue;
        dead = 1;
        break;
      }
      if (n == 0) { /* EOF: serial went away; reopen after a pause. */
        dead = 1;
        break;
      }
      if (c == '\n' || c == '\r') {
        line[len] = '\0';
        shell_dispatch(fd, line);
        len = 0;
        shell_write_all(fd, "bare-sh> ");
      } else if (c == 0x7f || c == '\b') {
        if (len > 0)
          len--;
      } else if (len + 1 < sizeof(line)) {
        line[len++] = c;
      }
    }
    close(fd);
    sleep(1);
  }
  return 0;
}

int bare_init_setup(void) {
  if (getpid() != 1)
    return 0;

  bare_log("PID 1 setup starting (no userspace; kern mounts everything itself)");

  /* Auto-reap children: as PID 1 we inherit every orphan (camd child,
   * shell).  SIG_IGN for SIGCHLD makes the kernel reap them for us;
   * kern_camera_launch()'s waitpid() tolerates the resulting ECHILD. */
  signal(SIGCHLD, SIG_IGN);

  mkdir("/proc", 0755);
  mkdir("/sys", 0755);
  mkdir("/dev", 0755);
  bare_mount("proc", "/proc", "proc");
  bare_mount("sysfs", "/sys", "sysfs");
  bare_mount("devtmpfs", "/dev", "devtmpfs");

  /* The BSP opens /dev/graphics/fb0 (a ueventd symlink under TWRP);
   * devtmpfs provides /dev/fb0.  Bridge the path here. */
  mkdir("/dev/graphics", 0755);
  struct stat st;
  if (stat("/dev/fb0", &st) == 0) {
    if (symlink("/dev/fb0", "/dev/graphics/fb0") != 0 && errno != EEXIST)
      bare_log("fb0 symlink: %s", strerror(errno));
    else
      bare_log("fb0: /dev/graphics/fb0 -> /dev/fb0 ready");
  } else {
    bare_log("fb0 node MISSING after devtmpfs mount");
  }

  mkdir("/data", 0755);

  /* Fork the serial shell NOW, while kern is still single-threaded.
   * Forking the multi-threaded LVGL process later would be unsafe. */
  pid_t shell = fork();
  if (shell == 0) {
    bare_shell_main();
    _exit(127);
  } else if (shell < 0) {
    bare_log("shell fork failed: %s (continuing without serial CLI)", strerror(errno));
  } else {
    bare_log("serial shell forked (pid %d); kern continues to UI init", (int)shell);
  }

  bare_log("PID 1 setup done; starting kern");
  return 0;
}

#endif /* KERN_BARE_INIT */
