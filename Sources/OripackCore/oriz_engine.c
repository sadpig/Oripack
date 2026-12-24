#include "ori_internal.h"

/* =========================================================================
 * Clean-Room OriZ Codec (Zstd-Inspired LZ77 + Repeat Offsets + tANS/FSE)
 * - Frame format ("ORIZ" v1): Upfront block directory for zero-copy multi-core
 *   parallel decompression (multi-GB/s on Apple M2 Pro).
 * - LZ77: 64 KiB (Fast) / 256 KiB (Balanced) / 512 KiB (Max) window,
 *   3-entry repeat-offset cache, ARM64 hybrid scalar+NEON match scan.
 * - Entropy: Clean-room tANS/FSE with 4-way interleaved literal coding
 *   (breaks serial state dependency on ARM64 out-of-order pipelines) +
 *   tANS sequence coding for (LitLen, MatchLen, OffsetCode).
 * ========================================================================= */

#define ORIZ_MAGIC        0x5A49524FU /* "ORIZ" LE */
#define ORIZ_VERSION      1U
#define ORIZ_LIT_TLOG     10          /* 1024-state tANS table for literals */
#define ORIZ_LIT_TSIZE    (1U << ORIZ_LIT_TLOG)
#define ORIZ_SEQ_TLOG     8           /* 256-state tANS table for LL/ML/OF */
#define ORIZ_SEQ_TSIZE    (1U << ORIZ_SEQ_TLOG)

#define ORIZ_BLK_RAW      0U
#define ORIZ_BLK_RLE      1U
#define ORIZ_BLK_COMP     2U

#define ORIZ_STREAM_RAW   0U
#define ORIZ_STREAM_RLE   1U
#define ORIZ_STREAM_TANS  2U

/* Sequence code tables (Zstd-inspired log2 bucketing) */
#define ORIZ_MAX_LL_CODE  35
#define ORIZ_MAX_ML_CODE  52
#define ORIZ_MAX_OF_CODE  22  /* 0..2 = rep[0..2], 3..22 = direct offsets up to 512 KiB+ */

static const uint32_t k_ll_base[36] = {
    0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15,
    16, 18, 20, 22, 24, 28, 32, 40, 48, 64, 128, 256, 512, 1024, 2048, 4096,
    8192, 16384, 32768, 65536
};
static const uint8_t k_ll_eb[36] = {
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    1, 1, 1, 1, 2, 2, 3, 3, 4, 6, 7, 8, 9, 10, 11, 12,
    13, 14, 15, 19
};

static const uint32_t k_ml_base[53] = {
    3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18,
    19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31, 32, 33, 34,
    35, 37, 39, 41, 43, 47, 51, 59, 67, 83, 99, 131, 259, 515, 1027, 2051,
    4099, 8195, 16387, 32771, 65539
};
static const uint8_t k_ml_eb[53] = {
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    1, 1, 1, 1, 2, 2, 3, 3, 4, 4, 5, 7, 8, 9, 10, 11,
    12, 13, 14, 15, 19
};

ORI_ALWAYS_INLINE uint8_t oriz_ll_code(uint32_t ll, uint32_t *extra_val) {
    if (ll < 16) {
        *extra_val = 0;
        return (uint8_t)ll;
    }
    for (int c = 16; c < 35; c++) {
        if (ll < k_ll_base[c + 1]) {
            *extra_val = ll - k_ll_base[c];
            return (uint8_t)c;
        }
    }
    *extra_val = ll - k_ll_base[35];
    return 35;
}

ORI_ALWAYS_INLINE uint8_t oriz_ml_code(uint32_t ml, uint32_t *extra_val) {
    if (ml < 35) {
        *extra_val = 0;
        return (uint8_t)(ml - 3);
    }
    for (int c = 32; c < 52; c++) {
        if (ml < k_ml_base[c + 1]) {
            *extra_val = ml - k_ml_base[c];
            return (uint8_t)c;
        }
    }
    *extra_val = ml - k_ml_base[52];
    return 52;
}

/* Offset codes:
 * 0 -> rep[0], 1 -> rep[1], 2 -> rep[2]
 * 3 + k (k = 0..19) -> direct offset in [2^k, 2^(k+1) - 1], with k extra bits!
 */
ORI_ALWAYS_INLINE uint8_t oriz_direct_of_code(uint32_t offset, uint32_t *extra_val, uint8_t *eb) {
    uint32_t k = 31U - (uint32_t)__builtin_clz(offset);
    *eb = (uint8_t)k;
    *extra_val = offset - (1U << k);
    return (uint8_t)(3U + k);
}

/* =========================================================================
 * Forward LSB Bit-Writer & Reverse MSB Bit-Reader (for tANS/FSE)
 * ========================================================================= */

typedef struct {
    uint8_t *start;
    uint8_t *out;
    uint8_t *end;
    uint64_t bitbuf;
    int bitcnt;
    int overflow;
} fse_bw_t;

ORI_ALWAYS_INLINE void fse_bw_init(fse_bw_t *bw, uint8_t *dst, size_t cap) {
    bw->start = dst;
    bw->out = dst;
    bw->end = dst + cap;
    bw->bitbuf = 0;
    bw->bitcnt = 0;
    bw->overflow = 0;
}

ORI_ALWAYS_INLINE void fse_bw_put(fse_bw_t *bw, uint64_t val, int bits) {
    if (bits == 0) return;
    bw->bitbuf |= (val & ((1ULL << bits) - 1ULL)) << bw->bitcnt;
    bw->bitcnt += bits;
    if (bw->bitcnt >= 32) {
        if (ORI_LIKELY(bw->out + 4 <= bw->end)) {
            ori_write32(bw->out, (uint32_t)bw->bitbuf);
            bw->out += 4;
        } else {
            bw->overflow = 1;
        }
        bw->bitbuf >>= 32;
        bw->bitcnt -= 32;
    }
}

static size_t fse_bw_close(fse_bw_t *bw) {
    /* Emit sentinel 1-bit at top */
    fse_bw_put(bw, 1ULL, 1);
    while (bw->bitcnt > 0) {
        if (ORI_LIKELY(bw->out < bw->end)) {
            *bw->out++ = (uint8_t)(bw->bitbuf & 0xFFU);
        } else {
            bw->overflow = 1;
        }
        bw->bitbuf >>= 8;
        bw->bitcnt -= 8;
    }
    return (size_t)(bw->out - bw->start);
}

typedef struct {
    const uint8_t *start;
    const uint8_t *ip;
    uint64_t bitbuf;
    int bitsleft;
} fse_br_t;

static int fse_br_init(fse_br_t *br, const uint8_t *src, size_t len) {
    if (len == 0) return -1;
    uint8_t last = src[len - 1];
    if (last == 0) return -1; /* Missing sentinel 1-bit */
    int high_bit = 31 - __builtin_clz((uint32_t)last);
    br->start = src;
    br->ip = src + len - 1;
    br->bitbuf = (uint64_t)(last & ((1U << high_bit) - 1U));
    br->bitsleft = high_bit;
    return 0;
}

ORI_ALWAYS_INLINE void fse_br_reload(fse_br_t *br) {
    if (br->bitsleft < 32) {
        if (ORI_LIKELY(br->ip >= br->start + 4)) {
            br->ip -= 4;
            uint32_t v = ori_read32(br->ip);
            br->bitbuf = (br->bitbuf << 32) | (uint64_t)v;
            br->bitsleft += 32;
        } else {
            while (br->bitsleft <= 55 && br->ip > br->start) {
                br->ip--;
                br->bitbuf = (br->bitbuf << 8) | (uint64_t)(*br->ip);
                br->bitsleft += 8;
            }
        }
    }
}

ORI_ALWAYS_INLINE uint32_t fse_br_get(fse_br_t *br, int bits) {
    if (bits == 0) return 0;
    br->bitsleft -= bits;
    return (uint32_t)((br->bitbuf >> br->bitsleft) & ((1ULL << bits) - 1ULL));
}

/* =========================================================================
 * Clean-Room tANS / FSE Table Builder (Encoder + Decoder)
 * ========================================================================= */

typedef struct {
    uint8_t symbol;
    uint8_t nb_bits;
    uint16_t base;
} fse_dec_entry_t;

typedef struct {
    int32_t delta_nb_bits;
    int32_t delta_find_state;
} fse_enc_sym_t;

static void fse_normalize_counts(
    const uint32_t *freqs,
    int num_syms,
    uint32_t table_size,
    uint16_t *norm
) {
    memset(norm, 0, (size_t)num_syms * sizeof(uint16_t));
    uint64_t total = 0;
    int active = 0;
    for (int s = 0; s < num_syms; s++) {
        if (freqs[s] > 0) {
            total += freqs[s];
            active++;
        }
    }
    if (active == 0) return;

    uint32_t sum = 0;
    int max_sym = 0;
    uint32_t max_freq = 0;
    for (int s = 0; s < num_syms; s++) {
        if (freqs[s] > 0) {
            uint32_t n = (uint32_t)(((uint64_t)freqs[s] * table_size + (total >> 1)) / total);
            if (n == 0) n = 1;
            norm[s] = (uint16_t)n;
            sum += n;
            if (freqs[s] > max_freq) {
                max_freq = freqs[s];
                max_sym = s;
            }
        }
    }

    while (sum < table_size) {
        norm[max_sym]++;
        sum++;
    }
    while (sum > table_size) {
        /* Subtract from the symbol with the largest normalized count > 1 */
        int best_s = -1;
        uint16_t best_n = 1;
        for (int s = 0; s < num_syms; s++) {
            if (norm[s] > best_n) {
                best_n = norm[s];
                best_s = s;
            }
        }
        if (best_s < 0) break;
        norm[best_s]--;
        sum--;
    }
}

static void fse_build_tables(
    const uint16_t *norm,
    int num_syms,
    int table_log,
    fse_dec_entry_t *dec_table,   /* optional (size 1<<table_log) */
    fse_enc_sym_t *enc_syms,      /* optional (size num_syms) */
    uint16_t *enc_state_table     /* optional (size 1<<table_log) */
) {
    uint32_t R = 1U << table_log;
    uint32_t mask = R - 1U;
    uint32_t step = (R >> 1) + (R >> 3) + 3U;

    uint8_t table_sym[1024];
    uint32_t cumul[257];
    uint16_t next_state[256];

    cumul[0] = 0;
    for (int s = 0; s < num_syms; s++) {
        cumul[s + 1] = cumul[s] + norm[s];
        next_state[s] = norm[s];
    }

    uint32_t pos = 0;
    for (int s = 0; s < num_syms; s++) {
        uint32_t c = norm[s];
        for (uint32_t i = 0; i < c; i++) {
            table_sym[pos] = (uint8_t)s;
            pos = (pos + step) & mask;
        }
    }

    if (dec_table) {
        for (uint32_t x = 0; x < R; x++) {
            uint8_t s = table_sym[x];
            uint32_t ns = next_state[s]++;
            int high = 31 - __builtin_clz(ns);
            uint8_t nb = (uint8_t)(table_log - high);
            dec_table[x].symbol = s;
            dec_table[x].nb_bits = nb;
            dec_table[x].base = (uint16_t)((ns << nb) - R);
        }
    }

    if (enc_syms && enc_state_table) {
        uint32_t sym_pos[256];
        for (int s = 0; s < num_syms; s++) {
            sym_pos[s] = cumul[s];
            if (norm[s] > 0) {
                int k = table_log - (31 - __builtin_clz((uint32_t)norm[s]));
                enc_syms[s].delta_nb_bits = (k << 16) - (int32_t)((uint32_t)norm[s] << k);
                enc_syms[s].delta_find_state = (int32_t)cumul[s] - (int32_t)norm[s];
            } else {
                enc_syms[s].delta_nb_bits = 0;
                enc_syms[s].delta_find_state = 0;
            }
        }
        for (uint32_t x = 0; x < R; x++) {
            uint8_t s = table_sym[x];
            enc_state_table[sym_pos[s]++] = (uint16_t)x;
        }
    }
}

/* Compact serialization of normalized counts:
 * Write count of active symbols (u8: 0 means 256), then for each active symbol:
 * sym(u8) + norm(u8 if < 255 else 255 + u16 LE).
 */
static uint8_t *fse_write_norm(
    uint8_t *op,
    uint8_t *oend,
    const uint16_t *norm,
    int num_syms
) {
    int active = 0;
    for (int s = 0; s < num_syms; s++) {
        if (norm[s] > 0) active++;
    }
    if (op >= oend) return NULL;
    *op++ = (uint8_t)(active & 0xFF);
    for (int s = 0; s < num_syms; s++) {
        if (norm[s] > 0) {
            if (norm[s] < 255) {
                if (op + 2 > oend) return NULL;
                *op++ = (uint8_t)s;
                *op++ = (uint8_t)norm[s];
            } else {
                if (op + 4 > oend) return NULL;
                *op++ = (uint8_t)s;
                *op++ = 255U;
                ori_write16(op, norm[s]);
                op += 2;
            }
        }
    }
    return op;
}

static const uint8_t *fse_read_norm(
    const uint8_t *ip,
    const uint8_t *iend,
    uint16_t *norm,
    int num_syms,
    uint32_t expected_sum
) {
    memset(norm, 0, (size_t)num_syms * sizeof(uint16_t));
    if (ip >= iend) return NULL;
    int active = *ip++;
    if (active == 0) active = 256;
    if (active > num_syms) return NULL;

    uint32_t sum = 0;
    for (int i = 0; i < active; i++) {
        if (ip + 2 > iend) return NULL;
        int s = *ip++;
        uint16_t n = *ip++;
        if (n == 255) {
            if (ip + 2 > iend) return NULL;
            n = ori_read16(ip);
            ip += 2;
        }
        if (s >= num_syms || n == 0) return NULL;
        norm[s] = n;
        sum += n;
    }
    if (sum != expected_sum) return NULL;
    return ip;
}

ORI_ALWAYS_INLINE void fse_encode_symbol(
    fse_bw_t *bw,
    uint32_t *state,
    uint8_t sym,
    uint32_t table_size,
    const fse_enc_sym_t *enc_syms,
    const uint16_t *state_table
) {
    const fse_enc_sym_t *tt = &enc_syms[sym];
    uint32_t st_plus_r = *state + table_size;
    int nb = (int)(((int32_t)st_plus_r + tt->delta_nb_bits) >> 16);
    fse_bw_put(bw, *state, nb);
    *state = state_table[(int32_t)(st_plus_r >> nb) + tt->delta_find_state];
}

/* =========================================================================
 * 4-Way Interleaved tANS Literal Codec (Multi-GB/s Decode on Apple Silicon)
 * ========================================================================= */

static ori_status_t oriz_encode_literals(
    const uint8_t *lits,
    size_t lit_len,
    uint8_t *dst,
    size_t dst_cap,
    size_t *out_len
) {
    if (lit_len == 0) {
        if (dst_cap < 1) return ORI_ERR_OUTPUT_TOO_SMALL;
        dst[0] = ORIZ_STREAM_RAW;
        *out_len = 1;
        return ORI_OK;
    }

    uint32_t freq[256];
    memset(freq, 0, sizeof(freq));
    for (size_t i = 0; i < lit_len; i++) {
        freq[lits[i]]++;
    }

    int active = 0;
    uint8_t single_sym = 0;
    for (int s = 0; s < 256; s++) {
        if (freq[s] > 0) {
            active++;
            single_sym = (uint8_t)s;
        }
    }

    if (active == 1) {
        if (dst_cap < 2) return ORI_ERR_OUTPUT_TOO_SMALL;
        dst[0] = ORIZ_STREAM_RLE;
        dst[1] = single_sym;
        *out_len = 2;
        return ORI_OK;
    }

    if (lit_len < 64) {
        goto emit_raw;
    }

    /* Try 4-way interleaved tANS */
    uint16_t norm[256];
    fse_normalize_counts(freq, 256, ORIZ_LIT_TSIZE, norm);

    fse_enc_sym_t enc_syms[256];
    uint16_t state_table[ORIZ_LIT_TSIZE];
    fse_build_tables(norm, 256, ORIZ_LIT_TLOG, NULL, enc_syms, state_table);

    uint8_t *op = dst;
    uint8_t *oend = dst + dst_cap;
    if (op + 1 > oend) return ORI_ERR_OUTPUT_TOO_SMALL;
    *op++ = ORIZ_STREAM_TANS;

    op = fse_write_norm(op, oend, norm, 256);
    if (!op || op + 4 > oend) goto emit_raw;

    uint8_t *size_slot = op;
    op += 4;

    fse_bw_t bw;
    fse_bw_init(&bw, op, (size_t)(oend - op));

    uint32_t s0 = 0, s1 = 0, s2 = 0, s3 = 0;
    size_t rem = lit_len & 3U;
    /* Encode tail bytes (lit_len - 1 down to lit_len - rem) on lane 0 */
    for (size_t i = lit_len; i > lit_len - rem; i--) {
        fse_encode_symbol(&bw, &s0, lits[i - 1], ORIZ_LIT_TSIZE, enc_syms, state_table);
    }
    /* Encode 4-way interleaved groups backward */
    for (size_t i = lit_len - rem; i > 0; i -= 4) {
        fse_encode_symbol(&bw, &s3, lits[i - 1], ORIZ_LIT_TSIZE, enc_syms, state_table);
        fse_encode_symbol(&bw, &s2, lits[i - 2], ORIZ_LIT_TSIZE, enc_syms, state_table);
        fse_encode_symbol(&bw, &s1, lits[i - 3], ORIZ_LIT_TSIZE, enc_syms, state_table);
        fse_encode_symbol(&bw, &s0, lits[i - 4], ORIZ_LIT_TSIZE, enc_syms, state_table);
    }

    /* Flush initial states (decoder pops s0, s1, s2, s3 in order -> push s3, s2, s1, s0) */
    fse_bw_put(&bw, s3, ORIZ_LIT_TLOG);
    fse_bw_put(&bw, s2, ORIZ_LIT_TLOG);
    fse_bw_put(&bw, s1, ORIZ_LIT_TLOG);
    fse_bw_put(&bw, s0, ORIZ_LIT_TLOG);

    size_t bslen = fse_bw_close(&bw);
    size_t total_tans = (size_t)((op + bslen) - dst);

    if (!bw.overflow && total_tans < lit_len + 1) {
        ori_write32(size_slot, (uint32_t)bslen);
        *out_len = total_tans;
        return ORI_OK;
    }

emit_raw:
    if (dst_cap < 1 + lit_len) return ORI_ERR_OUTPUT_TOO_SMALL;
    dst[0] = ORIZ_STREAM_RAW;
    memcpy(dst + 1, lits, lit_len);
    *out_len = 1 + lit_len;
    return ORI_OK;
}

static ori_status_t oriz_decode_literals(
    const uint8_t **in_p,
    const uint8_t *iend,
    uint8_t *out,
    size_t lit_len
) {
    const uint8_t *ip = *in_p;
    if (ip >= iend) return ORI_ERR_CORRUPT_DATA;
    uint8_t mode = *ip++;

    if (mode == ORIZ_STREAM_RAW) {
        if ((size_t)(iend - ip) < lit_len) return ORI_ERR_CORRUPT_DATA;
        if (lit_len > 0) memcpy(out, ip, lit_len);
        *in_p = ip + lit_len;
        return ORI_OK;
    }
    if (mode == ORIZ_STREAM_RLE) {
        if (ip >= iend) return ORI_ERR_CORRUPT_DATA;
        uint8_t b = *ip++;
        if (lit_len > 0) memset(out, b, lit_len);
        *in_p = ip;
        return ORI_OK;
    }
    if (mode != ORIZ_STREAM_TANS) return ORI_ERR_CORRUPT_DATA;

    uint16_t norm[256];
    ip = fse_read_norm(ip, iend, norm, 256, ORIZ_LIT_TSIZE);
    if (!ip || ip + 4 > iend) return ORI_ERR_CORRUPT_DATA;
    uint32_t bslen = ori_read32(ip);
    ip += 4;
    if ((size_t)(iend - ip) < bslen) return ORI_ERR_CORRUPT_DATA;

    fse_dec_entry_t dec[ORIZ_LIT_TSIZE];
    fse_build_tables(norm, 256, ORIZ_LIT_TLOG, dec, NULL, NULL);

    fse_br_t br;
    if (fse_br_init(&br, ip, bslen) != 0) return ORI_ERR_CORRUPT_DATA;

    fse_br_reload(&br);
    if (br.bitsleft < 4 * ORIZ_LIT_TLOG) {
        fse_br_reload(&br);
    }
    uint32_t s0 = fse_br_get(&br, ORIZ_LIT_TLOG);
    uint32_t s1 = fse_br_get(&br, ORIZ_LIT_TLOG);
    fse_br_reload(&br);
    uint32_t s2 = fse_br_get(&br, ORIZ_LIT_TLOG);
    uint32_t s3 = fse_br_get(&br, ORIZ_LIT_TLOG);

    /* 4-way interleaved decode loop: 4 independent states per iteration */
    size_t main_len = lit_len & ~(size_t)3U;
    uint8_t *op = out;
    uint8_t *om = out + main_len;

    while (op < om) {
        fse_br_reload(&br);
        fse_dec_entry_t e0 = dec[s0];
        fse_dec_entry_t e1 = dec[s1];
        fse_dec_entry_t e2 = dec[s2];
        fse_dec_entry_t e3 = dec[s3];

        op[0] = e0.symbol;
        op[1] = e1.symbol;
        op[2] = e2.symbol;
        op[3] = e3.symbol;
        op += 4;

        s0 = (uint32_t)e0.base + fse_br_get(&br, e0.nb_bits);
        s1 = (uint32_t)e1.base + fse_br_get(&br, e1.nb_bits);
        fse_br_reload(&br);
        s2 = (uint32_t)e2.base + fse_br_get(&br, e2.nb_bits);
        s3 = (uint32_t)e3.base + fse_br_get(&br, e3.nb_bits);
    }

    size_t rem = lit_len & 3U;
    for (size_t i = 0; i < rem; i++) {
        fse_br_reload(&br);
        fse_dec_entry_t e0 = dec[s0];
        *op++ = e0.symbol;
        s0 = (uint32_t)e0.base + fse_br_get(&br, e0.nb_bits);
    }

    if (br.bitsleft < 0) return ORI_ERR_CORRUPT_DATA;
    *in_p = ip + bslen;
    return ORI_OK;
}

/* =========================================================================
 * OriZ LZ77 + Sequence tANS Block Compressor
 * ========================================================================= */

typedef struct {
    uint32_t lit_len;
    uint32_t match_len;
    uint32_t of_val;    /* offset_code (0..2 = rep, 3..22 = direct) packed with extra */
    uint8_t  ll_code;
    uint8_t  ml_code;
    uint8_t  of_code;
    uint8_t  of_eb;
    uint32_t ll_ev;
    uint32_t ml_ev;
    uint32_t of_ev;
} oriz_seq_t;

ORI_ALWAYS_INLINE uint32_t oriz_hash4(uint32_t v, int bits) {
    return (v * 2654435761U) >> (32 - bits);
}

static ori_status_t oriz_compress_block(
    const uint8_t *src,
    size_t src_len,
    uint8_t *dst,
    size_t dst_cap,
    size_t *out_len,
    ori_level_t level
) {
    if (src_len == 0) {
        if (dst_cap < 1) return ORI_ERR_OUTPUT_TOO_SMALL;
        dst[0] = ORIZ_BLK_RAW;
        *out_len = 1;
        return ORI_OK;
    }

    /* Quick RLE check */
    uint8_t first_b = src[0];
    int all_same = 1;
    for (size_t i = 1; i < src_len; i++) {
        if (src[i] != first_b) { all_same = 0; break; }
    }
    if (all_same) {
        if (dst_cap < 2) return ORI_ERR_OUTPUT_TOO_SMALL;
        dst[0] = ORIZ_BLK_RLE;
        dst[1] = first_b;
        *out_len = 2;
        return ORI_OK;
    }

    if (src_len < 32) {
        if (dst_cap < 1 + src_len) return ORI_ERR_OUTPUT_TOO_SMALL;
        dst[0] = ORIZ_BLK_RAW;
        memcpy(dst + 1, src, src_len);
        *out_len = 1 + src_len;
        return ORI_OK;
    }

    /* Configure LZ77 parameters by level */
    size_t win_size;
    int hash_bits, max_probes, use_lazy;
    switch (level) {
        case ORI_LEVEL_FAST:
            win_size = 65536U;  hash_bits = 15; max_probes = 1;  use_lazy = 0; break;
        case ORI_LEVEL_MAX:
            win_size = 524288U; hash_bits = 17; max_probes = 48; use_lazy = 1; break;
        case ORI_LEVEL_BALANCED:
        default:
            win_size = 262144U; hash_bits = 16; max_probes = 14; use_lazy = 1; break;
    }
    size_t hash_size = 1U << hash_bits;
    size_t chain_size = win_size;
    size_t chain_mask = chain_size - 1U;

    int32_t *head = (int32_t *)malloc(hash_size * sizeof(int32_t));
    int32_t *chain = (max_probes > 1) ? (int32_t *)malloc(chain_size * sizeof(int32_t)) : NULL;
    uint8_t *lits = (uint8_t *)malloc(src_len);
    size_t seq_cap = (src_len / 4) + 64;
    oriz_seq_t *seqs = (oriz_seq_t *)malloc(seq_cap * sizeof(oriz_seq_t));

    if (!head || (max_probes > 1 && !chain) || !lits || !seqs) {
        free(head); free(chain); free(lits); free(seqs);
        return ORI_ERR_ALLOC;
    }

    for (size_t i = 0; i < hash_size; i++) head[i] = -1;

    uint32_t rep[3] = { 1, 4, 8 };
    size_t lit_pos = 0;
    size_t num_seqs = 0;
    size_t anchor = 0;
    size_t pos = 0;
    size_t limit = (src_len > 8) ? (src_len - 8) : 0;

    uint32_t ll_freq[ORIZ_MAX_LL_CODE + 1];
    uint32_t ml_freq[ORIZ_MAX_ML_CODE + 1];
    uint32_t of_freq[ORIZ_MAX_OF_CODE + 1];
    memset(ll_freq, 0, sizeof(ll_freq));
    memset(ml_freq, 0, sizeof(ml_freq));
    memset(of_freq, 0, sizeof(of_freq));

    uint32_t step_acc = 0;

    while (pos < limit) {
        size_t best_len = 0;
        size_t best_off = 0;
        int best_rep_idx = -1;

        /* 1. Check repeat offsets first (huge ratio win on structured data!) */
        for (int r = 0; r < 3; r++) {
            uint32_t roff = rep[r];
            if (roff > 0 && roff <= pos) {
                const uint8_t *ref = src + pos - roff;
                if (ref[0] == src[pos] && ref[1] == src[pos + 1] && ref[2] == src[pos + 2]) {
                    size_t ml = 3 + ori_match_len(ref + 3, src + pos + 3, src + src_len);
                    if (ml > best_len) {
                        best_len = ml;
                        best_off = roff;
                        best_rep_idx = r;
                    }
                }
            }
        }

        /* 2. Hash table / chain probe */
        uint32_t h = oriz_hash4(ori_read32(src + pos), hash_bits);
        int32_t cand = head[h];
        if (chain) {
            chain[pos & chain_mask] = cand;
        }
        head[h] = (int32_t)pos;

        if (best_len < 64 && pos + best_len < src_len) {
            int probes = max_probes;
            while (cand >= 0 && probes-- > 0) {
                size_t dist = pos - (size_t)cand;
                if (dist == 0 || dist > win_size) break;
                if (best_len < 4 || (pos + best_len < src_len && src[(size_t)cand + best_len] == src[pos + best_len])) {
                    if (ori_read32(src + cand) == ori_read32(src + pos)) {
                        size_t ml = 4 + ori_match_len(src + cand + 4, src + pos + 4, src + src_len);
                        /* Prefer repeat offset unless direct match is noticeably longer */
                        size_t req = (best_rep_idx >= 0) ? (best_len + 2) : (best_len + 1);
                        if (ml >= req) {
                            best_len = ml;
                            best_off = dist;
                            best_rep_idx = -1;
                            if (ml >= 128 || pos + ml >= src_len) break;
                        }
                    }
                }
                if (!chain) break;
                cand = chain[(size_t)cand & chain_mask];
            }
        }

        if (best_len < 3 || (best_rep_idx < 0 && best_len < 4)) {
            if (level == ORI_LEVEL_FAST) {
                pos += 1 + (step_acc >> 6);
                step_acc++;
            } else {
                pos++;
            }
            continue;
        }
        step_acc = 0;

        /* Lazy check at pos + 1 for balanced / max */
        if (use_lazy && best_len < 64 && pos + 1 < limit && pos + 1 + best_len + 2 < src_len) {
            size_t npos = pos + 1;
            uint32_t nh = oriz_hash4(ori_read32(src + npos), hash_bits);
            int32_t ncand = head[nh];
            size_t nbest = best_len + 2;
            int nprobes = max_probes >> 1;
            int better = 0;
            while (ncand >= 0 && nprobes-- > 0) {
                size_t dist = npos - (size_t)ncand;
                if (dist == 0 || dist > win_size) break;
                if (src[(size_t)ncand + nbest] == src[npos + nbest] &&
                    ori_read32(src + ncand) == ori_read32(src + npos)) {
                    size_t ml = 4 + ori_match_len(src + ncand + 4, src + npos + 4, src + src_len);
                    if (ml > nbest) {
                        better = 1;
                        break;
                    }
                }
                if (!chain) break;
                ncand = chain[(size_t)ncand & chain_mask];
            }
            if (better) {
                pos++;
                continue;
            }
        }

        /* Emit sequence */
        size_t ll = pos - anchor;
        if (ll > 0) {
            memcpy(lits + lit_pos, src + anchor, ll);
            lit_pos += ll;
        }

        if (num_seqs == seq_cap) {
            seq_cap *= 2;
            oriz_seq_t *ns = (oriz_seq_t *)realloc(seqs, seq_cap * sizeof(oriz_seq_t));
            if (!ns) {
                free(head); free(chain); free(lits); free(seqs);
                return ORI_ERR_ALLOC;
            }
            seqs = ns;
        }

        oriz_seq_t *sq = &seqs[num_seqs++];
        sq->lit_len = (uint32_t)ll;
        sq->match_len = (uint32_t)best_len;
        sq->ll_code = oriz_ll_code((uint32_t)ll, &sq->ll_ev);
        sq->ml_code = oriz_ml_code((uint32_t)best_len, &sq->ml_ev);

        /* Check if best_off matches any repeat offset (even if found via hash) */
        if (best_rep_idx < 0) {
            if (best_off == rep[0]) best_rep_idx = 0;
            else if (best_off == rep[1]) best_rep_idx = 1;
            else if (best_off == rep[2]) best_rep_idx = 2;
        }

        if (best_rep_idx >= 0) {
            sq->of_code = (uint8_t)best_rep_idx;
            sq->of_eb = 0;
            sq->of_ev = 0;
            uint32_t chosen = rep[best_rep_idx];
            if (best_rep_idx == 1) {
                rep[1] = rep[0];
                rep[0] = chosen;
            } else if (best_rep_idx == 2) {
                rep[2] = rep[1];
                rep[1] = rep[0];
                rep[0] = chosen;
            }
        } else {
            sq->of_code = oriz_direct_of_code((uint32_t)best_off, &sq->of_ev, &sq->of_eb);
            rep[2] = rep[1];
            rep[1] = rep[0];
            rep[0] = (uint32_t)best_off;
        }

        ll_freq[sq->ll_code]++;
        ml_freq[sq->ml_code]++;
        of_freq[sq->of_code]++;

        /* Insert skipped positions into hash chain for balanced/max */
        size_t next_pos = pos + best_len;
        if (chain && best_len <= 64) {
            for (size_t p = pos + 1; p < next_pos && p < limit; p++) {
                uint32_t ph = oriz_hash4(ori_read32(src + p), hash_bits);
                chain[p & chain_mask] = head[ph];
                head[ph] = (int32_t)p;
            }
        }
        pos = next_pos;
        anchor = pos;
    }

    /* Trailing literals */
    size_t tail_lits = src_len - anchor;
    if (tail_lits > 0) {
        memcpy(lits + lit_pos, src + anchor, tail_lits);
        lit_pos += tail_lits;
    }

    /* Serialize compressed block:
     * [mode=2 (1B)] [lit_len (4B)] [num_seqs (4B)]
     * [encoded literals stream]
     * [LL/ML/OF tANS norm headers]
     * [seq_bs_len (4B)] [interleaved backward sequence bitstream]
     */
    uint8_t *op = dst;
    uint8_t *oend = dst + dst_cap;
    if (op + 9 > oend) goto fallback_raw;

    *op++ = ORIZ_BLK_COMP;
    ori_write32(op, (uint32_t)lit_pos); op += 4;
    ori_write32(op, (uint32_t)num_seqs); op += 4;

    size_t enc_lit_len = 0;
    ori_status_t st = oriz_encode_literals(lits, lit_pos, op, (size_t)(oend - op), &enc_lit_len);
    if (st != ORI_OK) goto fallback_raw;
    op += enc_lit_len;

    if (num_seqs > 0) {
        uint16_t ll_norm[ORIZ_MAX_LL_CODE + 1];
        uint16_t ml_norm[ORIZ_MAX_ML_CODE + 1];
        uint16_t of_norm[ORIZ_MAX_OF_CODE + 1];

        fse_normalize_counts(ll_freq, ORIZ_MAX_LL_CODE + 1, ORIZ_SEQ_TSIZE, ll_norm);
        fse_normalize_counts(ml_freq, ORIZ_MAX_ML_CODE + 1, ORIZ_SEQ_TSIZE, ml_norm);
        fse_normalize_counts(of_freq, ORIZ_MAX_OF_CODE + 1, ORIZ_SEQ_TSIZE, of_norm);

        op = fse_write_norm(op, oend, ll_norm, ORIZ_MAX_LL_CODE + 1);
        if (!op) goto fallback_raw;
        op = fse_write_norm(op, oend, ml_norm, ORIZ_MAX_ML_CODE + 1);
        if (!op) goto fallback_raw;
        op = fse_write_norm(op, oend, of_norm, ORIZ_MAX_OF_CODE + 1);
        if (!op || op + 4 > oend) goto fallback_raw;

        fse_enc_sym_t ll_tt[ORIZ_MAX_LL_CODE + 1], ml_tt[ORIZ_MAX_ML_CODE + 1], of_tt[ORIZ_MAX_OF_CODE + 1];
        uint16_t ll_st[ORIZ_SEQ_TSIZE], ml_st[ORIZ_SEQ_TSIZE], of_st[ORIZ_SEQ_TSIZE];

        fse_build_tables(ll_norm, ORIZ_MAX_LL_CODE + 1, ORIZ_SEQ_TLOG, NULL, ll_tt, ll_st);
        fse_build_tables(ml_norm, ORIZ_MAX_ML_CODE + 1, ORIZ_SEQ_TLOG, NULL, ml_tt, ml_st);
        fse_build_tables(of_norm, ORIZ_MAX_OF_CODE + 1, ORIZ_SEQ_TLOG, NULL, of_tt, of_st);

        uint8_t *bs_size_slot = op;
        op += 4;

        fse_bw_t bw;
        fse_bw_init(&bw, op, (size_t)(oend - op));

        uint32_t s_ll = 0, s_ml = 0, s_of = 0;

        /* Encode sequences backward; decoder pops:
         * state updates (LL, ML, OF), then extra bits (LL_ev, ML_ev, OF_ev).
         * So encoder pushes in exact reverse order:
         * extra bits (OF_ev, ML_ev, LL_ev), then state updates (OF, ML, LL)!
         */
        for (size_t i = num_seqs; i > 0; i--) {
            const oriz_seq_t *sq = &seqs[i - 1];
            if (sq->of_eb) fse_bw_put(&bw, sq->of_ev, sq->of_eb);
            if (k_ml_eb[sq->ml_code]) fse_bw_put(&bw, sq->ml_ev, k_ml_eb[sq->ml_code]);
            if (k_ll_eb[sq->ll_code]) fse_bw_put(&bw, sq->ll_ev, k_ll_eb[sq->ll_code]);

            fse_encode_symbol(&bw, &s_of, sq->of_code, ORIZ_SEQ_TSIZE, of_tt, of_st);
            fse_encode_symbol(&bw, &s_ml, sq->ml_code, ORIZ_SEQ_TSIZE, ml_tt, ml_st);
            fse_encode_symbol(&bw, &s_ll, sq->ll_code, ORIZ_SEQ_TSIZE, ll_tt, ll_st);
        }

        /* Push initial states (decoder pops s_ll, s_ml, s_of -> push s_of, s_ml, s_ll) */
        fse_bw_put(&bw, s_of, ORIZ_SEQ_TLOG);
        fse_bw_put(&bw, s_ml, ORIZ_SEQ_TLOG);
        fse_bw_put(&bw, s_ll, ORIZ_SEQ_TLOG);

        size_t bslen = fse_bw_close(&bw);
        if (bw.overflow) goto fallback_raw;
        ori_write32(bs_size_slot, (uint32_t)bslen);
        op += bslen;
    }

    size_t comp_total = (size_t)(op - dst);
    if (comp_total < src_len + 1) {
        free(head); free(chain); free(lits); free(seqs);
        *out_len = comp_total;
        return ORI_OK;
    }

fallback_raw:
    free(head); free(chain); free(lits); free(seqs);
    if (dst_cap < 1 + src_len) return ORI_ERR_OUTPUT_TOO_SMALL;
    dst[0] = ORIZ_BLK_RAW;
    memcpy(dst + 1, src, src_len);
    *out_len = 1 + src_len;
    return ORI_OK;
}

/* =========================================================================
 * Ultra-Fast OriZ Block Decompressor
 * ========================================================================= */

static ori_status_t oriz_decompress_block(
    const uint8_t *src,
    size_t src_len,
    uint8_t *dst,
    size_t raw_len
) {
    if (src_len < 1) return ORI_ERR_CORRUPT_DATA;
    uint8_t mode = src[0];

    if (mode == ORIZ_BLK_RAW) {
        if (src_len != 1 + raw_len) return ORI_ERR_CORRUPT_DATA;
        if (raw_len > 0) memcpy(dst, src + 1, raw_len);
        return ORI_OK;
    }
    if (mode == ORIZ_BLK_RLE) {
        if (src_len != 2) return ORI_ERR_CORRUPT_DATA;
        if (raw_len > 0) memset(dst, src[1], raw_len);
        return ORI_OK;
    }
    if (mode != ORIZ_BLK_COMP || src_len < 9) return ORI_ERR_CORRUPT_DATA;

    const uint8_t *ip = src + 1;
    const uint8_t *iend = src + src_len;

    uint32_t lit_len = ori_read32(ip); ip += 4;
    uint32_t num_seqs = ori_read32(ip); ip += 4;
    if (lit_len > raw_len) return ORI_ERR_CORRUPT_DATA;

    /* Decode literals into scratch buffer (with 16-byte tail slop for wildcopy) */
    uint8_t *lits = (uint8_t *)malloc(lit_len + 32);
    if (!lits) return ORI_ERR_ALLOC;

    ori_status_t st = oriz_decode_literals(&ip, iend, lits, lit_len);
    if (st != ORI_OK) {
        free(lits);
        return st;
    }

    if (num_seqs == 0) {
        if (lit_len != raw_len) {
            free(lits);
            return ORI_ERR_CORRUPT_DATA;
        }
        if (lit_len > 0) memcpy(dst, lits, lit_len);
        free(lits);
        return ORI_OK;
    }

    uint16_t ll_norm[ORIZ_MAX_LL_CODE + 1];
    uint16_t ml_norm[ORIZ_MAX_ML_CODE + 1];
    uint16_t of_norm[ORIZ_MAX_OF_CODE + 1];

    ip = fse_read_norm(ip, iend, ll_norm, ORIZ_MAX_LL_CODE + 1, ORIZ_SEQ_TSIZE);
    if (!ip) { free(lits); return ORI_ERR_CORRUPT_DATA; }
    ip = fse_read_norm(ip, iend, ml_norm, ORIZ_MAX_ML_CODE + 1, ORIZ_SEQ_TSIZE);
    if (!ip) { free(lits); return ORI_ERR_CORRUPT_DATA; }
    ip = fse_read_norm(ip, iend, of_norm, ORIZ_MAX_OF_CODE + 1, ORIZ_SEQ_TSIZE);
    if (!ip || ip + 4 > iend) { free(lits); return ORI_ERR_CORRUPT_DATA; }

    uint32_t bslen = ori_read32(ip);
    ip += 4;
    if ((size_t)(iend - ip) < bslen) { free(lits); return ORI_ERR_CORRUPT_DATA; }

    fse_dec_entry_t ll_dec[ORIZ_SEQ_TSIZE];
    fse_dec_entry_t ml_dec[ORIZ_SEQ_TSIZE];
    fse_dec_entry_t of_dec[ORIZ_SEQ_TSIZE];

    fse_build_tables(ll_norm, ORIZ_MAX_LL_CODE + 1, ORIZ_SEQ_TLOG, ll_dec, NULL, NULL);
    fse_build_tables(ml_norm, ORIZ_MAX_ML_CODE + 1, ORIZ_SEQ_TLOG, ml_dec, NULL, NULL);
    fse_build_tables(of_norm, ORIZ_MAX_OF_CODE + 1, ORIZ_SEQ_TLOG, of_dec, NULL, NULL);

    fse_br_t br;
    if (fse_br_init(&br, ip, bslen) != 0) { free(lits); return ORI_ERR_CORRUPT_DATA; }

    fse_br_reload(&br);
    uint32_t s_ll = fse_br_get(&br, ORIZ_SEQ_TLOG);
    uint32_t s_ml = fse_br_get(&br, ORIZ_SEQ_TLOG);
    uint32_t s_of = fse_br_get(&br, ORIZ_SEQ_TLOG);

    uint32_t rep[3] = { 1, 4, 8 };
    const uint8_t *lp = lits;
    const uint8_t *lend = lits + lit_len;
    uint8_t *op = dst;
    uint8_t *oend = dst + raw_len;

    for (uint32_t i = 0; i < num_seqs; i++) {
        fse_br_reload(&br);
        fse_dec_entry_t ell = ll_dec[s_ll];
        fse_dec_entry_t eml = ml_dec[s_ml];
        fse_dec_entry_t eof = of_dec[s_of];

        s_ll = (uint32_t)ell.base + fse_br_get(&br, ell.nb_bits);
        s_ml = (uint32_t)eml.base + fse_br_get(&br, eml.nb_bits);
        s_of = (uint32_t)eof.base + fse_br_get(&br, eof.nb_bits);

        fse_br_reload(&br);
        uint8_t llc = ell.symbol;
        uint8_t mlc = eml.symbol;
        uint8_t ofc = eof.symbol;

        uint32_t ll = k_ll_base[llc] + (k_ll_eb[llc] ? fse_br_get(&br, k_ll_eb[llc]) : 0U);
        fse_br_reload(&br);
        uint32_t ml = k_ml_base[mlc] + (k_ml_eb[mlc] ? fse_br_get(&br, k_ml_eb[mlc]) : 0U);

        fse_br_reload(&br);
        uint32_t offset;
        if (ofc < 3) {
            offset = rep[ofc];
            if (ofc == 1) {
                rep[1] = rep[0];
                rep[0] = offset;
            } else if (ofc == 2) {
                rep[2] = rep[1];
                rep[1] = rep[0];
                rep[0] = offset;
            }
        } else {
            uint32_t k = (uint32_t)(ofc - 3);
            offset = (1U << k) + (k ? fse_br_get(&br, (int)k) : 0U);
            rep[2] = rep[1];
            rep[1] = rep[0];
            rep[0] = offset;
        }

        if (ORI_UNLIKELY((size_t)(lend - lp) < ll || (size_t)(oend - op) < ll)) {
            free(lits);
            return ORI_ERR_CORRUPT_DATA;
        }
        if (ll > 0) {
            if (ORI_LIKELY(op + ll + 16 <= oend)) {
                ori_wildcopy16(op, lp, op + ll);
            } else {
                memcpy(op, lp, ll);
            }
            lp += ll;
            op += ll;
        }

        if (ORI_UNLIKELY(offset == 0 || (size_t)(op - dst) < offset || (size_t)(oend - op) < ml)) {
            free(lits);
            return ORI_ERR_CORRUPT_DATA;
        }
        if (ORI_LIKELY(op + ml + 16 <= oend)) {
            ori_copy_match_wild(op, op - offset, ml);
        } else {
            ori_copy_match_safe(op, op - offset, ml);
        }
        op += ml;
    }

    /* Copy remaining literals */
    size_t tail = (size_t)(lend - lp);
    if ((size_t)(oend - op) != tail) {
        free(lits);
        return ORI_ERR_CORRUPT_DATA;
    }
    if (tail > 0) {
        memcpy(op, lp, tail);
    }

    free(lits);
    return ORI_OK;
}

/* =========================================================================
 * OriZ Parallel Frame Orchestration ("ORIZ" v1)
 * Header (32 bytes):
 *   0.. 3: Magic "ORIZ" (0x5A49524F)
 *   4.. 7: version(u16=1) | flags(u16=0)
 *   8..15: original_size (u64)
 *  16..19: block_size (u32)
 *  20..23: num_blocks (u32)
 *  24..31: content_xxh64 (u64)
 * Block directory: num_blocks * 8 bytes: (comp_size: u32, raw_size: u32)
 * Followed immediately by concatenated compressed blocks.
 * ========================================================================= */

size_t ori_oriz_bound(size_t src_len) {
    size_t block_size = 256U * 1024U;
    size_t nb = (src_len + block_size - 1) / block_size;
    if (nb == 0) nb = 1;
    return 32U + nb * 9U + src_len + 1024U;
}

typedef struct {
    const uint8_t *src;
    size_t src_len;
    size_t block_size;
    ori_level_t level;
    uint8_t **bufs;
    size_t *clens;
    size_t *rlens;
    ori_atomic_status_t status;
} oriz_comp_ctx_t;

static void oriz_comp_worker(size_t idx, void *vctx) {
    oriz_comp_ctx_t *ctx = (oriz_comp_ctx_t *)vctx;
    size_t off = idx * ctx->block_size;
    size_t len = ctx->src_len - off;
    if (len > ctx->block_size) len = ctx->block_size;
    ctx->rlens[idx] = len;

    size_t cap = len + 1024;
    uint8_t *buf = (uint8_t *)malloc(cap);
    if (!buf) {
        ori_status_record(&ctx->status, ORI_ERR_ALLOC);
        return;
    }

    size_t clen = 0;
    ori_status_t st = oriz_compress_block(ctx->src + off, len, buf, cap, &clen, ctx->level);
    if (st != ORI_OK) {
        free(buf);
        ori_status_record(&ctx->status, st);
        return;
    }
    ctx->bufs[idx] = buf;
    ctx->clens[idx] = clen;
}

ori_status_t ori_oriz_compress_alloc(
    const uint8_t *src, size_t src_len,
    uint8_t **out_buf, size_t *out_len,
    ori_level_t level, int num_threads
) {
    if ((!src && src_len > 0) || !out_buf || !out_len) {
        return ORI_ERR_INVALID_ARG;
    }
    *out_buf = NULL;
    *out_len = 0;

    int threads = (num_threads <= 0) ? ori_default_thread_count() : num_threads;
    size_t block_size = (level == ORI_LEVEL_MAX) ? (512U * 1024U) : (256U * 1024U);
    if (threads > 1 && src_len >= 512U * 1024U && src_len < 4U * 1024U * 1024U) {
        block_size = 256U * 1024U;
    }

    uint64_t hash = ori_xxh64(src, src_len, 0);

    if (src_len == 0) {
        uint8_t *dst = (uint8_t *)malloc(32);
        if (!dst) return ORI_ERR_ALLOC;
        ori_write32(dst, ORIZ_MAGIC);
        ori_write16(dst + 4, ORIZ_VERSION);
        ori_write16(dst + 6, 0);
        ori_write64(dst + 8, 0);
        ori_write32(dst + 16, (uint32_t)block_size);
        ori_write32(dst + 20, 0);
        ori_write64(dst + 24, hash);
        *out_buf = dst;
        *out_len = 32;
        return ORI_OK;
    }

    size_t num_blocks = (src_len + block_size - 1) / block_size;
    uint8_t **bufs = (uint8_t **)calloc(num_blocks, sizeof(uint8_t *));
    size_t *clens = (size_t *)calloc(num_blocks, sizeof(size_t));
    size_t *rlens = (size_t *)calloc(num_blocks, sizeof(size_t));
    if (!bufs || !clens || !rlens) {
        free(bufs); free(clens); free(rlens);
        return ORI_ERR_ALLOC;
    }

    oriz_comp_ctx_t ctx = {
        .src = src,
        .src_len = src_len,
        .block_size = block_size,
        .level = level,
        .bufs = bufs,
        .clens = clens,
        .rlens = rlens,
        .status = ORI_OK
    };
    ori_pool_parallel_for(num_blocks, threads, oriz_comp_worker, &ctx);

    ori_status_t st = ori_status_load(&ctx.status);
    size_t payload_total = 0;
    if (st == ORI_OK) {
        for (size_t i = 0; i < num_blocks; i++) payload_total += clens[i];
    }

    size_t header_total = 32U + num_blocks * 8U;
    uint8_t *dst = NULL;
    if (st == ORI_OK) {
        dst = (uint8_t *)malloc(header_total + payload_total);
        if (!dst) {
            st = ORI_ERR_ALLOC;
        } else {
            ori_write32(dst, ORIZ_MAGIC);
            ori_write16(dst + 4, ORIZ_VERSION);
            ori_write16(dst + 6, 0);
            ori_write64(dst + 8, (uint64_t)src_len);
            ori_write32(dst + 16, (uint32_t)block_size);
            ori_write32(dst + 20, (uint32_t)num_blocks);
            ori_write64(dst + 24, hash);

            uint8_t *dir = dst + 32;
            uint8_t *op = dst + header_total;
            for (size_t i = 0; i < num_blocks; i++) {
                ori_write32(dir + i * 8, (uint32_t)clens[i]);
                ori_write32(dir + i * 8 + 4, (uint32_t)rlens[i]);
                memcpy(op, bufs[i], clens[i]);
                op += clens[i];
            }
        }
    }

    for (size_t i = 0; i < num_blocks; i++) free(bufs[i]);
    free(bufs); free(clens); free(rlens);

    if (st != ORI_OK) {
        free(dst);
        return st;
    }
    *out_buf = dst;
    *out_len = header_total + payload_total;
    return ORI_OK;
}

typedef struct {
    const uint8_t *src;
    uint8_t *dst;
    const size_t *in_offs;
    const size_t *in_lens;
    const size_t *out_offs;
    const size_t *out_lens;
    ori_atomic_status_t status;
} oriz_dec_ctx_t;

static void oriz_dec_worker(size_t idx, void *vctx) {
    oriz_dec_ctx_t *ctx = (oriz_dec_ctx_t *)vctx;
    ori_status_t st = oriz_decompress_block(
        ctx->src + ctx->in_offs[idx],
        ctx->in_lens[idx],
        ctx->dst + ctx->out_offs[idx],
        ctx->out_lens[idx]
    );
    if (st != ORI_OK) {
        ori_status_record(&ctx->status, st);
    }
}

ori_status_t ori_oriz_decompress_alloc(
    const uint8_t *src, size_t src_len,
    uint8_t **out_buf, size_t *out_len,
    int num_threads
) {
    if (!src || !out_buf || !out_len || src_len < 32) {
        return ORI_ERR_INVALID_ARG;
    }
    *out_buf = NULL;
    *out_len = 0;

    if (ori_read32(src) != ORIZ_MAGIC) return ORI_ERR_CORRUPT_DATA;
    uint16_t version = ori_read16(src + 4);
    if (version != ORIZ_VERSION) return ORI_ERR_UNSUPPORTED;

    uint64_t orig_size = ori_read64(src + 8);
    uint32_t num_blocks = ori_read32(src + 20);
    uint64_t exp_hash = ori_read64(src + 24);

    if (orig_size == 0) {
        if (num_blocks != 0) return ORI_ERR_CORRUPT_DATA;
        if (ori_xxh64(NULL, 0, 0) != exp_hash) return ORI_ERR_CHECKSUM_MISMATCH;
        *out_buf = NULL;
        *out_len = 0;
        return ORI_OK;
    }

    size_t dir_bytes = (size_t)num_blocks * 8U;
    if (num_blocks == 0 || src_len < 32U + dir_bytes) {
        return ORI_ERR_CORRUPT_DATA;
    }

    size_t *in_offs  = (size_t *)malloc(num_blocks * sizeof(size_t));
    size_t *in_lens  = (size_t *)malloc(num_blocks * sizeof(size_t));
    size_t *out_offs = (size_t *)malloc(num_blocks * sizeof(size_t));
    size_t *out_lens = (size_t *)malloc(num_blocks * sizeof(size_t));
    if (!in_offs || !in_lens || !out_offs || !out_lens) {
        free(in_offs); free(in_lens); free(out_offs); free(out_lens);
        return ORI_ERR_ALLOC;
    }

    const uint8_t *dir = src + 32;
    size_t cur_in = 32U + dir_bytes;
    size_t cur_out = 0;
    for (uint32_t i = 0; i < num_blocks; i++) {
        uint32_t clen = ori_read32(dir + (size_t)i * 8);
        uint32_t rlen = ori_read32(dir + (size_t)i * 8 + 4);
        if (cur_in + clen > src_len || cur_out + rlen > orig_size) {
            free(in_offs); free(in_lens); free(out_offs); free(out_lens);
            return ORI_ERR_CORRUPT_DATA;
        }
        in_offs[i] = cur_in;
        in_lens[i] = clen;
        out_offs[i] = cur_out;
        out_lens[i] = rlen;
        cur_in += clen;
        cur_out += rlen;
    }

    if (cur_out != orig_size) {
        free(in_offs); free(in_lens); free(out_offs); free(out_lens);
        return ORI_ERR_CORRUPT_DATA;
    }

    /* Extra 32-byte tail slop so wildcopy16 / ori_copy_match_wild never read/write OOB */
    uint8_t *dst = (uint8_t *)malloc((size_t)orig_size + 32);
    if (!dst) {
        free(in_offs); free(in_lens); free(out_offs); free(out_lens);
        return ORI_ERR_ALLOC;
    }

    int threads = (num_threads <= 0) ? ori_default_thread_count() : num_threads;
    oriz_dec_ctx_t ctx = {
        .src = src,
        .dst = dst,
        .in_offs = in_offs,
        .in_lens = in_lens,
        .out_offs = out_offs,
        .out_lens = out_lens,
        .status = ORI_OK
    };
    ori_pool_parallel_for(num_blocks, threads, oriz_dec_worker, &ctx);

    free(in_offs); free(in_lens); free(out_offs); free(out_lens);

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
