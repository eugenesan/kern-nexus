# components/argon2d

Argon2d (RFC 9106, version 0x13) memory-hard KDF plus its BLAKE2b
(RFC 7693) hash, implemented from scratch in `argon2d.c`.  Written
for the sealed data store
(`components/nexus5/platform/sealed_store.c`): the Nexus 5 build is
one static ARMv7 binary and must not grow an external Argon2
dependency, and mbedTLS has no Argon2.  No upstream code copied --
the construction follows RFC 9106 directly (H0 context with
zero-length key/AD placeholders, memory filling with the BlaMka G
permutation, variable-length hash H').

Single entry point, `argon2d_hash(password, salt, memory_kib,
passes, lanes, out)` (see `argon2d.h`); lane parallelism uses
pthreads when `lanes > 1` (build with `-pthread`).  The sealed
store's enrollment defaults are 512 MiB / 3 passes / 4 lanes
(~7-8 s per unlock on the Nexus 5; parameters are stored in the
sealed header, so they can be retuned per store).

Implementation notes (bugs caught by the test vectors below during
development): the BlaMka G mixing must use 64-bit multiplication
with the BlaMka low-32-bit truncation, the compression function's
message operands are XORed as-is (not pre-mixed), and the H0 type
field is 0 for Argon2d (1 and 2 are Argon2i/Argon2id).

Tests: `test/test_argon2d.c` checks lanes 1/2/4, 64-byte outputs
against vectors produced by the independent `argon2-cffi` Python
binding (`argon2.low_level.hash_secret_raw`, type D):

```sh
cd components/argon2d/test
make test
# (also run by scripts/test.sh)
```
