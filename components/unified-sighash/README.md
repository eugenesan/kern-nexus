# components/unified-sighash

The unified opt-in sighash generator (Bitcoin Knots / tagged SHA256).

The vector test now lives with the firmware tests:

```
kern/main/core/test/test_unified_sighash.c          runner
kern/main/core/test/test_unified_sighash_vectors.c  generated vector table (166 vectors)
```

`kern/scripts/test.sh` runs it with the rest of the core suite:

```sh
make -C kern/main/core/test run
# 166 vectors, 0 failed
```

| file | purpose |
|---|---|
| (now in kern) `tools/gen_unified_sighash_vectors.py` | regenerates `kern/main/core/test/test_unified_sighash_vectors.c` |

The generator lives in kern's `tools/` (with `bake_icons.py` et al.);
its docstring documents the embit JSON input format and regeneration
procedure. This directory keeps only the vector-generator notes.

## Where it is wired

* `kern/main/core/psbt.c` computes the digest and signs it with libwally's
  EC primitives; there is **no libwally patch**.
* `psbt_sighash_is_supported()` accepts `UNIFIED|ALL` (`0x21`) and the
  review screen labels it `UNIFIED|ALL`.
* ECDSA (legacy, P2WPKH, P2WSH, P2SH) and taproot key-path and script-path
  inputs sign with the unified digest.
* The signing test in `kern/main/core/test/test_psbt_classify.c` signs a
  P2WPKH and a BIP86 PSBT and verifies each signature under the expected
  digest (`146 passed`).

Why not libwally: its signature-hash dispatch, key matching and taproot
branches all assume BIP143/BIP341.  Adding a fourth type there would mean
carrying a fork of a pinned submodule.  Kern already has the per-input
classification and PSBT map access, so the digest and the small signing
glue stay there; libwally remains the primitive library.

The vectors are byte-identical in the SeedSigner reference and the Krux
vendored embit:

```
/home/user/Develop/src/krux-mobile/seedsigner  (branch privkeio/unified-sighash,
  tests/unified/data/unified_sighash.json)
/home/user/Develop/src/krux-nexus/krux/vendor/embit/tests/tests/data/unified_sighash.json
```

`tools/gen_unified_sighash_vectors.py` (in kern) takes the path as an
argument; regenerate after an embit update.  It now emits the
clang-format guards the committed table needs.
