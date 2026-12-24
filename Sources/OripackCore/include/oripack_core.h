#ifndef ORIPACK_CORE_H
#define ORIPACK_CORE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* =========================================================================
 * Oripack Core — Clean-Room C17 + ARM64 NEON/ACLE Compression Engine
 * Zero third-party libraries. Zero OS compression frameworks.
 * ========================================================================= */

typedef enum {
    ORI_CODEC_LZ4       = 0,  /* Spec-exact LZ4 Frame (magic 0x184D2204) */
    ORI_CODEC_DEFLATE   = 1,  /* Spec-exact raw RFC 1951 DEFLATE */
    ORI_CODEC_GZIP      = 2,  /* Spec-exact RFC 1952 GZIP */
    ORI_CODEC_ORIZ      = 3,  /* Clean-room OriZ (LZ77 + repeat offsets + tANS/FSE + parallel blocks) */
    ORI_CODEC_ORIBWT    = 4,  /* Clean-room OriBWT (SA-BWT + MTF + RLE-0 + Canonical Huffman) */
    ORI_CODEC_LZ4_BLOCK = 5   /* Spec-exact raw LZ4 Block */
} ori_codec_t;

typedef enum {
    ORI_LEVEL_FAST     = 1,
    ORI_LEVEL_BALANCED = 2,
    ORI_LEVEL_MAX      = 3
} ori_level_t;

typedef enum {
    ORI_OK                    =  0,
    ORI_ERR_INVALID_ARG       = -1,
    ORI_ERR_OUTPUT_TOO_SMALL  = -2,
    ORI_ERR_CORRUPT_DATA      = -3,
    ORI_ERR_CHECKSUM_MISMATCH = -4,
    ORI_ERR_UNSUPPORTED       = -5,
    ORI_ERR_ALLOC             = -6
} ori_status_t;

/* -------------------------------------------------------------------------
 * Hardware Checksums (ARMv8 __crc32cd/__crc32cb + clean-room XXH32/XXH64)
 * ------------------------------------------------------------------------- */

/* IEEE 802.3 CRC-32 (pass seed = 0 for fresh hash; pass prior CRC to chain) */
uint32_t ori_crc32(uint32_t seed, const uint8_t *data, size_t len);

/* Clean-room XXH32 (used by LZ4 Frame checksums & general hashing) */
uint32_t ori_xxh32(const uint8_t *data, size_t len, uint32_t seed);

/* Clean-room XXH64 (used by OriZ, OriBWT, parallel frames, and .ori archives) */
uint64_t ori_xxh64(const uint8_t *data, size_t len, uint64_t seed);

/* -------------------------------------------------------------------------
 * Reusable Worker Thread Pool (zero per-call thread-spawn overhead)
 * ------------------------------------------------------------------------- */

int ori_default_thread_count(void);
int ori_logical_cpu_count(void);
void ori_pool_warmup(int num_threads);

typedef void (*ori_task_fn)(size_t index, void *ctx);
void ori_pool_parallel_for(size_t count, int max_threads, ori_task_fn fn, void *ctx);

/* -------------------------------------------------------------------------
 * Memory Management
 * ------------------------------------------------------------------------- */

void ori_free(void *ptr);

/* -------------------------------------------------------------------------
 * Unified Compression / Decompression API
 * num_threads <= 0 uses ori_default_thread_count(); num_threads == 1 is strictly single-threaded.
 * ------------------------------------------------------------------------- */

size_t ori_compress_bound(ori_codec_t codec, size_t src_len);

ori_status_t ori_compress(
    ori_codec_t codec,
    ori_level_t level,
    const uint8_t *src,
    size_t src_len,
    uint8_t *dst,
    size_t dst_cap,
    size_t *out_len,
    int num_threads
);

ori_status_t ori_decompress(
    ori_codec_t codec,
    const uint8_t *src,
    size_t src_len,
    uint8_t *dst,
    size_t dst_cap,
    size_t *out_len,
    int num_threads
);

ori_status_t ori_compress_alloc(
    ori_codec_t codec,
    ori_level_t level,
    const uint8_t *src,
    size_t src_len,
    uint8_t **out_buf,
    size_t *out_len,
    int num_threads
);

ori_status_t ori_decompress_alloc(
    ori_codec_t codec,
    const uint8_t *src,
    size_t src_len,
    size_t expected_size_hint,
    uint8_t **out_buf,
    size_t *out_len,
    int num_threads
);

/* -------------------------------------------------------------------------
 * Parallel Block Framing API (magic "ORPB") — wraps ANY ori_codec_t into
 * independent parallel blocks with XXH64 verification for multi-core speed.
 * ------------------------------------------------------------------------- */

ori_status_t ori_parallel_block_compress_alloc(
    ori_codec_t codec,
    ori_level_t level,
    const uint8_t *src,
    size_t src_len,
    size_t block_size,
    int num_threads,
    uint8_t **out_buf,
    size_t *out_len
);

ori_status_t ori_parallel_block_decompress_alloc(
    const uint8_t *src,
    size_t src_len,
    int num_threads,
    uint8_t **out_buf,
    size_t *out_len,
    ori_codec_t *out_codec
);

/* -------------------------------------------------------------------------
 * Direct Codec Entrypoints
 * ------------------------------------------------------------------------- */

/* LZ4 Block & Frame (0x184D2204) */
size_t ori_lz4_block_bound(size_t src_len);
ori_status_t ori_lz4_block_compress(
    const uint8_t *src, size_t src_len,
    uint8_t *dst, size_t dst_cap,
    size_t *out_len, ori_level_t level
);
ori_status_t ori_lz4_block_decompress(
    const uint8_t *src, size_t src_len,
    uint8_t *dst, size_t dst_cap,
    size_t *out_len
);
size_t ori_lz4_frame_bound(size_t src_len);
ori_status_t ori_lz4_frame_compress(
    const uint8_t *src, size_t src_len,
    uint8_t *dst, size_t dst_cap,
    size_t *out_len, ori_level_t level, int num_threads
);
ori_status_t ori_lz4_frame_decompress_alloc(
    const uint8_t *src, size_t src_len,
    size_t expected_size_hint,
    uint8_t **out_buf, size_t *out_len, int num_threads
);

/* RFC 1951 DEFLATE & RFC 1952 GZIP */
size_t ori_deflate_bound(size_t src_len);
ori_status_t ori_deflate_compress(
    const uint8_t *src, size_t src_len,
    uint8_t *dst, size_t dst_cap,
    size_t *out_len, ori_level_t level
);
ori_status_t ori_deflate_compress_mt(
    const uint8_t *src, size_t src_len,
    uint8_t *dst, size_t dst_cap,
    size_t *out_len, ori_level_t level, int num_threads
);
ori_status_t ori_deflate_decompress_alloc(
    const uint8_t *src, size_t src_len,
    size_t expected_size_hint,
    uint8_t **out_buf, size_t *out_len
);
size_t ori_gzip_bound(size_t src_len);
ori_status_t ori_gzip_compress(
    const uint8_t *src, size_t src_len,
    uint8_t *dst, size_t dst_cap,
    size_t *out_len, ori_level_t level, int num_threads
);
ori_status_t ori_gzip_decompress_alloc(
    const uint8_t *src, size_t src_len,
    size_t expected_size_hint,
    uint8_t **out_buf, size_t *out_len
);

/* OriZ (LZ77 + repeat offsets + tANS/FSE + parallel blocks) */
size_t ori_oriz_bound(size_t src_len);
ori_status_t ori_oriz_compress_alloc(
    const uint8_t *src, size_t src_len,
    uint8_t **out_buf, size_t *out_len,
    ori_level_t level, int num_threads
);
ori_status_t ori_oriz_decompress_alloc(
    const uint8_t *src, size_t src_len,
    uint8_t **out_buf, size_t *out_len,
    int num_threads
);

/* OriBWT (SA-BWT + MTF + RLE-0 + Canonical Huffman parallel blocks) */
size_t ori_oribwt_bound(size_t src_len);
ori_status_t ori_oribwt_compress_alloc(
    const uint8_t *src, size_t src_len,
    uint8_t **out_buf, size_t *out_len,
    ori_level_t level, int num_threads
);
ori_status_t ori_oribwt_decompress_alloc(
    const uint8_t *src, size_t src_len,
    uint8_t **out_buf, size_t *out_len,
    int num_threads
);

/* Clean-Room Snappy Framing + Block (ARM64 Hardware CRC32C) */
ori_status_t ori_snappy_frame_compress_alloc(
    const uint8_t *src, size_t src_len,
    uint8_t **out_buf, size_t *out_len,
    int num_threads
);
ori_status_t ori_snappy_frame_decompress_alloc(
    const uint8_t *src, size_t src_len,
    uint8_t **out_buf, size_t *out_len
);

/* Clean-Room LZIP v1 ("LZIP") + LZMA1 Range-Coded Codec */
ori_status_t ori_lzip_compress_alloc(
    const uint8_t *src, size_t src_len,
    uint8_t **out_buf, size_t *out_len,
    ori_level_t level
);
ori_status_t ori_lzip_decompress_alloc(
    const uint8_t *src, size_t src_len,
    uint8_t **out_buf, size_t *out_len
);

#ifdef __cplusplus
}
#endif

#endif /* ORIPACK_CORE_H */
