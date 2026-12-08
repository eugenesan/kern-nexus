# components/seedkeeper

The SeedKeeper/Satochip applet layer.  It speaks APDUs through
`seedkeeper_transport.h` and does not know which NFC frontend is behind it:

```c
typedef struct {
  int (*transmit)(void *ctx, const uint8_t *apdu, size_t apdu_len,
                  uint8_t *resp, size_t *resp_len,
                  uint8_t *sw1, uint8_t *sw2);
  int (*reactivate)(void *ctx);   /* optional */
} kern_seedkeeper_transport_t;
```

The plaintext protocol (P1=0x01) is the one SeedSigner writes and reads.
The applet v0.1 secure channel (INS 0x81/0x82) is implemented for cards
that report `needs_secure_channel`; it is on by default and can be built
out with `-DSEEDKEEPER_SECURE_CHANNEL=0`.

Ported from `krux-nexus/krux/src/krux/seedkeeper.py`:

* CLA `0xB0`; AID ASCII `"SeedKeeper"`;
* SELECT `00 A4 04 00 0A 53 65 65 64 4B 65 65 70 65 72`;
* INS: `2A` SETUP, `42` VERIFY_PIN, `3C` GET_STATUS, `A0` GENERATE_MASTERSEED,
  `A1` IMPORT_SECRET, `A2` EXPORT_SECRET, `A3` GENERATE_RANDOM_SECRET,
  `A5` RESET_SECRET, `A6` LIST_HEADERS, `A7` SEEDKEEPER_STATUS;
* 15-byte header + label; 128-byte import chunks; `9C12` ends a header walk;
* PIN 4..16; `63Cx` = wrong PIN with tries left; `6A82` = no applet;
* secret types `0x10/0x30/0x90/0xC0/0xC1`; subtype `0x01` = masterseed
  carrying BIP39 entropy, wordlist and passphrase;
* plaintext export `P1=0x01` is SeedSigner-compatible.

`seedkeeper.c` also packs/unpacks the BIP39 Masterseed payload and describes
status words.  Fingerprints use SHA-256 from the pinned mbedTLS.

```sh
cd components/seedkeeper/test
make test
# seedkeeper: checks passed
```

The mock transport tests cover select/PIN/status/list/import/export/reset,
the BIP39 payload, malformed responses and lost-command retry.  They build
with the secure channel off, so they need only mbedTLS; the firmware build
compiles the secure path (mbedTLS + libwally's raw-ECDH helper).

## Card authentikey (verified against hardware 2026-12-07)

Host probing over a USB CCID reader (direct APDUs, no PC/SC daemon)
against a real SeedKeeper card established the 0x81 response format:

```
len16 ‖ cardEphemeralX ‖ len16 ‖ sig1(DER) ‖ len16 ‖ sig2(DER) ‖ len16 ‖ authentikeyX
```

- `sig1`: ephemeral self-signature over `SHA256(0x0020‖cardX)`.
- `sig2`: authentikey signature over `SHA256(transcript prefix)`
  (everything before sig2), the same formula pysatochip verifies
  against the registered authentikey.
- Trailing field: the authentikey X coordinate in clear, constant
  across sessions.  Our card: `79a5fb39162ff84e61c4c821a469cb59714f10be1176376d5fe4270d11753938`.

`seedkeeper.c` recovers the authentikey from sig2, pins it by
SHA256 fingerprint in the multi-card pairing records
(`<nvs-dir>/seedkeeper_cards`, one record per card; see "Pairing"
below), and verifies export signatures (authentikey
over `header‖secret`) plus the header fingerprint.  Applet secure-
channel responses carry **no MAC** (body is `iv‖len‖ciphertext`
only; verified on-card) — the unwrap verifies a MAC only if present
and always checks the response counter's monotonicity.

Per-card uniqueness of the authentikey is inferred (upstream PKI
binds per-card certificates to the CPLC serial) but not yet directly
observed on two initialized cards: a second, same-batch card turned
out to be a blank JCOP with no applet installed.  CPLC serials read
via GP GET DATA (`80 CA 9F 7F`) differ per chip (card 1 serial region
`31553333353439`, card 2 `3235333333533438`); re-run the authentikey
comparison once card 2 is personalized.

## Pairing (multi-card, verified against hardware 2026-12-07)

`seedkeeper_pairing_secret()` read-or-creates a dedicated card
secret (label `kern-pairing`, `TYPE_DATA`, 32 bytes; INS A3 creation
mixes in device entropy; export requires a PIN-verified
secure-channel session).  Its SHA256 fingerprint, together with the
authentikey fingerprint above, forms one pairing record in
`<nvs-dir>/seedkeeper_cards` (`"<authfp_hex|-> <pairfp_hex|->"`, max
8 records, inside the sealed bundle when a sealed store is active;
legacy single-card `seedkeeper_authfp`/`seedkeeper_pairfp` files
migrate into the first record).  This layer is vendor-independent --
it does not rely on Satochip's authentikey PKI.

Login tries each record's authentikey fingerprint first: on mismatch
the library returns `SEEDKEEPER_ERR_AUTHFP` *before* the card PIN is
sent, so the page layer can retry the next record without burning
card PIN attempts; the pairing-secret fingerprint must then match
the matched record.  With no records, the first PIN-verified card
enrolls TOFU-style.  Additional cards enroll only through the hub
Pair Card ceremony (fingerprint confirm dialog) -- never implicitly
during a backup/restore login.  Both are runtime-optional: the
`sk_pair_req` setting (hub "Pairing Required", default on) disables
enforcement without deleting records (legacy login: card PIN +
secure channel only, no pinning, no pairing-secret access), and
"Remove Pairings" deletes all records with no card present.  A
downgrade latch
(`seedkeeper_require_secure_channel`) refuses plaintext-mode cards
once a secure-channel card has been used.  Design-level view:
[../../docs/design.md](../../docs/design.md) §11.

The component has an `idf_component_register()` and can be built by
ESP-IDF; the Nexus port links the same sources directly.
