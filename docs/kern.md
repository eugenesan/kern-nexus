# Kern fork changes (`kern/` vs `odudex/master`)

Canonical inventory of this project's changes inside the pinned `kern/`
submodule.  `kern/master` is **28 flat topic commits directly on
`odudex/master` `f2028ee`** (120+ files, ~13k insertions).  Everything
below is rebased onto `f2028ee` (31 upstream commits incl. BIP 377/BIP
flow, regtest network, OV02C10/Guition BSP, BBQr/libwally/cUR/k_quirc
updates — summarized in `status.md` §8; the port CMake in the outer repo
had to add `bip377` sources + `CONFIG_KERN_BOARD_NAME="nexus5"`).

Historical change summaries that previously lived in `status.md` /
`design.md` are consolidated here; other docs keep only the live design
rationale and current state.

## Build, vendoring and tests

| commit | change |
|---|---|
| `6eab3e9` | Vendor `third_party/` submodules (LVGL 9.5 etc.), fork `sdkconfig`/deps so the ESP-IDF build is not required on Linux host. |
| `8441f79` | Simulator uses in-tree LVGL only — no FetchContent/network. |
| `f152787`, `320b9a0` | Host-test outputs localized under the selected target's `artifacts/tests`; target roots canonicalized with `realpath -m`. |
| `8e6149c` | `bip138` host tests build from a disposable copy (keeps the nested submodule pristine). |
| `9a7ec08` | Simulator stubs for `app_video_scene_generation/is_sweeping/ae_locked` (required by scanner refocus code). |

## Seed entry UI (Electrum-style editor)

| commit | change |
|---|---|
| `23c5254` | Electrum-style seed-entry keyboard foundation in shared `ui_keyboard`: row sizing, `lv_keyboard` polish, amber accent, glyph fonts. |
| `ea3a0bf` | Editor final form: candidate strip, entered-words panel, display/selection modes, upstream two-column balanced grid, insert-on-second-tap, append-only across non-valid counts, “Press on words to edit” hint only in editable mode, delete-last clears first then removes slot. |

## Crypto and signing

| commit | change |
|---|---|
| `b70405e` | PSA streaming SHA-256 via `crypto_utils`; unified sighash (tagged SHA-256) signing with `UNIFIED\|ALL` gate/label. 166 vectors (`tools/gen_unified_sighash_vectors.py`, `main/core/test/test_unified_sighash*.c`).  XBT uses BLAKE2b block/PoW with the same unified sighash. |

## NFC and SeedKeeper

| commit | change |
|---|---|
| `1503d6d` | BCM2079x/NCI backend for Nexus 5: kernel driver is framed transport over `/dev/bcm2079x` only (`CONFIG_NFC` off); `nfc_nci.c` is the Nexus-specific NCI protocol layer. |
| `65d5a14` | SeedKeeper applet layer, NFC backends (BCM2079x + simulator PC/SC), card pages/menu wiring, standalone Identify, PIN-first single-presentation flows.  Deliberate omissions: PN532 stub backend (fork-only NFC), home-menu SeedKeeper entry (superseded by the storage block). |
| `e1f081c` | Wipe Flash also erases NVS and reopens PIN/settings handles (fixed bare partition-wipe resurrection of the PIN verifier/settings). |
| `909cef5` | Volatile `/data` fallback warning (`/data/.kern-volatile`, once per boot) + Check Flash (static e2fsck) in Security. |
| `5b566e8` | Device Settings & storage: post-load settings, Wipe Flash moved to Security, bare persist wipe, empty-flash browser fix. |
| `ef77dba` | Save-to-Flash export for signed PSBTs. |

## Platform adaptation (fork block)

| commit | change |
|---|---|
| `dfcd7f9` | Hide SD-dependent and ESP-only menu entries, SPIFFS never formats on mount failure, large page titles; Load page rewritten to flash `storage_browser`; scan export made flash-aware. |
| `bf6ca9b` | Simulator fork platform stubs + host-test infra; entropy from `hw_random`/`hwrng` directly (urandom fallback host-only; dropped `urandom.seed` pool). |
| `ba75ba7` | Simulator `sd_card_*` resolves `/spiffs/...` via `sim_flash_resolve_path()` (fixed bare/simulator Load/Save-from-Flash). |
| `ae7178b` | Regroup residuals: warning-cleanup hunks + Save-to-Flash label editor. |

## Camera and QR scanning

| commit | change |
|---|---|
| `db8afa6` | Y8 scanner/entropy pipeline and `video` format API (960×1280 Y8 frames into kern). |
| `8c55049` | Scanner/capture: adopt real gray frame dims, keep streaming after dims adopt, drop kmsg diagnostics. |
| `5463c06` | Scanner refocus cadence/cooldowns, prompt + scene-change refocus, 1:1 native preview path; removed temporary decode-chain diagnostics. |

## Device verification and Analyze Device

| commit | change |
|---|---|
| `7d7f38e` | Device verification foundation: rename/referral, layout polish, moved to About, orange styling. |
| `2a3eb24` | Analyze Device evolution: manifest rows dropped (kept only briefly), boot reason from `/proc/cmdline`, pre-clear BCB snapshot + boot hint, logical recovery/boot rows labelled “not .img”, fingerprint words in the power-off dialog, whole-device fingerprint domain `kern-device-fingerprint-v4` (stored state only). |

## Session, power, timers and navigation

| commit | change |
|---|---|
| `a8d3cd8` | Session/screensaver: power-button toggle API, dismiss callback, dim/restore brightness, dev-expiry blanking, quiet teardown. |
| `15e841e` | Timers: `session_activity` port input; ranges screensaver Off/1–5 min, session Off/2–10 min; strict session > screensaver gap enforced in UI and by effective-timer clamp. |
| `ce5589b` | Nav reshuffle: gear = Device Settings on login and home; About is a login menu entry; Wallet Settings is a home menu entry; Analyze Device under About; version macro. |
| `e1b2255` | PIN/power dialogs off-ESP: split PIN picker kept, eFuse/NVS dialogs skipped off-ESP, power-off dialog gains a Lock button (double-press power also locks), PIN-page About entry, label recolor. |

## Notes

- **TrustZone/QSEECOM** as a KEY5 analog remains parked in the outer
  repo (see `design.md` §10 / `hardware.md` §9); no kern change.
- Upstream B12 cleanup already landed in these topics: editor font
  ladder/title step-down/amber accent, keyboard sizing, SD disablement,
  volatile helpers — see the individual commits above.
- To review the series: `git -C kern log --oneline odudex/master..master`
  and `git -C kern diff --stat odudex/master..master`.
