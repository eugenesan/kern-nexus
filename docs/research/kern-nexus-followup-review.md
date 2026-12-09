# kern-nexus: follow-up security review

**Date:** 2026-12-08

**Disposition (2026-12-08):** 2.1, 2.2, 2.3, 4.x and 1c fixed as
recommended; 1a/1d addressed by the RAM-booted "Analyze" procedure
and stored-state-only fingerprint (v2); 1b mitigated to 4 words
(~44 bits) in the dialog with the full hash on the Analyze page;
1e chain/GPT coverage added; 3.1 comment corrected (trusted-card
policy); 3.2 documented as accepted residual in design §11.

**Scope:** the changes made after the 2026-12-07 audit, in three repositories:

- `eugenesan/kern-nexus` at `feace86` (commits `96deb00`, `1f355ff`, `9e716d6`, `035287e`, `feace86`);
- `eugenesan/kern` at `d12c2bc` (commits `a2dafda`, `69e34ec`, `1e1d8a4`, `d12c2bc`);
- `eugenesan/android_kernel_lge_hammerhead` at `591ebb89`.

**Method:** source review only. Nothing was built or run on a device.

## Summary

Most of the audit fixes are done correctly. Four problems remain:

- the device check doesn't yet do what it is meant to;
- three new bugs were introduced;
- two fixes don't fully deliver what their comments claim;
- a handful of minor issues.

| # | Item | Severity |
|---|---|---|
| 1a | The runtime check is still presented as verification | High |
| 1b | Fingerprint and card words are too short to compare by eye (22 to 32 bits) | High |
| 1c | The fingerprint very likely changes every boot (`urandom.seed` in `nvs/`) | High (needs confirming on device) |
| 1d | The fingerprint depends on which image is doing the measuring | Medium |
| 1e | Bootloader-chain partitions, `laf` and the partition table aren't covered | Low to Medium |
| 2.1 | NFC discovery parameters garbled | Medium (functional) |
| 2.2 | Unified tapscript signing broken by the leaf-version strip | Medium (functional, fails safe) |
| 2.3 | The HMAC key file can silently regenerate, which locks out the PIN | Medium |
| 3.1 | Entropy "mixed on-card" doesn't stop a malicious card | Medium |
| 3.2 | RAM wipe can't cover a `fastboot boot` dumper on an unlocked bootloader | Accepted limit, needs documenting |
| 4.x | BCB, partition-number and build edge cases | Low |

---

## Fixed correctly

**SeedKeeper card authentication (audit finding 4):**

- The card's long-term key ("authentikey") is recovered from the second signature in the handshake reply (INS 0x81).
- That signature covers the card's temporary key, so an impostor can't complete the secure channel.
- Cards without a secure channel are refused unconditionally, and so are cards that can't prove their identity key.
- Exports are signature-checked, and the export loop can't end without a signature.
- The identified card is pinned for the PIN step.
- Secret buffers are scrubbed with a scrub the compiler can't optimise away.

**`/data` lockdown:**

- camd only ever runs from the ramdisk, and its sockets moved to `/tmp`.
- `dev_no_sleep`, `cppmsg.bin`, `ispcfg` and the camera tunables are dev-only (`KERN_DEV_FILES`).

**Kernel:**

- `CONFIG_MODULES` and `CONFIG_ANDROID_RAM_CONSOLE` are off.
- The wipe marker is armed at every boot, so panics, watchdog resets and restarts wipe RAM on the next kern boot.

**Signing and crypto:**

- P2SH and P2WSH script hashes are checked, including nested P2SH-P2WSH.
- The taproot output key is compared before key-path signing.
- The ECDH context is randomized per call.

**BCB wipe:**

- Handled before the Vol+ gate and before `/data` is mounted.
- The request is written back before wiping, so an interrupted wipe restarts.
- Secure discard is used, with a zero-fill fallback.
- The device fails closed and powers off on error, and the BCB is cleared only after success.

**Smaller items:**

- The fixed `0x42` HMAC key is replaced with a per-device random one.
- The hardware RNG is mixed into `/dev/urandom`.
- The NFC listen mode is removed (but see 2.1).
- The camera frame copy is re-checked against the seqlock.
- The TWRP variant is dev-only.
- The busybox and TWRP template inputs are SHA-256 pinned.

---

## 1. The device check: what it can and can't do

The RAM-boot check is a sound idea:

- `fastboot boot` runs an image from your own computer.
- The chain up to `aboot` is LG-signed, so a swapped `recovery` can't interfere.
- The trusted image then measures the device's flash.

The items below undermine it.

### 1a. The runtime check is still presented as verification (High)

**Where:**

- `docs/design.md` says to note the words at power-off and compare them "on the next boot (full Verify Device State run) before entering a PIN".
- The page itself says "Mismatch: do not enter a PIN".

**Problem:** a swapped firmware simply shows the words you noted, so a match at runtime proves nothing. Only a measurement made by a trusted image booted from your computer counts.

**Recommendation:**

- Make the RAM-boot run the documented procedure.
- Relabel the runtime page and the power-off words as a diagnostic ("a match here proves nothing").

### 1b. The words are too short to compare by eye (High)

**Device fingerprint** (`device_verify.c:619`, `device_verify_words()`):

- Both words and the short id come from the *same* first 4 bytes of the hash, so there are 32 bits in total.
- The power-off dialog shows only the two words (22 bits).
- An attacker who has the phone can compute your current fingerprint, since everything it covers is readable.
- They can then search for a modified `recovery` image (varying filler bytes at the end of the ramdisk) whose fingerprint matches yours. That takes about 4 million hash attempts for 22 bits, about 4 billion for 32 bits: seconds to minutes on a GPU.

**Card identification** (`seedkeeper_page.c`, `card_words()`):

- The two words carry 22 bits of the card's identity-key hash, so a fake card can match them by generating about 4 million keys.
- The 16-hex id shown beside them (64 bits) is adequate, but only if the user actually compares it.

**Recommendation:**

- Compare at least 80 bits (for example 8 words, taken from separate parts of the hash), or the full hash.
- Better: have the RAM-booted verifier compare automatically against an expected value supplied from the host.
- For cards, show more words or require the hex comparison.

### 1c. The fingerprint very likely changes every boot (High, confirm on device)

**Where:**

- `urandom.seed` lives in `/data/kern/nvs` (`stubs.c:82`).
- `entropy_pool_init()` runs at every startup, and it rewrites that file.
- `hash_kern_files()` includes everything in `nvs/`.

**Problem:** the value shown at power-off won't match the next boot, whether RAM-booted or not, and users will learn to ignore mismatches.

**Recommendation:**

- Move the seed file out of `nvs/`, or exclude it from the manifest.
- Confirm that two consecutive boots give the same fingerprint.

### 1d. The fingerprint depends on which image is measuring (Medium)

**Where:** `compute_global()` (`device_verify.c:482-497`) mixes in the running image's manifest and the running-source byte.

**Problem:**

- A dev image RAM-booted to check a release install always reports a mismatch.
- A same-build image booted from RAM reports "from the recovery partition", contradicting the header comment that a temporary boot shows "neither".

**Recommendation:** fingerprint only the device's stored state, and show the running image separately.

### 1e. Coverage gaps (Low to Medium)

**Problem:**

- The other bootloader-chain partitions (`sbl1`, `tz`, `rpm`, `sdi`), their backups, `laf`, and the partition table itself (primary and backup) aren't covered.
- An older, vulnerable LG-signed `sbl1` flashed onto an unlocked device would otherwise go unnoticed.
- If the partition-table lookup fails, the boot fallback probes `mmcblk0p18` first. The code's own comment identifies that partition as `laf`.

**Recommendation:**

- Add these partitions (all small) to the measurement.
- Drop `p18` from the fallback.

---

## 2. New bugs

### 2.1 NFC discovery parameters garbled (`nfc_nci.c:154`)

The parameters are (mode, frequency) pairs, but the edit removed `0x01, 0x80` instead of `0x80, 0x01`.

- **Result:** NFC-A, then five NFC-B entries with frequencies 2, 6, 0x74 and 0x77. NFC-F, ISO 15693 and the proprietary poll entries are lost.
- **Impact:** some controllers will reject this outright.

The correct array is:

```c
static const uint8_t DISCOVER_PARAMS[] = {
    0x06, 0x00, 0x01, 0x01, 0x01, 0x02, 0x01,
    0x06, 0x01, 0x74, 0x01, 0x77, 0x01,
};
```

### 2.2 Unified tapscript signing broken (`psbt_sign.c:383`)

- The pinned libwally (`9ef3f1b`, `pull_taproot_leaf_script`) already strips the leaf version byte, which BIP371 puts at the *end* of the value. The stored value is the bare script.
- The new code treats the *first* byte as a version.
- Any script starting with an even byte from `0x02` to `0x7E` is skipped. That includes the standard `0x20 <key> OP_CHECKSIG` leaf.
- It fails safe (no signature is produced), but the feature no longer works.

**Fix:** remove the strip and the skip. Take the leaf version from the control block (`item->key[0] & 0xFE`) and require `0xC0`.

### 2.3 HMAC key file can silently regenerate (`efuse_hmac_sim.c:44,68`)

**Problem:**

- Any read failure or short read in `hmac_key()` generates a new random key and overwrites the file.
- The write isn't synced to disk, so a power cut can leave an empty file.
- The PIN then never verifies, and the device wipes after 10 attempts.

**Fix:**

- Generate a key only when the file doesn't exist (`ENOENT`).
- Write it to a temporary file, sync, then rename.
- Fail closed on any other error.

---

## 3. Fixes that don't fully deliver

### 3.1 "Device entropy mixed on-card" (`seedkeeper_new_seed.c:178`)

**Problem:**

- The card does the mixing, so a backdoored card can ignore the device entropy and return a seed the attacker knows.
- `save_entropy=1` is passed, but the saved entropy is never checked.
- The comment claims protection the code doesn't enforce.

**Recommendation (either one):**

- export the saved entropy and recompute the result on the device, refusing on mismatch; or
- mix on the device.

Otherwise correct the comment.

### 3.2 RAM wipe on an unlocked bootloader

The boot-time marker doesn't help against holding Vol-Down and `fastboot boot`-ing a RAM dumper. The dumper never runs the wipe. This is an inherent limit of keeping the bootloader unlocked, so document it as an accepted residual risk.

---

## 4. Minor

All in `components/nexus5/platform/bare_init.c` unless noted.

- **Read past the buffer:** the BCB scan reads one byte past `buf` (line 139). The 12-byte `--wipe_cache` compare runs under an 11-byte bound.
- **Non-standard BCB request:** the re-asserted request is written without the `recovery\n` prefix (line 234). TWRP and stock recovery won't parse it. Use `recovery\n--wipe_data\n`.
- **Wipe skipped silently:** if `misc` can't be opened, the wipe is skipped without a log line. Log it at minimum, or treat it as an error.
- **Hardcoded partition numbers:** destructive writes use fixed numbers (`p15`, `p27`, `p28`). A partition-table lookup already exists in `device_verify.c`, so use it for the BCB and wipe paths.
- **Formatting is optional:** a release built with `--no-busybox` has no `mkfs`. The wipe then reports success, and `/data` quietly becomes temporary from then on. Fail the build, or treat a format failure as a wipe failure.
- **Dev ACM console:** reading the non-blocking ACM port treats "no data yet" (`EAGAIN`) as a disconnect and reopens in a loop. Harmless; dev only.

---

## Suggested order

1. **1c:** confirm and fix the per-boot fingerprint drift.
2. **1a and 1b:** make the RAM-boot procedure the documented one, and lengthen the comparison codes.
3. **2.1 and 2.2:** fix the NFC array and the leaf-version handling.
4. **2.3 and 3.1:** make the HMAC key file robust, and either verify the on-card entropy mixing or fix its comment.
5. **1d, 1e and section 4.**

## Sources

- kern-nexus `feace86`: https://github.com/eugenesan/kern-nexus/tree/feace86dc20ebeb2cf96fb92fb1067471ffb3584
- kern `d12c2bc`: https://github.com/eugenesan/kern/tree/d12c2bc12586b50be9dcfe054ac2d59e2c4e5e46
- kernel `591ebb89`: https://github.com/eugenesan/android_kernel_lge_hammerhead/commit/591ebb89e07caca2744fa68c909c0b3066b158a5
- libwally `9ef3f1b` `psbt.c`: https://github.com/odudex/libwally-core/blob/9ef3f1b82b6514cd31f111c344091541efc843fe/src/psbt.c
