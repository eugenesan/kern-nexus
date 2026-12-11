# Proposed upstream PR: unified (opt-in) sighash signing

> Drafted 2026-12-09. Branch `master-upstream-ush` in the kern fork, based
> on `odudex/master` (`d20497f`). Two commits; the first is a generic
> crypto_utils addition that stands on its own.

## Commits

| commit | subject |
|---|---|
| `16ef2c3` | crypto_utils: streaming SHA-256 over PSA |
| `5e5bf73` | psbt: sign UNIFIED|ALL with the unified sighash |

## What and why

**Streaming SHA-256 (`16ef2c3`).** `crypto_sha256_begin/update/finish/
abort` over `psa_hash_operation_t`, behind an opaque context so PSA types
stay in `crypto_utils.c` (one-shot `crypto_sha256()` unchanged). Needed
by anything that hashes assembled field-by-field data — sighash
preimages — without materialising one contiguous buffer. Same pattern
as `fw_update.c`'s file hashing; single-use contexts, `begin` fully
(re)initialises, every failure is a returned error.

**Unified sighash (`5e5bf73`).** Support for Bitcoin Knots' opt-in
unified sighash flag (`0x20|ALL`, tagged SHA-256; the `0x20` bit is
defined locally in `psbt_audit.c` since the pinned libwally lacks it —
libwally itself is unmodified):

- `unified_sighash.{c,h}` — transaction parser + digest over the PSA
  streaming wrapper, with a sticky-error adapter so the field-by-field
  writers stay simple; all hash failures return `-1`.
- `psbt_audit.c` — `psbt_sighash_is_unified()` + the `UNIFIED|ALL`
  label in the supported set.
- `psbt_gate.c` — unified inputs count as amount-committing, like
  taproot (every input's amount is committed to).
- `psbt_sign.c` — unified inputs are signed (ECDSA and taproot
  key/script path) when spent UTXO data is present; refuses otherwise.
  Includes taproot output-key equality, P2SH/P2WSH scriptCode
  validation, and BIP371 tapscript-leaf matching (`ush_tapleaf_hash()`
  is fallible since the PSA switch; failure is treated as no match).
- `test/test_unified_sighash.c` + `test_unified_sighash_vectors.c` —
  166 vectors generated from embit's `unified_sighash.json` (Knots
  layout) by the included `tools/gen_unified_sighash_vectors.py`
  (regeneration byte-verified); `test_psbt_classify.c` gains unified
  P2WPKH and BIP86 sign-and-verify tests. Makefile gains the new test target; the
  classify/fuzz recipes compile `unified_sighash.c` (crypto_utils
  symbols come via the existing `CRYPTO_INIT_LIB`).

No new dependencies: PSA streaming is already used by `fw_update.c`;
the digest layer adds no mbedTLS/libwally requirements of its own.

## Security & air-gap impact

No new cryptographic primitives: SHA-256 comes from the existing PSA crypto_utils wrapper (streaming form added in the first commit), and the digest composition follows the Knots layout validated by 166 vectors plus an ASan/UBSan run. Signing fails closed without spent outputs or amounts. No network/radio surface; air-gap unchanged. Memory: the digest streams field-by-field (no whole-transaction buffer) and signing allocations follow existing PSBT patterns.

## Testing

Built and run under this branch's (upstream) test Makefile:
`test_unified_sighash` 166/166 vectors pass, `test_psbt_classify`
178/178 pass (including the unified sign tests); `fuzz_psbt` builds.
The same sources pass the fork's full host suite. Not yet run on
ESP32-P4 hardware in this environment — CI/device testing should
confirm; behaviour on failure paths aborts the operation and refuses
to sign rather than producing a fallback signature.
