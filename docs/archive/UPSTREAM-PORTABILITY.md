> **Archived 2026-12-06.** The implemented state and the remaining
> upstream patch series are summarised in
> [../bitcoin.md](../bitcoin.md) (§5); this file is the full
> 2026-12-04 assessment.

# Upstream portability: unified sighash and SeedKeeper

This records what the two features depend on, what an upstream (ESP-IDF,
ESP32-P4) adoption needs, and how to make SeedKeeper work with a different
NFC frontend.

## Implementation status (2026-12-04)

Items 2-5 below are implemented in this tree:

* `seedkeeper_transport.h` owns the APDU vtable and an optional
  `reactivate` hook; `seedkeeper.h` no longer includes `nfc.h`.
* The secure channel is controlled by `SEEDKEEPER_SECURE_CHANNEL`
  (default on), uses `ESP_LOG`/`esp_fill_random` on ESP-IDF and the
  `/dev/kmsg`/`/dev/urandom` fallbacks on POSIX, and gets its raw ECDH x
  coordinate from `kern_ecdh_raw_x()` in the libwally component.
* `components/nfc/nfc.c` dispatches `kern_nfc_open/bring_up/transceive`
  to a backend; the BCM2079x/NCI code is the first backend and
  `nfc_pn532.c` is a documented reference stub.
* Both components have IDF `CMakeLists.txt`; `nfc` also has a `Kconfig`
  backend choice.
* The Nexus pages use the dispatcher and platform-neutral logging.

What still belongs to the upstream patch: add `seedkeeper` and `nfc` to
`main/CMakeLists.txt`'s `PRIV_REQUIRES` when the pages are upstreamed.

## 1. Unified sighash (XBT `UNIFIED|ALL`)

Portable as-is.  It is four new core files plus small hooks into the PSBT
core:

| file | role |
|---|---|
| `main/core/unified_sha256.{c,h}` | self-contained SHA-256 (no mbedTLS/PSA) |
| `main/core/unified_sighash.{c,h}` | transaction parser and tagged digest for the 0x20/0x21 sighash |
| `main/core/psbt_audit.c` | `psbt_sighash_is_unified()`, supported-set and name |
| `main/core/psbt_sign.c` | `unified_ctx_*`, `unified_sign_input()`, two hooks in `psbt_sign()` |
| `main/core/psbt_gate.c` | unified inputs count as amount-committing |
| `main/core/test/test_psbt_classify.c` | P2WPKH and taproot sign/verify tests |
| `main/core/test/Makefile` | builds the two new sources into the test |
| `kern/main/core/test/test_unified.c` + `vectors.c` | 166 digest vectors |

Dependencies: libwally for key/signature handling (`wally_ec_sig_from_bytes`,
`wally_psbt_input_add_signature`, taproot signature setter) and the existing
kern helpers `psbt_tx_alloc()`, `psbt_get_input_amount()`,
`psbt_input_utxo_script()`.  All of those are already in upstream at the
pinned libwally.  `WALLY_SIGHASH_UNIFIED` is a local `#define 0x20`; no
libwally change is needed.

No submodules, no Linux-only calls, no platform headers.  The digest layer
does not know about XBT proof-of-work or BLAKE2b; it only implements the
tagged-SHA256 unified sighash, so it is the same code for Bitcoin and XBT.

Upstream caveat: the tests use helpers from `test_psbt_classify.c`
(`make_amount_psbt`, `make_tr_psbt`, `REF_SPK_P2WPKH`, `PSBT_VERSIONS`,
`TR_BIP86_OURS`), which exist in upstream's rewritten test file, and the
`PSBT_C_SRCS` split-source Makefile variable must be kept.

## 2. SeedKeeper

Three layers, with different portability:

| layer | location | portability |
|---|---|---|
| applet/APDU protocol | `components/seedkeeper/` (outer tree, ~1.2k lines) | good; only needs a `transmit` callback |
| transport | `components/nfc/` (outer tree, ~1k lines) | BCM2079x/NCI is Linux-only; the vtable is the portable part |
| UI pages | `kern/main/pages/seedkeeper/`, `load_seedkeeper.c` (~2.6k lines) | good LVGL/kern code, but calls the BCM-specific `kern_nfc_*` API |

No external submodules are involved.  Both components are ordinary tracked
files in the outer repository; libwally, cUR, k_quirc and bip138 are the
existing upstream submodules, and mbedTLS arrives with IDF.  Upstream
adoption therefore copies files, it does not add a submodule.

What had to change before upstream can build it (now done here):

1. **Component metadata.**  Neither component has `CMakeLists.txt` or
   `Kconfig`; the Linux port links them by file path.  Upstream needs
   `idf_component_register()` for both and `seedkeeper`/`nfc` added to
   `main/CMakeLists.txt`'s `PRIV_REQUIRES`.
2. **Transport header coupling.**  `seedkeeper.h` includes
   `"../nfc/nfc.h"` just for `kern_nfc_transport_t` and
   `KERN_NFC_MAX_PACKET`.  Move those two into a small
   `seedkeeper_transport.h` (or into `seedkeeper.h`) so the applet layer is
   independent of any particular driver.
3. **`KERN_NEXUS` gate.**  The applet v0.1 secure channel (INS `0x81`/`0x82`,
   ~390 lines) is wrapped in `#ifdef KERN_NEXUS`, a macro only the Nexus
   port defines.  An ESP-IDF build compiles it out and modern cards, which
   report `needs_secure_channel`, become unusable.  Make it unconditional
   (the component README's "secure channel not implemented" is stale).
4. **Linux-only helpers.**  Replace `sk_random()` (`/dev/urandom`) with the
   platform RNG (`crypto_random_bytes()` or `esp_random()`), and the
   `/dev/kmsg` `sk_trace()` / page `klog()` calls with `ESP_LOG*` or a weak
   log hook.
5. **Raw ECDH include.**  The secure channel needs the raw x coordinate and
   uses `<secp256k1.h>` / `<secp256k1_ecdh.h>`.  Upstream's libwally
   component keeps `upstream/src/secp256k1/include` in `PRIV_INCLUDE_DIRS`,
   so a sibling component cannot see it.  Either export that directory or,
   preferably, add a `kern_wally_ecdh_raw()` helper to
   `components/libwally-core/kern_wally.c` and call it from the applet
   layer.  Wally's public `wally_ecdh()` hashes the point, which is not what
   the applet's HMAC-SHA1 key derivation expects.
6. **Page logging.**  `seedkeeper_page.c` and `load_seedkeeper.c` open
   `/dev/kmsg`; switch them to `ESP_LOG*` (or the port's log hook).

## 3. Other NFC frontends (PN532, RC522)

The applet layer is already decoupled at the right place:

```c
typedef struct {
  int (*transmit)(void *ctx, const uint8_t *apdu, size_t apdu_len,
                  uint8_t *resp, size_t *resp_len,
                  uint8_t *sw1, uint8_t *sw2);
} kern_nfc_transport_t;
```

SeedKeeper never sees NCI, I2C, RC522 registers or PN532 frames.  A new
reader only has to turn one APDU into one ISO-DEP exchange and return the
response plus SW1/SW2.

The missing piece is the reader lifecycle, which the UI currently takes from
the BCM driver (`kern_nfc_open`, `kern_nfc_bring_up`,
`kern_nfc_transceive`, `kern_nfc_cancel`, `kern_nfc_close`).  This tree wraps that in one backend ops table
(`components/nfc/nfc.h`), keeps the existing function names as dispatchers
(`nfc.c`), and selects the backend at build time:

```c
typedef struct kern_nfc_reader kern_nfc_reader_t;

typedef struct {
  int  (*open)(kern_nfc_reader_t *r);
  int  (*bring_up)(kern_nfc_reader_t *r); /* discover + activate ISO-DEP */
  int  (*transmit)(void *ctx, const uint8_t *apdu, size_t apdu_len,
                   uint8_t *resp, size_t *resp_len,
                   uint8_t *sw1, uint8_t *sw2);
  void (*cancel)(kern_nfc_reader_t *r);
  void (*close)(kern_nfc_reader_t *r);
} kern_nfc_reader_ops_t;

struct kern_nfc_reader {
  const kern_nfc_reader_ops_t *ops;
  void *impl;
  int opened;
};
```

`KERN_NFC_BACKEND_BCM2079X` and `KERN_NFC_BACKEND_PN532` choose the
implementation (`Kconfig` for IDF, a compile definition for the port).  The
SeedKeeper pages only needed the transport type and an optional
`reactivate` callback; the `fd` check still works.

### PN532 (recommended first)

PN532 is the natural fit: it is a full ISO14443-4 reader, so it does the
ISO-DEP block protocol the applet needs.

* I2C (7-bit `0x24`), plus IRQ and reset/PDN GPIOs.
* `SAMConfiguration` once, `InListPassiveTarget` (106 kbps type A) in
  `bring_up`, `InDataExchange`/`InCommunicateThru` in `transmit`.
* SeedKeeper chunks are 128 bytes, so APDUs fit in one frame; extended
  APDU chaining is not needed.
* Return the last two response bytes as SW1/SW2.  Verify whether the
  firmware strips the ISO-DEP PCB on `InDataExchange`; if not, strip it in
  the backend.
* On timeout or RF loss, report a distinct "link lost" so the pages'
  existing re-`bring_up()` plus PIN re-verify path runs.

Estimated backend size: ~300–400 lines including the I2C command layer.

### RC522 (possible, more work)

RC522 is an ISO14443A frontend, not an ISO-DEP controller.  The host must
implement what the PN532 does internally:

* `RequestA`/`Select`, then `RATS` to enter ISO-DEP.
* I-block/R-block/S-block framing and block-number toggling.
* 64-byte FIFO, so 133-byte import APDUs need chaining.
* Retry/timeout handling for R-block ACKs and lost frames.
* Many RC522 modules are SPI-only; the I2C variant needs the EA pin wired.

It is feasible and the applet layer would not change, but it is ~500–800
lines and more timing-sensitive than PN532.  Recommend PN532 first and keep
RC522 as a second backend.

### Link supervision

The secure channel currently sends a `GET_STATUS` keepalive because the
BCM2079x drops an idle ISO-DEP link after ~0.3 s.  PN532/RC522 behave
differently; link supervision belongs in the backend.  The applet layer
already treats a failed transmit as `SEEDKEEPER_ERR_IO` and the pages
re-activate the card and re-verify the PIN, so a backend only has to fail
cleanly.

## 4. Suggested upstream patch series

1. `core: add the XBT unified sighash` — four core files, PSBT hooks,
   tests, vectors.
2. `seedkeeper: add the applet/APDU layer` — component, transport header,
   host mock tests, secure channel unconditional and platform-neutral.
3. `nfc: add the reader backend interface` — BCM2079x as the first backend;
   UI switches to the dispatcher.
4. `ui: add the SeedKeeper pages` — card menu, load/new/backup flows,
   menu wiring.
5. `nfc: add the PN532 backend` — I2C reader, ISO-DEP APDUs.
6. Optional: `nfc: add the RC522 backend` — ISO-DEP block layer.

Steps 1–4 are a straight port of files already in this tree; steps 5–6 are
new hardware support.
