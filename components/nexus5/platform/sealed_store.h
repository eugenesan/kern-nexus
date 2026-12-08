/*
 * Sealed data store: kern persistent state (NVS + flash storage)
 * encrypted at rest under a key derived from the device PIN.
 *
 * Key derivation: Argon2d(PIN, per-install salt) combined with the
 * per-device secret (efuse_hmac.key, bootstrap plaintext) and the
 * boot-image identity (hash of the flashed partition kern booted
 * from).  Offline attack against an eMMC dump must brute-force the
 * PIN through Argon2d; actual wallet secrets stay on the SeedKeeper
 * card behind its own PIN (tier 0).
 *
 * When a sealed store exists, kern state dirs are redirected to
 * /run/kern/{nvs,flash} (volatile) at boot; the PIN entry unlocks
 * the bundle into place.  Without a sealed store everything behaves
 * exactly as before (plaintext /data/kern).
 */
#pragma once

#include <stddef.h>
#include <stdint.h>

/* Boot image identity sources. */
enum {
  KERN_IMG_SRC_BOOT = 0,
  KERN_IMG_SRC_RECOVERY = 1,
  KERN_IMG_SRC_TEMP = 2, /* fastboot-booted / unflashed image */
};

/* SHA256 identity of the running boot image (deterministic per
 * flashed image; temp-boot fallback is manifest+binary hash).
 * source_out may be NULL.  Returns 0 on success. */
int kern_image_identity(uint8_t out32[32], int *source_out);

/* Weak-hook getters used by kern's PIN/anti-phishing code. */
int kern_sealed_store_active(void);
int kern_sealed_salt32(uint8_t out32[32]);
int kern_sealed_split_pos(void);
int kern_sealed_image_identity32(uint8_t out32[32]);

/* PIN-gated unlock: derive + AES-256-GCM decrypt the bundle into the
 * /run state dirs and start the reseal thread.  Returns 0 on success,
 * 1 if the attempt budget is exhausted (store wiped via BCB and the
 * caller should treat the device as wiped), -1 on wrong PIN/error. */
int kern_sealed_unlock_pin(const char *pin, size_t pin_len);

/* Enroll: generate the per-install salt, seal the current plaintext
 * state dirs, secure-delete the plaintexts.  Returns 0 on success. */
int kern_sealed_enroll(const char *pin, size_t pin_len);

/* Dev recovery: PIN-unlock the bundle back into the plaintext /data
 * dirs and remove the sealed files.  Returns 0 on success. */
int kern_sealed_unenroll(const char *pin, size_t pin_len);

/* Change the sealed PIN in an unlocked session (previous PIN already
 * proven by the unlock): rotate the salt, re-derive under new_pin,
 * reseal the current /run state and swap the session key.  The
 * caller (kern pin_setup) must already have updated the in-bundle
 * verifier/split so the bundle sealed here is self-consistent.
 * Returns 0 on success, -1 if not unlocked or on error. */
int kern_sealed_change_pin(const char *new_pin, size_t pin_len,
                           int split_pos);

/* Reset without the PIN ("forgot PIN"): delete the sealed files and
 * abandon the session state; the next boot is plaintext mode with no
 * PIN configured.  Card-resident secrets are unaffected (they are
 * behind the card PIN, tier 0).  Returns 0 on success. */
int kern_sealed_reset(void);
