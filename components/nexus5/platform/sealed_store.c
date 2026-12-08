/*
 * Sealed data store implementation.  See sealed_store.h.
 *
 * Layout under /data/kern/sealed/:
 *   store.hdr  128-byte plaintext header (salt + kdf params + image
 *              identity at seal time + attempt counter).  The attempts
 *              field is excluded from the GCM AAD so it can be
 *              incremented without the key.
 *   store.kdb  nonce(12) || ciphertext || tag(16); bundle format is
 *              entries of {u16 path_len, path, u32 data_len, data}
 *              terminated by path_len=0, paths "nvs/<file>" /
 *              "flash/<file>".
 *
 * Bootstrap plaintext (never sealed): efuse_hmac.key and
 * urandom.seed in the NVS dir -- they are derivation inputs / pool
 * seed and reveal nothing without the PIN.
 */
#ifdef KERN_BARE_INIT
#define _DEFAULT_SOURCE 1
#endif

#include "sealed_store.h"

#include <argon2d.h>
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <mbedtls/gcm.h>
#include <mbedtls/sha256.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <time.h>
#include <unistd.h>

#include "sim_flash.h"
#include "sim_nvs.h"

#define SEALED_DIR "/data/kern/sealed"
#define HDR_PATH SEALED_DIR "/store.hdr"
#define KDB_PATH SEALED_DIR "/store.kdb"
#define PLAIN_NVS "/data/kern/nvs"
#define PLAIN_FLASH "/data/kern/flash"
#define RUN_NVS "/run/kern/nvs"
#define RUN_FLASH "/run/kern/flash"
#define DEVSEC_PATH PLAIN_NVS "/efuse_hmac.key"
#define SEED_PATH PLAIN_NVS "/urandom.seed"
#define MANIFEST_PATH "/kern_manifest"

#define HDR_LEN 128
#define OFF_MAGIC 0
#define OFF_VERSION 8
#define OFF_MEM_KIB 12
#define OFF_PASSES 16
#define OFF_LANES 20
#define OFF_SALT 24
#define OFF_IMGID 56
#define OFF_ATTEMPTS 88
#define OFF_BUNDLE_LEN 92
#define OFF_SPLIT_POS 96 /* reserved byte: PIN split position */

#define SEALED_VERSION 1
#define SEALED_MAX_ATTEMPTS 10
#define ARGON_DEFAULT_MEM_KIB (512 * 1024) /* 512 MiB, tuned on device */
#define ARGON_DEFAULT_PASSES 3
#define ARGON_DEFAULT_LANES 4
#define BUNDLE_MAX (8 * 1024 * 1024)

static void scrub(void *p, size_t n) {
  volatile uint8_t *v = (volatile uint8_t *)p;
  while (n--)
    *v++ = 0;
}

static void put32(uint8_t *p, uint32_t w) {
  p[0] = (uint8_t)w;
  p[1] = (uint8_t)(w >> 8);
  p[2] = (uint8_t)(w >> 16);
  p[3] = (uint8_t)(w >> 24);
}

static uint32_t get32(const uint8_t *p) {
  return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) |
         ((uint32_t)p[3] << 24);
}

static int rand_bytes(uint8_t *buf, size_t len) {
  int fd = open("/dev/urandom", O_RDONLY | O_CLOEXEC);
  size_t got = 0;
  if (fd < 0)
    return -1;
  while (got < len) {
    ssize_t n = read(fd, buf + got, len - got);
    if (n <= 0) {
      close(fd);
      return -1;
    }
    got += (size_t)n;
  }
  close(fd);
  return 0;
}

static int read_file(const char *path, uint8_t *buf, size_t cap,
                     size_t *out_len) {
  int fd = open(path, O_RDONLY | O_CLOEXEC);
  size_t got = 0;
  if (fd < 0)
    return -1;
  while (got < cap) {
    ssize_t n = read(fd, buf + got, cap - got);
    if (n < 0) {
      close(fd);
      return -1;
    }
    if (n == 0)
      break;
    got += (size_t)n;
  }
  close(fd);
  *out_len = got;
  return 0;
}

static int write_file_atomic(const char *path, const uint8_t *data,
                             size_t len) {
  char tmp[160];
  int fd;
  snprintf(tmp, sizeof(tmp), "%s.tmp", path);
  fd = open(tmp, O_WRONLY | O_CREAT | O_TRUNC, 0600);
  if (fd < 0)
    return -1;
  if (write(fd, data, len) != (ssize_t)len || fsync(fd) != 0) {
    close(fd);
    unlink(tmp);
    return -1;
  }
  close(fd);
  if (rename(tmp, path) != 0) {
    unlink(tmp);
    return -1;
  }
  /* fsync the directory so the rename is durable */
  {
    char dir[160];
    const char *slash = strrchr(path, '/');
    int dfd;
    if (!slash)
      return 0;
    snprintf(dir, sizeof(dir), "%.*s", (int)(slash - path), path);
    dfd = open(dir, O_RDONLY | O_CLOEXEC);
    if (dfd >= 0) {
      fsync(dfd);
      close(dfd);
    }
  }
  return 0;
}

/* ------------------------------------------------------------------ */
/* Boot image identity.                                                */
/* ------------------------------------------------------------------ */

static uint8_t g_img_identity[32];
static int g_img_source = -1;
static int g_img_ready = 0;

static int hex_decode(const char *hex, size_t hex_len, uint8_t *out,
                      size_t out_len) {
  if (hex_len != out_len * 2)
    return -1;
  for (size_t i = 0; i < out_len; i++) {
    char c1 = hex[2 * i], c2 = hex[2 * i + 1];
    int v1 = (c1 >= '0' && c1 <= '9') ? c1 - '0' :
             (c1 >= 'a' && c1 <= 'f') ? c1 - 'a' + 10 :
             (c1 >= 'A' && c1 <= 'F') ? c1 - 'A' + 10 : -1;
    int v2 = (c2 >= '0' && c2 <= '9') ? c2 - '0' :
             (c2 >= 'a' && c2 <= 'f') ? c2 - 'a' + 10 :
             (c2 >= 'A' && c2 <= 'F') ? c2 - 'A' + 10 : -1;
    if (v1 < 0 || v2 < 0)
      return -1;
    out[i] = (uint8_t)((v1 << 4) | v2);
  }
  return 0;
}

/* SHA256 update over a region [off, off+len); len==0 means to EOF.
 * Updates ctx in place (caller finishes). */
static int hash_part(mbedtls_sha256_context *ctx, const char *dev,
                     uint64_t off, uint64_t len) {
  uint8_t buf[8192];
  int fd = open(dev, O_RDONLY | O_CLOEXEC);
  if (fd < 0)
    return -1;
  if (off && lseek(fd, (off_t)off, SEEK_SET) < 0) {
    close(fd);
    return -1;
  }
  for (;;) {
    size_t want = sizeof(buf);
    ssize_t n;
    if (len) {
      want = len > sizeof(buf) ? sizeof(buf) : (size_t)len;
      if (!want)
        break;
    }
    n = read(fd, buf, want);
    if (n < 0) {
      close(fd);
      return -1;
    }
    if (n == 0) {
      if (len)
        return -1; /* unexpected EOF inside partition region */
      break;
    }
    mbedtls_sha256_update(ctx, buf, (size_t)n);
    if (len)
      len -= (size_t)n;
  }
  close(fd);
  return 0;
}

static int hash_region(const char *dev, uint64_t off, uint64_t len,
                       uint8_t out32[32]) {
  mbedtls_sha256_context ctx;
  mbedtls_sha256_init(&ctx);
  if (hash_part(&ctx, dev, off, len) != 0)
    return -1;
  mbedtls_sha256_finish(&ctx, out32);
  return 0;
}

/* Try one boot-image partition: returns 1 if its kernel section
 * matches the manifest kernel hash. */
static int try_partition(const char *dev, const uint8_t manifest32[32],
                         uint8_t identity[32]) {
  uint8_t hdr[8192];
  uint8_t kcls[32];
  uint32_t ksize, rsize, psize;
  int fd = open(dev, O_RDONLY | O_CLOEXEC);
  if (fd < 0)
    return 0;
  if (read(fd, hdr, sizeof(hdr)) < 64 || memcmp(hdr, "ANDROID!", 8) != 0) {
    close(fd);
    return 0;
  }
  ksize = get32(hdr + 8);
  rsize = get32(hdr + 16);
  psize = get32(hdr + 36);
  close(fd);
  if (!psize || (psize & (psize - 1)) || psize > sizeof(hdr))
    return 0;
  if (hash_region(dev, psize, ksize, kcls) != 0)
    return 0;
  if (memcmp(kcls, manifest32, 32) != 0)
    return 0;
  /* Identity: SHA256(header page || kernel || ramdisk) as stored.
   * Android boot-image sections are page-aligned, so the ramdisk
   * starts at the next page boundary after the kernel, not at
   * psize+ksize.  (Stores enrolled under the old unaligned hash
   * migrate at unlock: derivation uses the header identity first,
   * then re-derives and reseals under the current one.) */
  {
    mbedtls_sha256_context ctx;
    uint32_t kpages = (ksize + psize - 1) / psize;
    struct {
      uint64_t off, len;
    } parts[3] = {{0, psize},
                  {psize, ksize},
                  {psize + (uint64_t)kpages * psize, rsize}};
    mbedtls_sha256_init(&ctx);
    for (int i = 0; i < 3; i++) {
      if (hash_part(&ctx, dev, parts[i].off, parts[i].len) != 0)
        return 0;
    }
    mbedtls_sha256_finish(&ctx, identity);
  }
  return 1;
}

extern int kern_bcb_was_recovery(void);

int kern_image_identity(uint8_t out32[32], int *source_out) {
  static const char *const cand_devs[] = {
      "/dev/mmcblk0p20", /* recovery (known) */
      "/dev/mmcblk0p18", /* boot (candidate) */
      "/dev/mmcblk0p19",
      "/dev/block/bootdevice/by-name/recovery",
      "/dev/block/bootdevice/by-name/boot",
      NULL};
  static const int cand_src[] = {KERN_IMG_SRC_RECOVERY, KERN_IMG_SRC_BOOT,
                                 KERN_IMG_SRC_BOOT, KERN_IMG_SRC_RECOVERY,
                                 KERN_IMG_SRC_BOOT};
  if (!g_img_ready) {
    /* Manifest v2: three hex lines — kernel, kern binary, firmware. */
    uint8_t m_kernel[32] = {0}, m_kernbin[32] = {0}, m_fw[32] = {0};
    int have_kernel = 0, have_kernbin = 0;
    FILE *mf = fopen(MANIFEST_PATH, "rb");
    if (mf) {
      char tok[256];
      size_t n = fread(tok, 1, sizeof(tok) - 1, mf);
      fclose(mf);
      tok[n] = '\0';
      char *save = NULL;
      char *t1 = strtok_r(tok, " \t\r\n", &save);
      char *t2 = t1 ? strtok_r(NULL, " \t\r\n", &save) : NULL;
      char *t3 = t2 ? strtok_r(NULL, " \t\r\n", &save) : NULL;
      if (t1 && hex_decode(t1, strlen(t1), m_kernel, 32) == 0)
        have_kernel = 1;
      if (t2 && hex_decode(t2, strlen(t2), m_kernbin, 32) == 0)
        have_kernbin = 1;
      if (t3)
        hex_decode(t3, strlen(t3), m_fw, 32);
    }
    /* Own executable hash (bare: /init; recovery: /opt/kern/kern-nexus). */
    uint8_t self_hash[32] = {0};
    {
      char exe[256];
      ssize_t el = readlink("/proc/self/exe", exe, sizeof(exe) - 1);
      if (el > 0) {
        exe[el] = '\0';
        if (hash_region(exe, 0, 0, self_hash) != 0)
          memset(self_hash, 0, sizeof(self_hash));
      }
    }
    int binary_ok = have_kernbin && memcmp(self_hash, m_kernbin, 32) == 0;
    g_img_source = KERN_IMG_SRC_TEMP;
    int matched = 0;
    if (have_kernel && binary_ok) {
      /* Kernel-only matching is not enough (same kernel, trojan
       * ramdisk): require the executing kern binary to match the
       * manifest too, then the identity covers the full partition
       * image (ramdisk included), so any ramdisk difference changes
       * the identity even when the kernel does not. */
      uint8_t identities[4][32];
      int sources[4];
      int nmatch = 0;
      for (int i = 0; cand_devs[i] && nmatch < 4; i++) {
        uint8_t identity[32];
        if (try_partition(cand_devs[i], m_kernel, identity)) {
          memcpy(identities[nmatch], identity, 32);
          sources[nmatch] = cand_src[i];
          nmatch++;
        }
      }
      if (nmatch) {
        int pick = 0;
        if (nmatch > 1 && kern_bcb_was_recovery()) {
          for (int i = 0; i < nmatch; i++)
            if (sources[i] == KERN_IMG_SRC_RECOVERY) {
              pick = i;
              break;
            }
        }
        memcpy(g_img_identity, identities[pick], 32);
        g_img_source = sources[pick];
        matched = 1;
      }
    }
    if (!matched) {
      /* Temp boot (fastboot) or recovery-variant ramdisk (no manifest):
       * identity from manifest material + own executable hash.  The
       * source stays TEMP; release builds refuse store unlock here. */
      mbedtls_sha256_context ctx;
      mbedtls_sha256_init(&ctx);
      mbedtls_sha256_update(&ctx, m_kernel, 32);
      mbedtls_sha256_update(&ctx, m_kernbin, 32);
      mbedtls_sha256_update(&ctx, m_fw, 32);
      mbedtls_sha256_update(&ctx, self_hash, 32);
      mbedtls_sha256_finish(&ctx, g_img_identity);
    }
    g_img_ready = 1;
  }
  if (out32)
    memcpy(out32, g_img_identity, 32);
  if (source_out)
    *source_out = g_img_source;
  return 0;
}

int kern_sealed_image_identity32(uint8_t out32[32]) {
  return kern_image_identity(out32, NULL);
}

/* ------------------------------------------------------------------ */
/* Header + key derivation.                                            */
/* ------------------------------------------------------------------ */

static int read_header(uint8_t hdr[HDR_LEN]) {
  size_t len = 0;
  if (read_file(HDR_PATH, hdr, HDR_LEN, &len) != 0 || len != HDR_LEN)
    return -1;
  return memcmp(hdr, "KSDB1", 5) == 0 ? 0 : -1;
}

static int write_header(const uint8_t hdr[HDR_LEN]) {
  mkdir("/data/kern", 0700);
  mkdir(SEALED_DIR, 0700);
  return write_file_atomic(HDR_PATH, hdr, HDR_LEN);
}

int kern_sealed_store_active(void) {
  uint8_t hdr[HDR_LEN];
  return read_header(hdr) == 0 ? 1 : 0;
}

int kern_sealed_salt32(uint8_t out32[32]) {
  uint8_t hdr[HDR_LEN];
  if (read_header(hdr) != 0)
    return -1;
  memcpy(out32, hdr + OFF_SALT, 32);
  return 0;
}

static int read_device_secret(uint8_t out32[32]) {
  size_t len = 0;
  mkdir("/data/kern/nvs", 0700);
  if (read_file(DEVSEC_PATH, out32, 32, &len) == 0 && len == 32)
    return 0;
  if (rand_bytes(out32, 32) != 0)
    return -1;
  return write_file_atomic(DEVSEC_PATH, out32, 32);
}

static int derive_key(const char *pin, size_t pin_len, const uint8_t *salt,
                      uint32_t mem_kib, uint32_t passes, uint32_t lanes,
                      const uint8_t img_identity[32], uint8_t key[32]) {
  uint8_t tmp[32];
  uint8_t devsec[32];
  struct timespec t0, t1;
  clock_gettime(CLOCK_MONOTONIC, &t0);
  if (argon2d_hash((const uint8_t *)pin, pin_len, salt, 32, mem_kib, passes,
                   lanes, tmp, 32) != 0)
    return -1;
  clock_gettime(CLOCK_MONOTONIC, &t1);
  fprintf(stderr,
          "kern: sealed derive mem=%uKiB passes=%u lanes=%u in %lld ms\n",
          mem_kib, passes, lanes,
          (long long)((t1.tv_sec - t0.tv_sec) * 1000 +
                      (t1.tv_nsec - t0.tv_nsec) / 1000000));
  if (read_device_secret(devsec) != 0) {
    scrub(tmp, sizeof(tmp));
    return -1;
  }
  {
    mbedtls_sha256_context ctx;
    mbedtls_sha256_init(&ctx);
    mbedtls_sha256_update(&ctx, tmp, 32);
    mbedtls_sha256_update(&ctx, devsec, 32);
    mbedtls_sha256_update(&ctx, img_identity, 32);
    mbedtls_sha256_finish(&ctx, key);
#ifdef KERN_DEV_FILES
    uint8_t devsec_hash[32];
    mbedtls_sha256(devsec, 32, devsec_hash, 0);
    fprintf(stderr, "kern: sealed derive argon=");
    for (int i = 0; i < 32; i++) fprintf(stderr, "%02x", tmp[i]);
    fprintf(stderr, " devsec_sha256=");
    for (int i = 0; i < 32; i++) fprintf(stderr, "%02x", devsec_hash[i]);
    fprintf(stderr, " identity=");
    for (int i = 0; i < 32; i++) fprintf(stderr, "%02x", img_identity[i]);
    fprintf(stderr, "\n");
    fprintf(stderr, "kern: sealed derive key=");
    for (int i = 0; i < 32; i++) fprintf(stderr, "%02x", key[i]);
    fprintf(stderr, "\n");
#endif
  }
  scrub(tmp, sizeof(tmp));
  scrub(devsec, sizeof(devsec));
  return 0;
}

/* ------------------------------------------------------------------ */
/* Bundle serialize/deserialize.                                       */
/* ------------------------------------------------------------------ */

struct bundle {
  uint8_t *data;
  size_t len;
  size_t cap;
};

static int bundle_add(struct bundle *b, const char *relpath,
                      const uint8_t *data, size_t len) {
  size_t plen = strlen(relpath);
  if (b->len + 2 + plen + 4 + len + 2 > b->cap)
    return -1;
  b->data[b->len++] = (uint8_t)(plen >> 8);
  b->data[b->len++] = (uint8_t)plen;
  memcpy(b->data + b->len, relpath, plen);
  b->len += plen;
  put32(b->data + b->len, (uint32_t)len);
  b->len += 4;
  memcpy(b->data + b->len, data, len);
  b->len += len;
  return 0;
}

static int bundle_from_dirs(const char *nvs_dir, const char *flash_dir,
                            struct bundle *out) {
  const struct {
    const char *dir;
    const char *prefix;
  } dirs[2] = {{nvs_dir, "nvs/"}, {flash_dir, "flash/"}};
  out->cap = BUNDLE_MAX + 4096;
  out->data = (uint8_t *)malloc(out->cap);
  out->len = 0;
  if (!out->data)
    return -1;
  for (int d = 0; d < 2; d++) {
    DIR *dir = opendir(dirs[d].dir);
    if (!dir)
      continue;
    struct dirent *de;
    while ((de = readdir(dir)) != NULL) {
      char path[512];
      char rel[576];
      struct stat st;
      if (de->d_name[0] == '.')
        continue;
      /* Bootstrap files are derivation inputs, never sealed. */
      if (strcmp(dirs[d].prefix, "nvs/") == 0 &&
          (strcmp(de->d_name, "efuse_hmac.key") == 0 ||
           strcmp(de->d_name, "urandom.seed") == 0))
        continue;
      snprintf(path, sizeof(path), "%s/%s", dirs[d].dir, de->d_name);
      if (stat(path, &st) != 0 || !S_ISREG(st.st_mode) || st.st_size < 0 ||
          st.st_size > (off_t)(1024 * 1024))
        continue;
      {
        uint8_t *buf = (uint8_t *)malloc((size_t)st.st_size ? (size_t)st.st_size : 1);
        size_t got = 0;
        if (!buf) {
          closedir(dir);
          return -1;
        }
        if (read_file(path, buf, (size_t)st.st_size, &got) != 0 ||
            got != (size_t)st.st_size) {
          free(buf);
          continue;
        }
        snprintf(rel, sizeof(rel), "%s%s", dirs[d].prefix, de->d_name);
        if (bundle_add(out, rel, buf, got) != 0) {
          free(buf);
          closedir(dir);
          return -1;
        }
        free(buf);
      }
    }
    closedir(dir);
  }
  if (out->len + 2 > out->cap)
    return -1;
  out->data[out->len++] = 0;
  out->data[out->len++] = 0;
  return 0;
}

static int bundle_to_dirs(const uint8_t *data, size_t len,
                          const char *nvs_dir, const char *flash_dir) {
  size_t off = 0;
  while (off + 2 <= len) {
    size_t plen = ((size_t)data[off] << 8) | data[off + 1];
    uint32_t dlen;
    char rel[600];
    char path[700];
    const char *base;
    if (plen == 0)
      return 0;
    if (off + 2 + plen + 4 > len)
      return -1;
    if (plen >= sizeof(rel))
      return -1;
    memcpy(rel, data + off + 2, plen);
    rel[plen] = '\0';
    dlen = get32(data + off + 2 + plen);
    if (off + 2 + plen + 4 + dlen > len)
      return -1;
    if (strncmp(rel, "nvs/", 4) == 0)
      base = nvs_dir;
    else if (strncmp(rel, "flash/", 6) == 0)
      base = flash_dir;
    else
      return -1;
    if (strstr(rel, "..") != NULL)
      return -1;
    snprintf(path, sizeof(path), "%s/%s", base, rel + (base == nvs_dir ? 4 : 6));
    if (write_file_atomic(path, data + off + 2 + plen + 4, dlen) != 0)
      return -1;
    off += 2 + plen + 4 + dlen;
  }
  return -1;
}

/* Secure-delete plaintext files of the plain dirs (bootstrap kept). */
static void wipe_plain_dirs(void) {
  const char *dirs[2] = {PLAIN_NVS, PLAIN_FLASH};
  for (int d = 0; d < 2; d++) {
    DIR *dir = opendir(dirs[d]);
    if (!dir)
      continue;
    struct dirent *de;
    while ((de = readdir(dir)) != NULL) {
      char path[512];
      struct stat st;
      int fd;
      if (de->d_name[0] == '.')
        continue;
      if (strcmp(de->d_name, "efuse_hmac.key") == 0 ||
          strcmp(de->d_name, "urandom.seed") == 0)
        continue;
      snprintf(path, sizeof(path), "%s/%s", dirs[d], de->d_name);
      if (stat(path, &st) != 0 || !S_ISREG(st.st_mode))
        continue;
      fd = open(path, O_RDWR | O_CLOEXEC);
      if (fd >= 0) {
        static const char zeros[8192] = {0};
        off_t left = st.st_size;
        while (left > 0) {
          size_t chunk = left > (off_t)sizeof(zeros) ? sizeof(zeros) : (size_t)left;
          if (write(fd, zeros, chunk) != (ssize_t)chunk)
            break;
          left -= chunk;
        }
        fsync(fd);
        close(fd);
      }
      unlink(path);
    }
    closedir(dir);
  }
}

/* ------------------------------------------------------------------ */
/* Seal / unseal / reseal.                                             */
/* ------------------------------------------------------------------ */

static uint8_t g_key[32];
static int g_unlocked = 0;
/* Serializes reseal_now (reseal thread) against change-pin/reset
 * (UI thread): bundle snapshot + seal + key swap must be atomic
 * w.r.t. each other so the on-disk bundle always matches g_key. */
static pthread_mutex_t g_seal_lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_t g_thread;
static int g_thread_started = 0;

static void aad_from_header(const uint8_t hdr[HDR_LEN], uint8_t aad[HDR_LEN]) {
  memcpy(aad, hdr, HDR_LEN);
  memset(aad + OFF_ATTEMPTS, 0, 4); /* attempts excluded from AAD */
}

static int seal_with_key(const uint8_t key[32], uint8_t hdr[HDR_LEN],
                         const uint8_t *bundle, size_t bundle_len) {
  uint8_t nonce[12];
  uint8_t aad[HDR_LEN];
  uint8_t *ct;
  uint8_t tag[16];
  mbedtls_gcm_context gcm;
  int rc;
  /* bundle_len is part of the AAD header: set it before tagging, not
   * after (unlock recomputes over the stored header and would fail
   * the tag check otherwise). */
  put32(hdr + OFF_BUNDLE_LEN, (uint32_t)bundle_len);
  aad_from_header(hdr, aad);
  if (rand_bytes(nonce, sizeof(nonce)) != 0)
    return -1;
  ct = (uint8_t *)malloc(bundle_len + sizeof(nonce) + sizeof(tag));
  if (!ct)
    return -1;
  mbedtls_gcm_init(&gcm);
  rc = mbedtls_gcm_setkey(&gcm, MBEDTLS_CIPHER_ID_AES, key, 256);
  if (rc == 0)
    rc = mbedtls_gcm_crypt_and_tag(&gcm, MBEDTLS_GCM_ENCRYPT, bundle_len,
                                   nonce, sizeof(nonce), aad, HDR_LEN,
                                   bundle, ct + sizeof(nonce), 16, tag);
  mbedtls_gcm_free(&gcm);
  if (rc != 0) {
    free(ct);
    return -1;
  }
  memcpy(ct, nonce, sizeof(nonce));
  memcpy(ct + sizeof(nonce) + bundle_len, tag, sizeof(tag));
  mkdir("/data/kern", 0700);
  mkdir(SEALED_DIR, 0700);
  rc = write_file_atomic(KDB_PATH, ct, sizeof(nonce) + bundle_len + sizeof(tag));
  free(ct);
  if (rc != 0)
    return -1;
  return write_header(hdr);
}

static int decrypt_bundle(const uint8_t key[32], const uint8_t hdr[HDR_LEN],
                          uint8_t **out, size_t *out_len) {
  uint8_t *blob;
  size_t blob_len = 0;
  uint8_t aad[HDR_LEN];
  mbedtls_gcm_context gcm;
  int rc;
  *out = NULL;
  {
    struct stat st;
    if (stat(KDB_PATH, &st) != 0)
      return -1;
    blob_len = (size_t)st.st_size;
  }
  if (blob_len < 12 + 16 || blob_len > BUNDLE_MAX + 4096)
    return -1;
  blob = (uint8_t *)malloc(blob_len);
  if (!blob)
    return -1;
  if (read_file(KDB_PATH, blob, blob_len, &blob_len) != 0) {
    free(blob);
    return -1;
  }
  aad_from_header(hdr, aad);
  *out = (uint8_t *)malloc(blob_len);
  if (!*out) {
    free(blob);
    return -1;
  }
  mbedtls_gcm_init(&gcm);
  rc = mbedtls_gcm_setkey(&gcm, MBEDTLS_CIPHER_ID_AES, key, 256);
  if (rc == 0)
    rc = mbedtls_gcm_auth_decrypt(&gcm, blob_len - 12 - 16, blob, 12, aad,
                                  HDR_LEN, blob + blob_len - 16, 16,
                                  blob + 12, *out);
  mbedtls_gcm_free(&gcm);
  free(blob);
  if (rc != 0) {
    free(*out);
    *out = NULL;
    return -1;
  }
  *out_len = get32(hdr + OFF_BUNDLE_LEN);
  return 0;
}

static int reseal_now(void) {
  struct bundle b;
  uint8_t hdr[HDR_LEN];
  int rc = -1;
  if (!g_unlocked)
    return -1;
  pthread_mutex_lock(&g_seal_lock);
  if (bundle_from_dirs(RUN_NVS, RUN_FLASH, &b) != 0) {
    pthread_mutex_unlock(&g_seal_lock);
    return -1;
  }
  if (read_header(hdr) != 0)
    goto done;
  rc = seal_with_key(g_key, hdr, b.data, b.len);
  if (rc == 0) {
    /* Persist bootstrap files refreshed in /run (pool seed, eFuse
     * flags, KEY4 material) back to the plaintext bootstrap dir so
     * the next boot's early init sees the same state. */
    static const char *const boot_names[] = {"urandom.seed", "efuse.sim",
                                             "efuse_hmac_key4.key"};
    for (size_t i = 0; i < sizeof(boot_names) / sizeof(boot_names[0]); i++) {
      char src[300], dst[300];
      uint8_t buf[8192];
      size_t got = 0;
      struct stat st;
      snprintf(src, sizeof(src), "%s/%s", RUN_NVS, boot_names[i]);
      snprintf(dst, sizeof(dst), "%s/%s", PLAIN_NVS, boot_names[i]);
      if (stat(src, &st) == 0 && st.st_size > 0 &&
          st.st_size <= (off_t)sizeof(buf) &&
          read_file(src, buf, sizeof(buf), &got) == 0 && got == (size_t)st.st_size)
        write_file_atomic(dst, buf, got);
    }
  }
done:
  scrub(b.data, b.len);
  free(b.data);
  pthread_mutex_unlock(&g_seal_lock);
  return rc;
}

struct snap_entry {
  char rel[600];
  time_t mtime;
  off_t size;
};
static struct snap_entry g_snap[256];
static size_t g_snap_count;

static void snapshot_take(struct snap_entry *snap, size_t *count) {
  const struct {
    const char *dir;
    const char *prefix;
  } dirs[2] = {{RUN_NVS, "nvs/"}, {RUN_FLASH, "flash/"}};
  *count = 0;
  for (int d = 0; d < 2; d++) {
    DIR *dir = opendir(dirs[d].dir);
    if (!dir)
      continue;
    struct dirent *de;
    while ((de = readdir(dir)) != NULL && *count < 256) {
      char path[700];
      struct stat st;
      if (de->d_name[0] == '.')
        continue;
      snprintf(path, sizeof(path), "%s/%s", dirs[d].dir, de->d_name);
      if (stat(path, &st) != 0)
        continue;
      snprintf(snap[*count].rel, sizeof(snap[*count].rel), "%s%s",
               dirs[d].prefix, de->d_name);
      snap[*count].mtime = st.st_mtime;
      snap[*count].size = st.st_size;
      (*count)++;
    }
    closedir(dir);
  }
}

static int snapshot_changed(void) {
  struct snap_entry now[256];
  size_t n = 0;
  snapshot_take(now, &n);
  if (n != g_snap_count)
    return 1;
  for (size_t i = 0; i < n; i++) {
    int found = 0;
    for (size_t j = 0; j < g_snap_count; j++) {
      if (strcmp(now[i].rel, g_snap[j].rel) == 0) {
        found = 1;
        if (now[i].mtime != g_snap[j].mtime || now[i].size != g_snap[j].size)
          return 1;
        break;
      }
    }
    if (!found)
      return 1;
  }
  return 0;
}

static void *reseal_thread(void *arg) {
  (void)arg;
  snapshot_take(g_snap, &g_snap_count);
  for (;;) {
    sleep(10);
    if (snapshot_changed()) {
      if (reseal_now() == 0)
        snapshot_take(g_snap, &g_snap_count);
    }
  }
  return NULL;
}

static void set_bcb_wipe(void) {
  int fd = open("/dev/mmcblk0p15", O_RDWR | O_CLOEXEC);
  char page[2048];
  if (fd < 0)
    return;
  memset(page, 0, sizeof(page));
  memcpy(page, "boot-recovery", 13);
  memcpy(page + 64, "--wipe_data", 11);
  if (pwrite(fd, page, sizeof(page), 0) == (ssize_t)sizeof(page))
    fsync(fd);
  close(fd);
}

int kern_sealed_unlock_pin(const char *pin, size_t pin_len) {
  uint8_t hdr[HDR_LEN];
  uint8_t key[32];
  uint8_t *bundle = NULL;
  size_t bundle_len = 0;
  uint32_t attempts;
  int rc = -1;

  if (read_header(hdr) != 0)
    return -1;
#ifndef KERN_DEV_FILES
  /* Release: refuse to unlock from a temp (fastboot-booted) image --
   * the running code is not the flashed image.  Dev builds
   * (KERN_DEV_FILES) keep the fastboot-boot workflow. */
  {
    int src = KERN_IMG_SRC_TEMP;
    kern_image_identity(NULL, &src);
    if (src == KERN_IMG_SRC_TEMP)
      return -1;
  }
#endif
  attempts = get32(hdr + OFF_ATTEMPTS);
  if (attempts >= SEALED_MAX_ATTEMPTS) {
    /* Crypto-erase by partition wipe on next boot (BCB), plus delete
     * the sealed files now. */
    unlink(KDB_PATH);
    unlink(HDR_PATH);
    set_bcb_wipe();
    sync();
    return 1;
  }
  if (derive_key(pin, pin_len, hdr + OFF_SALT, get32(hdr + OFF_MEM_KIB),
                 get32(hdr + OFF_PASSES), get32(hdr + OFF_LANES),
                 hdr + OFF_IMGID, key) != 0)
    return -1;
  if (decrypt_bundle(key, hdr, &bundle, &bundle_len) != 0) {
    put32(hdr + OFF_ATTEMPTS, attempts + 1);
    write_header(hdr);
    scrub(key, sizeof(key));
    return -1;
  }
  mkdir("/run", 0755);
  mkdir("/run/kern", 0700);
  mkdir(RUN_NVS, 0700);
  mkdir(RUN_FLASH, 0700);
  if (bundle_to_dirs(bundle, bundle_len, RUN_NVS, RUN_FLASH) != 0) {
    scrub(bundle, bundle_len);
    free(bundle);
    scrub(key, sizeof(key));
    return -1;
  }
  scrub(bundle, bundle_len);
  free(bundle);
  memcpy(g_key, key, 32);
  scrub(key, sizeof(key));
  g_unlocked = 1;
  put32(hdr + OFF_ATTEMPTS, 0);
  /* Split position persists from enroll/change-pin; do not recompute
   * it from the just-entered PIN length. */
  write_header(hdr);
  if (!g_thread_started) {
    if (pthread_create(&g_thread, NULL, reseal_thread, NULL) == 0)
      pthread_detach(g_thread);
    g_thread_started = 1;
  } else {
    snapshot_take(g_snap, &g_snap_count);
  }
  /* Migrate identity if firmware changed since sealing: the image
   * identity is an input to key derivation, so migration must
   * re-derive under the new identity and re-encrypt with the new
   * key (plain reseals keep the header identity untouched). */
  {
    uint8_t cur[32];
    kern_image_identity(cur, NULL);
    if (memcmp(cur, hdr + OFF_IMGID, 32) != 0) {
      uint8_t new_key[32];
      if (derive_key(pin, pin_len, hdr + OFF_SALT,
                     get32(hdr + OFF_MEM_KIB), get32(hdr + OFF_PASSES),
                     get32(hdr + OFF_LANES), cur, new_key) == 0) {
        memcpy(g_key, new_key, 32);
        memcpy(hdr + OFF_IMGID, cur, 32);
        write_header(hdr);
        reseal_now();
      }
      scrub(new_key, sizeof(new_key));
    }
  }
  return 0;
}

int kern_sealed_enroll(const char *pin, size_t pin_len) {
  uint8_t hdr[HDR_LEN];
  uint8_t key[32];
  struct bundle b;
  int rc = -1;

  if (kern_sealed_store_active())
    return -1;
  memset(hdr, 0, sizeof(hdr));
  memcpy(hdr, "KSDB1", 5);
  put32(hdr + OFF_VERSION, SEALED_VERSION);
  put32(hdr + OFF_MEM_KIB, ARGON_DEFAULT_MEM_KIB);
  put32(hdr + OFF_PASSES, ARGON_DEFAULT_PASSES);
  put32(hdr + OFF_LANES, ARGON_DEFAULT_LANES);
  if (rand_bytes(hdr + OFF_SALT, 32) != 0)
    return -1;
  kern_image_identity(hdr + OFF_IMGID, NULL);
  put32(hdr + OFF_ATTEMPTS, 0);
  hdr[OFF_SPLIT_POS] = pin_len >= 4 ? 3 : 1;
  if (derive_key(pin, pin_len, hdr + OFF_SALT, ARGON_DEFAULT_MEM_KIB,
                 ARGON_DEFAULT_PASSES, ARGON_DEFAULT_LANES, hdr + OFF_IMGID,
                 key) != 0)
    return -1;
  if (bundle_from_dirs(PLAIN_NVS, PLAIN_FLASH, &b) != 0) {
    fprintf(stderr, "kern: seal enroll bundle failed\n");
    scrub(key, sizeof(key));
    return -1;
  }
  fprintf(stderr, "kern: seal enroll bundle %zu bytes\n", b.len);
  rc = seal_with_key(key, hdr, b.data, b.len);
  fprintf(stderr, "kern: seal enroll seal rc=%d\n", rc);
  scrub(b.data, b.len);
  free(b.data);
  scrub(key, sizeof(key));
  if (rc != 0)
    return -1;
  wipe_plain_dirs();
  sync();
  return 0;
}

int kern_sealed_unenroll(const char *pin, size_t pin_len) {
  uint8_t hdr[HDR_LEN];
  uint8_t key[32];
  uint8_t *bundle = NULL;
  size_t bundle_len = 0;
  int rc = -1;

  if (read_header(hdr) != 0)
    return -1;
  if (derive_key(pin, pin_len, hdr + OFF_SALT, get32(hdr + OFF_MEM_KIB),
                 get32(hdr + OFF_PASSES), get32(hdr + OFF_LANES),
                 hdr + OFF_IMGID, key) != 0)
    return -1;
  if (decrypt_bundle(key, hdr, &bundle, &bundle_len) != 0) {
    scrub(key, sizeof(key));
    return -1;
  }
  scrub(key, sizeof(key));
  rc = bundle_to_dirs(bundle, bundle_len, PLAIN_NVS, PLAIN_FLASH);
  scrub(bundle, bundle_len);
  free(bundle);
  if (rc == 0) {
    unlink(KDB_PATH);
    unlink(HDR_PATH);
    sync();
  }
  return rc;
}

int kern_sealed_change_pin(const char *new_pin, size_t pin_len,
                           int split_pos) {
  uint8_t hdr[HDR_LEN];
  uint8_t new_key[32];
  struct bundle b;
  int rc = -1;

  if (!new_pin || pin_len == 0 || pin_len > 64 || split_pos < 1)
    return -1;
  pthread_mutex_lock(&g_seal_lock);
  if (!g_unlocked)
    goto done;
  if (read_header(hdr) != 0)
    goto done;
  if (rand_bytes(hdr + OFF_SALT, 32) != 0)
    goto done;
  /* ~seconds of Argon2d under the lock: the reseal thread waits. */
  if (derive_key(new_pin, pin_len, hdr + OFF_SALT, get32(hdr + OFF_MEM_KIB),
                 get32(hdr + OFF_PASSES), get32(hdr + OFF_LANES),
                 hdr + OFF_IMGID, new_key) != 0)
    goto done;
  if (bundle_from_dirs(RUN_NVS, RUN_FLASH, &b) != 0) {
    scrub(new_key, sizeof(new_key));
    goto done;
  }
  hdr[OFF_SPLIT_POS] = (uint8_t)split_pos;
  put32(hdr + OFF_ATTEMPTS, 0);
  rc = seal_with_key(new_key, hdr, b.data, b.len);
  scrub(b.data, b.len);
  free(b.data);
  if (rc == 0) {
    scrub(g_key, sizeof(g_key));
    memcpy(g_key, new_key, sizeof(g_key));
    snapshot_take(g_snap, &g_snap_count);
  }
  scrub(new_key, sizeof(new_key));
done:
  pthread_mutex_unlock(&g_seal_lock);
  return rc;
}

int kern_sealed_reset(void) {
  pthread_mutex_lock(&g_seal_lock);
  g_unlocked = 0;
  scrub(g_key, sizeof(g_key));
  unlink(KDB_PATH);
  unlink(HDR_PATH);
  sync();
  pthread_mutex_unlock(&g_seal_lock);
  return access(HDR_PATH, F_OK) != 0 ? 0 : -1;
}

int kern_sealed_split_pos(void) {
  uint8_t hdr[HDR_LEN];
  if (read_header(hdr) != 0)
    return 1;
  return hdr[OFF_SPLIT_POS] ? hdr[OFF_SPLIT_POS] : 1;
}
