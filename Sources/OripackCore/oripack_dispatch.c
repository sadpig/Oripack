#include "ori_internal.h"

/* =========================================================================
 * Unified Oripack Core Dispatch + Parallel Block Framing ("ORPB" v1)
 * ========================================================================= */

#define ORPB_MAGIC   0x4250524FU /* "ORPB" LE */
#define ORPB_VERSION 1U

void ori_free(void *ptr) {
    free(ptr);
}

size_t ori_compress_bound(ori_codec_t codec, size_t src_len) {
    switch (codec) {
        case ORI_CODEC_LZ4:       return ori_lz4_frame_bound(src_len);
        case ORI_CODEC_LZ4_BLOCK: return ori_lz4_block_bound(src_len);
        case ORI_CODEC_DEFLATE:   return ori_deflate_bound(src_len);
        case ORI_CODEC_GZIP:      return ori_gzip_bound(src_len);
        case ORI_CODEC_ORIZ:      return ori_oriz_bound(src_len);
        case ORI_CODEC_ORIBWT:    return ori_oribwt_bound(src_len);
        default:                  return src_len + 1024U;
    }
}

ori_status_t ori_compress_alloc(
    ori_codec_t codec,
    ori_level_t level,
    const uint8_t *src,
    size_t src_len,
    uint8_t **out_buf,
    size_t *out_len,
    int num_threads
) {
    if ((!src && src_len > 0) || !out_buf || !out_len) {
        return ORI_ERR_INVALID_ARG;
    }
    *out_buf = NULL;
    *out_len = 0;

    switch (codec) {
        case ORI_CODEC_ORIZ:
            return ori_oriz_compress_alloc(src, src_len, out_buf, out_len, level, num_threads);
        case ORI_CODEC_ORIBWT:
            return ori_oribwt_compress_alloc(src, src_len, out_buf, out_len, level, num_threads);
        case ORI_CODEC_LZ4:
        case ORI_CODEC_LZ4_BLOCK:
        case ORI_CODEC_DEFLATE:
        case ORI_CODEC_GZIP: {
            size_t bound = ori_compress_bound(codec, src_len);
            uint8_t *buf = (uint8_t *)malloc(bound > 0 ? bound : 1);
            if (!buf) return ORI_ERR_ALLOC;
            size_t clen = 0;
            ori_status_t st = ori_compress(codec, level, src, src_len, buf, bound, &clen, num_threads);
            if (st != ORI_OK) {
                free(buf);
                return st;
            }
            *out_buf = buf;
            *out_len = clen;
            return ORI_OK;
        }
        default:
            return ORI_ERR_UNSUPPORTED;
    }
}

ori_status_t ori_compress(
    ori_codec_t codec,
    ori_level_t level,
    const uint8_t *src,
    size_t src_len,
    uint8_t *dst,
    size_t dst_cap,
    size_t *out_len,
    int num_threads
) {
    if ((!src && src_len > 0) || !dst || !out_len) {
        return ORI_ERR_INVALID_ARG;
    }

    switch (codec) {
        case ORI_CODEC_LZ4:
            return ori_lz4_frame_compress(src, src_len, dst, dst_cap, out_len, level, num_threads);
        case ORI_CODEC_LZ4_BLOCK:
            return ori_lz4_block_compress(src, src_len, dst, dst_cap, out_len, level);
        case ORI_CODEC_DEFLATE:
            return ori_deflate_compress_mt(src, src_len, dst, dst_cap, out_len, level, num_threads);
        case ORI_CODEC_GZIP:
            return ori_gzip_compress(src, src_len, dst, dst_cap, out_len, level, num_threads);
        case ORI_CODEC_ORIZ:
        case ORI_CODEC_ORIBWT: {
            uint8_t *tmp = NULL;
            size_t tlen = 0;
            ori_status_t st = (codec == ORI_CODEC_ORIZ)
                ? ori_oriz_compress_alloc(src, src_len, &tmp, &tlen, level, num_threads)
                : ori_oribwt_compress_alloc(src, src_len, &tmp, &tlen, level, num_threads);
            if (st != ORI_OK) return st;
            if (tlen > dst_cap) {
                free(tmp);
                return ORI_ERR_OUTPUT_TOO_SMALL;
            }
            if (tlen > 0) memcpy(dst, tmp, tlen);
            free(tmp);
            *out_len = tlen;
            return ORI_OK;
        }
        default:
            return ORI_ERR_UNSUPPORTED;
    }
}

ori_status_t ori_decompress_alloc(
    ori_codec_t codec,
    const uint8_t *src,
    size_t src_len,
    size_t expected_size_hint,
    uint8_t **out_buf,
    size_t *out_len,
    int num_threads
) {
    if ((!src && src_len > 0) || !out_buf || !out_len) {
        return ORI_ERR_INVALID_ARG;
    }
    *out_buf = NULL;
    *out_len = 0;

    switch (codec) {
        case ORI_CODEC_LZ4:
            return ori_lz4_frame_decompress_alloc(src, src_len, expected_size_hint, out_buf, out_len, num_threads);
        case ORI_CODEC_LZ4_BLOCK: {
            size_t cap = expected_size_hint > 0 ? expected_size_hint : (src_len * 4 + 256);
            for (int attempt = 0; attempt < 6; attempt++) {
                uint8_t *buf = (uint8_t *)malloc(cap + 32);
                if (!buf) return ORI_ERR_ALLOC;
                size_t dlen = 0;
                ori_status_t st = ori_lz4_block_decompress(src, src_len, buf, cap, &dlen);
                if (st == ORI_OK) {
                    *out_buf = buf;
                    *out_len = dlen;
                    return ORI_OK;
                }
                free(buf);
                if (st != ORI_ERR_OUTPUT_TOO_SMALL) return st;
                cap *= 4;
            }
            return ORI_ERR_OUTPUT_TOO_SMALL;
        }
        case ORI_CODEC_DEFLATE:
            return ori_deflate_decompress_alloc(src, src_len, expected_size_hint, out_buf, out_len);
        case ORI_CODEC_GZIP:
            return ori_gzip_decompress_alloc(src, src_len, expected_size_hint, out_buf, out_len);
        case ORI_CODEC_ORIZ:
            return ori_oriz_decompress_alloc(src, src_len, out_buf, out_len, num_threads);
        case ORI_CODEC_ORIBWT:
            return ori_oribwt_decompress_alloc(src, src_len, out_buf, out_len, num_threads);
        default:
            return ORI_ERR_UNSUPPORTED;
    }
}

ori_status_t ori_decompress(
    ori_codec_t codec,
    const uint8_t *src,
    size_t src_len,
    uint8_t *dst,
    size_t dst_cap,
    size_t *out_len,
    int num_threads
) {
    if ((!src && src_len > 0) || (!dst && dst_cap > 0) || !out_len) {
        return ORI_ERR_INVALID_ARG;
    }

    if (codec == ORI_CODEC_LZ4_BLOCK) {
        return ori_lz4_block_decompress(src, src_len, dst, dst_cap, out_len);
    }

    uint8_t *tmp = NULL;
    size_t tlen = 0;
    ori_status_t st = ori_decompress_alloc(codec, src, src_len, dst_cap, &tmp, &tlen, num_threads);
    if (st != ORI_OK) return st;
    if (tlen > dst_cap) {
        free(tmp);
        return ORI_ERR_OUTPUT_TOO_SMALL;
    }
    if (tlen > 0) memcpy(dst, tmp, tlen);
    free(tmp);
    *out_len = tlen;
    return ORI_OK;
}

/* =========================================================================
 * Parallel Block Framing ("ORPB" v1) — wraps ANY ori_codec_t into
 * independent parallel blocks with upfront block directory & XXH64 checksum.
 * Header (36 bytes):
 *   0.. 3: Magic "ORPB"
 *   4.. 5: version (u16=1)
 *   6.. 7: codec (u16)
 *   8..15: original_size (u64)
 *  16..19: block_size (u32)
 *  20..23: num_blocks (u32)
 *  24..31: content_xxh64 (u64)
 *  32..35: reserved (u32=0)
 * Block directory: num_blocks * 8 bytes (comp_size: u32, raw_size: u32)
 *   (if comp_size == raw_size and bit 31 set: stored raw)
 * ========================================================================= */

typedef struct {
    ori_codec_t codec;
    ori_level_t level;
    const uint8_t *src;
    size_t src_len;
    size_t block_size;
    uint8_t **bufs;
    uint32_t *clens;
    uint32_t *rlens;
    int *is_raw;
    ori_atomic_status_t status;
} orpb_comp_ctx_t;

static void orpb_comp_worker(size_t idx, void *vctx) {
    orpb_comp_ctx_t *ctx = (orpb_comp_ctx_t *)vctx;
    size_t off = idx * ctx->block_size;
    size_t len = ctx->src_len - off;
    if (len > ctx->block_size) len = ctx->block_size;
    ctx->rlens[idx] = (uint32_t)len;

    uint8_t *cbuf = NULL;
    size_t clen = 0;
    /* Compress each block single-threaded since blocks are already parallelized */
    ori_status_t st = ori_compress_alloc(ctx->codec, ctx->level, ctx->src + off, len, &cbuf, &clen, 1);
    if (st != ORI_OK) {
        free(cbuf);
        ori_status_record(&ctx->status, st);
        return;
    }

    if (clen >= len) {
        free(cbuf);
        ctx->bufs[idx] = NULL;
        ctx->clens[idx] = (uint32_t)len;
        ctx->is_raw[idx] = 1;
    } else {
        ctx->bufs[idx] = cbuf;
        ctx->clens[idx] = (uint32_t)clen;
        ctx->is_raw[idx] = 0;
    }
}

ori_status_t ori_parallel_block_compress_alloc(
    ori_codec_t codec,
    ori_level_t level,
    const uint8_t *src,
    size_t src_len,
    size_t block_size,
    int num_threads,
    uint8_t **out_buf,
    size_t *out_len
) {
    if ((!src && src_len > 0) || !out_buf || !out_len) {
        return ORI_ERR_INVALID_ARG;
    }
    *out_buf = NULL;
    *out_len = 0;

    if (block_size < 4096U) block_size = 4096U;
    if (block_size > 16U * 1024U * 1024U) block_size = 16U * 1024U * 1024U;
    int threads = (num_threads <= 0) ? ori_default_thread_count() : num_threads;

    uint64_t hash = ori_xxh64(src, src_len, 0);

    if (src_len == 0) {
        uint8_t *dst = (uint8_t *)malloc(36);
        if (!dst) return ORI_ERR_ALLOC;
        ori_write32(dst, ORPB_MAGIC);
        ori_write16(dst + 4, ORPB_VERSION);
        ori_write16(dst + 6, (uint16_t)codec);
        ori_write64(dst + 8, 0);
        ori_write32(dst + 16, (uint32_t)block_size);
        ori_write32(dst + 20, 0);
        ori_write64(dst + 24, hash);
        ori_write32(dst + 32, 0);
        *out_buf = dst;
        *out_len = 36;
        return ORI_OK;
    }

    size_t num_blocks = (src_len + block_size - 1) / block_size;
    uint8_t **bufs = (uint8_t **)calloc(num_blocks, sizeof(uint8_t *));
    uint32_t *clens = (uint32_t *)calloc(num_blocks, sizeof(uint32_t));
    uint32_t *rlens = (uint32_t *)calloc(num_blocks, sizeof(uint32_t));
    int *is_raw = (int *)calloc(num_blocks, sizeof(int));
    if (!bufs || !clens || !rlens || !is_raw) {
        free(bufs); free(clens); free(rlens); free(is_raw);
        return ORI_ERR_ALLOC;
    }

    orpb_comp_ctx_t ctx = {
        .codec = codec,
        .level = level,
        .src = src,
        .src_len = src_len,
        .block_size = block_size,
        .bufs = bufs,
        .clens = clens,
        .rlens = rlens,
        .is_raw = is_raw,
        .status = ORI_OK
    };
    ori_pool_parallel_for(num_blocks, threads, orpb_comp_worker, &ctx);

    ori_status_t st = ori_status_load(&ctx.status);
    size_t payload_total = 0;
    if (st == ORI_OK) {
        for (size_t i = 0; i < num_blocks; i++) payload_total += clens[i];
    }

    size_t header_total = 36U + num_blocks * 8U;
    uint8_t *dst = NULL;
    if (st == ORI_OK) {
        dst = (uint8_t *)malloc(header_total + payload_total);
        if (!dst) {
            st = ORI_ERR_ALLOC;
        } else {
            ori_write32(dst, ORPB_MAGIC);
            ori_write16(dst + 4, ORPB_VERSION);
            ori_write16(dst + 6, (uint16_t)codec);
            ori_write64(dst + 8, (uint64_t)src_len);
            ori_write32(dst + 16, (uint32_t)block_size);
            ori_write32(dst + 20, (uint32_t)num_blocks);
            ori_write64(dst + 24, hash);
            ori_write32(dst + 32, 0);

            uint8_t *dir = dst + 36;
            uint8_t *op = dst + header_total;
            for (size_t i = 0; i < num_blocks; i++) {
                uint32_t encoded_clen = clens[i] | (is_raw[i] ? 0x80000000U : 0U);
                ori_write32(dir + i * 8, encoded_clen);
                ori_write32(dir + i * 8 + 4, rlens[i]);
                if (is_raw[i]) {
                    memcpy(op, src + i * block_size, clens[i]);
                } else {
                    memcpy(op, bufs[i], clens[i]);
                }
                op += clens[i];
            }
        }
    }

    for (size_t i = 0; i < num_blocks; i++) free(bufs[i]);
    free(bufs); free(clens); free(rlens); free(is_raw);

    if (st != ORI_OK) {
        free(dst);
        return st;
    }
    *out_buf = dst;
    *out_len = header_total + payload_total;
    return ORI_OK;
}

typedef struct {
    ori_codec_t codec;
    const uint8_t *src;
    uint8_t *dst;
    const size_t *in_offs;
    const uint32_t *in_lens;
    const int *is_raw;
    const size_t *out_offs;
    const uint32_t *out_lens;
    ori_atomic_status_t status;
} orpb_dec_ctx_t;

static void orpb_dec_worker(size_t idx, void *vctx) {
    orpb_dec_ctx_t *ctx = (orpb_dec_ctx_t *)vctx;
    if (ctx->is_raw[idx]) {
        memcpy(ctx->dst + ctx->out_offs[idx], ctx->src + ctx->in_offs[idx], ctx->out_lens[idx]);
        return;
    }
    size_t dlen = 0;
    ori_status_t st = ori_decompress(
        ctx->codec,
        ctx->src + ctx->in_offs[idx],
        ctx->in_lens[idx],
        ctx->dst + ctx->out_offs[idx],
        ctx->out_lens[idx],
        &dlen,
        1
    );
    if (st != ORI_OK || dlen != ctx->out_lens[idx]) {
        ori_status_record(&ctx->status, (st != ORI_OK) ? st : ORI_ERR_CORRUPT_DATA);
    }
}

ori_status_t ori_parallel_block_decompress_alloc(
    const uint8_t *src,
    size_t src_len,
    int num_threads,
    uint8_t **out_buf,
    size_t *out_len,
    ori_codec_t *out_codec
) {
    if (!src || !out_buf || !out_len || src_len < 36) {
        return ORI_ERR_INVALID_ARG;
    }
    *out_buf = NULL;
    *out_len = 0;

    if (ori_read32(src) != ORPB_MAGIC) return ORI_ERR_CORRUPT_DATA;
    if (ori_read16(src + 4) != ORPB_VERSION) return ORI_ERR_UNSUPPORTED;

    ori_codec_t codec = (ori_codec_t)ori_read16(src + 6);
    uint64_t orig_size = ori_read64(src + 8);
    uint32_t num_blocks = ori_read32(src + 20);
    uint64_t exp_hash = ori_read64(src + 24);

    if (out_codec) *out_codec = codec;

    if (orig_size == 0) {
        if (num_blocks != 0) return ORI_ERR_CORRUPT_DATA;
        if (ori_xxh64(NULL, 0, 0) != exp_hash) return ORI_ERR_CHECKSUM_MISMATCH;
        *out_buf = NULL;
        *out_len = 0;
        return ORI_OK;
    }

    size_t dir_bytes = (size_t)num_blocks * 8U;
    if (num_blocks == 0 || src_len < 36U + dir_bytes) {
        return ORI_ERR_CORRUPT_DATA;
    }

    size_t *in_offs   = (size_t *)malloc(num_blocks * sizeof(size_t));
    uint32_t *in_lens = (uint32_t *)malloc(num_blocks * sizeof(uint32_t));
    int *is_raw       = (int *)malloc(num_blocks * sizeof(int));
    size_t *out_offs  = (size_t *)malloc(num_blocks * sizeof(size_t));
    uint32_t *out_lens = (uint32_t *)malloc(num_blocks * sizeof(uint32_t));
    if (!in_offs || !in_lens || !is_raw || !out_offs || !out_lens) {
        free(in_offs); free(in_lens); free(is_raw); free(out_offs); free(out_lens);
        return ORI_ERR_ALLOC;
    }

    const uint8_t *dir = src + 36;
    size_t cur_in = 36U + dir_bytes;
    size_t cur_out = 0;
    for (uint32_t i = 0; i < num_blocks; i++) {
        uint32_t enc = ori_read32(dir + (size_t)i * 8);
        uint32_t rlen = ori_read32(dir + (size_t)i * 8 + 4);
        int raw = (enc & 0x80000000U) != 0;
        uint32_t clen = enc & 0x7FFFFFFFU;
        if ((raw && clen != rlen) || cur_in + clen > src_len || cur_out + rlen > orig_size) {
            free(in_offs); free(in_lens); free(is_raw); free(out_offs); free(out_lens);
            return ORI_ERR_CORRUPT_DATA;
        }
        in_offs[i] = cur_in;
        in_lens[i] = clen;
        is_raw[i] = raw;
        out_offs[i] = cur_out;
        out_lens[i] = rlen;
        cur_in += clen;
        cur_out += rlen;
    }

    if (cur_out != orig_size) {
        free(in_offs); free(in_lens); free(is_raw); free(out_offs); free(out_lens);
        return ORI_ERR_CORRUPT_DATA;
    }

    uint8_t *dst = (uint8_t *)malloc((size_t)orig_size);
    if (!dst) {
        free(in_offs); free(in_lens); free(is_raw); free(out_offs); free(out_lens);
        return ORI_ERR_ALLOC;
    }

    int threads = (num_threads <= 0) ? ori_default_thread_count() : num_threads;
    orpb_dec_ctx_t ctx = {
        .codec = codec,
        .src = src,
        .dst = dst,
        .in_offs = in_offs,
        .in_lens = in_lens,
        .is_raw = is_raw,
        .out_offs = out_offs,
        .out_lens = out_lens,
        .status = ORI_OK
    };
    ori_pool_parallel_for(num_blocks, threads, orpb_dec_worker, &ctx);

    free(in_offs); free(in_lens); free(is_raw); free(out_offs); free(out_lens);

    ori_status_t dec_st = ori_status_load(&ctx.status);
    if (dec_st != ORI_OK) {
        free(dst);
        return dec_st;
    }

    if (ori_xxh64(dst, (size_t)orig_size, 0) != exp_hash) {
        free(dst);
        return ORI_ERR_CHECKSUM_MISMATCH;
    }

    *out_buf = dst;
    *out_len = (size_t)orig_size;
    return ORI_OK;
}
