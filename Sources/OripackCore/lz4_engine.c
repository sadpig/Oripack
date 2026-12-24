#include "ori_internal.h"

/* =========================================================================
 * Clean-Room Spec-Exact LZ4 Block + LZ4 Frame (Magic 0x184D2204)
 * - Fast compressor: 16K hash table + skip-strength acceleration + NEON match scan
 * - HC compressor (ORI_LEVEL_MAX): 32K hash + 64K chain table + lazy matching
 * - Decompressor: 64-bit / 16-byte NEON wild-copy fast path + strict bounds checks
 * - Frame format: spec-exact v1.6.5 with parallel independent blocks on multi-core
 * ========================================================================= */

#define LZ4_MINMATCH      4
#define LZ4_LASTLITERALS  5
#define LZ4_MFLIMIT       12
#define LZ4_MAX_OFFSET    65535U
#define LZ4_HASH_LOG      14
#define LZ4_HASH_SIZE     (1U << LZ4_HASH_LOG)
#define LZ4_HC_HASH_LOG   15
#define LZ4_HC_HASH_SIZE  (1U << LZ4_HC_HASH_LOG)
#define LZ4_HC_CHAIN_MASK 0xFFFFU

#define LZ4_FRAME_MAGIC       0x184D2204U
#define LZ4_SKIPPABLE_BASE    0x184D2A50U
#define LZ4_SKIPPABLE_MASK    0xFFFFFFF0U
#define LZ4_BLOCK_SIZE_1MB    (1U << 20)

ORI_ALWAYS_INLINE uint32_t lz4_hash4(uint32_t seq, int hash_log) {
    return (seq * 2654435761U) >> (32 - hash_log);
}

size_t ori_lz4_block_bound(size_t src_len) {
    return src_len + (src_len / 255U) + 16U;
}

static uint8_t *lz4_write_varint(uint8_t *op, uint8_t *oend, size_t len) {
    while (len >= 255U) {
        if (ORI_UNLIKELY(op >= oend)) return NULL;
        *op++ = 255U;
        len -= 255U;
    }
    if (ORI_UNLIKELY(op >= oend)) return NULL;
    *op++ = (uint8_t)len;
    return op;
}

static ori_status_t lz4_compress_fast(
    const uint8_t *src,
    size_t src_len,
    uint8_t *dst,
    size_t dst_cap,
    size_t *out_len,
    int accel
) {
    if (src_len == 0) {
        *out_len = 0;
        return ORI_OK;
    }

    uint8_t *op = dst;
    uint8_t *oend = dst + dst_cap;

    if (src_len < LZ4_MFLIMIT + 1) {
        /* Emit all bytes as a single literal sequence */
        if (ORI_UNLIKELY(op >= oend)) return ORI_ERR_OUTPUT_TOO_SMALL;
        if (src_len >= 15) {
            *op++ = 0xF0U;
            op = lz4_write_varint(op, oend, src_len - 15);
            if (!op) return ORI_ERR_OUTPUT_TOO_SMALL;
        } else {
            *op++ = (uint8_t)(src_len << 4);
        }
        if (ORI_UNLIKELY((size_t)(oend - op) < src_len)) return ORI_ERR_OUTPUT_TOO_SMALL;
        memcpy(op, src, src_len);
        op += src_len;
        *out_len = (size_t)(op - dst);
        return ORI_OK;
    }

    uint32_t table[LZ4_HASH_SIZE];
    memset(table, 0, sizeof(table));

    const uint8_t *ip = src;
    const uint8_t *anchor = src;
    const uint8_t *iend = src + src_len;
    const uint8_t *mflimit = iend - LZ4_MFLIMIT;
    const uint8_t *matchlimit = iend - LZ4_LASTLITERALS;

    /* Seed position 0 */
    table[lz4_hash4(ori_read32(ip), LZ4_HASH_LOG)] = 0;
    ip++;

    uint32_t skip_trigger = (uint32_t)(1U << (accel > 1 ? 5 : 6));

    for (;;) {
        const uint8_t *match = NULL;
        uint32_t step = 1;
        uint32_t search_match_nb = skip_trigger;

        /* Find a match */
        for (;;) {
            if (ORI_UNLIKELY(ip > mflimit)) {
                goto emit_last_literals;
            }
            uint32_t h = lz4_hash4(ori_read32(ip), LZ4_HASH_LOG);
            uint32_t pos = (uint32_t)(ip - src);
            uint32_t ref_pos = table[h];
            table[h] = pos;

            uint32_t dist = pos - ref_pos;
            if (dist > 0 && dist <= LZ4_MAX_OFFSET && ori_read32(src + ref_pos) == ori_read32(ip)) {
                match = src + ref_pos;
                break;
            }

            ip += step;
            step = search_match_nb >> 6;
            search_match_nb += (uint32_t)accel;
        }

        /* Extend match backwards while possible */
        while (ip > anchor && match > src && ip[-1] == match[-1]) {
            ip--;
            match--;
        }

        /* Encode literals + match */
        size_t lit_len = (size_t)(ip - anchor);
        if (ORI_UNLIKELY(op + 1 + (lit_len >> 8) + lit_len + 8 > oend)) {
            return ORI_ERR_OUTPUT_TOO_SMALL;
        }

        uint8_t *token = op++;
        if (lit_len >= 15) {
            *token = 0xF0U;
            op = lz4_write_varint(op, oend, lit_len - 15);
            if (!op) return ORI_ERR_OUTPUT_TOO_SMALL;
        } else {
            *token = (uint8_t)(lit_len << 4);
        }

        if (lit_len > 0) {
            if (ORI_LIKELY(op + lit_len + 16 <= oend && anchor + lit_len + 16 <= iend)) {
                ori_wildcopy16(op, anchor, op + lit_len);
                op += lit_len;
            } else {
                if (ORI_UNLIKELY((size_t)(oend - op) < lit_len)) return ORI_ERR_OUTPUT_TOO_SMALL;
                memcpy(op, anchor, lit_len);
                op += lit_len;
            }
        }

    encode_match:
        /* Offset (2-byte LE) */
        if (ORI_UNLIKELY(op + 2 > oend)) return ORI_ERR_OUTPUT_TOO_SMALL;
        ori_write16(op, (uint16_t)(ip - match));
        op += 2;

        /* Match length (beyond MINMATCH = 4) using ARM64 hybrid scalar+NEON scan */
        ip += LZ4_MINMATCH;
        match += LZ4_MINMATCH;
        size_t mlen_extra = ori_match_len(match, ip, matchlimit);
        ip += mlen_extra;

        if (mlen_extra >= 15) {
            *token |= 0x0FU;
            op = lz4_write_varint(op, oend, mlen_extra - 15);
            if (!op) return ORI_ERR_OUTPUT_TOO_SMALL;
        } else {
            *token |= (uint8_t)mlen_extra;
        }

        anchor = ip;
        if (ORI_UNLIKELY(ip > mflimit)) {
            break;
        }

        /* Fill hash table with position just before current ip */
        table[lz4_hash4(ori_read32(ip - 2), LZ4_HASH_LOG)] = (uint32_t)((ip - 2) - src);

        /* Immediately test next position for consecutive match */
        {
            uint32_t h = lz4_hash4(ori_read32(ip), LZ4_HASH_LOG);
            uint32_t pos = (uint32_t)(ip - src);
            uint32_t ref_pos = table[h];
            table[h] = pos;
            uint32_t dist = pos - ref_pos;
            if (dist > 0 && dist <= LZ4_MAX_OFFSET && ori_read32(src + ref_pos) == ori_read32(ip)) {
                if (ORI_UNLIKELY(op >= oend)) return ORI_ERR_OUTPUT_TOO_SMALL;
                token = op++;
                *token = 0;
                match = src + ref_pos;
                goto encode_match;
            }
        }
        ip++;
    }

emit_last_literals:
    {
        size_t last_lits = (size_t)(iend - anchor);
        if (ORI_UNLIKELY(op >= oend)) return ORI_ERR_OUTPUT_TOO_SMALL;
        if (last_lits >= 15) {
            *op++ = 0xF0U;
            op = lz4_write_varint(op, oend, last_lits - 15);
            if (!op) return ORI_ERR_OUTPUT_TOO_SMALL;
        } else {
            *op++ = (uint8_t)(last_lits << 4);
        }
        if (ORI_UNLIKELY((size_t)(oend - op) < last_lits)) return ORI_ERR_OUTPUT_TOO_SMALL;
        if (last_lits > 0) {
            memcpy(op, anchor, last_lits);
            op += last_lits;
        }
    }

    *out_len = (size_t)(op - dst);
    return ORI_OK;
}

/* HC mode (ORI_LEVEL_MAX): hash-chain + lazy matching */
static ori_status_t lz4_compress_hc(
    const uint8_t *src,
    size_t src_len,
    uint8_t *dst,
    size_t dst_cap,
    size_t *out_len
) {
    if (src_len < LZ4_MFLIMIT + 1) {
        return lz4_compress_fast(src, src_len, dst, dst_cap, out_len, 1);
    }

    uint32_t *head = (uint32_t *)malloc(LZ4_HC_HASH_SIZE * sizeof(uint32_t));
    uint16_t *chain = (uint16_t *)malloc(65536U * sizeof(uint16_t));
    if (!head || !chain) {
        free(head);
        free(chain);
        return ORI_ERR_ALLOC;
    }
    memset(head, 0xFF, LZ4_HC_HASH_SIZE * sizeof(uint32_t));
    memset(chain, 0, 65536U * sizeof(uint16_t));

    uint8_t *op = dst;
    uint8_t *oend = dst + dst_cap;
    const uint8_t *iend = src + src_len;
    const uint8_t *mflimit = iend - LZ4_MFLIMIT;
    const uint8_t *matchlimit = iend - LZ4_LASTLITERALS;

    const uint8_t *anchor = src;
    size_t pos = 0;
    size_t inserted = 0;
    const int max_probes = 64;

    while (src + pos <= mflimit) {
        /* Insert positions up to pos */
        while (inserted <= pos) {
            uint32_t h = lz4_hash4(ori_read32(src + inserted), LZ4_HC_HASH_LOG);
            uint32_t prev = head[h];
            uint32_t delta = (prev != 0xFFFFFFFFU && inserted - prev <= LZ4_MAX_OFFSET)
                             ? (uint32_t)(inserted - prev) : 0;
            chain[inserted & LZ4_HC_CHAIN_MASK] = (uint16_t)delta;
            head[h] = (uint32_t)inserted;
            inserted++;
        }

        /* Search best match at pos */
        size_t best_len = LZ4_MINMATCH - 1;
        size_t best_off = 0;
        {
            uint32_t cur = head[lz4_hash4(ori_read32(src + pos), LZ4_HC_HASH_LOG)];
            uint16_t delta = chain[cur & LZ4_HC_CHAIN_MASK];
            int probes = max_probes;
            while (delta != 0 && probes-- > 0) {
                if (cur < delta) break;
                cur -= delta;
                if (pos - cur > LZ4_MAX_OFFSET) break;
                if (src[cur + best_len] == src[pos + best_len] &&
                    ori_read32(src + cur) == ori_read32(src + pos)) {
                    size_t ml = LZ4_MINMATCH + ori_match_len(src + cur + LZ4_MINMATCH,
                                                             src + pos + LZ4_MINMATCH,
                                                             matchlimit);
                    if (ml > best_len) {
                        best_len = ml;
                        best_off = pos - cur;
                        if (ml >= 128) break;
                    }
                }
                delta = chain[cur & LZ4_HC_CHAIN_MASK];
            }
        }

        if (best_len < LZ4_MINMATCH) {
            pos++;
            continue;
        }

        /* Lazy check at pos + 1 */
        if (src + pos + 1 <= mflimit && best_len < 128) {
            size_t next_pos = pos + 1;
            uint32_t h = lz4_hash4(ori_read32(src + next_pos), LZ4_HC_HASH_LOG);
            uint32_t prev = head[h];
            uint32_t d0 = (prev != 0xFFFFFFFFU && next_pos - prev <= LZ4_MAX_OFFSET)
                          ? (uint32_t)(next_pos - prev) : 0;
            chain[next_pos & LZ4_HC_CHAIN_MASK] = (uint16_t)d0;
            head[h] = (uint32_t)next_pos;
            inserted = next_pos + 1;

            size_t next_len = best_len;
            size_t next_off = 0;
            uint32_t cur = (uint32_t)next_pos;
            uint16_t delta = (uint16_t)d0;
            int probes = max_probes >> 1;
            while (delta != 0 && probes-- > 0) {
                if (cur < delta) break;
                cur -= delta;
                if (next_pos - cur > LZ4_MAX_OFFSET) break;
                if (src[cur + next_len] == src[next_pos + next_len] &&
                    ori_read32(src + cur) == ori_read32(src + next_pos)) {
                    size_t ml = LZ4_MINMATCH + ori_match_len(src + cur + LZ4_MINMATCH,
                                                             src + next_pos + LZ4_MINMATCH,
                                                             matchlimit);
                    if (ml > next_len + 1) {
                        next_len = ml;
                        next_off = next_pos - cur;
                        if (ml >= 128) break;
                    }
                }
                delta = chain[cur & LZ4_HC_CHAIN_MASK];
            }

            if (next_off != 0) {
                pos = next_pos;
                best_len = next_len;
                best_off = next_off;
            }
        }

        /* Emit sequence */
        size_t lit_len = (size_t)((src + pos) - anchor);
        if (ORI_UNLIKELY(op >= oend)) { free(head); free(chain); return ORI_ERR_OUTPUT_TOO_SMALL; }
        uint8_t *token = op++;
        if (lit_len >= 15) {
            *token = 0xF0U;
            op = lz4_write_varint(op, oend, lit_len - 15);
            if (!op) { free(head); free(chain); return ORI_ERR_OUTPUT_TOO_SMALL; }
        } else {
            *token = (uint8_t)(lit_len << 4);
        }

        if (lit_len > 0) {
            if (ORI_UNLIKELY((size_t)(oend - op) < lit_len)) { free(head); free(chain); return ORI_ERR_OUTPUT_TOO_SMALL; }
            memcpy(op, anchor, lit_len);
            op += lit_len;
        }

        if (ORI_UNLIKELY(op + 2 > oend)) { free(head); free(chain); return ORI_ERR_OUTPUT_TOO_SMALL; }
        ori_write16(op, (uint16_t)best_off);
        op += 2;

        size_t ml_extra = best_len - LZ4_MINMATCH;
        if (ml_extra >= 15) {
            *token |= 0x0FU;
            op = lz4_write_varint(op, oend, ml_extra - 15);
            if (!op) { free(head); free(chain); return ORI_ERR_OUTPUT_TOO_SMALL; }
        } else {
            *token |= (uint8_t)ml_extra;
        }

        pos += best_len;
        anchor = src + pos;
    }

    /* Emit final literals */
    {
        size_t last_lits = (size_t)(iend - anchor);
        if (ORI_UNLIKELY(op >= oend)) { free(head); free(chain); return ORI_ERR_OUTPUT_TOO_SMALL; }
        if (last_lits >= 15) {
            *op++ = 0xF0U;
            op = lz4_write_varint(op, oend, last_lits - 15);
            if (!op) { free(head); free(chain); return ORI_ERR_OUTPUT_TOO_SMALL; }
        } else {
            *op++ = (uint8_t)(last_lits << 4);
        }
        if (ORI_UNLIKELY((size_t)(oend - op) < last_lits)) { free(head); free(chain); return ORI_ERR_OUTPUT_TOO_SMALL; }
        if (last_lits > 0) {
            memcpy(op, anchor, last_lits);
            op += last_lits;
        }
    }

    free(head);
    free(chain);
    *out_len = (size_t)(op - dst);
    return ORI_OK;
}

ori_status_t ori_lz4_block_compress(
    const uint8_t *src, size_t src_len,
    uint8_t *dst, size_t dst_cap,
    size_t *out_len, ori_level_t level
) {
    if ((!src && src_len > 0) || !dst || !out_len) {
        return ORI_ERR_INVALID_ARG;
    }
    if (level == ORI_LEVEL_MAX) {
        return lz4_compress_hc(src, src_len, dst, dst_cap, out_len);
    }
    int accel = (level == ORI_LEVEL_FAST) ? 4 : 1;
    return lz4_compress_fast(src, src_len, dst, dst_cap, out_len, accel);
}

/* =========================================================================
 * Ultra-Fast Spec-Exact LZ4 Block Decompressor (64-bit / NEON Wild-Copy)
 * ========================================================================= */

ori_status_t ori_lz4_block_decompress(
    const uint8_t *src, size_t src_len,
    uint8_t *dst, size_t dst_cap,
    size_t *out_len
) {
    if ((!src && src_len > 0) || (!dst && dst_cap > 0) || !out_len) {
        return ORI_ERR_INVALID_ARG;
    }
    if (src_len == 0) {
        *out_len = 0;
        return ORI_OK;
    }

    const uint8_t *ip = src;
    const uint8_t *iend = src + src_len;
    const uint8_t *ifast_end = (src_len > 32) ? (iend - 32) : src;

    uint8_t *op = dst;
    uint8_t *oend = dst + dst_cap;
    uint8_t *ofast_end = (dst_cap > 32) ? (oend - 32) : dst;

    for (;;) {
        if (ORI_UNLIKELY(ip >= iend)) {
            return ORI_ERR_CORRUPT_DATA;
        }
        uint32_t token = *ip++;
        size_t lit_len = token >> 4;

        /* Fast path: short literals + short match inside slop region */
        if (ORI_LIKELY(lit_len < 15 && ip < ifast_end && op < ofast_end)) {
#if ORI_ARM64
            vst1q_u8(op, vld1q_u8(ip));
#else
            ori_write64(op, ori_read64(ip));
            ori_write64(op + 8, ori_read64(ip + 8));
#endif
            ip += lit_len;
            op += lit_len;

            uint32_t offset = ori_read16(ip);
            ip += 2;
            const uint8_t *match = op - offset;
            if (ORI_UNLIKELY(offset == 0 || match < dst)) {
                return ORI_ERR_CORRUPT_DATA;
            }

            size_t match_len = (token & 0x0FU) + LZ4_MINMATCH;
            if (ORI_LIKELY((token & 0x0FU) < 15 && op + match_len <= ofast_end)) {
                ori_copy_match_wild(op, match, match_len);
                op += match_len;
                continue;
            }
            /* Long match in fast path */
            if ((token & 0x0FU) == 15) {
                uint8_t s;
                do {
                    if (ORI_UNLIKELY(ip >= iend)) return ORI_ERR_CORRUPT_DATA;
                    s = *ip++;
                    match_len += s;
                } while (s == 255);
            }
            if (ORI_UNLIKELY((size_t)(oend - op) < match_len)) {
                return ORI_ERR_OUTPUT_TOO_SMALL;
            }
            if (ORI_LIKELY(op + match_len + 16 <= oend)) {
                ori_copy_match_wild(op, match, match_len);
            } else {
                ori_copy_match_safe(op, match, match_len);
            }
            op += match_len;
            continue;
        }

        /* General / tail path */
        if (lit_len == 15) {
            uint8_t s;
            do {
                if (ORI_UNLIKELY(ip >= iend)) return ORI_ERR_CORRUPT_DATA;
                s = *ip++;
                lit_len += s;
            } while (s == 255);
        }

        if (ORI_UNLIKELY((size_t)(iend - ip) < lit_len)) {
            return ORI_ERR_CORRUPT_DATA;
        }
        if (ORI_UNLIKELY((size_t)(oend - op) < lit_len)) {
            return ORI_ERR_OUTPUT_TOO_SMALL;
        }

        if (lit_len > 0) {
            if (ORI_LIKELY(op + lit_len + 16 <= oend && ip + lit_len + 16 <= iend)) {
                ori_wildcopy16(op, ip, op + lit_len);
            } else {
                memcpy(op, ip, lit_len);
            }
            ip += lit_len;
            op += lit_len;
        }

        /* End of block check (last sequence has no offset/match) */
        if (ip == iend) {
            break;
        }

        if (ORI_UNLIKELY(ip + 2 > iend)) {
            return ORI_ERR_CORRUPT_DATA;
        }
        uint32_t offset = ori_read16(ip);
        ip += 2;
        if (ORI_UNLIKELY(offset == 0 || (size_t)(op - dst) < offset)) {
            return ORI_ERR_CORRUPT_DATA;
        }
        const uint8_t *match = op - offset;

        size_t match_len = (token & 0x0FU) + LZ4_MINMATCH;
        if ((token & 0x0FU) == 15) {
            uint8_t s;
            do {
                if (ORI_UNLIKELY(ip >= iend)) return ORI_ERR_CORRUPT_DATA;
                s = *ip++;
                match_len += s;
            } while (s == 255);
        }

        if (ORI_UNLIKELY((size_t)(oend - op) < match_len)) {
            return ORI_ERR_OUTPUT_TOO_SMALL;
        }
        if (ORI_LIKELY(op + match_len + 16 <= oend)) {
            ori_copy_match_wild(op, match, match_len);
        } else {
            ori_copy_match_safe(op, match, match_len);
        }
        op += match_len;
    }

    *out_len = (size_t)(op - dst);
    return ORI_OK;
}

/* =========================================================================
 * Spec-Exact LZ4 Frame Format (Magic 0x184D2204, v1.6.5)
 * Uses Independent 1 MiB blocks (`BD=0x60`, `FLG=0x6C`: B.Indep + C.Size + C.Checksum)
 * with multi-core parallel compression and decompression!
 * ========================================================================= */

size_t ori_lz4_frame_bound(size_t src_len) {
    size_t num_blocks = (src_len + LZ4_BLOCK_SIZE_1MB - 1) / LZ4_BLOCK_SIZE_1MB;
    if (num_blocks == 0) num_blocks = 1;
    /* 15-byte header + per-block 4-byte header + incompressible raw fallback + 4-byte EndMark + 4-byte XXH32 */
    return 15U + src_len + num_blocks * 4U + 8U + 64U;
}

typedef struct {
    const uint8_t *src;
    size_t src_len;
    size_t block_size;
    ori_level_t level;
    uint8_t **comp_bufs;
    size_t *comp_lens;
    int *is_raw;
    ori_atomic_status_t status;
} lz4_frame_comp_ctx_t;

static void lz4_frame_comp_worker(size_t idx, void *vctx) {
    lz4_frame_comp_ctx_t *ctx = (lz4_frame_comp_ctx_t *)vctx;
    size_t off = idx * ctx->block_size;
    size_t len = ctx->src_len - off;
    if (len > ctx->block_size) len = ctx->block_size;

    size_t bound = ori_lz4_block_bound(len);
    uint8_t *buf = (uint8_t *)malloc(bound);
    if (!buf) {
        ori_status_record(&ctx->status, ORI_ERR_ALLOC);
        return;
    }

    size_t clen = 0;
    ori_status_t st = ori_lz4_block_compress(ctx->src + off, len, buf, bound, &clen, ctx->level);
    if (st != ORI_OK) {
        free(buf);
        ori_status_record(&ctx->status, st);
        return;
    }

    if (clen >= len) {
        /* Store uncompressed block (LZ4 Frame bit 31 set) */
        free(buf);
        ctx->comp_bufs[idx] = NULL;
        ctx->comp_lens[idx] = len;
        ctx->is_raw[idx] = 1;
    } else {
        ctx->comp_bufs[idx] = buf;
        ctx->comp_lens[idx] = clen;
        ctx->is_raw[idx] = 0;
    }
}

ori_status_t ori_lz4_frame_compress(
    const uint8_t *src, size_t src_len,
    uint8_t *dst, size_t dst_cap,
    size_t *out_len, ori_level_t level, int num_threads
) {
    if ((!src && src_len > 0) || !dst || !out_len) {
        return ORI_ERR_INVALID_ARG;
    }
    if (dst_cap < 23) {
        return ORI_ERR_OUTPUT_TOO_SMALL;
    }

    uint8_t *op = dst;
    uint8_t *oend = dst + dst_cap;

    /* 15-byte LZ4 Frame Header:
     * Magic(4) | FLG(1) | BD(1) | ContentSize(8) | HC(1)
     * FLG = 0x6C: version=01 (0x40) | B.Indep (0x20) | C.Size (0x08) | C.Checksum (0x04)
     * BD  = 0x60: Max Block Size = 1 MiB (code 6)
     */
    ori_write32(op, LZ4_FRAME_MAGIC);
    op[4] = 0x6CU;
    op[5] = 0x60U;
    ori_write64(op + 6, (uint64_t)src_len);
    op[14] = (uint8_t)((ori_xxh32(op + 4, 10, 0) >> 8) & 0xFFU);
    op += 15;

    if (src_len == 0) {
        ori_write32(op, 0); /* EndMark */
        op += 4;
        ori_write32(op, ori_xxh32(NULL, 0, 0)); /* Content Checksum */
        op += 4;
        *out_len = (size_t)(op - dst);
        return ORI_OK;
    }

    int threads = (num_threads <= 0) ? ori_default_thread_count() : num_threads;
    size_t block_size = LZ4_BLOCK_SIZE_1MB;
    /* Use 256 KiB blocks when parallelizing smaller multi-megabyte inputs so all P-cores stay busy */
    if (threads > 1 && src_len >= 512U * 1024U && src_len < 8U * 1024U * 1024U) {
        block_size = 256U * 1024U;
    }
    size_t num_blocks = (src_len + block_size - 1) / block_size;

    if (num_blocks == 1 || threads == 1) {
        /* Zero-allocation fast single-thread path */
        size_t off = 0;
        while (off < src_len) {
            size_t len = src_len - off;
            if (len > block_size) len = block_size;

            if (ORI_UNLIKELY((size_t)(oend - op) < 4 + len + 8)) {
                return ORI_ERR_OUTPUT_TOO_SMALL;
            }
            size_t clen = 0;
            ori_status_t st = ori_lz4_block_compress(
                src + off, len, op + 4, (size_t)(oend - (op + 4)), &clen, level
            );
            if (st == ORI_OK && clen < len) {
                ori_write32(op, (uint32_t)clen);
                op += 4 + clen;
            } else {
                /* Uncompressed block */
                ori_write32(op, (uint32_t)len | 0x80000000U);
                memcpy(op + 4, src + off, len);
                op += 4 + len;
            }
            off += len;
        }
    } else {
        /* Parallel independent block compression */
        uint8_t **comp_bufs = (uint8_t **)calloc(num_blocks, sizeof(uint8_t *));
        size_t *comp_lens = (size_t *)calloc(num_blocks, sizeof(size_t));
        int *is_raw = (int *)calloc(num_blocks, sizeof(int));
        if (!comp_bufs || !comp_lens || !is_raw) {
            free(comp_bufs); free(comp_lens); free(is_raw);
            return ORI_ERR_ALLOC;
        }

        lz4_frame_comp_ctx_t ctx = {
            .src = src,
            .src_len = src_len,
            .block_size = block_size,
            .level = level,
            .comp_bufs = comp_bufs,
            .comp_lens = comp_lens,
            .is_raw = is_raw,
            .status = ORI_OK
        };

        ori_pool_parallel_for(num_blocks, threads, lz4_frame_comp_worker, &ctx);

        ori_status_t st = ori_status_load(&ctx.status);
        if (st == ORI_OK) {
            for (size_t i = 0; i < num_blocks; i++) {
                size_t blen = comp_lens[i];
                if (ORI_UNLIKELY((size_t)(oend - op) < 4 + blen + 8)) {
                    st = ORI_ERR_OUTPUT_TOO_SMALL;
                    break;
                }
                if (is_raw[i]) {
                    ori_write32(op, (uint32_t)blen | 0x80000000U);
                    memcpy(op + 4, src + i * block_size, blen);
                } else {
                    ori_write32(op, (uint32_t)blen);
                    memcpy(op + 4, comp_bufs[i], blen);
                }
                op += 4 + blen;
            }
        }

        for (size_t i = 0; i < num_blocks; i++) {
            free(comp_bufs[i]);
        }
        free(comp_bufs);
        free(comp_lens);
        free(is_raw);

        if (st != ORI_OK) return st;
    }

    if (ORI_UNLIKELY((size_t)(oend - op) < 8)) {
        return ORI_ERR_OUTPUT_TOO_SMALL;
    }
    ori_write32(op, 0); /* EndMark */
    op += 4;
    ori_write32(op, ori_xxh32(src, src_len, 0));
    op += 4;

    *out_len = (size_t)(op - dst);
    return ORI_OK;
}

typedef struct {
    const uint8_t *data;
    uint32_t size;
    int is_raw;
    int has_block_checksum;
    uint32_t block_checksum;
} lz4_parsed_block_t;

typedef struct {
    const lz4_parsed_block_t *blocks;
    size_t max_block_size;
    uint8_t *direct_dst;
    size_t direct_total;
    uint8_t **out_slices;
    size_t *out_lens;
    ori_atomic_status_t status;
} lz4_frame_dec_ctx_t;

static void lz4_frame_dec_worker(size_t idx, void *vctx) {
    lz4_frame_dec_ctx_t *ctx = (lz4_frame_dec_ctx_t *)vctx;
    const lz4_parsed_block_t *b = &ctx->blocks[idx];

    if (b->has_block_checksum) {
        if (ori_xxh32(b->data, b->size, 0) != b->block_checksum) {
            ori_status_record(&ctx->status, ORI_ERR_CHECKSUM_MISMATCH);
            return;
        }
    }

    if (ctx->direct_dst) {
        size_t off = idx * ctx->max_block_size;
        size_t cap = ctx->direct_total - off;
        if (cap > ctx->max_block_size) cap = ctx->max_block_size;
        if (b->is_raw) {
            if (b->size > cap) { ori_status_record(&ctx->status, ORI_ERR_CORRUPT_DATA); return; }
            memcpy(ctx->direct_dst + off, b->data, b->size);
            ctx->out_lens[idx] = b->size;
            return;
        }
        size_t dlen = 0;
        ori_status_t st = ori_lz4_block_decompress(b->data, b->size, ctx->direct_dst + off, cap, &dlen);
        if (st != ORI_OK) {
            ori_status_record(&ctx->status, st);
            return;
        }
        ctx->out_lens[idx] = dlen;
        return;
    }

    if (b->is_raw) {
        ctx->out_slices[idx] = NULL; /* Copy directly from input during gather */
        ctx->out_lens[idx] = b->size;
        return;
    }

    uint8_t *buf = (uint8_t *)malloc(ctx->max_block_size + 32);
    if (!buf) {
        ori_status_record(&ctx->status, ORI_ERR_ALLOC);
        return;
    }
    size_t dlen = 0;
    ori_status_t st = ori_lz4_block_decompress(b->data, b->size, buf, ctx->max_block_size, &dlen);
    if (st != ORI_OK) {
        free(buf);
        ori_status_record(&ctx->status, st);
        return;
    }
    ctx->out_slices[idx] = buf;
    ctx->out_lens[idx] = dlen;
}

ori_status_t ori_lz4_frame_decompress_alloc(
    const uint8_t *src, size_t src_len,
    size_t expected_size_hint,
    uint8_t **out_buf, size_t *out_len, int num_threads
) {
    if (!src || !out_buf || !out_len || src_len < 7) {
        return ORI_ERR_INVALID_ARG;
    }
    *out_buf = NULL;
    *out_len = 0;

    const uint8_t *ip = src;
    const uint8_t *iend = src + src_len;

    /* Skip any leading skippable frames */
    while (ip + 8 <= iend && (ori_read32(ip) & LZ4_SKIPPABLE_MASK) == LZ4_SKIPPABLE_BASE) {
        uint32_t skip_len = ori_read32(ip + 4);
        ip += 8;
        if ((size_t)(iend - ip) < skip_len) return ORI_ERR_CORRUPT_DATA;
        ip += skip_len;
    }

    if (ip + 7 > iend) return ORI_ERR_CORRUPT_DATA;
    if (ori_read32(ip) != LZ4_FRAME_MAGIC) return ORI_ERR_CORRUPT_DATA;
    ip += 4;

    const uint8_t *hdr_start = ip;
    uint8_t flg = *ip++;
    uint8_t bd  = *ip++;

    if ((flg >> 6) != 1U) return ORI_ERR_UNSUPPORTED;
    if ((flg & 0x02U) != 0) return ORI_ERR_CORRUPT_DATA; /* Reserved bit */
    if ((bd & 0x8FU) != 0) return ORI_ERR_CORRUPT_DATA;  /* Reserved bits */

    int b_indep    = (flg >> 5) & 1;
    int b_checksum = (flg >> 4) & 1;
    int c_size_flg = (flg >> 3) & 1;
    int c_checksum = (flg >> 2) & 1;
    int dict_flg   = flg & 1;

    size_t max_block_size = 0;
    switch ((bd >> 4) & 0x07U) {
        case 4: max_block_size = 64U * 1024U; break;
        case 5: max_block_size = 256U * 1024U; break;
        case 6: max_block_size = 1024U * 1024U; break;
        case 7: max_block_size = 4U * 1024U * 1024U; break;
        default: return ORI_ERR_CORRUPT_DATA;
    }

    uint64_t content_size = 0;
    if (c_size_flg) {
        if (ip + 8 > iend) return ORI_ERR_CORRUPT_DATA;
        content_size = ori_read64(ip);
        ip += 8;
    }
    if (dict_flg) {
        if (ip + 4 > iend) return ORI_ERR_CORRUPT_DATA;
        ip += 4; /* DictID parsed (external dictionaries unsupported) */
    }

    if (ip >= iend) return ORI_ERR_CORRUPT_DATA;
    uint8_t hc_expected = (uint8_t)((ori_xxh32(hdr_start, (size_t)(ip - hdr_start), 0) >> 8) & 0xFFU);
    uint8_t hc_actual = *ip++;
    if (hc_actual != hc_expected) {
        return ORI_ERR_CHECKSUM_MISMATCH;
    }

    int threads = (num_threads <= 0) ? ori_default_thread_count() : num_threads;

    /* Pre-scan block headers */
    size_t blocks_cap = 16;
    size_t num_blocks = 0;
    lz4_parsed_block_t *blocks = (lz4_parsed_block_t *)malloc(blocks_cap * sizeof(lz4_parsed_block_t));
    if (!blocks) return ORI_ERR_ALLOC;

    for (;;) {
        if (ip + 4 > iend) {
            free(blocks);
            return ORI_ERR_CORRUPT_DATA;
        }
        uint32_t bheader = ori_read32(ip);
        ip += 4;
        if (bheader == 0) {
            break; /* EndMark */
        }
        int is_raw = (bheader & 0x80000000U) != 0;
        uint32_t bsize = bheader & 0x7FFFFFFFU;
        if (bsize > max_block_size || (size_t)(iend - ip) < bsize + (b_checksum ? 4U : 0U)) {
            free(blocks);
            return ORI_ERR_CORRUPT_DATA;
        }

        if (num_blocks == blocks_cap) {
            blocks_cap *= 2;
            lz4_parsed_block_t *nb = (lz4_parsed_block_t *)realloc(blocks, blocks_cap * sizeof(lz4_parsed_block_t));
            if (!nb) {
                free(blocks);
                return ORI_ERR_ALLOC;
            }
            blocks = nb;
        }

        blocks[num_blocks].data = ip;
        blocks[num_blocks].size = bsize;
        blocks[num_blocks].is_raw = is_raw;
        blocks[num_blocks].has_block_checksum = b_checksum;
        ip += bsize;
        if (b_checksum) {
            blocks[num_blocks].block_checksum = ori_read32(ip);
            ip += 4;
        } else {
            blocks[num_blocks].block_checksum = 0;
        }
        num_blocks++;
    }

    uint32_t expected_cc = 0;
    if (c_checksum) {
        if (ip + 4 > iend) {
            free(blocks);
            return ORI_ERR_CORRUPT_DATA;
        }
        expected_cc = ori_read32(ip);
        ip += 4;
    }

    if (num_blocks == 0) {
        free(blocks);
        if (c_size_flg && content_size != 0) return ORI_ERR_CORRUPT_DATA;
        if (c_checksum && ori_xxh32(NULL, 0, 0) != expected_cc) return ORI_ERR_CHECKSUM_MISMATCH;
        *out_buf = NULL;
        *out_len = 0;
        return ORI_OK;
    }

    /* Fast path: Parallel independent block decompression */
    if (b_indep && num_blocks >= 2 && threads > 1) {
        size_t *slice_lens = (size_t *)calloc(num_blocks, sizeof(size_t));
        if (!slice_lens) {
            free(blocks);
            return ORI_ERR_ALLOC;
        }

        /* Zero-copy direct-into-output fast path when Content Size matches standard block grid */
        int use_direct = (c_size_flg && content_size > 0 &&
                          num_blocks == ((size_t)content_size + max_block_size - 1U) / max_block_size);
        uint8_t *direct_dst = NULL;
        uint8_t **slices = NULL;

        if (use_direct) {
            direct_dst = (uint8_t *)malloc((size_t)content_size + 32);
            if (!direct_dst) {
                free(slice_lens); free(blocks);
                return ORI_ERR_ALLOC;
            }
        } else {
            slices = (uint8_t **)calloc(num_blocks, sizeof(uint8_t *));
            if (!slices) {
                free(slice_lens); free(blocks);
                return ORI_ERR_ALLOC;
            }
        }

        lz4_frame_dec_ctx_t ctx = {
            .blocks = blocks,
            .max_block_size = max_block_size,
            .direct_dst = direct_dst,
            .direct_total = (size_t)content_size,
            .out_slices = slices,
            .out_lens = slice_lens,
            .status = ORI_OK
        };
        ori_pool_parallel_for(num_blocks, threads, lz4_frame_dec_worker, &ctx);

        size_t total = 0;
        ori_status_t st = ori_status_load(&ctx.status);
        if (st == ORI_OK) {
            for (size_t i = 0; i < num_blocks; i++) total += slice_lens[i];
            if (c_size_flg && total != content_size) st = ORI_ERR_CORRUPT_DATA;
        }

        uint8_t *dst = NULL;
        if (use_direct) {
            if (st == ORI_OK) {
                /* Compact in-place only if any non-final block was shorter than max_block_size */
                size_t pos = 0;
                for (size_t i = 0; i < num_blocks; i++) {
                    size_t expected_off = i * max_block_size;
                    if (pos != expected_off && slice_lens[i] > 0) {
                        memmove(direct_dst + pos, direct_dst + expected_off, slice_lens[i]);
                    }
                    pos += slice_lens[i];
                }
                dst = direct_dst;
            } else {
                free(direct_dst);
            }
        } else {
            if (st == ORI_OK) {
                dst = (uint8_t *)malloc(total > 0 ? total : 1);
                if (!dst) {
                    st = ORI_ERR_ALLOC;
                } else {
                    size_t pos = 0;
                    for (size_t i = 0; i < num_blocks; i++) {
                        if (blocks[i].is_raw) {
                            memcpy(dst + pos, blocks[i].data, slice_lens[i]);
                        } else {
                            memcpy(dst + pos, slices[i], slice_lens[i]);
                        }
                        pos += slice_lens[i];
                    }
                }
            }
            for (size_t i = 0; i < num_blocks; i++) free(slices[i]);
            free(slices);
        }

        free(slice_lens);
        free(blocks);

        if (st != ORI_OK) {
            free(dst);
            return st;
        }

        if (c_checksum && ori_xxh32(dst, total, 0) != expected_cc) {
            free(dst);
            return ORI_ERR_CHECKSUM_MISMATCH;
        }

        *out_buf = dst;
        *out_len = total;
        return ORI_OK;
    }

    /* Single-thread zero-copy decompression directly into final output buffer */
    size_t dst_cap = c_size_flg ? (size_t)content_size
                   : (expected_size_hint > 0 ? expected_size_hint : num_blocks * max_block_size);
    if (dst_cap < max_block_size) dst_cap = max_block_size;
    uint8_t *dst = (uint8_t *)malloc(dst_cap + 32);
    if (!dst) {
        free(blocks);
        return ORI_ERR_ALLOC;
    }

    size_t out_pos = 0;
    for (size_t i = 0; i < num_blocks; i++) {
        const lz4_parsed_block_t *b = &blocks[i];
        if (b->has_block_checksum && ori_xxh32(b->data, b->size, 0) != b->block_checksum) {
            free(dst);
            free(blocks);
            return ORI_ERR_CHECKSUM_MISMATCH;
        }

        if (out_pos + max_block_size > dst_cap) {
            size_t new_cap = dst_cap * 2;
            if (new_cap < out_pos + max_block_size) new_cap = out_pos + max_block_size;
            uint8_t *nd = (uint8_t *)realloc(dst, new_cap + 32);
            if (!nd) {
                free(dst);
                free(blocks);
                return ORI_ERR_ALLOC;
            }
            dst = nd;
            dst_cap = new_cap;
        }

        if (b->is_raw) {
            memcpy(dst + out_pos, b->data, b->size);
            out_pos += b->size;
        } else if (b_indep) {
            size_t dlen = 0;
            ori_status_t st = ori_lz4_block_decompress(
                b->data, b->size, dst + out_pos, dst_cap - out_pos, &dlen
            );
            if (st != ORI_OK) {
                free(dst);
                free(blocks);
                return st;
            }
            out_pos += dlen;
        } else {
            /* Dependent blocks: allow back-references into previously decoded prefix */
            const uint8_t *bip = b->data;
            const uint8_t *biend = b->data + b->size;
            uint8_t *bop = dst + out_pos;
            uint8_t *boend = dst + dst_cap;
            while (bip < biend) {
                uint32_t tok = *bip++;
                size_t lits = tok >> 4;
                if (lits == 15) {
                    uint8_t s;
                    do {
                        if (bip >= biend) { free(dst); free(blocks); return ORI_ERR_CORRUPT_DATA; }
                        s = *bip++;
                        lits += s;
                    } while (s == 255);
                }
                if ((size_t)(biend - bip) < lits || (size_t)(boend - bop) < lits) {
                    free(dst); free(blocks); return ORI_ERR_CORRUPT_DATA;
                }
                memcpy(bop, bip, lits);
                bip += lits;
                bop += lits;
                if (bip == biend) break;
                if (bip + 2 > biend) { free(dst); free(blocks); return ORI_ERR_CORRUPT_DATA; }
                uint32_t off = ori_read16(bip);
                bip += 2;
                if (off == 0 || (size_t)(bop - dst) < off) {
                    free(dst); free(blocks); return ORI_ERR_CORRUPT_DATA;
                }
                size_t ml = (tok & 0x0FU) + LZ4_MINMATCH;
                if ((tok & 0x0FU) == 15) {
                    uint8_t s;
                    do {
                        if (bip >= biend) { free(dst); free(blocks); return ORI_ERR_CORRUPT_DATA; }
                        s = *bip++;
                        ml += s;
                    } while (s == 255);
                }
                if ((size_t)(boend - bop) < ml) {
                    free(dst); free(blocks); return ORI_ERR_CORRUPT_DATA;
                }
                ori_copy_match_safe(bop, bop - off, ml);
                bop += ml;
            }
            out_pos = (size_t)(bop - dst);
        }
    }

    free(blocks);

    if (c_size_flg && out_pos != content_size) {
        free(dst);
        return ORI_ERR_CORRUPT_DATA;
    }
    if (c_checksum && ori_xxh32(dst, out_pos, 0) != expected_cc) {
        free(dst);
        return ORI_ERR_CHECKSUM_MISMATCH;
    }

    *out_buf = dst;
    *out_len = out_pos;
    return ORI_OK;
}
