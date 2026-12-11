# Feature/Improvement draft: support signing UNIFIED|ALL (unified sighash)

## Diff
https://github.com/odudex/Kern/compare/master...eugenesan:Kern:master-upstream-ush

## Problem

Bitcoin Knots PSBTs can request the opt-in **unified sighash** flag
(`0x20|ALL`, tagged SHA-256 over a transaction-commitment layout
covering inputs, amounts, scriptPubKeys and outputs uniformly for
legacy, SegWit and taproot inputs). Kern currently cannot sign such
PSBTs: the sighash type is not classified, not amount-gated, and not
signed, so a coordinator emitting `0x21` inputs produces an unusable
PSBT for Kern.

## Proposal

- Classify `0x20|ALL` in `psbt_audit` (`psbt_sighash_is_unified()`,
  `UNIFIED|ALL` label; the `0x20` bit defined locally since pinned
  libwally lacks it — libwally itself unmodified).
- Treat unified inputs as amount-committing in `psbt_gate` (like
  taproot: every input's amount is committed to).
- Sign unified inputs in `psbt_sign` (ECDSA + taproot key/script path)
  when spent UTXO data is present, with taproot output-key equality,
  P2SH/P2WSH scriptCode validation and BIP371 leaf matching; refuse
  otherwise.
- Digest (`unified_sighash.c`) streams field-by-field over a new PSA
  streaming wrapper in `crypto_utils` — no new crypto primitives.
- Validate against the 166 embit/Knots reference vectors plus
  classify/sign tests.

## Questions for maintainers

- Acceptable to define `WALLY_SIGHASH_UNIFIED` locally in
  `psbt_audit.c`, or prefer bumping pinned libwally first?
- Any preference on exposing the streaming hash API in `crypto_utils`
  vs keeping it internal to the sighash module?
