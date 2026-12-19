# kern-nexus: bootloader locking on the Nexus 5

**Date:** 2026-12-07

**Scope:** whether a locked hammerhead bootloader blocks fastboot, and a review of the plan to lock the bootloader with kern in both `boot` and `recovery`.

**Basis:**

- Qualcomm LK source, read through lk2nd's `app/aboot/aboot.c`;
- the project's string analysis of LG's closed HHZ20h bootloader;
- public reports from hammerhead owners.

Anything specific to LG's build is marked as inferred. None of it has been tested on a device.

---

## Part 1: does fastboot allow boot commands when locked?

No. Public reports show the opposite: a locked Nexus 5 refuses `fastboot boot`, `fastboot flash` and `fastboot erase`. The `fastboot boot` recovery steps in the earlier BCB write-up assume an unlocked device.

### Evidence

From hammerhead owners:

- **`fastboot boot` is refused.** The image uploads fine, but the boot step fails with `FAILED (remote: not supported in locked device)`.
- **Erasing is refused too.** `erasing 'cache'... FAILED (remote: not supported in locked device)`, and the same for userdata.
- **Flashing is refused.** Reflashing a Google factory image doesn't complete while the bootloader is locked.

### Correction to the project's research doc

`docs/research/hardening-kern-nexus5.md` §A2/§A3 infer that locking might change nothing on the host side, because Qualcomm's lock-refusal strings were missing from HHZ20h. LG evidently uses its own message, "not supported in locked device". Running `strings` on the HHZ20h `aboot` and searching for that text would confirm it in the binary.

### What this means for kern-nexus

1. **Locking does buy something.** On a locked device, an attacker at the USB port can't `fastboot boot` a RAM dumper or `fastboot flash` a backdoored recovery. That closes the fastboot RAM-dump route (audit finding 5) and the host-side flashing route.
2. **It isn't a boundary on its own.** There are three ways around it:
   - **Unlock from the menu:** that is still available, and the bootloader then requests a wipe. That only protects anything if kern's recovery actually wipes. Today the bare variant drops the request, so the attacker unlocks and keeps your data.
   - **Root on the device:** anything with root (the co-installed Android, TWRP, a planted `camd`) can flip byte `0x4010` in `misc` and unlock silently, without the wipe.
   - **The image still isn't checked:** a locked phone boots whatever is in `recovery`.
3. **Recovering a stuck device changes when locked.** The `fastboot boot` fixes aren't available. The only way out is `fastboot oem unlock`, which wipes if the recovery honours the request.

Locking makes sense only with three other changes:

- kern honours the BCB wipe;
- Android is removed or neutralised, so nothing on the phone can flip the flag;
- the TWRP root UI is gone.

Before relying on it, run the lock/unlock test on a spare device.

---

## Part 2: review of the plan to lock the bootloader

### The proposed plan

1. Implement secure wiping of the cache partition.
2. Respond to the `--wipe_data` request in the BCB by wiping the cache partition.
3. Flash the kern image to both `boot` and `recovery`.
4. Lock the bootloader.
5. If someone unlocks the bootloader, it starts recovery with the wipe request, and kern wipes the cache partition.

Goal: a safe-ish data store for the SeedKeeper pairing, an optional PIN, optional backups, a device key and a device ID. That would then allow a real PIN, anti-phishing words, a proper device ID and SeedKeeper pairing.

### Verdict

Locking is the right call, and flashing kern into both `boot` and `recovery` is the biggest gain: it removes the networked Android, which was the main thing able to tamper with the device. But step 5 has a hole. **The wipe after an unlock can be skipped**, so it can't be what keeps your data confidential.

### The hole in step 5

After `oem unlock` the bootloader writes the wipe request and reboots into recovery. It doesn't wipe anything itself, and it doesn't refuse to do anything else until the wipe has happened.

In Qualcomm LK, a held Vol-Down overrides the recovery restart reason. In `aboot_init()`, the key check sets `boot_into_fastboot`, and the later `RECOVERY_MODE` check only sets `boot_into_recovery` without clearing it, so fastboot wins. LG's build is closed, so treat this as likely, not proven.

The attack:

1. `fastboot oem unlock` and confirm on screen.
2. Hold Vol-Down during the reboot. The phone lands in fastboot, now unlocked, with the wipe still pending.
3. `fastboot boot dumper.img`. That image ignores the BCB and copies the cache partition. Kern never runs.

Two more routes skip the lock entirely:

- **Qualcomm EDL** (emergency download mode, reached via a test point or a `reboot edl`) reads and writes the raw eMMC.
- **Chip-off:** desoldering the eMMC does the same.

LG's download mode (Vol-Up with USB connected) is a third possible route. Whether it respects the lock on hammerhead is unverified.

**What follows from this:** the wipe and the lock are worth doing, but only as extra layers. What must protect the data is encryption, with a key that isn't on the phone.

### Revised plan

**1. Seal the store with a key held on the SeedKeeper card.** This is the piece that turns "safe-ish" into safe.

- Generate a random 32-byte storage key and keep it on the card as a secret, protected by the card PIN.
- Encrypt everything on `cache` with it (AES-GCM): the pairing record, settings, backups, device ID.
- The card's PIN retry counter then does the job the eFuse HMAC does on the ESP32: offline brute force is capped by the card's retry limit, not by your PBKDF2 settings.
- A raw dump of the phone (EDL, chip-off, dumper image) then yields only ciphertext.
- This needs card authentication first (audit finding 4). Otherwise a fake card simply receives the key when you store it.

**2. Wipe by destroying the key (crypto-erase), plus a best-effort physical wipe.**

- eMMC wear levelling means overwriting a file doesn't guarantee the old blocks are gone.
- Keep a small key-wrapping record on `cache`. Wiping that record makes the rest of the store unreadable, and it's quick and reliable.
- Then issue `BLKSECDISCARD`, falling back to `BLKDISCARD`, on the whole partition and reformat. Check whether hammerhead's eMMC and the 3.4 kernel actually support secure discard.

**3. Handle the BCB on every boot, in both images.**

- The bootloader's argument is `--wipe_data` (underscore). Also handle `--wipe_cache`.
- Process it before the Vol+ gate:
  - write the request back as `boot-recovery` so an interrupted wipe restarts;
  - wipe;
  - clear only the first 2048 bytes of `misc`;
  - restart.
- **Also check the lock flag yourself at every boot.** If the byte at `misc+0x4010` says unlocked, wipe the store and refuse to load secrets. This also catches a lost BCB request, a hard reset during the unlock reboot, and someone editing `misc` directly.

**4. Flash kern to `boot` and `recovery`, lock, then set up the device.**

- Locking itself probably queues a `--wipe_data` (Qualcomm LK does this). So set up pairing, PIN and device ID only after the lock.
- Updates then go: unlock (which wipes) → flash → relock → set up again. Alternatively, kern could install signed updates itself. That's more work, and it gives kern write access to its own partitions.

**5. Fix the audit items the lock relies on.** The lock byte is plain data in `misc`, so any code running as root can unlock without triggering a wipe.

- Stop loading or running anything from `/data` (`camd`, `cppmsg.bin`, `dev_no_sleep`).
- Remove TWRP from the release image.
- Never write past byte 2047 of `misc`.

**6. Consider removing LG's download mode.**

- Erasing the `laf` partition shuts one physical route.
- It also removes your main way to recover a bricked phone, so decide this deliberately after testing.

### PIN, anti-phishing words, device ID, pairing

**Pairing, device ID, PIN state and backups** are fine once they're sealed under the card key.

**Anti-phishing words** are harder:

- They have to appear before the PIN is entered. So they can't come from a secret the card only releases after the PIN.
- If they come from a secret stored on the phone, anyone who reads the eMMC can copy them into a fake firmware.

Options:

- **Accept the limit:** say the words protect against an attacker who swaps the firmware the normal way (unlock, which wipes the secret), but not against EDL or chip-off.
- **Lean on the card:** let the card do the authenticating, with its long-term key verified by the device and its own PIN counter, and treat the words as a convenience feature.

### Tests to run on a spare device first

1. **Does a held Vol-Down skip recovery after `oem unlock`?** This decides how much the wipe on unlock is worth.
2. **Does `oem lock` write `--wipe_data`?** Hexdump `misc` at `0x0` and `0x4000` after each step.
3. **Do `fastboot boot`, `flash` and `erase` fail while locked on your HHZ20h?** Public reports say they do.
4. **Does LG download mode work while locked, and can it read partitions?**
5. **Does `BLKSECDISCARD` work on the cache partition?**

If test 1 shows Vol-Down does skip recovery, the plan is still worth doing. Items 1 and 3 (the card key and the lock-flag check) then carry the confidentiality, and the wipe is extra cover.

---

## Sources

- Nexus 5 `fastboot boot` refused while locked: https://forums.androidcentral.com/threads/need-to-use-fastboot-boot-command-with-bootloader-locked.673269
- Nexus 5 `fastboot erase` refused while locked: https://forums.ubports.com/post/5233
- Nexus 5 factory flash blocked while locked: https://forums.ubports.com/post/30431?page=1
- Qualcomm LK key and restart-reason precedence (`aboot_init`): https://github.com/msm8916-mainline/lk2nd/blob/master/app/aboot/aboot.c
- Hammerhead lock/tamper flag offsets in `misc`: https://github.com/segv11/boot-unlocker/blob/master/app/src/main/java/net/segv11/bootunlocker/bootLoader_N5.java
- kern-nexus hardening research doc: https://github.com/eugenesan/kern-nexus/blob/main/docs/research/hardening-kern-nexus5.md
