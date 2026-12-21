# Kern fork changes (`kern/` vs `odudex/master`)

Canonical inventory of this project's changes inside the pinned `kern/`
submodule.  `kern/master` is **18 flat topic commits directly on
`odudex/master` `97cd121`** (version 0.0.24, libwally 1.7.0; ~13k
insertions).  The shared/grouped topics were last rewritten 2026-12-21
(device verification + Analyze Device + uname, tests, simulator,
camera/scan/scanner, and the former `regroup residuals` commit spread
into the related topics).

Historical change summaries that previously lived in `status.md` /
`design.md` are consolidated here; other docs keep only the live design
rationale and current state.

## Build, vendoring and tests

| commit | change |
|---|---|
| `dd969ed` | Vendor `third_party/` submodules (LVGL 9.5 etc.), fork `sdkconfig`/deps so the ESP-IDF build is not required on Linux host. |
| `9875241` | Host-test outputs localized under the selected target's `artifacts/tests`; target roots canonicalized with `realpath -m`; `bip138` host tests build from a disposable copy (keeps the nested submodule pristine). |
| `dce7ae9` | Simulator fork platform stubs + host-test infra; uses in-tree LVGL only (no FetchContent/network); `sd_card_*` resolves `/spiffs/...` via `sim_flash_resolve_path()`; `app_video` scene-generation/is_sweeping/ae_locked stubs; entropy from `hw_random`/`hwrng` directly (urandom fallback host-only; dropped `urandom.seed` pool); warning-cleanup stub checks. |

## Seed entry UI (Electrum-style editor)

| commit | change |
|---|---|
| `64b18a0` | Electrum-style seed-entry keyboard foundation in shared `ui_keyboard`: row sizing, `lv_keyboard` polish, amber accent, glyph fonts. |
| `42caf67` | Editor final form: candidate strip, entered-words panel, display/selection modes, upstream two-column balanced grid, insert-on-second-tap, append-only across non-valid counts, “Press on words to edit” hint only in editable mode, delete-last clears first then removes slot; warning-cleanup bounded word shifts. |

## Crypto and signing

| commit | change |
|---|---|
| `15fe3a5` | PSA streaming SHA-256 via `crypto_utils`; unified sighash (tagged SHA-256) signing with `UNIFIED\|ALL` gate/label. 166 vectors (`tools/gen_unified_sighash_vectors.py`, `main/core/test/test_unified_sighash*.c`).  XBT uses BLAKE2b block/PoW with the same unified sighash. |

## NFC and SeedKeeper

| commit | change |
|---|---|
| `5238d38` | BCM2079x/NCI backend for Nexus 5: kernel driver is framed transport over `/dev/bcm2079x` only (`CONFIG_NFC` off); `nfc_nci.c` is the Nexus-specific NCI protocol layer. |
| `90f9d64` | SeedKeeper applet layer, NFC backends (BCM2079x + simulator PC/SC), card pages/menu wiring, standalone Identify, PIN-first single-presentation flows; bounded `kern_secret_strndup` scan.  Deliberate omissions: PN532 stub backend (fork-only NFC), home-menu SeedKeeper entry (superseded by the storage block). |
| `e3b7dcb` | Wipe Flash also erases NVS and reopens PIN/settings handles (fixed bare partition-wipe resurrection of the PIN verifier/settings). |
| `52e8030` | Volatile `/data` fallback warning (`/data/.kern-volatile`, once per boot) + Check Flash (static e2fsck) in Security. |
| `b63985c` | Device Settings & storage: post-load settings, Wipe Flash moved to Security, bare persist wipe, empty-flash browser fix. |

## Platform adaptation (fork block)

| commit | change |
|---|---|
| `1007cf5` | Hide SD-dependent and ESP-only menu entries, SPIFFS never formats on mount failure, large page titles; Load page rewritten to flash `storage_browser`; scan export made flash-aware. |

## Camera and QR scanning

| commit | change |
|---|---|
| `5536e70` | Y8 scanner/entropy pipeline and `video` format API; real gray frame dims and streaming after adopt; scanner refocus cadence/cooldowns, prompt + scene-change refocus, 1:1 native preview path; signed-PSBT and mnemonic Save-to-Flash export (including label editor); camera/scanner warning-cleanup hunks. |

## Device verification and Analyze Device

| commit | change |
|---|---|
| `c76fd8f` | Device verification foundation: rename/referral, layout polish, moved to About, orange styling; Analyze Device evolution (manifest rows dropped, boot reason from `/proc/cmdline`, pre-clear BCB snapshot + boot hint, logical recovery/boot rows labelled “not .img”, whole-device fingerprint domain `kern-device-fingerprint-v4`, stored state only, power-off fingerprint words, labelled `uname -a` output); menu bounds warning hunk. |

## Session, power, timers and navigation

| commit | change |
|---|---|
| `b279e80` | Session/screensaver: power-button toggle API, dismiss callback, dim/restore brightness, dev-expiry blanking, quiet teardown. |
| `9f9efd6` | Timers: `session_activity` port input; ranges screensaver Off/1–5 min, session Off/2–10 min; strict session > screensaver gap enforced in UI and by effective-timer clamp. |
| `e36a10b` | Nav reshuffle: gear = Device Settings on login and home; About is a login menu entry; Wallet Settings is a home menu entry; Analyze Device under About; version macro. |
| `647c59f` | PIN/power dialogs off-ESP: split PIN picker kept, eFuse/NVS dialogs skipped off-ESP, power-off dialog gains a Lock button (double-press power also locks), PIN-page About entry, label recolor. |

## Notes

- **TrustZone/QSEECOM** as a KEY5 analog remains parked in the outer
  repo (see `design.md` §10 / `hardware.md` §9); no kern change.
- To review the series: `git -C kern log --oneline odudex/master..master`
  and `git -C kern diff --stat odudex/master..master`.
