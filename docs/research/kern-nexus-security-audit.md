# kern-nexus security audit

**Date:** 2026-12-07
**Scope:**

- `eugenesan/kern-nexus` at `184dfcd`
- the pinned kern fork `eugenesan/kern` at `da597fc`, diffed against upstream `1363dfe`
- the pinned libwally-core (`odudex/libwally-core` `9ef3f1b`)
- the reboot/wipe paths of the kernel fork (`eugenesan/android_kernel_lge_hammerhead`, branch `airgap-cam-wipe`, `4a34f4f`)

**Method:** source review only. Nothing was built or run.

## Summary

The Nexus 5 port drops protections the ESP32 hardware gave upstream kern (an eFuse-held secret, a trusted boot chain, isolated storage), and nothing replaces them. Several of the resulting risks aren't covered by the project's own docs or its 2026-12-06 review.

| # | Finding | Severity |
|---|---|---|
| 1 | The PIN and anti-phishing words use a hardcoded public HMAC key | High |
| 2 | The signer trusts Android's `/data`, including running `camd` from it as root | High |
| 3 | No chain of trust; plain boot gives TWRP root; Android can rewrite recovery | High |
| 4 | SeedKeeper cards are never authenticated; encryption can be downgraded; card-only seed generation | High |
| 5 | The RAM wipe runs only on POWER_OFF and is easy to sidestep | Medium |
| 6 | Seed randomness on Linux 3.4 hasn't been checked | Medium |
| 7 | Unified-sighash signing path: dropped taproot check, no chain separation | Low to Medium |
| 8 | Hygiene: memory scrubbing, NFC listen mode, log leakage, unpinned inputs | Low |

---

## 1. The PIN and anti-phishing words use a hardcoded public key (High)

**Where:**

- `components/nexus5/CMakeLists.txt:173` links `simulator/platform/esp_idf_stubs/efuse_hmac_sim.c` into the device binary.
- `efuse_hmac_sim.c:16`: `SIM_HMAC_KEY` is 32 bytes of `0x42`.
- `main/core/pin.c:41-60` (`compute_device_salt`) and `pin.c` `pin_compute_anti_phishing()`.

**Problem:**

- The PIN salt is `HMAC(0x42…, SHA256("C-Krux-PIN-salt-v1"))`, the same constant on every kern-nexus device.
- The PIN hash, `PBKDF2(PIN, salt, 100000)`, sits in plain files under `/data/kern/nvs`. It can be brute-forced offline, and one precomputed table works for every unit.
- The anti-phishing words come from the same public key. Anyone can compute them for any PIN prefix, so a malicious firmware shows exactly the expected words.
- The failure counter and the 10-attempt wipe live in a writable file. An attacker copies the data or resets the counter.
- `docs/bitcoin.md` §4 lists "replace the simulator's fixed HMAC key with a per-device random salt" as an invariant. It was never done.

**Fix:**

- Generate a per-device random secret on first boot.
- State clearly that without a hardware secret, the anti-phishing words give no protection against a swapped firmware. Consider hiding them on this platform.

## 2. The signer trusts Android's `/data`, including running code from it (High)

**Where:**

- `components/init-stub/init-stub.c:283-284`: `mount_data()` mounts `/dev/block/bootdevice/by-name/userdata` (Android's userdata) before branching to TWRP or kern. This happens in release images too, which contradicts the file's header comment.
- `components/nexus5/platform/app_video_camera.c:34,717`: `/data/kern/camd` is executed as root in preference to `/opt/kern/camd` whenever it exists. Nothing restricts this to dev builds.
- `components/camera/camd.c:1526`: `/data/kern/cppmsg.bin` is loaded as a raw camera-processor frame message and sent to the hardware.
- `main/core/settings.c:236` (kern fork): `/data/kern/dev_no_sleep` disables the screensaver and session timeout. There is no release-build check.
- Other files read from there: `app_frame_delay_ms`, `ae_warmup`, `ae_settle_ms`, `ispcfg`, `state/*`. In dev images, the kern binary itself (`/data/kern/kern-nexus`) and `state/autostart` are also read.

**Problem:** the phone dual-boots a networked Android from the `boot` partition, which shares that userdata partition. Root malware on the Android side (or anyone at the TWRP prompt) can:

- plant `/data/kern/camd`, which then runs as root next to the loaded seed the next time a camera page opens. It can read kern's memory and leave data for Android to collect later;
- disable auto-lock;
- copy the PIN hash and the KEF/BIP138-encrypted backups for offline attack (see finding 1).

**Fix:**

- In release builds, never execute or load configuration from `/data`.
- Give the signer its own partition, or put a MAC on its state with a device secret.
- Don't mount userdata at all on the TWRP path.

## 3. No chain of trust; plain boot gives root; Android can rewrite recovery (High)

The project's research (`docs/research/hardening-kern-nexus5.md`) correctly concludes that hammerhead's LK bootloader can't verify the recovery image. Two consequences are missing from the threat model:

- **Remote persistence:** root malware in the on-device Android can overwrite the recovery partition (`mmcblk0p20`) with a backdoored kern. No physical access is needed.
- **Plain boot gives root:** on the shipped "sealed" image, a plain power-on lands in TWRP, which offers a root terminal, file manager, `start-adb`, `start-serial` and ADB sideload. Hiding `adbd` doesn't change that.

Together with finding 1, a backdoored firmware can't be detected from the device itself.

**Fix:**

- Wipe or neutralize Android on signer devices (empty the `boot` partition, or at least never let it run).
- Remove the TWRP UI from release images.
- Use an external check of the image hash (for example, stored on the SeedKeeper card or compared by the operator).

## 4. SeedKeeper cards are never authenticated (High)

**Where:** `components/seedkeeper/seedkeeper.c`, and `main/pages/seedkeeper/seedkeeper_new_seed.c` in the kern fork.

**No card authentication:** `sk_recover_peer()` (line 171) recovers a public key from the card's signature over its own temporary key and checks that it matches that same key. This is self-referential. The card's long-term authentication key (the applet's second signature) is ignored, so any device can complete the "secure channel". It stops passive eavesdropping, not an active impostor or relay.

**Downgrade to plaintext:** `seedkeeper_card_status()` (line 727) takes `needs_secure_channel` from the card. A fake card reports 0 and then receives:

- the PIN in clear (`VERIFY_PIN`);
- backed-up secrets in clear (`IMPORT_SECRET`).

**Card-chosen seed:** "New mnemonic → From SeedKeeper" (`seedkeeper_new_seed.c:168`) uses the card's INS A0 randomness as the only source of entropy, with no device randomness mixed in. A fake or backdoored card, including an Android phone emulating the applet over NFC, can supply a seed the attacker already knows. INS A3 with external entropy exists in the library but isn't used.

**Unauthenticated replies:**

- `sk_sc_unwrap()` checks no MAC and no counter on card responses.
- `seedkeeper_export_secret()` explicitly doesn't verify the card's signature on exported secrets.

**Fix:**

- Pin or verify the card's authentication key (show its fingerprint at pairing, store it in device state).
- Refuse plaintext mode once a card has been paired.
- Always mix device entropy into card-generated seeds, for example `SHA256(card || device)`, or use A3 with external entropy and verify the proof.
- Verify the export signature.

## 5. The RAM wipe is easy to sidestep (Medium)

**Where:** `kernel/sys.c:492` (kernel fork) only intercepts `LINUX_REBOOT_CMD_POWER_OFF`. `simulator/platform/esp_idf_stubs/stubs.c:133` (non-bare `esp_restart`) calls `exit(0)`.

**Paths that skip the wipe:**

- **Reboot and too many wrong PINs:** in the TWRP variant, kern's Reboot and `pin_wipe_all()` call `esp_restart()`, which exits the process. TWRP's init restarts the `kern` service, the stub falls through to TWRP root, and the dead process's memory is never wiped.
- **Loadable modules:** `CONFIG_MODULES=y` (not stripped by the profiles) lets that root shell load a module that reads physical memory.
- **Other restarts:**
  - kernel panic (`CONFIG_PANIC_TIMEOUT=5`, panic restart patch);
  - watchdog reset;
  - 10-second power-button reset;
  - holding Vol-Down during the wipe's reboot-to-recovery. Because the bootloader is unlocked, any of these lets an attacker `fastboot boot` a RAM dumper before anything is wiped.
- **Bare variant:** a restart uses `LINUX_REBOOT_CMD_RESTART`, which also isn't wiped.
- **Already documented:** reserved carveouts (framebuffer, ION/camera) are never wiped.

**Fix:**

- Set the wipe marker on every restart path (RESTART and RESTART2 as well as POWER_OFF), and route `esp_restart()` through it.
- Disable `CONFIG_MODULES`.
- Make kern scrub its own memory before any exit.

## 6. Seed randomness hasn't been checked (Medium)

- On this port, `esp_fill_random()` reads `/dev/urandom`, which never blocks on Linux 3.4.
- There's no saved seed file across boots.
- `CONFIG_HW_RANDOM_MSM=y` exposes `/dev/hw_random`, but on 3.4 the hardware RNG doesn't feed the kernel pool unless a userspace daemon does it (qrngd/rngd), and none runs here.
- In the bare variant, kern is the first process, started seconds after the kernel.
- kern's `entropy_pool` stirs in camera frames, but its init sources (`esp_random`, cycle counter, timer) are weak stand-ins on Linux.

**Fix:**

- Measure `/proc/sys/kernel/random/entropy_avail` when a seed is generated.
- Read and mix in `/dev/hw_random`.
- Block seed generation until the pool is reasonably seeded, or require dice or camera entropy.

## 7. Unified-sighash signing path (Low to Medium)

**Where:** `main/core/psbt_sign.c` (kern fork), `unified_sign_input()` and `unified_sighash.c`.

- **Separate signing routine:** unified (0x21) inputs bypass `wally_psbt_sign_bip32()`.
- **Dropped taproot check:** the key-path branch (lines 389-403) decides "is internal key" from the PSBT's `TAP_INTERNAL_KEY` field. It tweaks with whatever `TAP_MERKLE_ROOT` the PSBT supplies, and drops libwally's check that `tweak(key, root)` equals the output key actually being spent. The worst outcome found is an invalid signature or a signature under an attacker-chosen tweaked key, not theft.
- **Unchecked scripts:** P2SH redeem scripts and P2WSH witness scripts used as the scriptCode aren't checked against the scriptPubKey's hash.
- **Fixed leaf version:** the tapleaf version is hardcoded to `0xC0`.
- **Design question, chain separation:** the unified digest commits to no chain or genesis identifier. If both Bitcoin (through Knots' opt-in) and XBT ever accept 0x21, a signature for one chain can be replayed on the other. Also, `psbt_sighash_is_supported()` accepts unified on every network.

## 8. Lower severity and hygiene

- **Secrets left in memory** (already a known release gate): `seedkeeper.c` doesn't scrub any of these:
  - decrypted replies (`plain[256]` in `seedkeeper_command`);
  - padded plaintext commands containing the PIN and secrets (`sk_sc_wrap`);
  - ECDH material on error paths;
  - the cached `sk->pin`;
  - export buffers.

  Where wiping does happen, `memset` is used on stack buffers, and the compiler can remove it.
- **NFC listen mode:** `DISCOVER_PARAMS` (`nfc_nci.c:150`) includes `0x80`, NFC-A passive *listen* (the phone can act as a card). `RF_INTF_ACTIVATED_NTF` is accepted without checking which RF mode was used. Remove listen mode.
- **Logs leak to Android:** kmsg log lines (SeedKeeper secret labels and ids, camera state) end up in `CONFIG_ANDROID_RAM_CONSOLE`. Android can read them as last_kmsg after any restart that skips the wipe. They also go out on the UART console.
- **Unpinned inputs:**
  - `artifacts/twrp-3.7.0_9-HH.R.17-MADV_WIPEONFORK.img`, which supplies the entire userspace except kern, is gitignored and not hash-pinned. Its provenance is undocumented.
  - `scripts/build-busybox.sh` downloads its tarball with `curl` and no checksum.
- **Torn camera frames:** `app_video_camera.c` validates the shared-memory header under the seqlock, then copies the frame without re-checking, so a frame can be torn.
- **Doc vs code:** `bare_init.c:935` says release kernels force `CONFIG_DEBUG_FS=n`, but no build script does this, and `docs/design.md` says it stays enabled.
- **Unblinded ECDH context:** `kern_ecdh_raw_x()` creates a secp256k1 context that is never randomized (no side-channel blinding) and isn't thread-safe.

## Not reviewed

- `components/camera/camd.c` line by line (about 4,500 lines)
- upstream kern's core (PSBT parsing, descriptors, KEF)
- the full kernel patch set
- the TWRP binary
- runtime behaviour on hardware

## Highest-value fixes

1. Stop executing or loading anything from `/data` in release builds, and stop mounting Android userdata.
2. Mix device randomness into card-generated seeds. Pin the card's authentication key and refuse plaintext mode.
3. Wipe RAM on every restart path. Disable kernel modules.
4. Replace the fixed HMAC key with a per-device secret, and be explicit that anti-phishing gives no protection without secure hardware.
5. Neutralize the on-device Android, and remove the TWRP UI from release images.

## Source references

- https://github.com/eugenesan/kern-nexus/blob/184dfcd/components/init-stub/init-stub.c
- https://github.com/eugenesan/kern-nexus/blob/184dfcd/components/nexus5/platform/app_video_camera.c
- https://github.com/eugenesan/kern-nexus/blob/184dfcd/components/nexus5/CMakeLists.txt
- https://github.com/eugenesan/kern-nexus/blob/184dfcd/components/seedkeeper/seedkeeper.c
- https://github.com/eugenesan/kern-nexus/blob/184dfcd/components/nfc/nfc_nci.c
- https://github.com/eugenesan/kern-nexus/blob/184dfcd/components/camera/camd.c
- https://github.com/eugenesan/kern/blob/da597fc/simulator/platform/esp_idf_stubs/efuse_hmac_sim.c
- https://github.com/eugenesan/kern/blob/da597fc/simulator/platform/esp_idf_stubs/stubs.c
- https://github.com/eugenesan/kern/blob/da597fc/main/core/pin.c
- https://github.com/eugenesan/kern/blob/da597fc/main/core/psbt_sign.c
- https://github.com/eugenesan/kern/blob/da597fc/main/core/settings.c
- https://github.com/eugenesan/kern/blob/da597fc/main/pages/seedkeeper/seedkeeper_new_seed.c
- https://github.com/eugenesan/android_kernel_lge_hammerhead/blob/4a34f4f/kernel/sys.c
