# Proposed upstream PR: SeedKeeper smartcard support

> Drafted 2026-12-09. Branch `master-upstream-sk` in the kern fork, based
> on `odudex/master` (`79dd95f`). Six commits; the simulator commit is
> last and independently droppable.

## Commits

| commit | subject |
|---|---|
| `ddeac14` | components: SeedKeeper applet layer |
| `69a02d0` | components: NFC reader dispatcher and backend API |
| `a359c33` | libwally: kern_ecdh_raw_x helper |
| `dfb8c42` | pages: SeedKeeper card pages |
| `3249fc1` | pages: wire SeedKeeper into menus |
| `16b28c0` | simulator: SeedKeeper stack + PC/SC host backend |

## What and why

**Applet layer (`ddeac14`).** APDU protocol for the Satochip SeedKeeper
JavaCard applet (`components/seedkeeper/`): select, status, VERIFY_PIN,
secret list/import/export/generate/delete, BIP39 masterseed packing, and
the v0.1 secure channel (INS 0x81/0x82) with authentikey
recover-and-pin (TOFU enrollment, enforced thereafter; export signatures
verified). Transport-neutral behind `seedkeeper_transport.h`.
Plaintext mode is refused for PIN/secret operations at two layers:
`SEEDKEEPER_SECURE_CHANNEL` defaults on, the component latches
secure-channel-required (never falls back once a secure card is seen,
sensitive commands refuse plaintext), and the pages refuse plaintext
cards before any PIN is sent (see the component README). Host
mock-transport and applet-emulator flow tests included.

**NFC dispatcher (`69a02d0`).** `kern_nfc_*` dispatch over a build-time
backend vtable (`prepare`/`wait_card` split for the tap prompt,
optional `reactivate` for handshake retries, sticky `cancel`). The
PN532 backend is a documented reference stub (the exact I2C command
layer is listed in its header); `KERN_NFC_BACKEND_NONE` fails cleanly.
ESP-IDF wiring via Kconfig/CMakeLists as in-tree.

**ECDH helper (`a359c33`).** `kern_ecdh_raw_x()` in kern_wally — raw
ECDH x-coordinate for the secure-channel handshake.

**Pages (`dfb8c42`, `3249fc1`).** Hub (identify card — standalone, shows
fingerprint words; list/delete; card info; free space; backup), the
shared PIN-first single-presentation card page (PIN typed first, then
one card presentation; identification on request only), backup-to-card,
new-seed-from-card, and Load-from-SeedKeeper, wired into Home,
login-settings, Backup, Load and New-Mnemonic menus. Includes the
shared prerequisites the pages need: passphrase-aware key confirmation,
dialog label-returning `_ex` variants, and a minimal `theme_font_large`
(next baked size above medium; boards must enable that size). The
standard kern text keyboard is used for the card PIN: card PINs are
opaque 4–16 byte strings, not numeric-only.

Registering `seedkeeper`/`nfc` in `main` PRIV_REQUIRES comes with the
menu wiring commit; page sources are picked up by the existing glob.

**Simulator (`16b28c0`).** Builds the whole stack in the host simulator:
without a backend, card operations fail cleanly. With
`-DKERN_SIM_PCSC=ON` (needs libpcsclite + pcscd), the PC/SC backend runs
the pages against a real card in any CCID reader — multi-interface
readers are handled by trying every enumerated reader; this is how the
stack was live-tested (identify + PIN login + status against a real
SeedKeeper card through the simulator).

## Testing

- Component host tests (mock transport + applet-emulator flows):
  pass on this branch.
- Simulator builds with and without `KERN_SIM_PCSC`; live-verified
  against a real card + CCID reader through the simulator (identify
  words, PIN login over the secure channel, card status).
- Page/component sources are identical to the fork tree in daily use,
  except: menu integration keeps upstream SD entries and the upstream
  power-off dialog (fork-only variants excluded), `theme_font_large`
  is the minimal subset (no 48px bake on upstream boards), and build
  glue (test Makefile mbedTLS path, PN532-only Kconfig) is adapted.
- Not built under ESP-IDF here (no toolchain in this environment);
  CI should cover the firmware build. The PN532 backend remains a
  stub — real I2C hardware support is the natural follow-up, now
  testable on the host through the simulator first.
