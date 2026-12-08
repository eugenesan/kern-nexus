/*
 * Argon2d version negotiation: implements RFC 9106 Argon2d (v0x13)
 * with BLAKE2b (RFC 7693) included below.  Lanes are processed with
 * a pthread barrier when lanes > 1; lanes == 1 is fully sequential.
 */
#include "argon2d.h"

#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#ifndef ARGON2D_NO_THREADS
#define ARGON2D_HAVE_THREADS 1
#endif

/* ------------------------------------------------------------------ */
/* BLAKE2b (RFC 7693), variable output length 1..64, no key.          */
/* ------------------------------------------------------------------ */

typedef struct {
  uint64_t h[8];
  uint64_t t[2];
  uint64_t f[2];
  uint8_t buf[128];
  size_t buflen;
  size_t outlen;
} blake2b_ctx;

static const uint64_t blake2b_iv[8] = {
    0x6a09e667f3bcc908ULL, 0xbb67ae8584caa73bULL,
    0x3c6ef372fe94f82bULL, 0xa54ff53a5f1d36f1ULL,
    0x510e527fade682d1ULL, 0x9b05688c2b3e6c1fULL,
    0x1f83d9abfb41bd6bULL, 0x5be0cd19137e2179ULL};

static const uint8_t blake2b_sigma[12][16] = {
    {0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15},
    {14, 10, 4, 8, 9, 15, 13, 6, 1, 12, 0, 2, 11, 7, 5, 3},
    {11, 8, 12, 0, 5, 2, 15, 13, 10, 14, 3, 6, 7, 1, 9, 4},
    {7, 9, 3, 1, 13, 12, 11, 14, 2, 6, 5, 10, 4, 0, 15, 8},
    {9, 0, 5, 7, 2, 4, 10, 15, 14, 1, 11, 12, 6, 8, 3, 13},
    {2, 12, 6, 10, 0, 11, 8, 3, 4, 13, 7, 5, 15, 14, 1, 9},
    {12, 5, 1, 15, 14, 13, 4, 10, 0, 7, 6, 3, 9, 2, 8, 11},
    {13, 11, 7, 14, 12, 1, 3, 9, 5, 0, 15, 4, 8, 6, 2, 10},
    {6, 15, 14, 9, 11, 3, 0, 8, 12, 2, 13, 7, 1, 4, 10, 5},
    {10, 2, 8, 4, 7, 6, 1, 5, 15, 11, 9, 14, 3, 12, 13, 0},
    {0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15},
    {14, 10, 4, 8, 9, 15, 13, 6, 1, 12, 0, 2, 11, 7, 5, 3}};

#define ROTR64(x, y) (((x) >> (y)) | ((x) << (64 - (y))))
#define B2_G(a, b, c, d, x, y)                                            \
  do {                                                                    \
    (a) = (a) + (b) + (x);                                                \
    (d) = ROTR64((d) ^ (a), 32);                                          \
    (c) = (c) + (d);                                                      \
    (b) = ROTR64((b) ^ (c), 24);                                          \
    (a) = (a) + (b) + (y);                                                \
    (d) = ROTR64((d) ^ (a), 16);                                          \
    (c) = (c) + (d);                                                      \
    (b) = ROTR64((b) ^ (c), 63);                                          \
  } while (0)

static uint64_t load64(const uint8_t *p) {
  uint64_t w = 0;
  for (int i = 0; i < 8; i++)
    w |= (uint64_t)p[i] << (8 * i);
  return w;
}

static void store64(uint8_t *p, uint64_t w) {
  for (int i = 0; i < 8; i++)
    p[i] = (uint8_t)(w >> (8 * i));
}

static void blake2b_compress(blake2b_ctx *ctx, const uint8_t *block) {
  uint64_t m[16], v[16];
  for (int i = 0; i < 16; i++)
    m[i] = load64(block + 8 * i);
  for (int i = 0; i < 8; i++)
    v[i] = ctx->h[i];
  v[8] = blake2b_iv[0];
  v[9] = blake2b_iv[1];
  v[10] = blake2b_iv[2];
  v[11] = blake2b_iv[3];
  v[12] = blake2b_iv[4] ^ ctx->t[0];
  v[13] = blake2b_iv[5] ^ ctx->t[1];
  v[14] = blake2b_iv[6] ^ ctx->f[0];
  v[15] = blake2b_iv[7] ^ ctx->f[1];
  for (int r = 0; r < 12; r++) {
    const uint8_t *s = blake2b_sigma[r];
    B2_G(v[0], v[4], v[8], v[12], m[s[0]], m[s[1]]);
    B2_G(v[1], v[5], v[9], v[13], m[s[2]], m[s[3]]);
    B2_G(v[2], v[6], v[10], v[14], m[s[4]], m[s[5]]);
    B2_G(v[3], v[7], v[11], v[15], m[s[6]], m[s[7]]);
    B2_G(v[0], v[5], v[10], v[15], m[s[8]], m[s[9]]);
    B2_G(v[1], v[6], v[11], v[12], m[s[10]], m[s[11]]);
    B2_G(v[2], v[7], v[8], v[13], m[s[12]], m[s[13]]);
    B2_G(v[3], v[4], v[9], v[14], m[s[14]], m[s[15]]);
  }
  for (int i = 0; i < 8; i++)
    ctx->h[i] ^= v[i] ^ v[i + 8];
}

static void blake2b_init(blake2b_ctx *ctx, size_t outlen) {
  for (int i = 0; i < 8; i++)
    ctx->h[i] = blake2b_iv[i];
  ctx->h[0] ^= 0x01010000 ^ (uint64_t)outlen;
  ctx->t[0] = ctx->t[1] = ctx->f[0] = ctx->f[1] = 0;
  ctx->buflen = 0;
  ctx->outlen = outlen;
}

static void blake2b_update(blake2b_ctx *ctx, const uint8_t *in, size_t inlen) {
  while (inlen > 0) {
    size_t left = ctx->buflen;
    size_t fill = 128 - left;
    if (inlen > fill) {
      ctx->buflen = 0;
      memcpy(ctx->buf + left, in, fill);
      ctx->t[0] += 128;
      if (ctx->t[0] < 128)
        ctx->t[1]++;
      blake2b_compress(ctx, ctx->buf);
      in += fill;
      inlen -= fill;
    } else {
      memcpy(ctx->buf + left, in, inlen);
      ctx->buflen = left + inlen;
      return;
    }
  }
}

static void blake2b_final(blake2b_ctx *ctx, uint8_t *out) {
  uint8_t full[64];
  ctx->t[0] += ctx->buflen;
  if (ctx->t[0] < ctx->buflen)
    ctx->t[1]++;
  ctx->f[0] = ~(uint64_t)0;
  memset(ctx->buf + ctx->buflen, 0, 128 - ctx->buflen);
  blake2b_compress(ctx, ctx->buf);
  for (int i = 0; i < 8; i++)
    store64(full + 8 * i, ctx->h[i]);
  memcpy(out, full, ctx->outlen);
}

static void blake2b_hash(uint8_t *out, size_t outlen, const uint8_t *in,
                         size_t inlen) {
  blake2b_ctx ctx;
  blake2b_init(&ctx, outlen);
  blake2b_update(&ctx, in, inlen);
  blake2b_final(&ctx, out);
}

/* Variable-length hash H' from RFC 9106 section 3.2. */
static void blake2b_long(uint8_t *out, size_t outlen, const uint8_t *in,
                         size_t inlen) {
  uint8_t outlen_le[4] = {(uint8_t)outlen, (uint8_t)(outlen >> 8),
                          (uint8_t)(outlen >> 16), (uint8_t)(outlen >> 24)};
  if (outlen <= 64) {
    blake2b_ctx ctx;
    blake2b_init(&ctx, outlen);
    blake2b_update(&ctx, outlen_le, 4);
    blake2b_update(&ctx, in, inlen);
    blake2b_final(&ctx, out);
    return;
  }
  blake2b_ctx ctx;
  uint8_t outbuf[64];
  blake2b_init(&ctx, 64);
  blake2b_update(&ctx, outlen_le, 4);
  blake2b_update(&ctx, in, inlen);
  blake2b_final(&ctx, outbuf);
  memcpy(out, outbuf, 32);
  out += 32;
  outlen -= 32;
  while (outlen > 64) {
    uint8_t inbuf[64];
    memcpy(inbuf, outbuf, 64);
    blake2b_hash(outbuf, 64, inbuf, 64);
    memcpy(out, outbuf, 32);
    out += 32;
    outlen -= 32;
  }
  blake2b_hash(out, outlen, outbuf, 64);
}

/* ------------------------------------------------------------------ */
/* Argon2d core.                                                       */
/* ------------------------------------------------------------------ */

#define ARGON2_SYNC_POINTS 4
#define ARGON2_BLOCK_WORDS 128

typedef struct {
  uint64_t v[ARGON2_BLOCK_WORDS];
} argon2_block;

static void store32(uint8_t *p, uint32_t w) {
  p[0] = (uint8_t)w;
  p[1] = (uint8_t)(w >> 8);
  p[2] = (uint8_t)(w >> 16);
  p[3] = (uint8_t)(w >> 24);
}

/* BlaMka G (Argon2 compression, RFC 9106 GB): additions replaced by
 * fBlaMka(x, y) = x + y + 2 * uint32(x) * uint32(y); no message words. */
#define FBLAMKA(x, y) ((x) + (y) + 2ULL * (uint64_t)(uint32_t)(x) * (uint32_t)(y))
#define ARG_G(a, b, c, d)                                                   \
  do {                                                                      \
    (a) = FBLAMKA(a, b);                                                    \
    (d) = ROTR64((d) ^ (a), 32);                                            \
    (c) = FBLAMKA(c, d);                                                    \
    (b) = ROTR64((b) ^ (c), 24);                                            \
    (a) = FBLAMKA(a, b);                                                    \
    (d) = ROTR64((d) ^ (a), 16);                                            \
    (c) = FBLAMKA(c, d);                                                    \
    (b) = ROTR64((b) ^ (c), 63);                                            \
  } while (0)

/* One Blake2 round (reference BLAKE2_ROUND_NOMSG). */
static void argon2_round(uint64_t v[16]) {
  ARG_G(v[0], v[4], v[8], v[12]);
  ARG_G(v[1], v[5], v[9], v[13]);
  ARG_G(v[2], v[6], v[10], v[14]);
  ARG_G(v[3], v[7], v[11], v[15]);
  ARG_G(v[0], v[5], v[10], v[15]);
  ARG_G(v[1], v[6], v[11], v[12]);
  ARG_G(v[2], v[7], v[8], v[13]);
  ARG_G(v[3], v[4], v[9], v[14]);
}

static void fill_block(const argon2_block *prev, const argon2_block *ref,
                       argon2_block *next, int with_xor) {
  argon2_block blockR, block_tmp;
  uint64_t v[16];
  for (int i = 0; i < ARGON2_BLOCK_WORDS; i++) {
    blockR.v[i] = prev->v[i] ^ ref->v[i];
    block_tmp.v[i] = blockR.v[i];
  }
  /* rows: 8 registers of 2 words each per row */
  for (int i = 0; i < 8; i++) {
    for (int j = 0; j < 16; j++)
      v[j] = block_tmp.v[i * 16 + j];
    argon2_round(v);
    for (int j = 0; j < 16; j++)
      block_tmp.v[i * 16 + j] = v[j];
  }
  /* columns: registers (row, col) for col fixed, rows 0..7 */
  for (int c = 0; c < 8; c++) {
    for (int r = 0; r < 8; r++) {
      v[2 * r] = block_tmp.v[r * 16 + 2 * c];
      v[2 * r + 1] = block_tmp.v[r * 16 + 2 * c + 1];
    }
    argon2_round(v);
    for (int r = 0; r < 8; r++) {
      block_tmp.v[r * 16 + 2 * c] = v[2 * r];
      block_tmp.v[r * 16 + 2 * c + 1] = v[2 * r + 1];
    }
  }
  for (int i = 0; i < ARGON2_BLOCK_WORDS; i++) {
    uint64_t x = block_tmp.v[i] ^ blockR.v[i];
    next->v[i] = with_xor ? (next->v[i] ^ x) : x;
  }
}

typedef struct {
  argon2_block *memory;
  uint32_t segment_length;
  uint32_t lane_length;
  uint32_t lanes;
  uint32_t passes;
} argon2_ctx;

static void fill_segment(argon2_ctx *ctx, uint32_t pass, uint32_t lane,
                         uint32_t slice) {
  uint32_t seg_len = ctx->segment_length;
  uint32_t lane_len = ctx->lane_length;
  int starting_index = 0;
  if (pass == 0 && slice == 0)
    starting_index = 2;
  for (uint32_t i = starting_index; i < seg_len; i++) {
    uint32_t cur = slice * seg_len + i;
    uint32_t prev = (cur == 0) ? (lane_len - 1) : (cur - 1);
    const argon2_block *prev_block =
        &ctx->memory[(size_t)lane * lane_len + prev];
    uint64_t pseudo_rand = prev_block->v[0];
    uint32_t ref_lane = (uint32_t)(pseudo_rand >> 32) % ctx->lanes;
    if (pass == 0 && slice == 0)
      ref_lane = lane;
    uint32_t ref_area_size;
    if (pass == 0) {
      if (slice == 0) {
        ref_area_size = i - 1;
      } else {
        ref_area_size = slice * seg_len + i - 1;
        if (ref_lane != lane)
          ref_area_size = slice * seg_len + ((i == 0) ? (uint32_t)-1 : 0);
      }
    } else {
      if (ref_lane == lane) {
        ref_area_size = lane_len - seg_len + i - 1;
      } else {
        ref_area_size = lane_len - seg_len + ((i == 0) ? (uint32_t)-1 : 0);
      }
    }
    uint64_t rel = (uint32_t)pseudo_rand;
    rel = (rel * rel) >> 32;
    rel = ref_area_size - 1 - ((ref_area_size * rel) >> 32);
    uint32_t start_pos;
    if (pass == 0) {
      start_pos = 0;
    } else {
      start_pos = (slice == ARGON2_SYNC_POINTS - 1)
                      ? 0
                      : (slice + 1) * seg_len;
    }
    uint32_t abs_pos = (uint32_t)(start_pos + rel) % lane_len;
    const argon2_block *ref_block =
        &ctx->memory[(size_t)ref_lane * lane_len + abs_pos];
    argon2_block *cur_block = &ctx->memory[(size_t)lane * lane_len + cur];
    fill_block(prev_block, ref_block, cur_block, pass != 0);
  }
}

typedef struct {
  argon2_ctx *ctx;
  uint32_t pass, lane, slice;
} lane_job;

#ifdef ARGON2D_HAVE_THREADS
static void *lane_thread(void *arg) {
  lane_job *j = (lane_job *)arg;
  fill_segment(j->ctx, j->pass, j->lane, j->slice);
  return NULL;
}
#endif

int argon2d_hash(const uint8_t *password, size_t password_len,
                 const uint8_t *salt, size_t salt_len,
                 uint32_t memory_kib, uint32_t passes, uint32_t lanes,
                 uint8_t *out, size_t out_len) {
  argon2_ctx ctx;
  uint8_t H0[64];
  uint32_t segment_length, memory_blocks, lane_length;
  int rc = -1;

  if (!password || !salt || !out || !out_len || !passes || !lanes)
    return -1;
  if (memory_kib < 2 * ARGON2_SYNC_POINTS * lanes)
    memory_kib = 2 * ARGON2_SYNC_POINTS * lanes;
  segment_length = memory_kib / (lanes * ARGON2_SYNC_POINTS);
  memory_blocks = segment_length * lanes * ARGON2_SYNC_POINTS;
  lane_length = segment_length * ARGON2_SYNC_POINTS;

  {
    blake2b_ctx h;
    uint8_t le[4];
    blake2b_init(&h, 64);
    store32(le, lanes); blake2b_update(&h, le, 4);
    store32(le, (uint32_t)out_len); blake2b_update(&h, le, 4);
    store32(le, memory_kib); blake2b_update(&h, le, 4);
    store32(le, passes); blake2b_update(&h, le, 4);
    store32(le, ARGON2D_VERSION); blake2b_update(&h, le, 4);
    store32(le, 0); blake2b_update(&h, le, 4); /* Argon2d type = 0 */
    store32(le, (uint32_t)password_len); blake2b_update(&h, le, 4);
    blake2b_update(&h, password, password_len);
    store32(le, (uint32_t)salt_len); blake2b_update(&h, le, 4);
    blake2b_update(&h, salt, salt_len);
    store32(le, 0); blake2b_update(&h, le, 4); /* secret len */
    store32(le, 0); blake2b_update(&h, le, 4); /* AD len */
    blake2b_final(&h, H0);
  }

  ctx.memory = (argon2_block *)calloc(memory_blocks, sizeof(argon2_block));
  if (!ctx.memory)
    return -1;
  ctx.segment_length = segment_length;
  ctx.lane_length = lane_length;
  ctx.lanes = lanes;
  ctx.passes = passes;

  /* First two blocks of each lane from H0 || LE32(i) || LE32(lane). */
  for (uint32_t lane = 0; lane < lanes; lane++) {
    for (uint32_t blk = 0; blk < 2; blk++) {
      uint8_t input[72];
      uint8_t blockhash_bytes[1024];
      memcpy(input, H0, 64);
      store32(input + 64, blk);
      store32(input + 68, lane);
      blake2b_long(blockhash_bytes, 1024, input, sizeof(input));
      memcpy(ctx.memory[(size_t)lane * lane_length + blk].v, blockhash_bytes,
             1024);
    }
  }


  for (uint32_t pass = 0; pass < passes; pass++) {
    for (uint32_t slice = 0; slice < ARGON2_SYNC_POINTS; slice++) {
#ifdef ARGON2D_HAVE_THREADS
      if (lanes > 1) {
        pthread_t threads[16];
        lane_job jobs[16];
        uint32_t spawned = 0;
        if (lanes > 16) {
          rc = -1;
          goto done;
        }
        for (uint32_t lane = 0; lane < lanes; lane++) {
          jobs[lane] = (lane_job){&ctx, pass, lane, slice};
          if (pthread_create(&threads[lane], NULL, lane_thread,
                             &jobs[lane]) != 0)
            break;
          spawned++;
        }
        for (uint32_t l = 0; l < spawned; l++)
          pthread_join(threads[l], NULL);
        for (uint32_t lane = spawned; lane < lanes; lane++)
          fill_segment(&ctx, pass, lane, slice);
        if (spawned == lanes)
          continue;
      }
#endif
      for (uint32_t lane = 0; lane < lanes; lane++)
        fill_segment(&ctx, pass, lane, slice);
    }
  }


  {
    argon2_block final_block = ctx.memory[lane_length - 1];
    for (uint32_t lane = 1; lane < lanes; lane++) {
      const argon2_block *b = &ctx.memory[(size_t)lane * lane_length + lane_length - 1];
      for (int i = 0; i < ARGON2_BLOCK_WORDS; i++)
        final_block.v[i] ^= b->v[i];
    }
    {
      uint8_t final_bytes[1024];
      memcpy(final_bytes, final_block.v, 1024);
      blake2b_long(out, out_len, final_bytes, 1024);
    }
    rc = 0;
  }
done:
  free(ctx.memory);
  return rc;
}
