/*
 * Device-state measurement.  See device_verify.h.
 *
 * Partition map (hammerhead, from fastboot getvar):
 *   aboot    p??  0x80000    bootloader container
 *   boot     p18/p19 candidate  0x1600000  (stock Android; untouched)
 *   recovery p20  0x1600000  kern release lives here
 *   misc     p15  BCB
 *   cache    p27  ext4, kern /data backing in bare builds
 *   devinfo  (lock flag; located via the by-name symlink when present)
 *
 * The boot partition number varies by SKU/firmware layout, so boot
 * is probed at p18 and p19 and accepted when its kernel section
 * matches the manifest kernel hash; recovery is p20 (known).
 */
#ifdef KERN_BARE_INIT
#define _DEFAULT_SOURCE 1
#endif

#include "device_verify.h"

#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <linux/fs.h>
#include <mbedtls/sha256.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <stdarg.h>
#include <sys/stat.h>
#include <unistd.h>

#include <wally_bip39.h>

#define BYNAME_ABOOT "/dev/block/platform/msm_sdcc.1/by-name/aboot"
#define BYNAME_BOOT "/dev/block/platform/msm_sdcc.1/by-name/boot"
#define BYNAME_RECOVERY "/dev/block/platform/msm_sdcc.1/by-name/recovery"
#define BYNAME_DEVINFO "/dev/block/platform/msm_sdcc.1/by-name/devinfo"
/* p18 is laf (also ANDROID!) -- never a boot candidate. */
#define DEV_BOOT_CANDS \
  { "/dev/mmcblk0p19", BYNAME_BOOT, NULL }
#define DEV_RECOVERY "/dev/mmcblk0p20"
#define DEV_RECOVERY_ALT BYNAME_RECOVERY
#define DEV_MISC "/dev/mmcblk0p15"
#define DEV_CACHE "/dev/mmcblk0p27"
#define DEV_DEVINFO_ALT BYNAME_DEVINFO
#define MANIFEST_PATH "/kern_manifest"

#define HASH_BUFSZ 16384

static int hash_region_fd(mbedtls_sha256_context *ctx, int fd, uint64_t off,
                          uint64_t len) {
  uint8_t buf[HASH_BUFSZ];
  if (off && lseek(fd, (off_t)off, SEEK_SET) < 0)
    return -1;
  while (len) {
    size_t want = len > sizeof(buf) ? sizeof(buf) : (size_t)len;
    ssize_t n = read(fd, buf, want);
    if (n <= 0)
      return -1;
    mbedtls_sha256_update(ctx, buf, (size_t)n);
    len -= (uint64_t)n;
  }
  return 0;
}

/* Block-device size via BLKGETSIZE64 (fstat size is 0 for block
 * devices -- the reason whole-partition hashing reported
 * unavailable).  Falls back to fstat for regular files. */
static int part_size(int fd, uint64_t *out) {
  uint64_t sz = 0;
  struct stat st;

  if (ioctl(fd, BLKGETSIZE64, &sz) == 0 && sz > 0) {
    *out = sz;
    return 0;
  }
  if (fstat(fd, &st) == 0 && st.st_size > 0) {
    *out = (uint64_t)st.st_size;
    return 0;
  }
  return -1;
}

static int hash_whole_part(const char *path, uint8_t out[32]) {
  int fd = open(path, O_RDONLY | O_CLOEXEC);
  uint64_t psize = 0;
  mbedtls_sha256_context ctx;
  int rc = -1;

  if (fd < 0)
    return -1;
  if (part_size(fd, &psize) != 0)
    goto done;
  mbedtls_sha256_init(&ctx);
  if (hash_region_fd(&ctx, fd, 0, psize) == 0) {
    mbedtls_sha256_finish(&ctx, out);
    rc = 0;
  }
  done:
  close(fd);
  return rc;
}

static uint32_t get32le(const uint8_t *p) {
  return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) |
         ((uint32_t)p[3] << 24);
}

/* Logical boot-image hash + kernel-section hash for one partition.
 * Returns 0 when the partition holds an ANDROID! image. */
static int bootimg_hashes(const char *path, uint8_t logical[32],
                          uint8_t kernel_sec[32]) {
  uint8_t hdr[8192];
  uint32_t ksize, rsize, psize, kpages;
  int fd;
  int rc = -1;

  fd = open(path, O_RDONLY | O_CLOEXEC);
  if (fd < 0)
    return -1;
  if (read(fd, hdr, sizeof(hdr)) < 64 || memcmp(hdr, "ANDROID!", 8) != 0)
    goto done;
  ksize = get32le(hdr + 8);
  rsize = get32le(hdr + 16);
  psize = get32le(hdr + 36);
  if (!psize || (psize & (psize - 1)) || psize > sizeof(hdr) || !ksize)
    goto done;

  {
    mbedtls_sha256_context ctx;
    mbedtls_sha256_init(&ctx);
    if (hash_region_fd(&ctx, fd, psize, ksize) != 0)
      goto done;
    mbedtls_sha256_finish(&ctx, kernel_sec);
  }
  kpages = (ksize + psize - 1) / psize;
  {
    mbedtls_sha256_context ctx;
    struct {
      uint64_t off, len;
    } parts[3] = {{0, psize},
                  {psize, ksize},
                  {psize + (uint64_t)kpages * psize, rsize}};
    mbedtls_sha256_init(&ctx);
    for (int i = 0; i < 3; i++)
      if (hash_region_fd(&ctx, fd, parts[i].off, parts[i].len) != 0)
        goto done;
    mbedtls_sha256_finish(&ctx, logical);
  }
  rc = 0;
done:
  close(fd);
  return rc;
}

static int hex_decode(const char *hex, size_t hex_len, uint8_t *out,
                      size_t out_len) {
  if (hex_len != out_len * 2)
    return -1;
  for (size_t i = 0; i < out_len; i++) {
    int v1 = (hex[2 * i] >= '0' && hex[2 * i] <= '9') ? hex[2 * i] - '0' :
             (hex[2 * i] >= 'a' && hex[2 * i] <= 'f') ? hex[2 * i] - 'a' + 10 :
             (hex[2 * i] >= 'A' && hex[2 * i] <= 'F') ? hex[2 * i] - 'A' + 10 : -1;
    int v2 = (hex[2 * i + 1] >= '0' && hex[2 * i + 1] <= '9') ? hex[2 * i + 1] - '0' :
             (hex[2 * i + 1] >= 'a' && hex[2 * i + 1] <= 'f') ? hex[2 * i + 1] - 'a' + 10 :
             (hex[2 * i + 1] >= 'A' && hex[2 * i + 1] <= 'F') ? hex[2 * i + 1] - 'A' + 10 : -1;
    if (v1 < 0 || v2 < 0)
      return -1;
    out[i] = (uint8_t)((v1 << 4) | v2);
  }
  return 0;
}

static int read_manifest(device_verify_result_t *r) {
  char tok[256];
  size_t n;
  FILE *mf = fopen(MANIFEST_PATH, "rb");
  char *save = NULL, *t1, *t2, *t3;

  if (!mf)
    return -1;
  n = fread(tok, 1, sizeof(tok) - 1, mf);
  fclose(mf);
  tok[n] = '\0';
  t1 = strtok_r(tok, " \t\r\n", &save);
  t2 = t1 ? strtok_r(NULL, " \t\r\n", &save) : NULL;
  t3 = t2 ? strtok_r(NULL, " \t\r\n", &save) : NULL;
  if (t1 && hex_decode(t1, strlen(t1), r->manifest_kernel_sha, 32) != 0)
    t1 = NULL;
  if (t2 && hex_decode(t2, strlen(t2), r->manifest_kern_sha, 32) != 0)
    t2 = NULL;
  if (t3)
    hex_decode(t3, strlen(t3), r->manifest_fw_sha, 32);
  r->manifest_present = (t1 && t2) ? 1 : 0;
  return r->manifest_present ? 0 : -1;
}

/* Hash one regular file. */
static int hash_file(const char *path, uint8_t out[32], uint64_t *size_out) {
  int fd = open(path, O_RDONLY | O_CLOEXEC);
  struct stat st;
  mbedtls_sha256_context ctx;
  int rc = -1;

  if (fd < 0)
    return -1;
  if (fstat(fd, &st) != 0)
    goto done;
  *size_out = (uint64_t)st.st_size;
  mbedtls_sha256_init(&ctx);
  if (hash_region_fd(&ctx, fd, 0, (uint64_t)st.st_size) == 0) {
    mbedtls_sha256_finish(&ctx, out);
    rc = 0;
  }
done:
  close(fd);
  return rc;
}

static int cmp_str(const void *a, const void *b) {
  return strcmp((const char *)a, (const char *)b);
}

#define KERN_FILES_MAX 256
#define KERN_PATH_MAX 320

/* Manifest hash over /data/kern/{nvs,flash} regular files. */
static int hash_kern_files(device_verify_result_t *r) {
  static const char *const dirs[2] = {"/data/kern/nvs", "/data/kern/flash"};
  static char paths[KERN_FILES_MAX][KERN_PATH_MAX];
  size_t count = 0;
  mbedtls_sha256_context ctx;

  memset(r->kern_files_sha, 0, sizeof(r->kern_files_sha));
  r->kern_file_count = 0;

  for (int d = 0; d < 2; d++) {
    DIR *dir = opendir(dirs[d]);
    struct dirent *de;
    if (!dir)
      continue;
    while ((de = readdir(dir)) != NULL && count < KERN_FILES_MAX) {
      char full[KERN_PATH_MAX], rel[KERN_PATH_MAX];
      struct stat st;
      if (de->d_name[0] == '.')
        continue;
      snprintf(full, sizeof(full), "%s/%s", dirs[d], de->d_name);
      if (stat(full, &st) != 0 || !S_ISREG(st.st_mode))
        continue;
      /* urandom.seed is rewritten with fresh entropy at every boot
       * (stubs.c); including it would drift the fingerprint daily. */
      if (strcmp(de->d_name, "urandom.seed") == 0)
        continue;
      /* Key by the path relative to /data for stable ordering. */
      snprintf(rel, sizeof(rel), "kern/%s/%s", d == 0 ? "nvs" : "flash",
               de->d_name);
      snprintf(paths[count], sizeof(paths[count]), "%s", rel);
      count++;
    }
    closedir(dir);
  }
  qsort(paths, count, KERN_PATH_MAX, cmp_str);

  mbedtls_sha256_init(&ctx);
  for (size_t i = 0; i < count; i++) {
    char full[KERN_PATH_MAX], line[KERN_PATH_MAX + 96];
    uint8_t fh[32];
    uint64_t fsize = 0;
    snprintf(full, sizeof(full), "/data/%s", paths[i]);
    if (hash_file(full, fh, &fsize) != 0)
      continue;
    snprintf(line, sizeof(line), "%s %llu ", paths[i],
             (unsigned long long)fsize);
    mbedtls_sha256_update(&ctx, (const uint8_t *)line, strlen(line));
    mbedtls_sha256_update(&ctx, fh, 32);
    mbedtls_sha256_update(&ctx, (const uint8_t *)"\n", 1);
    r->kern_file_count++;
  }
  mbedtls_sha256_finish(&ctx, r->kern_files_sha);
  return 0;
}

/* Lock flag byte.  hammerhead stores devinfo at misc+0x4000 with
 * is_unlocked at +0x4010 (plain eMMC, no RPMB).  The by-name devinfo
 * symlink only exists in TWRP boots; bare boots read misc directly
 * (read-only -- never write past the BCB page). */
static int read_unlocked(void) {
  int fd = open(DEV_DEVINFO_ALT, O_RDONLY | O_CLOEXEC);
  if (fd >= 0) {
    uint8_t page[64];
    ssize_t n = read(fd, page, sizeof(page));
    close(fd);
    if (n > 0 && (page[0] == 0 || page[0] == 1))
      return page[0];
  }
  fd = open(DEV_MISC, O_RDONLY | O_CLOEXEC);
  if (fd < 0)
    return -1;
  if (lseek(fd, 0x4010, SEEK_SET) < 0) {
    close(fd);
    return -1;
  }
  uint8_t b = 0xff;
  ssize_t n = read(fd, &b, 1);
  close(fd);
  if (n == 1 && (b == 0 || b == 1))
    return b;
  return -1;
}

static void dv_log(const char *fmt, ...) {
  char buf[256];
  va_list ap;
  va_start(ap, fmt);
  vsnprintf(buf, sizeof(buf), fmt, ap);
  va_end(ap);
  int fd = open("/dev/kmsg", O_WRONLY | O_CLOEXEC);
  if (fd >= 0) {
    dprintf(fd, "kern-nexus verify: %s\n", buf);
    close(fd);
  }
}

/* GPT lookup by partition name.  The on-device aboot partition is a
 * raw LK segment image -- the BOOTLDR! container exists only in the
 * factory bootloader-*.img file -- so content probing cannot find
 * it.  The GPT (header at LBA1, entries at the header's LBA) is the
 * authoritative name->range map on hammerhead.  Sizes are 512-byte
 * LBAs.  Returns 0 and fills first/last LBA on match. */
static int gpt_find(const char *want, uint64_t *first_lba,
                    uint64_t *last_lba) {
  uint8_t hdr[512];
  uint64_t entries_lba, num_entries;
  uint32_t entry_size;
  int fd;
  int rc = -1;

  fd = open("/dev/mmcblk0", O_RDONLY | O_CLOEXEC);
  if (fd < 0)
    return -1;
  if (lseek(fd, 512, SEEK_SET) < 0 ||
      read(fd, hdr, sizeof(hdr)) != (ssize_t)sizeof(hdr) ||
      memcmp(hdr, "EFI PART", 8) != 0)
    goto done;
  entries_lba = 0;
  memcpy(&entries_lba, hdr + 72, 8);
  num_entries = 0;
  memcpy(&num_entries, hdr + 80, 8);
  memcpy(&entry_size, hdr + 84, 4);
  if (!entries_lba || !num_entries || entry_size < 128 ||
      entry_size > 4096 || num_entries > 1024)
    goto done;

  for (uint64_t i = 0; i < num_entries; i++) {
    uint8_t ent[256];
    char name[37];
    size_t ni = 0;
    int match;

    if (lseek(fd, (off_t)(entries_lba * 512 + i * entry_size),
              SEEK_SET) < 0 ||
        read(fd, ent, entry_size < sizeof(ent) ? entry_size
                                                : sizeof(ent)) <= 0)
      break;
    /* Skip unused entries (zero type GUID). */
    int zero = 1;
    for (int b = 0; b < 16; b++)
      if (ent[b])
        zero = 0;
    if (zero)
      continue;
    memset(name, 0, sizeof(name));
    for (int u = 0; u < 36; u++) {
      uint16_t c = ent[56 + 2 * u] | (ent[56 + 2 * u + 1] << 8);
      if (!c)
        break;
      name[ni++] = c < 128 ? (char)c : '?';
    }
    match = strcmp(name, want) == 0;
    if (match) {
      memcpy(first_lba, ent + 32, 8);
      memcpy(last_lba, ent + 40, 8);
      rc = 0;
      break;
    }
  }
done:
  close(fd);
  return rc;
}

/* Hash a GPT partition range on the whole-disk device. */
static int hash_gpt_part(const char *name, uint8_t out[32]) {
  uint64_t first = 0, last = 0;
  mbedtls_sha256_context ctx;
  int fd;
  int rc = -1;

  if (gpt_find(name, &first, &last) != 0 || last < first)
    return -1;
  fd = open("/dev/mmcblk0", O_RDONLY | O_CLOEXEC);
  if (fd < 0)
    return -1;
  if (lseek(fd, (off_t)(first * 512), SEEK_SET) < 0)
    goto done;
  mbedtls_sha256_init(&ctx);
  if (hash_region_fd(&ctx, fd, 0, (last - first + 1) * 512) == 0) {
    mbedtls_sha256_finish(&ctx, out);
    rc = 0;
  }
done:
  close(fd);
  if (rc == 0)
    dv_log("gpt %s ok lba %llu..%llu", name, (unsigned long long)first,
           (unsigned long long)last);
  return rc;
}

/* Logical boot-image hash for a GPT-named Android partition. */
static int gpt_bootimg_hashes(const char *name, uint8_t logical[32],
                              uint8_t kernel_sec[32]) {
  uint64_t first = 0, last = 0;
  uint8_t hdr[8192];
  uint32_t ksize, rsize, psize, kpages;
  int fd;
  int rc = -1;

  (void)last;
  if (gpt_find(name, &first, &last) != 0)
    return -1;
  fd = open("/dev/mmcblk0", O_RDONLY | O_CLOEXEC);
  if (fd < 0)
    return -1;
  if (lseek(fd, (off_t)(first * 512), SEEK_SET) < 0 ||
      read(fd, hdr, sizeof(hdr)) < 64 || memcmp(hdr, "ANDROID!", 8) != 0)
    goto done;
  ksize = get32le(hdr + 8);
  rsize = get32le(hdr + 16);
  psize = get32le(hdr + 36);
  if (!psize || (psize & (psize - 1)) || psize > sizeof(hdr) || !ksize)
    goto done;
  {
    mbedtls_sha256_context ctx;
    mbedtls_sha256_init(&ctx);
    if (hash_region_fd(&ctx, fd, psize, ksize) != 0)
      goto done;
    mbedtls_sha256_finish(&ctx, kernel_sec);
  }
  kpages = (ksize + psize - 1) / psize;
  {
    mbedtls_sha256_context ctx;
    struct {
      uint64_t off, len;
    } parts[3] = {{0, psize},
                  {psize, ksize},
                  {psize + (uint64_t)kpages * psize, rsize}};
    mbedtls_sha256_init(&ctx);
    for (int i = 0; i < 3; i++)
      if (hash_region_fd(&ctx, fd, parts[i].off, parts[i].len) != 0)
        goto done;
    mbedtls_sha256_finish(&ctx, logical);
  }
  rc = 0;
done:
  close(fd);
  return rc;
}

/* Locate and hash the aboot partition: GPT by name first, then the
 * by-name symlink (TWRP boots), then the historical p6 guess. */
static int find_aboot(uint8_t out[32]) {
  if (hash_gpt_part("aboot", out) == 0)
    return 0;
  if (hash_whole_part(BYNAME_ABOOT, out) == 0)
    return 0;
  if (hash_whole_part("/dev/mmcblk0p6", out) == 0)
    return 0;
  dv_log("aboot not found (gpt/byname/p6)");
  return -1;
}

/* Whole-device fingerprint over the stored state only (see header).
 * The running image's manifest and source are deliberately NOT
 * inputs: a RAM-booted checker (host-supplied image) must produce
 * the same value as the flashed install measures. */
static void compute_global(device_verify_result_t *r) {
  mbedtls_sha256_context ctx;
  static const char domain[] = "kern-device-fingerprint-v2";
  uint8_t unk = r->unlocked < 0 ? 0xff : (uint8_t)r->unlocked;

  mbedtls_sha256_init(&ctx);
  mbedtls_sha256_update(&ctx, (const uint8_t *)domain, sizeof(domain) - 1);
  mbedtls_sha256_update(&ctx, r->aboot_sha, 32);
  mbedtls_sha256_update(&ctx, r->sbl1_sha, 32);
  mbedtls_sha256_update(&ctx, r->tz_sha, 32);
  mbedtls_sha256_update(&ctx, r->rpm_sha, 32);
  mbedtls_sha256_update(&ctx, r->sdi_sha, 32);
  mbedtls_sha256_update(&ctx, r->boot_logical_sha, 32);
  mbedtls_sha256_update(&ctx, r->recovery_logical_sha, 32);
  mbedtls_sha256_update(&ctx, r->kern_files_sha, 32);
  mbedtls_sha256_update(&ctx, &unk, 1);
  mbedtls_sha256_finish(&ctx, r->global_sha);
}

static int measure_inner(device_verify_result_t *r, int full) {
  int ok = 1;
  uint8_t self_hash[32];

  if (!r)
    return -1;
  memset(r, 0, sizeof(*r));
  r->running_source = DEVICE_VERIFY_SOURCE_NEITHER;
  r->unlocked = -1;

  /* Own executable hash (bare: /init; recovery: /opt/kern/kern-nexus). */
  {
    char exe[256];
    ssize_t el = readlink("/proc/self/exe", exe, sizeof(exe) - 1);
    memset(self_hash, 0, sizeof(self_hash));
    if (el > 0) {
      exe[el] = '\0';
      uint64_t sz = 0;
      if (hash_file(exe, self_hash, &sz) != 0)
        memset(self_hash, 0, sizeof(self_hash));
    }
  }

  if (find_aboot(r->aboot_sha) != 0)
    ok = 0;
  /* Bootloader chain (small, stable, LG-signed): an older/vulnerable
   * sbl1 flashed onto an unlocked device must not go unnoticed. */
  if (hash_gpt_part("sbl1", r->sbl1_sha) != 0)
    ok = 0;
  if (hash_gpt_part("tz", r->tz_sha) != 0)
    ok = 0;
  if (hash_gpt_part("rpm", r->rpm_sha) != 0)
    ok = 0;
  if (hash_gpt_part("sdi", r->sdi_sha) != 0)
    ok = 0;
  /* Primary GPT header + entries (backup covered by the same
   * lookup succeeding at all; hash the primary region). */
  {
    mbedtls_sha256_context ctx;
    int fd = open("/dev/mmcblk0", O_RDONLY | O_CLOEXEC);
    int gpt_ok = 0;
    if (fd >= 0) {
      mbedtls_sha256_init(&ctx);
      if (hash_region_fd(&ctx, fd, 512, 512 * 33) == 0) {
        mbedtls_sha256_finish(&ctx, r->gpt_sha);
        gpt_ok = 1;
      }
      close(fd);
    }
    if (!gpt_ok)
      ok = 0;
  }
  if (full) {
    /* Volatile raw sweeps: page-only evidence, excluded from the
     * global fingerprint. */
    if (hash_whole_part(DEV_MISC, r->misc_sha) != 0)
      ok = 0;
    if (hash_whole_part(DEV_CACHE, r->cache_sha) != 0)
      ok = 0;
  }

  read_manifest(r);

  {
    /* GPT by name first (p18 is laf, also ANDROID! -- probing
     * candidates by magic hashes the wrong partition). */
    uint8_t boot_kernel_sec[32];
    int have_boot = 0;

    memset(boot_kernel_sec, 0, sizeof(boot_kernel_sec));
    if (gpt_bootimg_hashes("boot", r->boot_logical_sha,
                           boot_kernel_sec) == 0) {
      have_boot = 1;
    } else {
      static const char *const boot_cands[] = DEV_BOOT_CANDS;
      for (int i = 0; boot_cands[i]; i++) {
        if (bootimg_hashes(boot_cands[i], r->boot_logical_sha,
                           boot_kernel_sec) == 0) {
          have_boot = 1;
          break;
        }
      }
    }
    if (!have_boot)
      memset(r->boot_logical_sha, 0, sizeof(r->boot_logical_sha));

    {
      uint8_t rec_kernel_sec[32];
      int have_rec = gpt_bootimg_hashes("recovery",
                                        r->recovery_logical_sha,
                                        rec_kernel_sec) == 0;
      if (!have_rec)
        have_rec = bootimg_hashes(DEV_RECOVERY, r->recovery_logical_sha,
                                  rec_kernel_sec) == 0;
      if (!have_rec &&
          bootimg_hashes(DEV_RECOVERY_ALT, r->recovery_logical_sha,
                         rec_kernel_sec) == 0)
        have_rec = 1;
      if (!have_rec)
        memset(r->recovery_logical_sha, 0, sizeof(r->recovery_logical_sha));

      if (r->manifest_present) {
        int binary_ok =
            memcmp(self_hash, r->manifest_kern_sha, 32) == 0;
        if (binary_ok && have_boot &&
            memcmp(boot_kernel_sec, r->manifest_kernel_sha, 32) == 0)
          r->running_source = DEVICE_VERIFY_SOURCE_BOOT;
        else if (binary_ok && have_rec &&
                 memcmp(rec_kernel_sec, r->manifest_kernel_sha, 32) == 0)
          r->running_source = DEVICE_VERIFY_SOURCE_RECOVERY;
      }
    }
  }

  hash_kern_files(r);
  r->unlocked = read_unlocked();
  compute_global(r);
  r->ok = ok;
  return 0;
}

int device_verify_measure(device_verify_result_t *r) {
  return measure_inner(r, 1);
}

int device_verify_light_fingerprint(uint8_t global_sha[32],
                                    uint8_t recovery_sha[32],
                                    uint8_t kern_files_sha[32],
                                    int *kern_file_count) {
  device_verify_result_t tmp;

  if (!global_sha || !recovery_sha || !kern_files_sha)
    return -1;
  memset(&tmp, 0, sizeof(tmp));
  if (measure_inner(&tmp, 0) != 0)
    return -1;
  memcpy(global_sha, tmp.global_sha, 32);
  memcpy(recovery_sha, tmp.recovery_logical_sha, 32);
  memcpy(kern_files_sha, tmp.kern_files_sha, 32);
  if (kern_file_count)
    *kern_file_count = tmp.kern_file_count;
  return 0;
}

void device_verify_words(const uint8_t sha[32], char w1[32], char w2[32],
                         char short_id[9]) {
  static const char hexd[] = "0123456789abcdef";
  struct words *wordlist = NULL;
  const char *a = NULL, *b = NULL;
  uint32_t val;

  w1[0] = '\0';
  w2[0] = '\0';
  for (int i = 0; i < 4; i++) {
    short_id[2 * i] = hexd[sha[i] >> 4];
    short_id[2 * i + 1] = hexd[sha[i] & 0xF];
  }
  short_id[8] = '\0';

  if (bip39_get_wordlist(NULL, &wordlist) != WALLY_OK || !wordlist)
    return;
  val = ((uint32_t)sha[0] << 16) | ((uint32_t)sha[1] << 8) | sha[2];
  a = bip39_get_word_by_index(wordlist, (val >> 11) & 0x7FF);
  b = bip39_get_word_by_index(wordlist, val & 0x7FF);
  if (a)
    snprintf(w1, 32, "%s", a);
  if (b)
    snprintf(w2, 32, "%s", b);
}

void device_verify_words4(const uint8_t sha[32], char w1[32], char w2[32],
                          char w3[32], char w4[32]) {
  struct words *wordlist = NULL;
  char *outs[4] = {w1, w2, w3, w4};

  for (int i = 0; i < 4; i++)
    outs[i][0] = '\0';
  if (bip39_get_wordlist(NULL, &wordlist) != WALLY_OK || !wordlist)
    return;
  /* Two independent 24-bit slices (bytes 0-2 and 3-5), two 11-bit
   * words each: ~44 bits an attacker must match. */
  for (int i = 0; i < 2; i++) {
    const uint8_t *p = sha + 3 * i;
    uint32_t val = ((uint32_t)p[0] << 16) | ((uint32_t)p[1] << 8) | p[2];
    const char *a = bip39_get_word_by_index(wordlist, (val >> 11) & 0x7FF);
    const char *b = bip39_get_word_by_index(wordlist, val & 0x7FF);
    if (a)
      snprintf(outs[2 * i], 32, "%s", a);
    if (b)
      snprintf(outs[2 * i + 1], 32, "%s", b);
  }
}
