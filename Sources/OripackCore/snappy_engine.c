#include "ori_internal.h"

/* =========================================================================
 * Clean-Room C17 + ARM64 CRC32C Snappy Framing & Block Codec
 * Spec: Google Snappy Block Format + Snappy Framing Format (0xFF 06 00 00 sNaPpY)
 * Zero third-party libraries.
 * ========================================================================= */

#define SNAPPY_MAX_CHUNK 65536U
#define SNAPPY_HASH_BITS 14
#define SNAPPY_HASH_SIZE (1U << SNAPPY_HASH_BITS)

static uint32_t ori_crc32c(const uint8_t *data, size_t len) {
    uint32_t crc = 0xFFFFFFFFU;
    size_t i = 0;
#if ORI_ARM64
    while (i + 8 <= len) {
        crc = __crc32cd(crc, ori_read64(data + i));
        i += 8;
    }
    while (i < len) {
        crc = __crc32cb(crc, data[i++]);
    }
#else
    for (; i < len; i++) {
        crc ^= data[i];
        for (int b = 0; b < 8; b++) {
            crc = (crc >> 1) ^ (0x82F63B78U & (uint32_t)(-(int32_t)(crc & 1U)));
        }
    }
#endif
    return ~crc;
}

static inline uint32_t snappy_mask_crc32c(uint32_t crc) {
    return ((crc >> 15) | (crc << 17)) + 0xA282EAD8U;
}

static inline uint8_t *snappy_put_varint(uint8_t *op, uint32_t v) {
    while (v >= 0x80U) {
        *op++ = (uint8_t)((v & 0x7FU) | 0x80U);
        v >>= 7;
    }
    *op++ = (uint8_t)v;
    return op;
}

static inline int snappy_get_varint(const uint8_t **ip, const uint8_t *iend, uint32_t *out) {
    uint32_t result = 0;
    int shift = 0;
    while (*ip < iend && shift < 35) {
        uint8_t b = *(*ip)++;
        result |= (uint32_t)(b & 0x7FU) << shift;
        if ((b & 0x80U) == 0) {
            *out = result;
            return 1;
        }
        shift += 7;
    }
    return 0;
}

static inline uint8_t *snappy_emit_literal(uint8_t *op, const uint8_t *lit, size_t len) {
    size_t n = len - 1;
    if (n < 60) {
        *op++ = (uint8_t)(n << 2);
    } else if (n < 256) {
        *op++ = (uint8_t)(60 << 2);
        *op++ = (uint8_t)n;
    } else if (n < 65536) {
        *op++ = (uint8_t)(61 << 2);
        ori_write16(op, (uint16_t)n);
        op += 2;
    } else if (n < (1U << 24)) {
        *op++ = (uint8_t)(62 << 2);
        op[0] = (uint8_t)(n & 0xFFU);
        op[1] = (uint8_t)((n >> 8) & 0xFFU);
        op[2] = (uint8_t)((n >> 16) & 0xFFU);
        op += 3;
    } else {
        *op++ = (uint8_t)(63 << 2);
        ori_write32(op, (uint32_t)n);
        op += 4;
    }
    memcpy(op, lit, len);
    return op + len;
}

static inline uint8_t *snappy_emit_copy(uint8_t *op, size_t offset, size_t len) {
    while (len >= 68) {
        *op++ = (uint8_t)(((64 - 1) << 2) | 2);
        ori_write16(op, (uint16_t)offset);
        op += 2;
        len -= 64;
    }
    if (len > 64) {
        *op++ = (uint8_t)(((60 - 1) << 2) | 2);
        ori_write16(op, (uint16_t)offset);
        op += 2;
        len -= 60;
    }
    if (len < 12 && offset < 2048) {
        *op++ = (uint8_t)(((offset >> 8) << 5) | ((len - 4) << 2) | 1);
        *op++ = (uint8_t)(offset & 0xFFU);
    } else {
        *op++ = (uint8_t)(((len - 1) << 2) | 2);
        ori_write16(op, (uint16_t)offset);
        op += 2;
    }
    return op;
}

static size_t snappy_block_bound(size_t src_len) {
    return 32 + src_len + src_len / 6;
}

static size_t snappy_block_compress(const uint8_t *src, size_t src_len, uint8_t *dst) {
    uint8_t *op = snappy_put_varint(dst, (uint32_t)src_len);
    if (src_len == 0) return (size_t)(op - dst);
    if (src_len < 16) {
        op = snappy_emit_literal(op, src, src_len);
        return (size_t)(op - dst);
    }

    uint16_t table[SNAPPY_HASH_SIZE];
    memset(table, 0, sizeof(table));

    const uint8_t *ip = src + 1;
    const uint8_t *anchor = src;
    const uint8_t *iend = src + src_len;
    const uint8_t *ilimit = iend - 15;

    while (ip < ilimit) {
        uint32_t skip = 32;
        const uint8_t *next_ip = ip;
        const uint8_t *candidate = NULL;
        while (1) {
            ip = next_ip;
            uint32_t step = skip >> 5;
            next_ip = ip + step;
            skip += step;
            if (next_ip > ilimit) goto emit_remainder;
            uint32_t v = ori_read32(ip);
            uint32_t h = (v * 0x1E35A7BDU) >> (32 - SNAPPY_HASH_BITS);
            candidate = src + table[h];
            table[h] = (uint16_t)(ip - src);
            if (candidate < ip && ori_read32(candidate) == v) {
                break;
            }
        }

        if (ip > anchor) {
            op = snappy_emit_literal(op, anchor, (size_t)(ip - anchor));
        }

        while (1) {
            size_t offset = (size_t)(ip - candidate);
            size_t matched = 4 + ori_match_len(candidate + 4, ip + 4, iend);
            op = snappy_emit_copy(op, offset, matched);
            ip += matched;
            anchor = ip;
            if (ip >= ilimit) goto emit_remainder;

            uint32_t prev_h = (ori_read32(ip - 1) * 0x1E35A7BDU) >> (32 - SNAPPY_HASH_BITS);
            table[prev_h] = (uint16_t)((ip - 1) - src);
            uint32_t cur_v = ori_read32(ip);
            uint32_t cur_h = (cur_v * 0x1E35A7BDU) >> (32 - SNAPPY_HASH_BITS);
            candidate = src + table[cur_h];
            table[cur_h] = (uint16_t)(ip - src);
            if (!(candidate < ip && ori_read32(candidate) == cur_v)) {
                ip++;
                break;
            }
        }
    }

emit_remainder:
    if (anchor < iend) {
        op = snappy_emit_literal(op, anchor, (size_t)(iend - anchor));
    }
    return (size_t)(op - dst);
}

static ori_status_t snappy_block_decompress(
    const uint8_t *src, size_t src_len,
    uint8_t *dst, size_t dst_cap, size_t *out_len
) {
    const uint8_t *ip = src;
    const uint8_t *iend = src + src_len;
    uint32_t expected = 0;
    if (!snappy_get_varint(&ip, iend, &expected)) return ORI_ERR_CORRUPT_DATA;
    if (expected > dst_cap) return ORI_ERR_OUTPUT_TOO_SMALL;

    uint8_t *op = dst;
    uint8_t *oend = dst + expected;

    while (ip < iend) {
        uint8_t tag = *ip++;
        uint8_t type = tag & 0x03U;
        if (type == 0) {
            size_t len = (size_t)(tag >> 2);
            if (len >= 60) {
                size_t extra = len - 59;
                if ((size_t)(iend - ip) < extra) return ORI_ERR_CORRUPT_DATA;
                len = 0;
                for (size_t i = 0; i < extra; i++) {
                    len |= (size_t)(*ip++) << (8 * i);
                }
            }
            len += 1;
            if ((size_t)(iend - ip) < len || (size_t)(oend - op) < len) return ORI_ERR_CORRUPT_DATA;
            memcpy(op, ip, len);
            ip += len;
            op += len;
        } else {
            size_t len = 0;
            size_t offset = 0;
            if (type == 1) {
                if (ip >= iend) return ORI_ERR_CORRUPT_DATA;
                len = ((size_t)(tag >> 2) & 0x07U) + 4;
                offset = (((size_t)(tag >> 5)) << 8) | (size_t)(*ip++);
            } else if (type == 2) {
                if (ip + 2 > iend) return ORI_ERR_CORRUPT_DATA;
                len = (size_t)(tag >> 2) + 1;
                offset = ori_read16(ip);
                ip += 2;
            } else {
                if (ip + 4 > iend) return ORI_ERR_CORRUPT_DATA;
                len = (size_t)(tag >> 2) + 1;
                offset = ori_read32(ip);
                ip += 4;
            }
            if (offset == 0 || offset > (size_t)(op - dst) || (size_t)(oend - op) < len) {
                return ORI_ERR_CORRUPT_DATA;
            }
            const uint8_t *ref = op - offset;
            if (offset >= len) {
                memcpy(op, ref, len);
                op += len;
            } else {
                for (size_t i = 0; i < len; i++) {
                    *op++ = *ref++;
                }
            }
        }
    }

    if (op != oend) return ORI_ERR_CORRUPT_DATA;
    *out_len = expected;
    return ORI_OK;
}

typedef struct {
    const uint8_t *src;
    size_t src_len;
    size_t num_chunks;
    uint8_t **bufs;
    size_t *lens;
    ori_atomic_status_t status;
} snappy_par_ctx_t;

static void snappy_par_worker(size_t idx, void *vctx) {
    snappy_par_ctx_t *ctx = (snappy_par_ctx_t *)vctx;
    size_t off = idx * SNAPPY_MAX_CHUNK;
    size_t len = ctx->src_len - off;
    if (len > SNAPPY_MAX_CHUNK) len = SNAPPY_MAX_CHUNK;

    const uint8_t *chunk = ctx->src + off;
    uint32_t masked_crc = snappy_mask_crc32c(ori_crc32c(chunk, len));

    size_t bound = snappy_block_bound(len);
    uint8_t *buf = (uint8_t *)malloc(8 + bound);
    if (!buf) {
        ori_status_record(&ctx->status, ORI_ERR_ALLOC);
        return;
    }

    size_t clen = snappy_block_compress(chunk, len, buf + 8);
    if (clen < len) {
        /* 0x00 = Compressed data chunk */
        size_t payload_len = 4 + clen;
        buf[0] = 0x00;
        buf[1] = (uint8_t)(payload_len & 0xFFU);
        buf[2] = (uint8_t)((payload_len >> 8) & 0xFFU);
        buf[3] = (uint8_t)((payload_len >> 16) & 0xFFU);
        ori_write32(buf + 4, masked_crc);
        ctx->bufs[idx] = buf;
        ctx->lens[idx] = 4 + payload_len;
    } else {
        /* 0x01 = Uncompressed data chunk */
        size_t payload_len = 4 + len;
        buf[0] = 0x01;
        buf[1] = (uint8_t)(payload_len & 0xFFU);
        buf[2] = (uint8_t)((payload_len >> 8) & 0xFFU);
        buf[3] = (uint8_t)((payload_len >> 16) & 0xFFU);
        ori_write32(buf + 4, masked_crc);
        memcpy(buf + 8, chunk, len);
        ctx->bufs[idx] = buf;
        ctx->lens[idx] = 4 + payload_len;
    }
}

ori_status_t ori_snappy_frame_compress_alloc(
    const uint8_t *src, size_t src_len,
    uint8_t **out_buf, size_t *out_len,
    int num_threads
) {
    if ((!src && src_len > 0) || !out_buf || !out_len) return ORI_ERR_INVALID_ARG;
    *out_buf = NULL;
    *out_len = 0;

    static const uint8_t stream_id[10] = {
        0xFF, 0x06, 0x00, 0x00, 's', 'N', 'a', 'P', 'p', 'Y'
    };

    if (src_len == 0) {
        uint8_t *out = (uint8_t *)malloc(10);
        if (!out) return ORI_ERR_ALLOC;
        memcpy(out, stream_id, 10);
        *out_buf = out;
        *out_len = 10;
        return ORI_OK;
    }

    size_t num_chunks = (src_len + SNAPPY_MAX_CHUNK - 1) / SNAPPY_MAX_CHUNK;
    uint8_t **bufs = (uint8_t **)calloc(num_chunks, sizeof(uint8_t *));
    size_t *lens = (size_t *)calloc(num_chunks, sizeof(size_t));
    if (!bufs || !lens) {
        free(bufs); free(lens);
        return ORI_ERR_ALLOC;
    }

    int threads = (num_threads <= 0) ? ori_default_thread_count() : num_threads;
    snappy_par_ctx_t ctx = {
        .src = src,
        .src_len = src_len,
        .num_chunks = num_chunks,
        .bufs = bufs,
        .lens = lens,
        .status = ORI_OK
    };
    ori_pool_parallel_for(num_chunks, threads, snappy_par_worker, &ctx);

    ori_status_t st = ori_status_load(&ctx.status);
    if (st != ORI_OK) {
        for (size_t i = 0; i < num_chunks; i++) free(bufs[i]);
        free(bufs); free(lens);
        return st;
    }

    size_t total = 10;
    for (size_t i = 0; i < num_chunks; i++) total += lens[i];

    uint8_t *out = (uint8_t *)malloc(total);
    if (!out) {
        for (size_t i = 0; i < num_chunks; i++) free(bufs[i]);
        free(bufs); free(lens);
        return ORI_ERR_ALLOC;
    }

    memcpy(out, stream_id, 10);
    size_t pos = 10;
    for (size_t i = 0; i < num_chunks; i++) {
        memcpy(out + pos, bufs[i], lens[i]);
        pos += lens[i];
        free(bufs[i]);
    }
    free(bufs);
    free(lens);

    *out_buf = out;
    *out_len = total;
    return ORI_OK;
}

ori_status_t ori_snappy_frame_decompress_alloc(
    const uint8_t *src, size_t src_len,
    uint8_t **out_buf, size_t *out_len
) {
    if (!src || !out_buf || !out_len || src_len < 10) return ORI_ERR_INVALID_ARG;
    *out_buf = NULL;
    *out_len = 0;

    static const uint8_t stream_id[10] = {
        0xFF, 0x06, 0x00, 0x00, 's', 'N', 'a', 'P', 'p', 'Y'
    };
    if (memcmp(src, stream_id, 10) != 0) return ORI_ERR_CORRUPT_DATA;

    if (src_len > (SIZE_MAX - 65536U) / 2U) return ORI_ERR_INVALID_ARG;
    size_t cap = src_len * 2 + 65536;
    uint8_t *dst = (uint8_t *)malloc(cap);
    if (!dst) return ORI_ERR_ALLOC;
    size_t out_pos = 0;

    const uint8_t *ip = src + 10;
    const uint8_t *iend = src + src_len;

    while (ip < iend) {
        if (ip + 4 > iend) { free(dst); return ORI_ERR_CORRUPT_DATA; }
        uint8_t chunk_type = ip[0];
        size_t chunk_len = (size_t)ip[1] | ((size_t)ip[2] << 8) | ((size_t)ip[3] << 16);
        ip += 4;
        if ((size_t)(iend - ip) < chunk_len) { free(dst); return ORI_ERR_CORRUPT_DATA; }

        if (chunk_type == 0xFF) {
            if (chunk_len != 6 || memcmp(ip, "sNaPpY", 6) != 0) { free(dst); return ORI_ERR_CORRUPT_DATA; }
            ip += chunk_len;
            continue;
        }
        if (chunk_type >= 0x80 && chunk_type <= 0xFD) {
            /* Skippable chunk */
            ip += chunk_len;
            continue;
        }
        if (chunk_type == 0x00 || chunk_type == 0x01) {
            if (chunk_len < 4) { free(dst); return ORI_ERR_CORRUPT_DATA; }
            uint32_t expected_crc = ori_read32(ip);
            const uint8_t *payload = ip + 4;
            size_t payload_len = chunk_len - 4;
            ip += chunk_len;

            if (out_pos + SNAPPY_MAX_CHUNK > cap) {
                size_t new_cap = cap * 2;
                if (new_cap < out_pos + SNAPPY_MAX_CHUNK) new_cap = out_pos + SNAPPY_MAX_CHUNK;
                uint8_t *nd = (uint8_t *)realloc(dst, new_cap);
                if (!nd) { free(dst); return ORI_ERR_ALLOC; }
                dst = nd;
                cap = new_cap;
            }

            size_t decoded_len = 0;
            if (chunk_type == 0x01) {
                if (payload_len > SNAPPY_MAX_CHUNK) { free(dst); return ORI_ERR_CORRUPT_DATA; }
                memcpy(dst + out_pos, payload, payload_len);
                decoded_len = payload_len;
            } else {
                ori_status_t st = snappy_block_decompress(
                    payload, payload_len, dst + out_pos, SNAPPY_MAX_CHUNK, &decoded_len
                );
                if (st != ORI_OK) { free(dst); return st; }
            }

            uint32_t actual_crc = snappy_mask_crc32c(ori_crc32c(dst + out_pos, decoded_len));
            if (actual_crc != expected_crc) {
                free(dst);
                return ORI_ERR_CHECKSUM_MISMATCH;
            }
            out_pos += decoded_len;
        } else {
            free(dst);
            return ORI_ERR_UNSUPPORTED;
        }
    }

    *out_buf = dst;
    *out_len = out_pos;
    return ORI_OK;
}
