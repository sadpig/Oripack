#include "ori_internal.h"

/* =========================================================================
 * Clean-Room OriBWT Codec
 * - Linear-time O(N) SA-IS (Induced Sorting) Burrows-Wheeler Transform
 * - Move-To-Front (MTF) + Bijective Base-2 RLE-0 (RUNA / RUNB)
 * - Multi-table Clustered Canonical Huffman (1..4 tables, 64-symbol groups,
 *   length-limited <= 15 bits via Package-Merge, fast 2-level table decode)
 * - Upfront parallel block directory ("OBWT" v1) for multi-core encode/decode
 * ========================================================================= */

#define OBWT_MAGIC        0x5457424FU /* "OBWT" LE */
#define OBWT_VERSION      1U
#define OBWT_BLK_RAW      0U
#define OBWT_BLK_RLE      1U
#define OBWT_BLK_BWT      2U

#define BWT_ALPHA_SIZE    258 /* 0=RUNA, 1=RUNB, 2..256=MTF(1..255)+1, 257=EOB */
#define BWT_GROUP_SIZE    64
#define BWT_MAX_TABLES    4
#define BWT_ROOT_BITS     10
#define BWT_ROOT_SIZE     (1U << BWT_ROOT_BITS)

/* =========================================================================
 * Linear-Time O(N) SA-IS Suffix Array Construction
 * ========================================================================= */

static void sais_get_buckets(
    const uint32_t *S,
    int32_t *bkt,
    size_t n,
    size_t K,
    int end
) {
    memset(bkt, 0, K * sizeof(int32_t));
    for (size_t i = 0; i < n; i++) {
        bkt[S[i]]++;
    }
    int32_t sum = 0;
    for (size_t i = 0; i < K; i++) {
        sum += bkt[i];
        bkt[i] = end ? sum : (sum - bkt[i]);
    }
}

static void sais_induce_l(
    const uint32_t *S,
    int32_t *SA,
    const uint8_t *t,
    int32_t *bkt,
    size_t n,
    size_t K
) {
    sais_get_buckets(S, bkt, n, K, 0);
    for (size_t i = 0; i < n; i++) {
        int32_t j = SA[i] - 1;
        if (j >= 0 && t[j] == 0) {
            SA[bkt[S[j]]++] = j;
        }
    }
}

static void sais_induce_s(
    const uint32_t *S,
    int32_t *SA,
    const uint8_t *t,
    int32_t *bkt,
    size_t n,
    size_t K
) {
    sais_get_buckets(S, bkt, n, K, 1);
    for (size_t i = n; i > 0; i--) {
        int32_t j = SA[i - 1] - 1;
        if (j >= 0 && t[j] == 1) {
            SA[--bkt[S[j]]] = j;
        }
    }
}

ORI_ALWAYS_INLINE int sais_is_lms(const uint8_t *t, size_t i) {
    return (i > 0 && t[i] == 1 && t[i - 1] == 0);
}

static int sais_build(const uint32_t *S, int32_t *SA, size_t n, size_t K) {
    uint8_t *t = (uint8_t *)malloc(n);
    int32_t *bkt = (int32_t *)malloc(K * sizeof(int32_t));
    if (!t || !bkt) {
        free(t);
        free(bkt);
        return -1;
    }

    /* Classify S-type (1) and L-type (0) suffixes */
    t[n - 1] = 1;
    if (n >= 2) {
        t[n - 2] = 0;
        for (size_t i = n - 2; i > 0; i--) {
            size_t idx = i - 1;
            if (S[idx] < S[idx + 1]) t[idx] = 1;
            else if (S[idx] > S[idx + 1]) t[idx] = 0;
            else t[idx] = t[idx + 1];
        }
    }

    /* Stage 1: Put all LMS characters at the ends of their S-buckets */
    for (size_t i = 0; i < n; i++) SA[i] = -1;
    sais_get_buckets(S, bkt, n, K, 1);
    for (size_t i = 1; i < n; i++) {
        if (sais_is_lms(t, i)) {
            SA[--bkt[S[i]]] = (int32_t)i;
        }
    }

    /* Induce-sort LMS substrings */
    sais_induce_l(S, SA, t, bkt, n, K);
    sais_induce_s(S, SA, t, bkt, n, K);

    /* Compact sorted LMS positions into SA[0..n1-1] */
    size_t n1 = 0;
    for (size_t i = 0; i < n; i++) {
        int32_t p = SA[i];
        if (p > 0 && sais_is_lms(t, (size_t)p)) {
            SA[n1++] = p;
        }
    }

    /* Assign lexicographic names to LMS substrings */
    for (size_t i = n1; i < n; i++) SA[i] = -1;
    uint32_t name = 0;
    int32_t prev = -1;
    for (size_t i = 0; i < n1; i++) {
        int32_t pos = SA[i];
        int diff = 0;
        if (prev < 0) {
            diff = 1;
        } else {
            for (size_t d = 0; d < n; d++) {
                size_t p1 = (size_t)pos + d;
                size_t p2 = (size_t)prev + d;
                if (S[p1] != S[p2] || t[p1] != t[p2]) {
                    diff = 1;
                    break;
                }
                if (d > 0 && (sais_is_lms(t, p1) || sais_is_lms(t, p2))) {
                    break;
                }
            }
        }
        if (diff && prev >= 0) {
            name++;
        }
        prev = pos;
        SA[n1 + ((size_t)pos >> 1)] = (int32_t)name;
    }

    /* Build reduced string S1 of length n1 */
    uint32_t *S1 = (uint32_t *)malloc(n1 * sizeof(uint32_t));
    int32_t *SA1 = (int32_t *)malloc(n1 * sizeof(int32_t));
    int32_t *lms_pos = (int32_t *)malloc(n1 * sizeof(int32_t));
    if (!S1 || !SA1 || !lms_pos) {
        free(S1); free(SA1); free(lms_pos); free(t); free(bkt);
        return -1;
    }

    size_t j = 0;
    for (size_t i = n1; i < n; i++) {
        if (SA[i] >= 0) {
            S1[j++] = (uint32_t)SA[i];
        }
    }

    /* Collect LMS positions in text order */
    j = 0;
    for (size_t i = 1; i < n; i++) {
        if (sais_is_lms(t, i)) {
            lms_pos[j++] = (int32_t)i;
        }
    }

    /* Stage 2: Solve reduced problem */
    if ((size_t)(name + 1) < n1) {
        if (sais_build(S1, SA1, n1, (size_t)(name + 1)) != 0) {
            free(S1); free(SA1); free(lms_pos); free(t); free(bkt);
            return -1;
        }
    } else {
        for (size_t i = 0; i < n1; i++) {
            SA1[S1[i]] = (int32_t)i;
        }
    }

    /* Stage 3: Final induced sort using exact LMS order */
    for (size_t i = 0; i < n; i++) SA[i] = -1;
    sais_get_buckets(S, bkt, n, K, 1);
    for (size_t i = n1; i > 0; i--) {
        int32_t p = lms_pos[SA1[i - 1]];
        SA[--bkt[S[p]]] = p;
    }

    sais_induce_l(S, SA, t, bkt, n, K);
    sais_induce_s(S, SA, t, bkt, n, K);

    free(S1);
    free(SA1);
    free(lms_pos);
    free(t);
    free(bkt);
    return 0;
}

/* =========================================================================
 * Bitstream & 2-Level Huffman Table Helpers for OriBWT
 * ========================================================================= */

typedef struct {
    uint8_t *out;
    uint8_t *end;
    uint64_t bitbuf;
    int bitcnt;
    int overflow;
} bwt_bw_t;

ORI_ALWAYS_INLINE void bwt_bw_init(bwt_bw_t *bw, uint8_t *dst, size_t cap) {
    bw->out = dst;
    bw->end = dst + cap;
    bw->bitbuf = 0;
    bw->bitcnt = 0;
    bw->overflow = 0;
}

ORI_ALWAYS_INLINE void bwt_bw_put(bwt_bw_t *bw, uint64_t val, int bits) {
    bw->bitbuf |= (val << bw->bitcnt);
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

static void bwt_bw_flush(bwt_bw_t *bw) {
    while (bw->bitcnt > 0) {
        if (ORI_LIKELY(bw->out < bw->end)) {
            *bw->out++ = (uint8_t)(bw->bitbuf & 0xFFU);
        } else {
            bw->overflow = 1;
        }
        bw->bitbuf >>= 8;
        bw->bitcnt -= 8;
    }
}

/* Decode table entry (32-bit):
 * bits  0.. 7: bits consumed (or subtable bit width)
 * bits  8..11: kind (0=invalid, 1=symbol, 2=subtable)
 * bits 16..31: symbol (0..257) or subtable offset
 */
#define BWT_KIND_INVALID  0U
#define BWT_KIND_SYM      1U
#define BWT_KIND_SUB      2U
#define BWT_PACK(k, b, v) (((uint32_t)(b) & 0xFFU) | (((uint32_t)(k) & 0x0FU) << 8) | ((uint32_t)(v) << 16))
#define BWT_BITS(e)       ((e) & 0xFFU)
#define BWT_KIND(e)       (((e) >> 8) & 0x0FU)
#define BWT_VAL(e)        ((e) >> 16)

static int bwt_build_dec_table(const uint8_t *lengths, int num_syms, uint32_t *table, size_t cap) {
    uint16_t count[16];
    memset(count, 0, sizeof(count));
    int max_len = 0;
    for (int i = 0; i < num_syms; i++) {
        if (lengths[i] > 15) return -1;
        if (lengths[i] > 0) {
            count[lengths[i]]++;
            if (lengths[i] > max_len) max_len = lengths[i];
        }
    }
    if (max_len == 0) return -1;

    int32_t left = 1;
    int total = 0;
    for (int l = 1; l <= 15; l++) {
        left = (left << 1) - count[l];
        total += count[l];
        if (left < 0) return -1;
    }
    if (left > 0 && !(total == 1 && count[1] == 1)) return -1;

    uint16_t next_code[16];
    uint16_t code = 0;
    next_code[0] = 0;
    for (int l = 1; l <= 15; l++) {
        code = (uint16_t)((code + count[l - 1]) << 1);
        next_code[l] = code;
    }

    memset(table, 0, BWT_ROOT_SIZE * sizeof(uint32_t));
    uint8_t sub_max[BWT_ROOT_SIZE];
    memset(sub_max, 0, sizeof(sub_max));

    uint16_t sym_rev[BWT_ALPHA_SIZE];
    for (int s = 0; s < num_syms; s++) {
        int l = lengths[s];
        if (l == 0) continue;
        uint16_t rev = ori_bitrev16(next_code[l]++, l);
        sym_rev[s] = rev;
        if (l > BWT_ROOT_BITS) {
            uint16_t p = rev & (BWT_ROOT_SIZE - 1U);
            if ((uint8_t)(l - BWT_ROOT_BITS) > sub_max[p]) {
                sub_max[p] = (uint8_t)(l - BWT_ROOT_BITS);
            }
        }
    }

    size_t next_sub = BWT_ROOT_SIZE;
    for (size_t p = 0; p < BWT_ROOT_SIZE; p++) {
        if (sub_max[p] > 0) {
            size_t sz = 1U << sub_max[p];
            if (next_sub + sz > cap) return -1;
            table[p] = BWT_PACK(BWT_KIND_SUB, sub_max[p], (uint32_t)next_sub);
            memset(table + next_sub, 0, sz * sizeof(uint32_t));
            next_sub += sz;
        }
    }

    for (int s = 0; s < num_syms; s++) {
        int l = lengths[s];
        if (l == 0) continue;
        uint16_t rev = sym_rev[s];
        if (l <= BWT_ROOT_BITS) {
            uint32_t ent = BWT_PACK(BWT_KIND_SYM, l, (uint32_t)s);
            size_t step = 1U << l;
            for (size_t idx = rev; idx < BWT_ROOT_SIZE; idx += step) {
                table[idx] = ent;
            }
        } else {
            uint16_t p = rev & (BWT_ROOT_SIZE - 1U);
            uint32_t sub_ent = table[p];
            size_t off = BWT_VAL(sub_ent);
            size_t sz = 1U << BWT_BITS(sub_ent);
            uint32_t ent = BWT_PACK(BWT_KIND_SYM, l - BWT_ROOT_BITS, (uint32_t)s);
            size_t step = 1U << (l - BWT_ROOT_BITS);
            for (size_t idx = rev >> BWT_ROOT_BITS; idx < sz; idx += step) {
                table[off + idx] = ent;
            }
        }
    }
    return 0;
}

/* =========================================================================
 * OriBWT Block Compressor (SA-IS BWT -> MTF -> RLE-0 -> Multi-Table Huffman)
 * ========================================================================= */

static ori_status_t bwt_compress_block(
    const uint8_t *src,
    size_t src_len,
    uint8_t *dst,
    size_t dst_cap,
    size_t *out_len
) {
    if (src_len == 0) {
        if (dst_cap < 1) return ORI_ERR_OUTPUT_TOO_SMALL;
        dst[0] = OBWT_BLK_RAW;
        *out_len = 1;
        return ORI_OK;
    }

    /* Quick RLE check */
    uint8_t b0 = src[0];
    int all_same = 1;
    for (size_t i = 1; i < src_len; i++) {
        if (src[i] != b0) { all_same = 0; break; }
    }
    if (all_same) {
        if (dst_cap < 2) return ORI_ERR_OUTPUT_TOO_SMALL;
        dst[0] = OBWT_BLK_RLE;
        dst[1] = b0;
        *out_len = 2;
        return ORI_OK;
    }

    if (src_len < 32) {
        if (dst_cap < 1 + src_len) return ORI_ERR_OUTPUT_TOO_SMALL;
        dst[0] = OBWT_BLK_RAW;
        memcpy(dst + 1, src, src_len);
        *out_len = 1 + src_len;
        return ORI_OK;
    }

    /* 1. Build SA via linear-time O(N) SA-IS */
    size_t n = src_len + 1;
    uint32_t *S = (uint32_t *)malloc(n * sizeof(uint32_t));
    int32_t *SA = (int32_t *)malloc(n * sizeof(int32_t));
    uint8_t *bwt = (uint8_t *)malloc(src_len);
    if (!S || !SA || !bwt) {
        free(S); free(SA); free(bwt);
        return ORI_ERR_ALLOC;
    }

    for (size_t i = 0; i < src_len; i++) S[i] = (uint32_t)src[i] + 1U;
    S[src_len] = 0;

    if (sais_build(S, SA, n, 257) != 0) {
        free(S); free(SA); free(bwt);
        return ORI_ERR_ALLOC;
    }

    uint32_t primary_index = 0;
    size_t bo = 0;
    for (size_t i = 0; i < n; i++) {
        if (SA[i] == 0) {
            primary_index = (uint32_t)i;
        } else {
            bwt[bo++] = src[SA[i] - 1];
        }
    }
    free(S);
    free(SA);

    /* 2. Move-To-Front + Bijective Base-2 RLE-0 (RUNA=0, RUNB=1, MTF+1=2..256, EOB=257) */
    uint8_t mtf[256];
    for (int i = 0; i < 256; i++) mtf[i] = (uint8_t)i;

    uint16_t *syms = (uint16_t *)malloc((src_len + 16) * sizeof(uint16_t));
    if (!syms) {
        free(bwt);
        return ORI_ERR_ALLOC;
    }

    size_t num_syms = 0;
    size_t zero_run = 0;
    uint8_t prev_b = 0;
    int have_prev = 0;

    for (size_t i = 0; i < src_len; i++) {
        uint8_t c = bwt[i];
        if (have_prev && c == prev_b) {
            /* MTF index 0 fast path! */
            zero_run++;
            continue;
        }
        have_prev = 1;
        prev_b = c;

        int pos = 0;
        while (mtf[pos] != c) pos++;
        if (pos == 0) {
            zero_run++;
        } else {
            /* Flush any pending zero run using RUNA(0) / RUNB(1) */
            while (zero_run > 0) {
                syms[num_syms++] = (uint16_t)((zero_run & 1U) ? 0U : 1U);
                zero_run = (zero_run - 1U) >> 1;
            }
            /* Move c to front */
            memmove(mtf + 1, mtf, (size_t)pos);
            mtf[0] = c;
            syms[num_syms++] = (uint16_t)(pos + 1);
        }
    }
    while (zero_run > 0) {
        syms[num_syms++] = (uint16_t)((zero_run & 1U) ? 0U : 1U);
        zero_run = (zero_run - 1U) >> 1;
    }
    syms[num_syms++] = 257U; /* EOB */
    free(bwt);

    /* 3. Multi-Table Clustered Canonical Huffman (1..4 tables, groups of 64 symbols) */
    size_t num_groups = (num_syms + BWT_GROUP_SIZE - 1) / BWT_GROUP_SIZE;
    int num_tables = (num_syms >= 2048) ? BWT_MAX_TABLES : 1;

    uint8_t *selectors = (uint8_t *)calloc(num_groups, 1);
    if (!selectors) {
        free(syms);
        return ORI_ERR_ALLOC;
    }

    uint8_t tbl_lens[BWT_MAX_TABLES][BWT_ALPHA_SIZE];
    uint16_t tbl_codes[BWT_MAX_TABLES][BWT_ALPHA_SIZE];

    if (num_tables == 1) {
        uint32_t freq[BWT_ALPHA_SIZE];
        memset(freq, 0, sizeof(freq));
        for (size_t i = 0; i < num_syms; i++) freq[syms[i]]++;
        ori_build_limited_huffman(freq, BWT_ALPHA_SIZE, 15, tbl_lens[0]);
        ori_assign_canonical_codes(tbl_lens[0], BWT_ALPHA_SIZE, tbl_codes[0]);
    } else {
        /* Initialize selectors by dividing groups evenly into num_tables buckets */
        for (size_t g = 0; g < num_groups; g++) {
            selectors[g] = (uint8_t)((g * (size_t)num_tables) / num_groups);
        }

        /* 4 iterations of k-means style table refinement */
        uint32_t freqs[BWT_MAX_TABLES][BWT_ALPHA_SIZE];
        for (int iter = 0; iter < 4; iter++) {
            memset(freqs, 0, sizeof(freqs));
            for (size_t g = 0; g < num_groups; g++) {
                int t = selectors[g];
                size_t start = g * BWT_GROUP_SIZE;
                size_t end = start + BWT_GROUP_SIZE;
                if (end > num_syms) end = num_syms;
                for (size_t i = start; i < end; i++) {
                    freqs[t][syms[i]]++;
                }
            }
            /* Ensure every active symbol has non-zero frequency in every table so any group can choose any table */
            uint32_t global_present[BWT_ALPHA_SIZE];
            memset(global_present, 0, sizeof(global_present));
            for (int t = 0; t < num_tables; t++) {
                for (int s = 0; s < BWT_ALPHA_SIZE; s++) {
                    global_present[s] |= freqs[t][s];
                }
            }
            for (int t = 0; t < num_tables; t++) {
                for (int s = 0; s < BWT_ALPHA_SIZE; s++) {
                    if (global_present[s] && freqs[t][s] == 0) {
                        freqs[t][s] = 1;
                    }
                }
                ori_build_limited_huffman(freqs[t], BWT_ALPHA_SIZE, 15, tbl_lens[t]);
            }

            if (iter < 3) {
                for (size_t g = 0; g < num_groups; g++) {
                    size_t start = g * BWT_GROUP_SIZE;
                    size_t end = start + BWT_GROUP_SIZE;
                    if (end > num_syms) end = num_syms;
                    int best_t = 0;
                    uint32_t best_cost = UINT32_MAX;
                    for (int t = 0; t < num_tables; t++) {
                        uint32_t cost = 0;
                        for (size_t i = start; i < end; i++) {
                            cost += tbl_lens[t][syms[i]];
                        }
                        if (cost < best_cost) {
                            best_cost = cost;
                            best_t = t;
                        }
                    }
                    selectors[g] = (uint8_t)best_t;
                }
            }
        }
        for (int t = 0; t < num_tables; t++) {
            ori_assign_canonical_codes(tbl_lens[t], BWT_ALPHA_SIZE, tbl_codes[t]);
        }
    }

    /* 4. Serialize block:
     * [mode=2 (1B)] [primary_index (4B)] [num_tables (1B)] [num_groups (4B)]
     * [table lengths: per table, packed 4-bit nibbles (129 bytes)]
     * [selectors: if num_tables > 1, 2 bits per group]
     * [Huffman symbol bitstream]
     */
    if (dst_cap < 10) {
        free(selectors); free(syms);
        return ORI_ERR_OUTPUT_TOO_SMALL;
    }

    uint8_t *op = dst;
    *op++ = OBWT_BLK_BWT;
    ori_write32(op, primary_index); op += 4;
    *op++ = (uint8_t)num_tables;
    ori_write32(op, (uint32_t)num_groups); op += 4;

    bwt_bw_t bw;
    bwt_bw_init(&bw, op, dst_cap - 10);

    for (int t = 0; t < num_tables; t++) {
        for (int s = 0; s < BWT_ALPHA_SIZE; s++) {
            bwt_bw_put(&bw, tbl_lens[t][s], 4);
        }
    }

    if (num_tables > 1) {
        for (size_t g = 0; g < num_groups; g++) {
            bwt_bw_put(&bw, selectors[g], 2);
        }
    }

    for (size_t g = 0; g < num_groups; g++) {
        int t = (num_tables > 1) ? selectors[g] : 0;
        const uint8_t *lens = tbl_lens[t];
        const uint16_t *codes = tbl_codes[t];
        size_t start = g * BWT_GROUP_SIZE;
        size_t end = start + BWT_GROUP_SIZE;
        if (end > num_syms) end = num_syms;
        for (size_t i = start; i < end; i++) {
            uint16_t sym = syms[i];
            bwt_bw_put(&bw, codes[sym], lens[sym]);
        }
    }
    bwt_bw_flush(&bw);

    free(selectors);
    free(syms);

    size_t comp_len = (size_t)(bw.out - dst);
    if (!bw.overflow && comp_len < src_len + 1) {
        *out_len = comp_len;
        return ORI_OK;
    }

    if (dst_cap < 1 + src_len) return ORI_ERR_OUTPUT_TOO_SMALL;
    dst[0] = OBWT_BLK_RAW;
    memcpy(dst + 1, src, src_len);
    *out_len = 1 + src_len;
    return ORI_OK;
}

/* =========================================================================
 * OriBWT Block Decompressor (2-Level Huffman -> Inverse RLE-0/MTF -> LF-Map)
 * ========================================================================= */

static ori_status_t bwt_decompress_block(
    const uint8_t *src,
    size_t src_len,
    uint8_t *dst,
    size_t raw_len
) {
    if (src_len < 1) return ORI_ERR_CORRUPT_DATA;
    uint8_t mode = src[0];

    if (mode == OBWT_BLK_RAW) {
        if (src_len != 1 + raw_len) return ORI_ERR_CORRUPT_DATA;
        if (raw_len > 0) memcpy(dst, src + 1, raw_len);
        return ORI_OK;
    }
    if (mode == OBWT_BLK_RLE) {
        if (src_len != 2) return ORI_ERR_CORRUPT_DATA;
        if (raw_len > 0) memset(dst, src[1], raw_len);
        return ORI_OK;
    }
    if (mode != OBWT_BLK_BWT || src_len < 10) return ORI_ERR_CORRUPT_DATA;

    uint32_t primary_index = ori_read32(src + 1);
    int num_tables = src[5];
    uint32_t num_groups = ori_read32(src + 6);
    if (num_tables < 1 || num_tables > BWT_MAX_TABLES || primary_index > raw_len || primary_index == 0) {
        return ORI_ERR_CORRUPT_DATA;
    }
    if (num_groups == 0 || num_groups > (raw_len / BWT_GROUP_SIZE) + 16) {
        return ORI_ERR_CORRUPT_DATA;
    }

    const uint8_t *ip = src + 10;
    const uint8_t *iend = src + src_len;
    uint64_t bitbuf = 0;
    int bitsleft = 0;

#define BWT_FILL() do { \
    while (bitsleft <= 56 && ip < iend) { \
        bitbuf |= (uint64_t)(*ip++) << bitsleft; \
        bitsleft += 8; \
    } \
} while (0)

    uint32_t dec_tables[BWT_MAX_TABLES][2048];
    for (int t = 0; t < num_tables; t++) {
        uint8_t lens[BWT_ALPHA_SIZE];
        for (int s = 0; s < BWT_ALPHA_SIZE; s++) {
            if (bitsleft < 4) BWT_FILL();
            if (bitsleft < 4) return ORI_ERR_CORRUPT_DATA;
            lens[s] = (uint8_t)(bitbuf & 0x0FU);
            bitbuf >>= 4;
            bitsleft -= 4;
        }
        if (bwt_build_dec_table(lens, BWT_ALPHA_SIZE, dec_tables[t], 2048) != 0) {
            return ORI_ERR_CORRUPT_DATA;
        }
    }

    uint8_t *selectors = (uint8_t *)calloc(num_groups, 1);
    uint8_t *bwt = (uint8_t *)malloc(raw_len);
    if (!selectors || !bwt) {
        free(selectors); free(bwt);
        return ORI_ERR_ALLOC;
    }

    if (num_tables > 1) {
        for (uint32_t g = 0; g < num_groups; g++) {
            if (bitsleft < 2) BWT_FILL();
            if (bitsleft < 2) { free(selectors); free(bwt); return ORI_ERR_CORRUPT_DATA; }
            selectors[g] = (uint8_t)(bitbuf & 3U);
            bitbuf >>= 2;
            bitsleft -= 2;
            if (selectors[g] >= num_tables) {
                free(selectors); free(bwt); return ORI_ERR_CORRUPT_DATA;
            }
        }
    }

    /* Decode Huffman symbols -> Inverse RLE-0 -> Inverse MTF directly into bwt[0..raw_len-1] */
    uint8_t mtf[256];
    for (int i = 0; i < 256; i++) mtf[i] = (uint8_t)i;

    size_t out_pos = 0;
    size_t run_power = 1;
    size_t run_acc = 0;
    int got_eob = 0;

    for (uint32_t g = 0; g < num_groups && !got_eob; g++) {
        const uint32_t *tbl = dec_tables[(num_tables > 1) ? selectors[g] : 0];
        for (int k = 0; k < BWT_GROUP_SIZE; k++) {
            if (bitsleft < 16) BWT_FILL();
            uint32_t e = tbl[bitbuf & (BWT_ROOT_SIZE - 1U)];
            uint32_t kind = BWT_KIND(e);
            int nb = (int)BWT_BITS(e);
            if (kind == BWT_KIND_SUB) {
                if (bitsleft < BWT_ROOT_BITS) { free(selectors); free(bwt); return ORI_ERR_CORRUPT_DATA; }
                uint32_t mask = (1U << BWT_BITS(e)) - 1U;
                uint32_t se = tbl[BWT_VAL(e) + ((bitbuf >> BWT_ROOT_BITS) & mask)];
                kind = BWT_KIND(se);
                nb = BWT_ROOT_BITS + (int)BWT_BITS(se);
                e = se;
            }
            if (kind != BWT_KIND_SYM || nb > bitsleft) {
                free(selectors); free(bwt); return ORI_ERR_CORRUPT_DATA;
            }
            bitbuf >>= nb;
            bitsleft -= nb;
            uint32_t sym = BWT_VAL(e);

            if (sym <= 1U) {
                /* RUNA (0) adds 1*power, RUNB (1) adds 2*power */
                run_acc += (sym + 1U) * run_power;
                run_power <<= 1;
                if (out_pos + run_acc > raw_len) {
                    free(selectors); free(bwt); return ORI_ERR_CORRUPT_DATA;
                }
            } else {
                if (run_acc > 0) {
                    memset(bwt + out_pos, mtf[0], run_acc);
                    out_pos += run_acc;
                    run_acc = 0;
                    run_power = 1;
                }
                if (sym == 257U) {
                    got_eob = 1;
                    break;
                }
                if (out_pos >= raw_len || sym > 256U) {
                    free(selectors); free(bwt); return ORI_ERR_CORRUPT_DATA;
                }
                int pos = (int)(sym - 1U);
                uint8_t c = mtf[pos];
                memmove(mtf + 1, mtf, (size_t)pos);
                mtf[0] = c;
                bwt[out_pos++] = c;
            }
        }
    }
#undef BWT_FILL

    free(selectors);

    if (!got_eob || out_pos != raw_len) {
        free(bwt);
        return ORI_ERR_CORRUPT_DATA;
    }

    /* Inverse Sentinel BWT via O(N) LF-Mapping:
     * L[i] = '$' at i == primary_index, else bwt[i < primary_index ? i : i - 1].
     * F[0] = '$', F[1..raw_len] = sorted bytes of bwt.
     * Start at idx = 0 (suffix '$', preceded by original last byte).
     */
    size_t n = raw_len + 1;
    uint32_t counts[256];
    memset(counts, 0, sizeof(counts));
    for (size_t i = 0; i < raw_len; i++) counts[bwt[i]]++;

    uint32_t base[256];
    uint32_t sum = 1; /* F[0] is sentinel '$' */
    for (int c = 0; c < 256; c++) {
        base[c] = sum;
        sum += counts[c];
    }

    uint32_t *lf = (uint32_t *)malloc(n * sizeof(uint32_t));
    if (!lf) {
        free(bwt);
        return ORI_ERR_ALLOC;
    }

    for (size_t i = 0; i < primary_index; i++) {
        uint8_t c = bwt[i];
        lf[i] = base[c]++;
    }
    lf[primary_index] = 0;
    for (size_t i = primary_index; i < raw_len; i++) {
        uint8_t c = bwt[i];
        lf[i + 1] = base[c]++;
    }

    uint32_t idx = 0;
    for (size_t k = raw_len; k > 0; k--) {
        if (idx == primary_index) {
            free(lf); free(bwt);
            return ORI_ERR_CORRUPT_DATA;
        }
        uint8_t c = (idx < primary_index) ? bwt[idx] : bwt[idx - 1];
        dst[k - 1] = c;
        idx = lf[idx];
    }

    free(lf);
    free(bwt);
    return (idx == primary_index) ? ORI_OK : ORI_ERR_CORRUPT_DATA;
}

/* =========================================================================
 * OriBWT Parallel Frame Orchestration ("OBWT" v1)
 * ========================================================================= */

size_t ori_oribwt_bound(size_t src_len) {
    size_t block_size = 256U * 1024U;
    size_t nb = (src_len + block_size - 1) / block_size;
    if (nb == 0) nb = 1;
    return 32U + nb * 9U + src_len + 1024U;
}

typedef struct {
    const uint8_t *src;
    size_t src_len;
    size_t block_size;
    uint8_t **bufs;
    size_t *clens;
    size_t *rlens;
    ori_atomic_status_t status;
} obwt_comp_ctx_t;

static void obwt_comp_worker(size_t idx, void *vctx) {
    obwt_comp_ctx_t *ctx = (obwt_comp_ctx_t *)vctx;
    size_t off = idx * ctx->block_size;
    size_t len = ctx->src_len - off;
    if (len > ctx->block_size) len = ctx->block_size;
    ctx->rlens[idx] = len;

    size_t cap = len + 2048;
    uint8_t *buf = (uint8_t *)malloc(cap);
    if (!buf) {
        ori_status_record(&ctx->status, ORI_ERR_ALLOC);
        return;
    }

    size_t clen = 0;
    ori_status_t st = bwt_compress_block(ctx->src + off, len, buf, cap, &clen);
    if (st != ORI_OK) {
        free(buf);
        ori_status_record(&ctx->status, st);
        return;
    }
    ctx->bufs[idx] = buf;
    ctx->clens[idx] = clen;
}

ori_status_t ori_oribwt_compress_alloc(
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
    size_t block_size;
    switch (level) {
        case ORI_LEVEL_FAST:     block_size = 256U * 1024U; break;
        case ORI_LEVEL_MAX:      block_size = 900U * 1024U; break;
        case ORI_LEVEL_BALANCED:
        default:                 block_size = 512U * 1024U; break;
    }

    uint64_t hash = ori_xxh64(src, src_len, 0);

    if (src_len == 0) {
        uint8_t *dst = (uint8_t *)malloc(32);
        if (!dst) return ORI_ERR_ALLOC;
        ori_write32(dst, OBWT_MAGIC);
        ori_write16(dst + 4, OBWT_VERSION);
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

    obwt_comp_ctx_t ctx = {
        .src = src,
        .src_len = src_len,
        .block_size = block_size,
        .bufs = bufs,
        .clens = clens,
        .rlens = rlens,
        .status = ORI_OK
    };
    ori_pool_parallel_for(num_blocks, threads, obwt_comp_worker, &ctx);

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
            ori_write32(dst, OBWT_MAGIC);
            ori_write16(dst + 4, OBWT_VERSION);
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
} obwt_dec_ctx_t;

static void obwt_dec_worker(size_t idx, void *vctx) {
    obwt_dec_ctx_t *ctx = (obwt_dec_ctx_t *)vctx;
    ori_status_t st = bwt_decompress_block(
        ctx->src + ctx->in_offs[idx],
        ctx->in_lens[idx],
        ctx->dst + ctx->out_offs[idx],
        ctx->out_lens[idx]
    );
    if (st != ORI_OK) {
        ori_status_record(&ctx->status, st);
    }
}

ori_status_t ori_oribwt_decompress_alloc(
    const uint8_t *src, size_t src_len,
    uint8_t **out_buf, size_t *out_len,
    int num_threads
) {
    if (!src || !out_buf || !out_len || src_len < 32) {
        return ORI_ERR_INVALID_ARG;
    }
    *out_buf = NULL;
    *out_len = 0;

    if (ori_read32(src) != OBWT_MAGIC) return ORI_ERR_CORRUPT_DATA;
    if (ori_read16(src + 4) != OBWT_VERSION) return ORI_ERR_UNSUPPORTED;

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

    uint8_t *dst = (uint8_t *)malloc((size_t)orig_size);
    if (!dst) {
        free(in_offs); free(in_lens); free(out_offs); free(out_lens);
        return ORI_ERR_ALLOC;
    }

    int threads = (num_threads <= 0) ? ori_default_thread_count() : num_threads;
    obwt_dec_ctx_t ctx = {
        .src = src,
        .dst = dst,
        .in_offs = in_offs,
        .in_lens = in_lens,
        .out_offs = out_offs,
        .out_lens = out_lens,
        .status = ORI_OK
    };
    ori_pool_parallel_for(num_blocks, threads, obwt_dec_worker, &ctx);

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
