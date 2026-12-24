#include "ori_internal.h"

/* =========================================================================
 * Clean-Room C17 LZIP v1 ("LZIP") + LZMA1 Range-Coded Codec
 * Spec: LZIP v1 Format Specification (lc=3, lp=0, pb=2, 11-bit range coder)
 * Zero third-party libraries.
 * ========================================================================= */

#define LZMA_PROB_BITS 11
#define LZMA_PROB_TOTAL (1U << LZMA_PROB_BITS)
#define LZMA_PROB_INIT (LZMA_PROB_TOTAL >> 1)
#define LZMA_MOVE_BITS 5
#define LZMA_TOP_VALUE (1U << 24)

#define LZMA_NUM_STATES 12
#define LZMA_POS_BITS 2
#define LZMA_NUM_POS_STATES (1U << LZMA_POS_BITS)
#define LZMA_POS_MASK (LZMA_NUM_POS_STATES - 1U)
#define LZMA_LC 3
#define LZMA_LIT_CONTEXTS (1U << LZMA_LC)

#define LZMA_MIN_MATCH 2
#define LZMA_MAX_MATCH 273
#define LZMA_LEN_LOW_BITS 3
#define LZMA_LEN_MID_BITS 3
#define LZMA_LEN_HIGH_BITS 8
#define LZMA_NUM_LEN_TO_POS_STATES 4
#define LZMA_ALIGN_BITS 4

typedef struct {
    uint16_t choice;
    uint16_t choice2;
    uint16_t low[LZMA_NUM_POS_STATES][1U << LZMA_LEN_LOW_BITS];
    uint16_t mid[LZMA_NUM_POS_STATES][1U << LZMA_LEN_MID_BITS];
    uint16_t high[1U << LZMA_LEN_HIGH_BITS];
} lzma_len_model_t;

typedef struct {
    uint16_t is_match[LZMA_NUM_STATES][LZMA_NUM_POS_STATES];
    uint16_t is_rep[LZMA_NUM_STATES];
    uint16_t is_rep_g0[LZMA_NUM_STATES];
    uint16_t is_rep_g1[LZMA_NUM_STATES];
    uint16_t is_rep_g2[LZMA_NUM_STATES];
    uint16_t is_rep0_long[LZMA_NUM_STATES][LZMA_NUM_POS_STATES];
    uint16_t pos_slot[LZMA_NUM_LEN_TO_POS_STATES][64];
    uint16_t pos_special[115];
    uint16_t pos_align[1U << LZMA_ALIGN_BITS];
    uint16_t lit[LZMA_LIT_CONTEXTS][0x300];
    lzma_len_model_t match_len;
    lzma_len_model_t rep_len;
} lzma_model_t;

static void lzma_model_init(lzma_model_t *m) {
    uint16_t *p = (uint16_t *)m;
    size_t count = sizeof(*m) / sizeof(uint16_t);
    for (size_t i = 0; i < count; i++) p[i] = LZMA_PROB_INIT;
}

static inline uint32_t lzma_state_lit(uint32_t s) {
    return (s < 4) ? 0 : (s < 10 ? s - 3 : s - 6);
}
static inline uint32_t lzma_state_match(uint32_t s) { return s < 7 ? 7 : 10; }
static inline uint32_t lzma_state_rep(uint32_t s) { return s < 7 ? 8 : 11; }
static inline uint32_t lzma_state_short_rep(uint32_t s) { return s < 7 ? 9 : 11; }

static inline uint32_t lzma_len_to_pos_state(uint32_t len) {
    uint32_t v = len - LZMA_MIN_MATCH;
    return v < LZMA_NUM_LEN_TO_POS_STATES ? v : (LZMA_NUM_LEN_TO_POS_STATES - 1);
}

static inline uint32_t lzma_get_pos_slot(uint32_t dist) {
    if (dist < 4) return dist;
    uint32_t msb = 31U - (uint32_t)__builtin_clz(dist);
    return (msb << 1) + ((dist >> (msb - 1)) & 1U);
}

/* --- Range Encoder --- */
typedef struct {
    uint8_t *buf;
    size_t pos;
    size_t cap;
    uint64_t low;
    uint32_t range;
    uint8_t cache;
    uint64_t cache_size;
    int error;
} lzma_renc_t;

static void renc_init(lzma_renc_t *rc, size_t initial_cap) {
    rc->buf = (uint8_t *)malloc(initial_cap);
    rc->pos = 0;
    rc->cap = rc->buf ? initial_cap : 0;
    rc->low = 0;
    rc->range = 0xFFFFFFFFU;
    rc->cache = 0;
    rc->cache_size = 1;
    rc->error = rc->buf ? 0 : 1;
}

static inline void renc_put_byte(lzma_renc_t *rc, uint8_t b) {
    if (ORI_UNLIKELY(rc->pos >= rc->cap)) {
        size_t ncap = rc->cap * 2;
        if (ncap < 4096) ncap = 4096;
        uint8_t *nb = (uint8_t *)realloc(rc->buf, ncap);
        if (!nb) { rc->error = 1; return; }
        rc->buf = nb;
        rc->cap = ncap;
    }
    rc->buf[rc->pos++] = b;
}

static void renc_shift_low(lzma_renc_t *rc) {
    if ((uint32_t)rc->low < 0xFF000000U || (rc->low >> 32) != 0) {
        uint8_t temp = rc->cache;
        do {
            renc_put_byte(rc, (uint8_t)(temp + (uint8_t)(rc->low >> 32)));
            temp = 0xFFU;
        } while (--rc->cache_size != 0);
        rc->cache = (uint8_t)((uint32_t)rc->low >> 24);
    }
    rc->cache_size++;
    rc->low = (uint64_t)((uint32_t)rc->low << 8);
}

static inline void renc_bit(lzma_renc_t *rc, uint16_t *prob, uint32_t bit) {
    uint32_t p = *prob;
    uint32_t bound = (rc->range >> LZMA_PROB_BITS) * p;
    if (bit == 0) {
        rc->range = bound;
        *prob = (uint16_t)(p + ((LZMA_PROB_TOTAL - p) >> LZMA_MOVE_BITS));
    } else {
        rc->low += bound;
        rc->range -= bound;
        *prob = (uint16_t)(p - (p >> LZMA_MOVE_BITS));
    }
    if (rc->range < LZMA_TOP_VALUE) {
        rc->range <<= 8;
        renc_shift_low(rc);
    }
}

static inline void renc_direct(lzma_renc_t *rc, uint32_t val, int bits) {
    for (int i = bits - 1; i >= 0; i--) {
        rc->range >>= 1;
        if ((val >> i) & 1U) rc->low += rc->range;
        if (rc->range < LZMA_TOP_VALUE) {
            rc->range <<= 8;
            renc_shift_low(rc);
        }
    }
}

static void renc_tree(lzma_renc_t *rc, uint16_t *probs, int num_bits, uint32_t sym) {
    uint32_t m = 1;
    for (int i = num_bits - 1; i >= 0; i--) {
        uint32_t bit = (sym >> i) & 1U;
        renc_bit(rc, &probs[m], bit);
        m = (m << 1) | bit;
    }
}

static void renc_tree_rev(lzma_renc_t *rc, uint16_t *probs, int num_bits, uint32_t sym) {
    uint32_t m = 1;
    for (int i = 0; i < num_bits; i++) {
        uint32_t bit = sym & 1U;
        renc_bit(rc, &probs[m], bit);
        m = (m << 1) | bit;
        sym >>= 1;
    }
}

static void renc_len(lzma_renc_t *rc, lzma_len_model_t *lm, uint32_t len, uint32_t pos_state) {
    uint32_t v = len - LZMA_MIN_MATCH;
    if (v < 8) {
        renc_bit(rc, &lm->choice, 0);
        renc_tree(rc, lm->low[pos_state], LZMA_LEN_LOW_BITS, v);
    } else {
        renc_bit(rc, &lm->choice, 1);
        if (v < 16) {
            renc_bit(rc, &lm->choice2, 0);
            renc_tree(rc, lm->mid[pos_state], LZMA_LEN_MID_BITS, v - 8);
        } else {
            renc_bit(rc, &lm->choice2, 1);
            renc_tree(rc, lm->high, LZMA_LEN_HIGH_BITS, v - 16);
        }
    }
}

static void renc_dist(lzma_renc_t *rc, lzma_model_t *m, uint32_t dist, uint32_t len) {
    uint32_t slot = lzma_get_pos_slot(dist);
    renc_tree(rc, m->pos_slot[lzma_len_to_pos_state(len)], 6, slot);
    if (slot >= 4) {
        int footer_bits = (int)((slot >> 1) - 1);
        uint32_t base = (2U | (slot & 1U)) << footer_bits;
        uint32_t rem = dist - base;
        if (slot < 14) {
            renc_tree_rev(rc, m->pos_special + base - slot, footer_bits, rem);
        } else {
            renc_direct(rc, rem >> LZMA_ALIGN_BITS, footer_bits - LZMA_ALIGN_BITS);
            renc_tree_rev(rc, m->pos_align, LZMA_ALIGN_BITS, rem & ((1U << LZMA_ALIGN_BITS) - 1U));
        }
    }
}

static void renc_literal(lzma_renc_t *rc, uint16_t *probs, uint8_t sym, uint8_t match_byte, int use_match) {
    uint32_t ctx = 1;
    if (use_match) {
        for (int i = 7; i >= 0; i--) {
            uint32_t mbit = (match_byte >> i) & 1U;
            uint32_t bit = (sym >> i) & 1U;
            renc_bit(rc, &probs[((1U + mbit) << 8) + ctx], bit);
            ctx = (ctx << 1) | bit;
            if (mbit != bit) {
                for (int j = i - 1; j >= 0; j--) {
                    uint32_t b2 = (sym >> j) & 1U;
                    renc_bit(rc, &probs[ctx], b2);
                    ctx = (ctx << 1) | b2;
                }
                return;
            }
        }
    } else {
        for (int i = 7; i >= 0; i--) {
            uint32_t bit = (sym >> i) & 1U;
            renc_bit(rc, &probs[ctx], bit);
            ctx = (ctx << 1) | bit;
        }
    }
}

/* --- Range Decoder --- */
typedef struct {
    const uint8_t *ip;
    const uint8_t *iend;
    uint32_t range;
    uint32_t code;
    int overread;
    int error;
} lzma_rdec_t;

static int rdec_init(lzma_rdec_t *rc, const uint8_t *src, size_t len) {
    if (len < 5 || src[0] != 0) return 0;
    rc->ip = src + 1;
    rc->iend = src + len;
    rc->range = 0xFFFFFFFFU;
    rc->code = 0;
    rc->overread = 0;
    rc->error = 0;
    for (int i = 0; i < 4; i++) {
        rc->code = (rc->code << 8) | *rc->ip++;
    }
    return 1;
}

static inline void rdec_norm(lzma_rdec_t *rc) {
    if (rc->range < LZMA_TOP_VALUE) {
        rc->range <<= 8;
        if (rc->ip < rc->iend) {
            rc->code = (rc->code << 8) | *rc->ip++;
        } else {
            rc->code <<= 8;
            rc->overread++;
            if (rc->overread > 8) {
                rc->error = 1;
            }
        }
    }
}

static inline uint32_t rdec_bit(lzma_rdec_t *rc, uint16_t *prob) {
    uint32_t p = *prob;
    uint32_t bound = (rc->range >> LZMA_PROB_BITS) * p;
    if (rc->code < bound) {
        rc->range = bound;
        *prob = (uint16_t)(p + ((LZMA_PROB_TOTAL - p) >> LZMA_MOVE_BITS));
        rdec_norm(rc);
        return 0;
    } else {
        rc->range -= bound;
        rc->code -= bound;
        *prob = (uint16_t)(p - (p >> LZMA_MOVE_BITS));
        rdec_norm(rc);
        return 1;
    }
}

static inline uint32_t rdec_direct(lzma_rdec_t *rc, int bits) {
    uint32_t v = 0;
    for (int i = 0; i < bits; i++) {
        rc->range >>= 1;
        uint32_t t = (rc->code - rc->range) >> 31;
        rc->code -= rc->range & (t - 1U);
        v = (v << 1) | (1U - t);
        rdec_norm(rc);
    }
    return v;
}

static uint32_t rdec_tree(lzma_rdec_t *rc, uint16_t *probs, int num_bits) {
    uint32_t m = 1;
    for (int i = 0; i < num_bits; i++) {
        m = (m << 1) | rdec_bit(rc, &probs[m]);
    }
    return m - (1U << num_bits);
}

static uint32_t rdec_tree_rev(lzma_rdec_t *rc, uint16_t *probs, int num_bits) {
    uint32_t m = 1;
    uint32_t sym = 0;
    for (int i = 0; i < num_bits; i++) {
        uint32_t bit = rdec_bit(rc, &probs[m]);
        m = (m << 1) | bit;
        sym |= (bit << i);
    }
    return sym;
}

static uint32_t rdec_len(lzma_rdec_t *rc, lzma_len_model_t *lm, uint32_t pos_state) {
    if (rdec_bit(rc, &lm->choice) == 0) {
        return LZMA_MIN_MATCH + rdec_tree(rc, lm->low[pos_state], LZMA_LEN_LOW_BITS);
    }
    if (rdec_bit(rc, &lm->choice2) == 0) {
        return LZMA_MIN_MATCH + 8 + rdec_tree(rc, lm->mid[pos_state], LZMA_LEN_MID_BITS);
    }
    return LZMA_MIN_MATCH + 16 + rdec_tree(rc, lm->high, LZMA_LEN_HIGH_BITS);
}

static uint32_t rdec_dist(lzma_rdec_t *rc, lzma_model_t *m, uint32_t len) {
    uint32_t slot = rdec_tree(rc, m->pos_slot[lzma_len_to_pos_state(len)], 6);
    if (slot < 4) return slot;
    int footer_bits = (int)((slot >> 1) - 1);
    uint32_t base = (2U | (slot & 1U)) << footer_bits;
    if (slot < 14) {
        return base + rdec_tree_rev(rc, m->pos_special + base - slot, footer_bits);
    }
    uint32_t direct = rdec_direct(rc, footer_bits - LZMA_ALIGN_BITS) << LZMA_ALIGN_BITS;
    return base + direct + rdec_tree_rev(rc, m->pos_align, LZMA_ALIGN_BITS);
}

#define LZIP_HASH_BITS 16
#define LZIP_HASH_SIZE (1U << LZIP_HASH_BITS)

ori_status_t ori_lzip_compress_alloc(
    const uint8_t *src, size_t src_len,
    uint8_t **out_buf, size_t *out_len,
    ori_level_t level
) {
    if ((!src && src_len > 0) || !out_buf || !out_len) return ORI_ERR_INVALID_ARG;
    *out_buf = NULL;
    *out_len = 0;

    /* Dict size: 1 MiB (ds = 20) for fast, 4 MiB (ds = 22) for balanced/max */
    uint8_t ds_byte = (level == ORI_LEVEL_FAST) ? 20U : 22U;
    size_t dict_size = 1U << ds_byte;

    lzma_model_t *m = (lzma_model_t *)malloc(sizeof(lzma_model_t));
    int32_t *hash_tbl = (int32_t *)malloc(LZIP_HASH_SIZE * sizeof(int32_t));
    if (!m || !hash_tbl) {
        free(m); free(hash_tbl);
        return ORI_ERR_ALLOC;
    }
    lzma_model_init(m);
    for (size_t i = 0; i < LZIP_HASH_SIZE; i++) hash_tbl[i] = -1;

    lzma_renc_t rc;
    renc_init(&rc, src_len / 2 + 4096);
    if (rc.error) {
        free(m); free(hash_tbl);
        return ORI_ERR_ALLOC;
    }

    /* 6-byte LZIP v1 header */
    renc_put_byte(&rc, 'L');
    renc_put_byte(&rc, 'Z');
    renc_put_byte(&rc, 'I');
    renc_put_byte(&rc, 'P');
    renc_put_byte(&rc, 1);
    renc_put_byte(&rc, ds_byte);

    uint32_t state = 0;
    uint32_t rep[4] = {0, 0, 0, 0};
    size_t pos = 0;

    while (pos < src_len && !rc.error) {
        uint32_t pos_state = (uint32_t)(pos & LZMA_POS_MASK);

        /* 1. Check rep0 match first */
        int best_rep = -1;
        size_t best_rep_len = 0;
        for (int r = 0; r < 4; r++) {
            size_t d = (size_t)rep[r] + 1;
            if (d <= pos && d <= dict_size) {
                size_t max_ml = src_len - pos;
                if (max_ml > LZMA_MAX_MATCH) max_ml = LZMA_MAX_MATCH;
                if (src[pos] == src[pos - d]) {
                    size_t ml = ori_match_len(src + pos - d, src + pos, src + pos + max_ml);
                    if (ml > best_rep_len) {
                        best_rep_len = ml;
                        best_rep = r;
                    }
                }
            }
        }

        if (best_rep >= 0 && best_rep_len >= 2) {
            renc_bit(&rc, &m->is_match[state][pos_state], 1);
            renc_bit(&rc, &m->is_rep[state], 1);
            if (best_rep == 0) {
                renc_bit(&rc, &m->is_rep_g0[state], 0);
                renc_bit(&rc, &m->is_rep0_long[state][pos_state], 1);
            } else {
                renc_bit(&rc, &m->is_rep_g0[state], 1);
                uint32_t dist_r = rep[best_rep];
                if (best_rep == 1) {
                    renc_bit(&rc, &m->is_rep_g1[state], 0);
                } else {
                    renc_bit(&rc, &m->is_rep_g1[state], 1);
                    renc_bit(&rc, &m->is_rep_g2[state], (uint32_t)(best_rep == 3));
                    if (best_rep == 3) rep[3] = rep[2];
                    rep[2] = rep[1];
                }
                rep[1] = rep[0];
                rep[0] = dist_r;
            }
            renc_len(&rc, &m->rep_len, (uint32_t)best_rep_len, pos_state);
            state = lzma_state_rep(state);
            if (pos + 4 <= src_len) {
                uint32_t h = (ori_read32(src + pos) * 0x1E35A7BDU) >> (32 - LZIP_HASH_BITS);
                hash_tbl[h] = (int32_t)pos;
            }
            pos += best_rep_len;
            continue;
        }

        /* 2. Check 4-byte hash match */
        size_t match_len = 0;
        size_t match_dist = 0;
        if (pos + 4 <= src_len) {
            uint32_t v = ori_read32(src + pos);
            uint32_t h = (v * 0x1E35A7BDU) >> (32 - LZIP_HASH_BITS);
            int32_t cand = hash_tbl[h];
            hash_tbl[h] = (int32_t)pos;
            if (cand >= 0 && (pos - (size_t)cand) <= dict_size && ori_read32(src + cand) == v) {
                size_t max_ml = src_len - pos;
                if (max_ml > LZMA_MAX_MATCH) max_ml = LZMA_MAX_MATCH;
                match_len = 4 + ori_match_len(src + cand + 4, src + pos + 4, src + pos + max_ml);
                match_dist = pos - (size_t)cand - 1;
            }
        }

        if (match_len >= 4) {
            renc_bit(&rc, &m->is_match[state][pos_state], 1);
            renc_bit(&rc, &m->is_rep[state], 0);
            state = lzma_state_match(state);
            renc_len(&rc, &m->match_len, (uint32_t)match_len, pos_state);
            renc_dist(&rc, m, (uint32_t)match_dist, (uint32_t)match_len);
            rep[3] = rep[2];
            rep[2] = rep[1];
            rep[1] = rep[0];
            rep[0] = (uint32_t)match_dist;
            pos += match_len;
        } else {
            /* 3. Emit literal */
            renc_bit(&rc, &m->is_match[state][pos_state], 0);
            uint8_t prev_b = pos > 0 ? src[pos - 1] : 0;
            uint32_t lctx = prev_b >> (8 - LZMA_LC);
            uint8_t match_b = (state >= 7 && (size_t)rep[0] + 1 <= pos) ? src[pos - ((size_t)rep[0] + 1)] : 0;
            renc_literal(&rc, m->lit[lctx], src[pos], match_b, state >= 7);
            state = lzma_state_lit(state);
            pos++;
        }
    }

    /* Emit EOS marker: match with dist = 0xFFFFFFFF, len = 2 */
    uint32_t eos_ps = (uint32_t)(pos & LZMA_POS_MASK);
    renc_bit(&rc, &m->is_match[state][eos_ps], 1);
    renc_bit(&rc, &m->is_rep[state], 0);
    renc_len(&rc, &m->match_len, LZMA_MIN_MATCH, eos_ps);
    renc_dist(&rc, m, 0xFFFFFFFFU, LZMA_MIN_MATCH);

    for (int i = 0; i < 5; i++) renc_shift_low(&rc);

    free(m);
    free(hash_tbl);

    if (rc.error) {
        free(rc.buf);
        return ORI_ERR_ALLOC;
    }

    /* 20-byte LZIP v1 trailer: CRC32 (u32), DataSize (u64), MemberSize (u64) */
    uint32_t crc = ori_crc32(0, src, src_len);
    uint64_t data_size = (uint64_t)src_len;
    uint64_t member_size = (uint64_t)rc.pos + 20ULL;
    uint8_t trailer[20];
    ori_write32(trailer, crc);
    ori_write64(trailer + 4, data_size);
    ori_write64(trailer + 12, member_size);
    for (int i = 0; i < 20; i++) renc_put_byte(&rc, trailer[i]);

    if (rc.error) {
        free(rc.buf);
        return ORI_ERR_ALLOC;
    }
    *out_buf = rc.buf;
    *out_len = rc.pos;
    return ORI_OK;
}

ori_status_t ori_lzip_decompress_alloc(
    const uint8_t *src, size_t src_len,
    uint8_t **out_buf, size_t *out_len
) {
    if (!src || !out_buf || !out_len || src_len < 36) return ORI_ERR_INVALID_ARG;
    *out_buf = NULL;
    *out_len = 0;

    if (memcmp(src, "LZIP", 4) != 0 || src[4] != 1) return ORI_ERR_CORRUPT_DATA;

    uint32_t exp_crc = ori_read32(src + src_len - 20);
    uint64_t exp_data_size = ori_read64(src + src_len - 16);
    uint64_t exp_member_size = ori_read64(src + src_len - 8);
    if (exp_member_size > src_len || exp_data_size > 2ULL * 1024ULL * 1024ULL * 1024ULL) {
        return ORI_ERR_CORRUPT_DATA;
    }

    size_t target = (size_t)exp_data_size;
    size_t init_cap = src_len < (SIZE_MAX / 4) ? (src_len * 4) : target;
    if (init_cap < 65536U) init_cap = 65536U;
    if (target > 0 && init_cap > target) init_cap = target;
    if (init_cap == 0) init_cap = 1;

    lzma_model_t *m = (lzma_model_t *)malloc(sizeof(lzma_model_t));
    uint8_t *dst = (uint8_t *)malloc(init_cap);
    if (!m || !dst) {
        free(m); free(dst);
        return ORI_ERR_ALLOC;
    }
    size_t cap = init_cap;
    lzma_model_init(m);

    lzma_rdec_t rc;
    if (!rdec_init(&rc, src + 6, src_len - 26)) {
        free(m); free(dst);
        return ORI_ERR_CORRUPT_DATA;
    }

    uint32_t state = 0;
    uint32_t rep[4] = {0, 0, 0, 0};
    size_t out_pos = 0;

    while (1) {
        if (ORI_UNLIKELY(rc.error)) {
            free(m); free(dst);
            return ORI_ERR_CORRUPT_DATA;
        }
        uint32_t pos_state = (uint32_t)(out_pos & LZMA_POS_MASK);
        if (rdec_bit(&rc, &m->is_match[state][pos_state]) == 0) {
            if (out_pos >= target) { free(m); free(dst); return ORI_ERR_CORRUPT_DATA; }
            if (out_pos + 1 > cap) {
                size_t new_cap = cap < (target / 2) ? (cap * 2) : target;
                if (new_cap < out_pos + 1) new_cap = out_pos + 1;
                uint8_t *nd = (uint8_t *)realloc(dst, new_cap);
                if (!nd) { free(m); free(dst); return ORI_ERR_ALLOC; }
                dst = nd;
                cap = new_cap;
            }
            uint8_t prev_b = out_pos > 0 ? dst[out_pos - 1] : 0;
            uint32_t lctx = prev_b >> (8 - LZMA_LC);
            uint16_t *probs = m->lit[lctx];
            uint32_t sym = 1;
            if (state >= 7) {
                uint8_t mb = ((size_t)rep[0] + 1 <= out_pos) ? dst[out_pos - ((size_t)rep[0] + 1)] : 0;
                do {
                    uint32_t mbit = (mb >> 7) & 1U;
                    mb <<= 1;
                    uint32_t bit = rdec_bit(&rc, &probs[((1U + mbit) << 8) + sym]);
                    sym = (sym << 1) | bit;
                    if (mbit != bit) break;
                } while (sym < 0x100);
            }
            while (sym < 0x100) {
                sym = (sym << 1) | rdec_bit(&rc, &probs[sym]);
            }
            dst[out_pos++] = (uint8_t)(sym & 0xFFU);
            state = lzma_state_lit(state);
        } else {
            uint32_t len = 0;
            if (rdec_bit(&rc, &m->is_rep[state]) == 1) {
                if (rdec_bit(&rc, &m->is_rep_g0[state]) == 0) {
                    if (rdec_bit(&rc, &m->is_rep0_long[state][pos_state]) == 0) {
                        if (out_pos >= target || (size_t)rep[0] + 1 > out_pos) {
                            free(m); free(dst); return ORI_ERR_CORRUPT_DATA;
                        }
                        if (out_pos + 1 > cap) {
                            size_t new_cap = cap < (target / 2) ? (cap * 2) : target;
                            if (new_cap < out_pos + 1) new_cap = out_pos + 1;
                            uint8_t *nd = (uint8_t *)realloc(dst, new_cap);
                            if (!nd) { free(m); free(dst); return ORI_ERR_ALLOC; }
                            dst = nd;
                            cap = new_cap;
                        }
                        dst[out_pos] = dst[out_pos - ((size_t)rep[0] + 1)];
                        out_pos++;
                        state = lzma_state_short_rep(state);
                        continue;
                    }
                } else {
                    uint32_t d;
                    if (rdec_bit(&rc, &m->is_rep_g1[state]) == 0) {
                        d = rep[1];
                    } else {
                        if (rdec_bit(&rc, &m->is_rep_g2[state]) == 0) {
                            d = rep[2];
                        } else {
                            d = rep[3];
                            rep[3] = rep[2];
                        }
                        rep[2] = rep[1];
                    }
                    rep[1] = rep[0];
                    rep[0] = d;
                }
                len = rdec_len(&rc, &m->rep_len, pos_state);
                state = lzma_state_rep(state);
            } else {
                rep[3] = rep[2];
                rep[2] = rep[1];
                rep[1] = rep[0];
                len = rdec_len(&rc, &m->match_len, pos_state);
                state = lzma_state_match(state);
                uint32_t dist = rdec_dist(&rc, m, len);
                if (dist == 0xFFFFFFFFU) {
                    break; /* EOS marker */
                }
                rep[0] = dist;
            }

            size_t d = (size_t)rep[0] + 1;
            if (d > out_pos || out_pos + len > target) {
                free(m); free(dst);
                return ORI_ERR_CORRUPT_DATA;
            }
            if (out_pos + len > cap) {
                size_t new_cap = cap < (target / 2) ? (cap * 2) : target;
                if (new_cap < out_pos + len) new_cap = out_pos + len;
                uint8_t *nd = (uint8_t *)realloc(dst, new_cap);
                if (!nd) { free(m); free(dst); return ORI_ERR_ALLOC; }
                dst = nd;
                cap = new_cap;
            }
            for (uint32_t i = 0; i < len; i++) {
                dst[out_pos] = dst[out_pos - d];
                out_pos++;
            }
        }
    }

    free(m);

    if (out_pos != target) {
        free(dst);
        return ORI_ERR_CORRUPT_DATA;
    }
    uint32_t act_crc = ori_crc32(0, dst, out_pos);
    if (act_crc != exp_crc) {
        free(dst);
        return ORI_ERR_CHECKSUM_MISMATCH;
    }
    *out_buf = dst;
    *out_len = out_pos;
    return ORI_OK;
}
