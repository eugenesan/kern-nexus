/*
 * Argon2d (version 0x13) — memory-hard KDF for the sealed data store.
 *
 * Single-thread-callable; internal lane parallelism uses pthreads when
 * lanes > 1 (build with -pthread).  The reference construction follows
 * RFC 9106.  No secret key / associated data (H0 includes zero-length
 * placeholders for both).
 */
#pragma once

#include <stddef.h>
#include <stdint.h>

#define ARGON2D_VERSION 0x13
#define ARGON2D_BLOCK_KIB 1 /* one block is 1024 bytes */

/* Derive out_len bytes from password/salt.
 * memory_kib: memory size in kibibytes (blocks).  passes: time cost.
 * lanes: parallelism lanes (1..4 practical here).  Returns 0 on success. */
int argon2d_hash(const uint8_t *password, size_t password_len,
                 const uint8_t *salt, size_t salt_len,
                 uint32_t memory_kib, uint32_t passes, uint32_t lanes,
                 uint8_t *out, size_t out_len);
