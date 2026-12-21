/*
 * Device-state measurement for the "Verify Device State" page.
 *
 * Hashes the flashed partitions that carry the boot chain and kern
 * state, so the user can compare the result against expected values
 * (published release hashes, or the words shown before entering a
 * PIN).  This is tamper-evidence, not verification: on an unlocked
 * bootloader nothing on the device can prove the measurement code
 * itself is the code the user thinks it is.  The value is that a
 * swapped firmware must still produce the expected hashes to pass.
 *
 * All functions are blocking and read-only; call them on a worker
 * task.  Weak symbols: targets without this platform component
 * (host simulator) report "unavailable".
 */
#pragma once

#include <stddef.h>
#include <stdint.h>

typedef struct {
  /* SHA-256 over the whole partition (raw bytes, partition size). */
  uint8_t aboot_sha[32]; /* aboot (LK) partition, located via GPT by
                            name (raw segment image on-device) */
  uint8_t gpt_sha[32];   /* primary GPT header + entries */

  /* Logical Android boot-image hashes for boot and recovery:
   * SHA256(header page || kernel || ramdisk), page-aligned sections.
   * Zero when the partition does not hold an ANDROID! image. */
  uint8_t boot_logical_sha[32];
  uint8_t recovery_logical_sha[32];

  /* Kern-file state hash: number of regular files under /data/kern/nvs
   * and /data/kern/flash, and SHA256 over their sorted
   * "path size sha256\n" lines.  Stable across journal noise,
   * unlike the raw cache hash. */
  uint8_t kern_files_sha[32];
  int kern_file_count;

  /* Whole-device fingerprint over the stored state only:
   * SHA256(domain || aboot || boot || recovery || kern-files ||
   * unlocked).  Domain v4. */
  uint8_t global_sha[32];

  /* Lock flag from the devinfo partition (plain eMMC on
   * hammerhead): 1 unlocked, 0 locked, -1 unknown.  Reported for
   * information only; the byte is writable by root code. */
  int unlocked;

  char boot_reason[64]; /* bootreason= / androidboot.bootreason= from /proc/cmdline */
  char bcb_request[96]; /* BCB command/wipe token snapshotted before clear */
  char boot_hint[24];   /* heuristic: recovery / fastboot / boot / unknown */
  char uname_a[384];    /* "uname -a" line (Linux sysname/nodename/release/version/machine) */

  int ok; /* 1 when every read succeeded */
} device_verify_result_t;

/* Measure everything.  Returns 0 on success (result->ok set),
 * -1 on hard failure. */
int device_verify_measure(device_verify_result_t *out);

/* Light fingerprint for the power-off confirmation dialog: all
 * stable inputs (aboot/boot/recovery logical, kern files, lock).
 * The global fingerprint computed here is identical to the full
 * measure's global_sha.  Blocking; call on a worker.
 * Returns 0 on success. */
int device_verify_light_fingerprint(uint8_t global_sha[32],
                                    uint8_t recovery_sha[32],
                                    uint8_t kern_files_sha[32],
                                    int *kern_file_count);

/* Four BIP39 words from independent 11-bit slices of the hash
 * (~44 bits) for the power-off dialog, where only words fit.
 * Word buffers must hold 32 bytes each. */
void device_verify_words4(const uint8_t sha[32], char w1[32], char w2[32],
                          char w3[32], char w4[32]);
