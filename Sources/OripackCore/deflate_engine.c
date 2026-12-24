#include "ori_internal.h"
#include <pthread.h>

/* =========================================================================
 * Clean-Room RFC 1951 DEFLATE + RFC 1952 GZIP Engine
 * - Package-Merge exact length-limited Canonical Huffman (<= 15 / <= 7 bits)
 * - Hash-chain lazy-matching LZ77 + ARM64 hybrid scalar/NEON match-length scan
 * - Ultra-fast 64-bit branchless bit-buffer + 2-level Huffman table Inflate
 * - Parallel pigz-style single-member GZIP compression + multi-member Gunzip
 * - 100% interoperable with macOS /usr/bin/gzip and /usr/bin/unzip
 * ========================================================================= */

#define DEF_LITLEN_SYMS  286
#define DEF_DIST_SYMS    30
#define DEF_PRECODE_SYMS 19
#define DEF_MAX_BITS     15
#define DEF_WINDOW_SIZE  32768U
#define DEF_WINDOW_MASK  (DEF_WINDOW_SIZE - 1U)
#define DEF_HASH_BITS    15
#define DEF_HASH_SIZE    (1U << DEF_HASH_BITS)
#define DEF_MIN_MATCH    3U
#define DEF_MAX_MATCH    258U

static const uint16_t k_len_base[29] = {
    3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31,
    35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258
};
static const uint8_t k_len_extra[29] = {
    0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2,
    3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0
};
static const uint16_t k_dist_base[30] = {
    1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193,
    257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577
};
static const uint8_t k_dist_extra[30] = {
    0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6,
    7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13
};
static const uint8_t k_precode_order[19] = {
    16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15
};

/* =========================================================================
 * Exact Length-Limited Canonical Huffman via Package-Merge
 * ========================================================================= */

typedef struct {
    uint64_t weight;
    uint16_t sym;
} pm_sym_t;

void ori_build_limited_huffman(
    const uint32_t *freqs,
    int num_syms,
    int max_bits,
    uint8_t *out_lengths
) {
    memset(out_lengths, 0, (size_t)num_syms);

    pm_sym_t syms[288];
    int k = 0;
    for (int i = 0; i < num_syms; i++) {
        if (freqs[i] > 0) {
            syms[k].weight = (uint64_t)freqs[i];
            syms[k].sym = (uint16_t)i;
            k++;
        }
    }

    if (k == 0) {
        return;
    }
    if (k == 1) {
        out_lengths[syms[0].sym] = 1;
        return;
    }

    /* Insertion sort active symbols ascending by weight (stable on sym) */
    for (int i = 1; i < k; i++) {
        pm_sym_t key = syms[i];
        int j = i - 1;
        while (j >= 0 && (syms[j].weight > key.weight ||
                          (syms[j].weight == key.weight && syms[j].sym > key.sym))) {
            syms[j + 1] = syms[j];
            j--;
        }
        syms[j + 1] = key;
    }

    /* Limit max_bits to at least ceil(log2(k)) */
    int min_bits = 1;
    while ((1 << min_bits) < k) min_bits++;
    if (max_bits < min_bits) max_bits = min_bits;
    if (max_bits > 15) max_bits = 15;

    /* Package-Merge across max_bits levels */
    enum { MAX_ITEMS = 600 };
    uint64_t cur_w[MAX_ITEMS];
    uint64_t next_w[MAX_ITEMS];
    uint64_t pkg_w[MAX_ITEMS];
    uint8_t is_pkg[16][MAX_ITEMS];

    int cur_n = k;
    for (int i = 0; i < k; i++) {
        cur_w[i] = syms[i].weight;
        is_pkg[0][i] = 0;
    }

    for (int d = 1; d < max_bits; d++) {
        int num_pkgs = cur_n / 2;
        for (int i = 0; i < num_pkgs; i++) {
            pkg_w[i] = cur_w[2 * i] + cur_w[2 * i + 1];
        }

        /* Merge sorted leaves syms[0..k-1] with sorted pkg_w[0..num_pkgs-1] */
        int li = 0, pi = 0, out_n = 0;
        while (li < k && pi < num_pkgs) {
            if (syms[li].weight <= pkg_w[pi]) {
                next_w[out_n] = syms[li].weight;
                is_pkg[d][out_n] = 0;
                li++;
            } else {
                next_w[out_n] = pkg_w[pi];
                is_pkg[d][out_n] = 1;
                pi++;
            }
            out_n++;
        }
        while (li < k) {
            next_w[out_n] = syms[li].weight;
            is_pkg[d][out_n] = 0;
            li++;
            out_n++;
        }
        while (pi < num_pkgs) {
            next_w[out_n] = pkg_w[pi];
            is_pkg[d][out_n] = 1;
            pi++;
            out_n++;
        }

        memcpy(cur_w, next_w, (size_t)out_n * sizeof(uint64_t));
        cur_n = out_n;
    }

    /* Traceback from top level (max_bits - 1) down to 0 */
    uint8_t len_by_rank[288];
    memset(len_by_rank, 0, (size_t)k);

    int need = 2 * k - 2;
    for (int d = max_bits - 1; d >= 0; d--) {
        int leaves = 0;
        int pkgs = 0;
        for (int j = 0; j < need; j++) {
            if (is_pkg[d][j]) {
                pkgs++;
            } else {
                leaves++;
            }
        }
        for (int j = 0; j < leaves; j++) {
            len_by_rank[j]++;
        }
        need = 2 * pkgs;
    }

    for (int i = 0; i < k; i++) {
        out_lengths[syms[i].sym] = len_by_rank[i];
    }
}

void ori_assign_canonical_codes(
    const uint8_t *lengths,
    int num_syms,
    uint16_t *out_codes
) {
    uint16_t bl_count[16];
    uint16_t next_code[16];
    memset(bl_count, 0, sizeof(bl_count));

    for (int i = 0; i < num_syms; i++) {
        if (lengths[i] > 0 && lengths[i] <= 15) {
            bl_count[lengths[i]]++;
        }
    }

    uint16_t code = 0;
    next_code[0] = 0;
    for (int bits = 1; bits <= 15; bits++) {
        code = (uint16_t)((code + bl_count[bits - 1]) << 1);
        next_code[bits] = code;
    }

    for (int i = 0; i < num_syms; i++) {
        uint8_t len = lengths[i];
        if (len > 0) {
            out_codes[i] = ori_bitrev16(next_code[len]++, len);
        } else {
            out_codes[i] = 0;
        }
    }
}

/* =========================================================================
 * Bit Writer (64-bit LSB accumulator)
 * ========================================================================= */

typedef struct {
    uint8_t *out;
    uint8_t *end;
    uint64_t bitbuf;
    int bitcnt;
    int overflow;
} def_bw_t;

ORI_ALWAYS_INLINE void bw_init(def_bw_t *bw, uint8_t *dst, size_t cap) {
    bw->out = dst;
    bw->end = dst + cap;
    bw->bitbuf = 0;
    bw->bitcnt = 0;
    bw->overflow = 0;
}

ORI_ALWAYS_INLINE void bw_put(def_bw_t *bw, uint64_t bits, int count) {
    bw->bitbuf |= (bits << bw->bitcnt);
    bw->bitcnt += count;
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

static void bw_align_byte(def_bw_t *bw) {
    while (bw->bitcnt >= 8) {
        if (ORI_LIKELY(bw->out < bw->end)) {
            *bw->out++ = (uint8_t)(bw->bitbuf & 0xFFU);
        } else {
            bw->overflow = 1;
        }
        bw->bitbuf >>= 8;
        bw->bitcnt -= 8;
    }
    if (bw->bitcnt > 0) {
        if (ORI_LIKELY(bw->out < bw->end)) {
            *bw->out++ = (uint8_t)(bw->bitbuf & 0xFFU);
        } else {
            bw->overflow = 1;
        }
        bw->bitbuf = 0;
        bw->bitcnt = 0;
    }
}

static void bw_write_bytes(def_bw_t *bw, const uint8_t *data, size_t len) {
    if (ORI_UNLIKELY((size_t)(bw->end - bw->out) < len)) {
        bw->overflow = 1;
        return;
    }
    if (len > 0) {
        memcpy(bw->out, data, len);
        bw->out += len;
    }
}

/* =========================================================================
 * Length / Distance Symbol Lookup Tables
 * ========================================================================= */

static uint8_t g_len_sym[259];
static uint8_t g_len_eb[259];
static uint8_t g_len_ev[259];
static uint8_t g_dist_sym_small[512];
static uint8_t g_dist_sym_large[256];
static pthread_once_t g_def_tables_once = PTHREAD_ONCE_INIT;

static void def_init_enc_tables_impl(void) {
    for (int c = 0; c < 29; c++) {
        int base = k_len_base[c];
        int eb = k_len_extra[c];
        int span = (c == 28) ? 1 : (1 << eb);
        for (int e = 0; e < span && base + e <= 258; e++) {
            g_len_sym[base + e] = (uint8_t)c;
            g_len_eb[base + e] = (uint8_t)eb;
            g_len_ev[base + e] = (uint8_t)e;
        }
    }

    for (int c = 0; c < 30; c++) {
        int base = k_dist_base[c];
        int eb = k_dist_extra[c];
        int span = 1 << eb;
        for (int d = base; d < base + span && d <= 32768; d++) {
            if (d <= 512) {
                g_dist_sym_small[d - 1] = (uint8_t)c;
            }
            if (((d - 1) & 127) == 0) {
                g_dist_sym_large[(d - 1) >> 7] = (uint8_t)c;
            }
        }
    }
}

static void def_init_enc_tables(void) {
    pthread_once(&g_def_tables_once, def_init_enc_tables_impl);
}

ORI_ALWAYS_INLINE uint8_t def_dist_code(uint32_t dist) {
    uint32_t d = dist - 1;
    if (d < 512) return g_dist_sym_small[d];
    return g_dist_sym_large[d >> 7];
}

/* =========================================================================
 * DEFLATE Compressor (LZ77 Hash-Chain + Lazy Matching + Dynamic/Fixed/Stored)
 * ========================================================================= */

typedef struct {
    uint16_t lit_or_len; /* < 256: literal; >= 256: match length + 256 (i.e. 259..514) */
    uint16_t dist;       /* 0 for literal, 1..32768 for match */
} def_token_t;

#define DEF_MAX_TOKENS 32768U

ORI_ALWAYS_INLINE uint32_t def_hash3(const uint8_t *p) {
    uint32_t v = (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16);
    return (v * 2654435761U) >> (32 - DEF_HASH_BITS);
}

static size_t def_estimate_fixed_bits(
    const uint32_t *ll_freq,
    const uint32_t *d_freq
) {
    size_t bits = 3; /* BFINAL + BTYPE */
    for (int i = 0; i <= 143; i++) bits += (size_t)ll_freq[i] * 8;
    for (int i = 144; i <= 255; i++) bits += (size_t)ll_freq[i] * 9;
    for (int i = 256; i <= 279; i++) bits += (size_t)ll_freq[i] * 7;
    for (int i = 280; i <= 285; i++) bits += (size_t)ll_freq[i] * 8;
    for (int i = 257; i <= 285; i++) bits += (size_t)ll_freq[i] * k_len_extra[i - 257];
    for (int i = 0; i < 30; i++) bits += (size_t)d_freq[i] * (5U + k_dist_extra[i]);
    return bits;
}

static void def_emit_stored_block(
    def_bw_t *bw,
    const uint8_t *raw,
    size_t raw_len,
    int is_final
) {
    size_t off = 0;
    do {
        size_t chunk = raw_len - off;
        if (chunk > 65535U) chunk = 65535U;
        int final_chunk = is_final && (off + chunk == raw_len);
        bw_put(bw, (uint64_t)(final_chunk ? 1U : 0U), 3); /* BTYPE=00 */
        bw_align_byte(bw);
        uint16_t len16 = (uint16_t)chunk;
        uint16_t nlen16 = (uint16_t)~len16;
        uint8_t hdr[4];
        ori_write16(hdr, len16);
        ori_write16(hdr + 2, nlen16);
        bw_write_bytes(bw, hdr, 4);
        bw_write_bytes(bw, raw + off, chunk);
        off += chunk;
    } while (off < raw_len);
}

static void def_flush_block(
    def_bw_t *bw,
    const uint8_t *raw,
    size_t raw_len,
    const def_token_t *tokens,
    size_t num_tokens,
    const uint32_t *ll_freq_in,
    const uint32_t *d_freq_in,
    int is_final
) {
    uint32_t ll_freq[DEF_LITLEN_SYMS];
    uint32_t d_freq[DEF_DIST_SYMS];
    memcpy(ll_freq, ll_freq_in, sizeof(ll_freq));
    memcpy(d_freq, d_freq_in, sizeof(d_freq));
    ll_freq[256] = 1; /* EOB */

    /* Ensure at least 1 distance symbol for valid dynamic header */
    int d_active = 0;
    for (int i = 0; i < DEF_DIST_SYMS; i++) {
        if (d_freq[i] > 0) d_active++;
    }
    if (d_active == 0) {
        d_freq[0] = 1;
    }

    uint8_t ll_len[DEF_LITLEN_SYMS];
    uint8_t d_len[DEF_DIST_SYMS];
    ori_build_limited_huffman(ll_freq, DEF_LITLEN_SYMS, 15, ll_len);
    ori_build_limited_huffman(d_freq, DEF_DIST_SYMS, 15, d_len);

    /* RLE-encode combined lengths for dynamic header */
    int hlit = DEF_LITLEN_SYMS;
    while (hlit > 257 && ll_len[hlit - 1] == 0) hlit--;
    int hdist = DEF_DIST_SYMS;
    while (hdist > 1 && d_len[hdist - 1] == 0) hdist--;

    uint8_t all_lens[DEF_LITLEN_SYMS + DEF_DIST_SYMS];
    memcpy(all_lens, ll_len, (size_t)hlit);
    memcpy(all_lens + hlit, d_len, (size_t)hdist);
    int total_lens = hlit + hdist;

    uint8_t rle_sym[DEF_LITLEN_SYMS + DEF_DIST_SYMS];
    uint8_t rle_extra[DEF_LITLEN_SYMS + DEF_DIST_SYMS];
    int rle_n = 0;
    uint32_t pre_freq[DEF_PRECODE_SYMS];
    memset(pre_freq, 0, sizeof(pre_freq));

    for (int i = 0; i < total_lens; ) {
        uint8_t v = all_lens[i];
        int run = 1;
        while (i + run < total_lens && all_lens[i + run] == v) run++;
        int orig_run = run;

        if (v == 0) {
            while (run >= 11) {
                int c = run > 138 ? 138 : run;
                rle_sym[rle_n] = 18;
                rle_extra[rle_n] = (uint8_t)(c - 11);
                rle_n++;
                pre_freq[18]++;
                run -= c;
            }
            if (run >= 3) {
                rle_sym[rle_n] = 17;
                rle_extra[rle_n] = (uint8_t)(run - 3);
                rle_n++;
                pre_freq[17]++;
                run = 0;
            }
            while (run-- > 0) {
                rle_sym[rle_n] = 0;
                rle_extra[rle_n] = 0;
                rle_n++;
                pre_freq[0]++;
            }
        } else {
            rle_sym[rle_n] = v;
            rle_extra[rle_n] = 0;
            rle_n++;
            pre_freq[v]++;
            run--;
            while (run >= 3) {
                int c = run > 6 ? 6 : run;
                rle_sym[rle_n] = 16;
                rle_extra[rle_n] = (uint8_t)(c - 3);
                rle_n++;
                pre_freq[16]++;
                run -= c;
            }
            while (run-- > 0) {
                rle_sym[rle_n] = v;
                rle_extra[rle_n] = 0;
                rle_n++;
                pre_freq[v]++;
            }
        }
        i += orig_run;
    }

    uint8_t pre_len[DEF_PRECODE_SYMS];
    ori_build_limited_huffman(pre_freq, DEF_PRECODE_SYMS, 7, pre_len);

    int hclen = DEF_PRECODE_SYMS;
    while (hclen > 4 && pre_len[k_precode_order[hclen - 1]] == 0) hclen--;

    /* Measure exact dynamic bit cost */
    size_t dyn_bits = 3 + 5 + 5 + 4 + (size_t)hclen * 3;
    for (int i = 0; i < rle_n; i++) {
        uint8_t s = rle_sym[i];
        dyn_bits += pre_len[s];
        if (s == 16) dyn_bits += 2;
        else if (s == 17) dyn_bits += 3;
        else if (s == 18) dyn_bits += 7;
    }
    for (int i = 0; i < DEF_LITLEN_SYMS; i++) {
        if (ll_freq[i]) {
            dyn_bits += (size_t)ll_freq[i] * ll_len[i];
            if (i >= 257) dyn_bits += (size_t)ll_freq[i] * k_len_extra[i - 257];
        }
    }
    for (int i = 0; i < DEF_DIST_SYMS; i++) {
        if (d_freq_in[i]) {
            dyn_bits += (size_t)d_freq_in[i] * (d_len[i] + k_dist_extra[i]);
        }
    }

    size_t fixed_bits = def_estimate_fixed_bits(ll_freq, d_freq_in);
    size_t stored_chunks = (raw_len + 65534U) / 65535U;
    if (stored_chunks == 0) stored_chunks = 1;
    size_t stored_bits = stored_chunks * 40U + raw_len * 8U + 7U;

    /* Choose smallest block representation */
    if (stored_bits < dyn_bits && stored_bits < fixed_bits) {
        def_emit_stored_block(bw, raw, raw_len, is_final);
        return;
    }

    uint16_t ll_code[DEF_LITLEN_SYMS];
    uint16_t d_code[DEF_DIST_SYMS];

    if (fixed_bits <= dyn_bits) {
        /* Fixed Huffman block (BTYPE = 01) */
        bw_put(bw, (uint64_t)((is_final ? 1U : 0U) | (1U << 1)), 3);

        uint8_t fix_ll_len[288];
        uint8_t fix_d_len[32];
        for (int i = 0; i <= 143; i++) fix_ll_len[i] = 8;
        for (int i = 144; i <= 255; i++) fix_ll_len[i] = 9;
        for (int i = 256; i <= 279; i++) fix_ll_len[i] = 7;
        for (int i = 280; i <= 287; i++) fix_ll_len[i] = 8;
        for (int i = 0; i < 32; i++) fix_d_len[i] = 5;

        uint16_t fix_ll_code[288];
        uint16_t fix_d_code[32];
        ori_assign_canonical_codes(fix_ll_len, 288, fix_ll_code);
        ori_assign_canonical_codes(fix_d_len, 32, fix_d_code);

        memcpy(ll_len, fix_ll_len, DEF_LITLEN_SYMS);
        memcpy(ll_code, fix_ll_code, DEF_LITLEN_SYMS * sizeof(uint16_t));
        memcpy(d_len, fix_d_len, DEF_DIST_SYMS);
        memcpy(d_code, fix_d_code, DEF_DIST_SYMS * sizeof(uint16_t));
    } else {
        /* Dynamic Huffman block (BTYPE = 10) */
        uint16_t pre_code[DEF_PRECODE_SYMS];
        ori_assign_canonical_codes(pre_len, DEF_PRECODE_SYMS, pre_code);
        ori_assign_canonical_codes(ll_len, DEF_LITLEN_SYMS, ll_code);
        ori_assign_canonical_codes(d_len, DEF_DIST_SYMS, d_code);

        bw_put(bw, (uint64_t)((is_final ? 1U : 0U) | (2U << 1)), 3);
        bw_put(bw, (uint64_t)(hlit - 257), 5);
        bw_put(bw, (uint64_t)(hdist - 1), 5);
        bw_put(bw, (uint64_t)(hclen - 4), 4);
        for (int i = 0; i < hclen; i++) {
            bw_put(bw, pre_len[k_precode_order[i]], 3);
        }
        for (int i = 0; i < rle_n; i++) {
            uint8_t s = rle_sym[i];
            bw_put(bw, pre_code[s], pre_len[s]);
            if (s == 16) bw_put(bw, rle_extra[i], 2);
            else if (s == 17) bw_put(bw, rle_extra[i], 3);
            else if (s == 18) bw_put(bw, rle_extra[i], 7);
        }
    }

    /* Emit token stream */
    for (size_t i = 0; i < num_tokens; i++) {
        uint16_t v = tokens[i].lit_or_len;
        if (v < 256) {
            bw_put(bw, ll_code[v], ll_len[v]);
        } else {
            uint32_t mlen = v - 256;
            uint8_t lc = g_len_sym[mlen];
            uint32_t lsym = 257U + lc;
            bw_put(bw, ll_code[lsym], ll_len[lsym]);
            if (g_len_eb[mlen]) {
                bw_put(bw, g_len_ev[mlen], g_len_eb[mlen]);
            }

            uint32_t dist = tokens[i].dist;
            uint8_t dc = def_dist_code(dist);
            bw_put(bw, d_code[dc], d_len[dc]);
            if (k_dist_extra[dc]) {
                bw_put(bw, dist - k_dist_base[dc], k_dist_extra[dc]);
            }
        }
    }

    /* Emit EOB (symbol 256) */
    bw_put(bw, ll_code[256], ll_len[256]);
}

size_t ori_deflate_bound(size_t src_len) {
    size_t stored_blocks = (src_len + DEF_MAX_TOKENS - 1U) / DEF_MAX_TOKENS;
    if (stored_blocks == 0) stored_blocks = 1;
    size_t sync_chunks = (src_len / (256U * 1024U)) + 1U;
    return src_len + stored_blocks * 6U + sync_chunks * 16U + 128U;
}

static ori_status_t deflate_compress_internal(
    const uint8_t *src,
    size_t src_len,
    uint8_t *dst,
    size_t dst_cap,
    size_t *out_len,
    ori_level_t level,
    int final_stream,
    int append_sync_flush
) {
    def_init_enc_tables();

    def_bw_t bw;
    bw_init(&bw, dst, dst_cap);

    if (src_len == 0) {
        if (final_stream) {
            /* Minimal fixed-Huffman empty block: BFINAL=1, BTYPE=01, EOB(0000000) -> 0x03 0x00 */
            bw_put(&bw, 3, 10);
            bw_align_byte(&bw);
        } else if (append_sync_flush) {
            bw_put(&bw, 0, 3);
            bw_align_byte(&bw);
            uint8_t sync[4] = {0, 0, 0xFF, 0xFF};
            bw_write_bytes(&bw, sync, 4);
        }
        if (bw.overflow) return ORI_ERR_OUTPUT_TOO_SMALL;
        *out_len = (size_t)(bw.out - dst);
        return ORI_OK;
    }

    int max_chain, nice_len, use_lazy;
    switch (level) {
        case ORI_LEVEL_FAST:
            max_chain = 4;  nice_len = 32;  use_lazy = 0; break;
        case ORI_LEVEL_MAX:
            max_chain = 96; nice_len = 258; use_lazy = 1; break;
        case ORI_LEVEL_BALANCED:
        default:
            max_chain = 24; nice_len = 128; use_lazy = 1; break;
    }

    int32_t *head = (int32_t *)malloc(DEF_HASH_SIZE * sizeof(int32_t));
    uint16_t *prev = (uint16_t *)malloc(DEF_WINDOW_SIZE * sizeof(uint16_t));
    def_token_t *tokens = (def_token_t *)malloc(DEF_MAX_TOKENS * sizeof(def_token_t));
    if (!head || !prev || !tokens) {
        free(head); free(prev); free(tokens);
        return ORI_ERR_ALLOC;
    }

    for (size_t i = 0; i < DEF_HASH_SIZE; i++) head[i] = -65536;
    memset(prev, 0, DEF_WINDOW_SIZE * sizeof(uint16_t));

    uint32_t ll_freq[DEF_LITLEN_SYMS];
    uint32_t d_freq[DEF_DIST_SYMS];
    memset(ll_freq, 0, sizeof(ll_freq));
    memset(d_freq, 0, sizeof(d_freq));

    size_t num_tokens = 0;
    size_t block_start = 0;
    size_t pos = 0;
    size_t miss_count = 0;

    while (pos < src_len) {
        size_t best_len = 0;
        size_t best_dist = 0;

        if (pos + DEF_MIN_MATCH <= src_len) {
            uint32_t h = def_hash3(src + pos);
            int32_t cur = head[h];
            uint32_t delta0 = (cur >= 0 && (pos - (size_t)cur) <= DEF_WINDOW_SIZE)
                              ? (uint32_t)(pos - (size_t)cur) : 0;
            prev[pos & DEF_WINDOW_MASK] = (uint16_t)(delta0 >= DEF_WINDOW_SIZE ? 0 : delta0);
            head[h] = (int32_t)pos;

            size_t max_ml = src_len - pos;
            if (max_ml > DEF_MAX_MATCH) max_ml = DEF_MAX_MATCH;
            const uint8_t *ml_end = src + pos + max_ml;

            int chain = max_chain;
            int32_t cand = cur;
            while (cand >= 0 && (pos - (size_t)cand) <= DEF_WINDOW_SIZE && chain-- > 0) {
                size_t dist = pos - (size_t)cand;
                if (best_len < 3 || src[cand + best_len] == src[pos + best_len]) {
                    if (src[cand] == src[pos] && src[cand + 1] == src[pos + 1] && src[cand + 2] == src[pos + 2]) {
                        size_t ml = 3 + ori_match_len(src + cand + 3, src + pos + 3, ml_end);
                        if (ml > best_len) {
                            best_len = ml;
                            best_dist = dist;
                            if (best_len >= (size_t)nice_len || best_len == max_ml) {
                                break;
                            }
                        }
                    }
                }
                uint16_t d = prev[(size_t)cand & DEF_WINDOW_MASK];
                if (d == 0) break;
                cand -= (int32_t)d;
            }

            /* Lazy matching at pos + 1 */
            if (use_lazy && best_len >= DEF_MIN_MATCH && best_len < (size_t)nice_len && pos + 1 + best_len + 1 < src_len) {
                size_t npos = pos + 1;
                uint32_t nh = def_hash3(src + npos);
                int32_t ncur = head[nh];
                size_t nmax_ml = src_len - npos;
                if (nmax_ml > DEF_MAX_MATCH) nmax_ml = DEF_MAX_MATCH;
                const uint8_t *nml_end = src + npos + nmax_ml;

                size_t nbest_len = best_len;
                int nchain = max_chain >> 1;
                int32_t ncand = ncur;
                while (ncand >= 0 && (npos - (size_t)ncand) <= DEF_WINDOW_SIZE && nchain-- > 0) {
                    if (src[ncand + nbest_len] == src[npos + nbest_len] &&
                        src[ncand] == src[npos] && src[ncand + 1] == src[npos + 1] && src[ncand + 2] == src[npos + 2]) {
                        size_t ml = 3 + ori_match_len(src + ncand + 3, src + npos + 3, nml_end);
                        if (ml > nbest_len + 1) {
                            /* Emit literal at pos and defer to npos */
                            best_len = 0;
                            break;
                        }
                    }
                    uint16_t d = prev[(size_t)ncand & DEF_WINDOW_MASK];
                    if (d == 0) break;
                    ncand -= (int32_t)d;
                }
            }
        }

        if (best_len >= DEF_MIN_MATCH) {
            miss_count = 0;
            tokens[num_tokens].lit_or_len = (uint16_t)(256U + best_len);
            tokens[num_tokens].dist = (uint16_t)best_dist;
            num_tokens++;

            ll_freq[257U + g_len_sym[best_len]]++;
            d_freq[def_dist_code((uint32_t)best_dist)]++;

            /* Insert intermediate positions into hash chain (skip on very long runs in FAST mode) */
            size_t insert_end = pos + best_len;
            if (level == ORI_LEVEL_FAST && best_len > 16) {
                pos = insert_end;
            } else {
                for (size_t p = pos + 1; p < insert_end && p + DEF_MIN_MATCH <= src_len; p++) {
                    uint32_t h = def_hash3(src + p);
                    int32_t cur = head[h];
                    uint32_t d = (cur >= 0 && (p - (size_t)cur) <= DEF_WINDOW_SIZE)
                                 ? (uint32_t)(p - (size_t)cur) : 0;
                    prev[p & DEF_WINDOW_MASK] = (uint16_t)(d >= DEF_WINDOW_SIZE ? 0 : d);
                    head[h] = (int32_t)p;
                }
                pos = insert_end;
            }
        } else {
            uint8_t lit = src[pos];
            tokens[num_tokens].lit_or_len = lit;
            tokens[num_tokens].dist = 0;
            num_tokens++;
            ll_freq[lit]++;
            pos++;
            miss_count++;

            /* Adaptive miss-skip stride on incompressible regions */
            if (level != ORI_LEVEL_MAX && miss_count > 64) {
                size_t extra = (miss_count - 64) >> 5;
                if (extra > 15) extra = 15;
                size_t rem_src = src_len - pos;
                size_t rem_tok = DEF_MAX_TOKENS - num_tokens;
                if (extra > rem_src) extra = rem_src;
                if (extra > rem_tok) extra = rem_tok;
                for (size_t s = 0; s < extra; s++) {
                    uint8_t slit = src[pos++];
                    tokens[num_tokens].lit_or_len = slit;
                    tokens[num_tokens].dist = 0;
                    num_tokens++;
                    ll_freq[slit]++;
                }
                miss_count += extra;
            }
        }

        if (num_tokens == DEF_MAX_TOKENS || pos == src_len) {
            int is_last_block = (pos == src_len) && final_stream;
            def_flush_block(&bw, src + block_start, pos - block_start,
                            tokens, num_tokens, ll_freq, d_freq, is_last_block);
            if (bw.overflow) {
                free(head); free(prev); free(tokens);
                return ORI_ERR_OUTPUT_TOO_SMALL;
            }
            num_tokens = 0;
            block_start = pos;
            memset(ll_freq, 0, sizeof(ll_freq));
            memset(d_freq, 0, sizeof(d_freq));
        }
    }

    if (append_sync_flush) {
        /* Append 0-length non-final stored block to byte-align chunk for parallel GZIP */
        bw_put(&bw, 0, 3);
        bw_align_byte(&bw);
        uint8_t sync[4] = {0, 0, 0xFF, 0xFF};
        bw_write_bytes(&bw, sync, 4);
    } else {
        bw_align_byte(&bw);
    }

    free(head);
    free(prev);
    free(tokens);

    if (bw.overflow) {
        return ORI_ERR_OUTPUT_TOO_SMALL;
    }
    *out_len = (size_t)(bw.out - dst);
    return ORI_OK;
}

ori_status_t ori_deflate_compress(
    const uint8_t *src, size_t src_len,
    uint8_t *dst, size_t dst_cap,
    size_t *out_len, ori_level_t level
) {
    if ((!src && src_len > 0) || !dst || !out_len) {
        return ORI_ERR_INVALID_ARG;
    }
    return deflate_compress_internal(src, src_len, dst, dst_cap, out_len, level, 1, 0);
}

typedef struct {
    const uint8_t *src;
    size_t src_len;
    size_t chunk_size;
    size_t num_chunks;
    ori_level_t level;
    uint8_t **bufs;
    size_t *lens;
    ori_atomic_status_t status;
} deflate_par_ctx_t;

static void deflate_par_worker(size_t idx, void *vctx) {
    deflate_par_ctx_t *ctx = (deflate_par_ctx_t *)vctx;
    size_t off = idx * ctx->chunk_size;
    size_t len = ctx->src_len - off;
    if (len > ctx->chunk_size) len = ctx->chunk_size;

    size_t bound = ori_deflate_bound(len) + 16;
    uint8_t *buf = (uint8_t *)malloc(bound);
    if (!buf) {
        ori_status_record(&ctx->status, ORI_ERR_ALLOC);
        return;
    }

    int is_last = (idx + 1 == ctx->num_chunks);
    size_t clen = 0;
    ori_status_t st = deflate_compress_internal(
        ctx->src + off, len, buf, bound, &clen, ctx->level,
        is_last, !is_last
    );
    if (st != ORI_OK) {
        free(buf);
        ori_status_record(&ctx->status, st);
        return;
    }
    ctx->bufs[idx] = buf;
    ctx->lens[idx] = clen;
}

ori_status_t ori_deflate_compress_mt(
    const uint8_t *src, size_t src_len,
    uint8_t *dst, size_t dst_cap,
    size_t *out_len, ori_level_t level, int num_threads
) {
    if ((!src && src_len > 0) || !dst || !out_len) {
        return ORI_ERR_INVALID_ARG;
    }

    int threads = (num_threads <= 0) ? ori_default_thread_count() : num_threads;
    if (threads <= 1 || src_len < 512U * 1024U) {
        return deflate_compress_internal(src, src_len, dst, dst_cap, out_len, level, 1, 0);
    }

    size_t chunk_size = (src_len < 4U * 1024U * 1024U) ? (256U * 1024U) : (512U * 1024U);
    size_t num_chunks = (src_len + chunk_size - 1U) / chunk_size;

    uint8_t **bufs = (uint8_t **)calloc(num_chunks, sizeof(uint8_t *));
    size_t *lens = (size_t *)calloc(num_chunks, sizeof(size_t));
    if (!bufs || !lens) {
        free(bufs); free(lens);
        return ORI_ERR_ALLOC;
    }

    deflate_par_ctx_t ctx = {
        .src = src,
        .src_len = src_len,
        .chunk_size = chunk_size,
        .num_chunks = num_chunks,
        .level = level,
        .bufs = bufs,
        .lens = lens,
        .status = ORI_OK
    };
    ori_pool_parallel_for(num_chunks, threads, deflate_par_worker, &ctx);

    ori_status_t st = ori_status_load(&ctx.status);
    size_t pos = 0;
    if (st == ORI_OK) {
        for (size_t i = 0; i < num_chunks; i++) {
            if (pos + lens[i] > dst_cap) {
                st = ORI_ERR_OUTPUT_TOO_SMALL;
                break;
            }
            memcpy(dst + pos, bufs[i], lens[i]);
            pos += lens[i];
        }
    }

    for (size_t i = 0; i < num_chunks; i++) free(bufs[i]);
    free(bufs);
    free(lens);

    if (st != ORI_OK) return st;
    *out_len = pos;
    return ORI_OK;
}

/* =========================================================================
 * Ultra-Fast RFC 1951 DEFLATE Decompressor (64-bit Bit-Buffer + 2-Level Tables)
 * ========================================================================= */

#define INF_LIT_ROOT_BITS  10
#define INF_LIT_ROOT_SIZE  (1U << INF_LIT_ROOT_BITS)
#define INF_DIST_ROOT_BITS 9
#define INF_DIST_ROOT_SIZE (1U << INF_DIST_ROOT_BITS)

/* Table entry layout (32-bit):
 * bits  0.. 7: bits consumed (or subtable bit width)
 * bits  8..11: extra_bits
 * bits 12..15: kind (0=invalid, 1=literal, 2=eob, 3=len/dist, 4=subtable)
 * bits 16..31: value (literal byte, base_len, base_dist, or subtable offset)
 */
#define INF_KIND_INVALID  0U
#define INF_KIND_LITERAL  1U
#define INF_KIND_EOB      2U
#define INF_KIND_LENDIST  3U
#define INF_KIND_SUBTABLE 4U

#define INF_PACK(kind, bits, extra, val) \
    (((uint32_t)(bits) & 0xFFU) | \
     (((uint32_t)(extra) & 0x0FU) << 8) | \
     (((uint32_t)(kind) & 0x0FU) << 12) | \
     ((uint32_t)(val) << 16))

#define INF_BITS(e)  ((e) & 0xFFU)
#define INF_EXTRA(e) (((e) >> 8) & 0x0FU)
#define INF_KIND(e)  (((e) >> 12) & 0x0FU)
#define INF_VAL(e)   ((e) >> 16)

/* Build a 2-level Huffman decode table. Returns 0 on success, -1 on corrupt tree. */
static int inf_build_table(
    const uint8_t *lengths,
    int num_syms,
    int root_bits,
    int is_dist,
    uint32_t *table,
    size_t table_cap
) {
    uint16_t count[16];
    memset(count, 0, sizeof(count));

    int max_len = 0;
    int min_len = 16;
    for (int i = 0; i < num_syms; i++) {
        int l = lengths[i];
        if (l > 15) return -1;
        if (l > 0) {
            count[l]++;
            if (l > max_len) max_len = l;
            if (l < min_len) min_len = l;
        }
    }

    size_t root_size = 1U << root_bits;
    if (max_len == 0) {
        /* Empty distance tree is valid for literal-only blocks; fill with invalid entries */
        if (!is_dist) return -1;
        memset(table, 0, root_size * sizeof(uint32_t));
        return 0;
    }

    /* Validate Kraft inequality */
    int32_t left = 1;
    for (int len = 1; len <= 15; len++) {
        left <<= 1;
        left -= count[len];
        if (left < 0) return -1; /* Oversubscribed */
    }
    /* Incomplete trees: RFC 1951 allows a single-code length-1 distance (or precode) tree */
    if (left > 0) {
        int total_codes = 0;
        for (int len = 1; len <= 15; len++) total_codes += count[len];
        if (!(total_codes == 1 && count[1] == 1)) {
            return -1;
        }
    }

    /* Compute starting canonical code per bit length */
    uint16_t next_code[16];
    uint16_t code = 0;
    next_code[0] = 0;
    for (int len = 1; len <= 15; len++) {
        code = (uint16_t)((code + count[len - 1]) << 1);
        next_code[len] = code;
    }

    memset(table, 0, root_size * sizeof(uint32_t));

    /* Track max bit length per root prefix for codes > root_bits */
    uint8_t sub_max[1024];
    memset(sub_max, 0, root_size);

    uint16_t sym_rev[288];
    for (int sym = 0; sym < num_syms; sym++) {
        int l = lengths[sym];
        if (l == 0) continue;
        uint16_t rev = ori_bitrev16(next_code[l]++, l);
        sym_rev[sym] = rev;
        if (l > root_bits) {
            uint16_t prefix = rev & (uint16_t)(root_size - 1U);
            if ((uint8_t)(l - root_bits) > sub_max[prefix]) {
                sub_max[prefix] = (uint8_t)(l - root_bits);
            }
        }
    }

    /* Allocate subtables right after the root table */
    size_t next_sub = root_size;
    for (size_t p = 0; p < root_size; p++) {
        if (sub_max[p] > 0) {
            size_t sub_sz = 1U << sub_max[p];
            if (next_sub + sub_sz > table_cap) return -1;
            table[p] = INF_PACK(INF_KIND_SUBTABLE, sub_max[p], 0, (uint32_t)next_sub);
            memset(table + next_sub, 0, sub_sz * sizeof(uint32_t));
            next_sub += sub_sz;
        }
    }

    /* Populate entries */
    for (int sym = 0; sym < num_syms; sym++) {
        int l = lengths[sym];
        if (l == 0) continue;

        uint32_t entry;
        if (is_dist) {
            if (sym >= 30) {
                entry = INF_PACK(INF_KIND_INVALID, 0, 0, 0);
            } else {
                int eff_l = (l <= root_bits) ? l : (l - root_bits);
                entry = INF_PACK(INF_KIND_LENDIST, eff_l, k_dist_extra[sym], k_dist_base[sym]);
            }
        } else {
            int eff_l = (l <= root_bits) ? l : (l - root_bits);
            if (sym < 256) {
                entry = INF_PACK(INF_KIND_LITERAL, eff_l, 0, (uint32_t)sym);
            } else if (sym == 256) {
                entry = INF_PACK(INF_KIND_EOB, eff_l, 0, 0);
            } else if (sym <= 285) {
                entry = INF_PACK(INF_KIND_LENDIST, eff_l, k_len_extra[sym - 257], k_len_base[sym - 257]);
            } else {
                entry = INF_PACK(INF_KIND_INVALID, 0, 0, 0);
            }
        }

        uint16_t rev = sym_rev[sym];
        if (l <= root_bits) {
            size_t step = 1U << l;
            for (size_t idx = rev; idx < root_size; idx += step) {
                table[idx] = entry;
            }
        } else {
            uint16_t prefix = rev & (uint16_t)(root_size - 1U);
            uint32_t sub_ent = table[prefix];
            size_t sub_off = INF_VAL(sub_ent);
            int sub_bits = (int)INF_BITS(sub_ent);
            size_t sub_sz = 1U << sub_bits;
            size_t sub_idx = rev >> root_bits;
            size_t step = 1U << (l - root_bits);
            for (size_t idx = sub_idx; idx < sub_sz; idx += step) {
                table[sub_off + idx] = entry;
            }
        }
    }

    return 0;
}

/* Pre-built fixed Huffman tables */
static uint32_t g_fixed_lit_table[2048];
static uint32_t g_fixed_dist_table[1024];
static pthread_once_t g_fixed_inf_once = PTHREAD_ONCE_INIT;

static void inf_init_fixed_tables_impl(void) {
    uint8_t ll[288];
    uint8_t dl[32];
    for (int i = 0; i <= 143; i++) ll[i] = 8;
    for (int i = 144; i <= 255; i++) ll[i] = 9;
    for (int i = 256; i <= 279; i++) ll[i] = 7;
    for (int i = 280; i <= 287; i++) ll[i] = 8;
    for (int i = 0; i < 32; i++) dl[i] = 5;
    inf_build_table(ll, 288, INF_LIT_ROOT_BITS, 0, g_fixed_lit_table, 2048);
    inf_build_table(dl, 32, INF_DIST_ROOT_BITS, 1, g_fixed_dist_table, 1024);
}

static void inf_init_fixed_tables(void) {
    pthread_once(&g_fixed_inf_once, inf_init_fixed_tables_impl);
}

/* Safe slow-path bit puller */
ORI_ALWAYS_INLINE void inf_fill_slow(
    uint64_t *bitbuf,
    int *bitsleft,
    const uint8_t **ip,
    const uint8_t *iend
) {
    while (*bitsleft <= 56 && *ip < iend) {
        *bitbuf |= (uint64_t)(*(*ip)++) << *bitsleft;
        *bitsleft += 8;
    }
}

static ori_status_t inflate_core(
    const uint8_t *src,
    size_t src_len,
    size_t expected_size_hint,
    uint8_t **out_buf,
    size_t *out_len,
    size_t *consumed_bytes
) {
    inf_init_fixed_tables();

    size_t cap = expected_size_hint > 0 ? expected_size_hint : (src_len < 65536 ? src_len * 4 + 256 : src_len * 3);
    if (cap < 256) cap = 256;
    uint8_t *dst = (uint8_t *)malloc(cap + 32);
    if (!dst) return ORI_ERR_ALLOC;

    const uint8_t *ip = src;
    const uint8_t *iend = src + src_len;
    uint64_t bitbuf = 0;
    int bitsleft = 0;
    size_t out_pos = 0;

    uint32_t dyn_lit_table[2048];
    uint32_t dyn_dist_table[1024];

    int bfinal = 0;
    while (!bfinal) {
        inf_fill_slow(&bitbuf, &bitsleft, &ip, iend);
        if (bitsleft < 3) {
            free(dst);
            return ORI_ERR_CORRUPT_DATA;
        }
        bfinal = (int)(bitbuf & 1U);
        uint32_t btype = (uint32_t)((bitbuf >> 1) & 3U);
        bitbuf >>= 3;
        bitsleft -= 3;

        if (btype == 3U) {
            free(dst);
            return ORI_ERR_CORRUPT_DATA;
        }

        if (btype == 0U) {
            /* Stored block: discard partial bits, rewind unused whole bytes */
            int drop = bitsleft & 7;
            bitbuf >>= drop;
            bitsleft -= drop;
            ip -= (bitsleft >> 3);
            bitbuf = 0;
            bitsleft = 0;

            if (ip + 4 > iend) {
                free(dst);
                return ORI_ERR_CORRUPT_DATA;
            }
            uint16_t len = ori_read16(ip);
            uint16_t nlen = ori_read16(ip + 2);
            ip += 4;
            if ((uint16_t)(len ^ nlen) != 0xFFFFU || (size_t)(iend - ip) < len) {
                free(dst);
                return ORI_ERR_CORRUPT_DATA;
            }
            if (out_pos + len > cap) {
                size_t new_cap = cap * 2;
                if (new_cap < out_pos + len) new_cap = out_pos + len + 4096;
                uint8_t *nd = (uint8_t *)realloc(dst, new_cap + 32);
                if (!nd) { free(dst); return ORI_ERR_ALLOC; }
                dst = nd;
                cap = new_cap;
            }
            if (len > 0) {
                memcpy(dst + out_pos, ip, len);
                ip += len;
                out_pos += len;
            }
            continue;
        }

        const uint32_t *lit_table;
        const uint32_t *dist_table;

        if (btype == 1U) {
            lit_table = g_fixed_lit_table;
            dist_table = g_fixed_dist_table;
        } else {
            /* Dynamic Huffman header */
            inf_fill_slow(&bitbuf, &bitsleft, &ip, iend);
            if (bitsleft < 14) { free(dst); return ORI_ERR_CORRUPT_DATA; }
            int hlit  = (int)(bitbuf & 0x1FU) + 257; bitbuf >>= 5;
            int hdist = (int)(bitbuf & 0x1FU) + 1;   bitbuf >>= 5;
            int hclen = (int)(bitbuf & 0x0FU) + 4;   bitbuf >>= 4;
            bitsleft -= 14;

            if (hlit > 286 || hdist > 30) {
                free(dst);
                return ORI_ERR_CORRUPT_DATA;
            }

            uint8_t pre_lens[19];
            memset(pre_lens, 0, sizeof(pre_lens));
            for (int i = 0; i < hclen; i++) {
                if (bitsleft < 3) inf_fill_slow(&bitbuf, &bitsleft, &ip, iend);
                if (bitsleft < 3) { free(dst); return ORI_ERR_CORRUPT_DATA; }
                pre_lens[k_precode_order[i]] = (uint8_t)(bitbuf & 7U);
                bitbuf >>= 3;
                bitsleft -= 3;
            }

            /* 7-bit direct lookup table for precode */
            uint32_t pre_table[128];
            if (inf_build_table(pre_lens, 19, 7, 0, pre_table, 128) != 0) {
                free(dst);
                return ORI_ERR_CORRUPT_DATA;
            }

            uint8_t lens[320];
            int total = hlit + hdist;
            int idx = 0;
            while (idx < total) {
                if (bitsleft < 14) inf_fill_slow(&bitbuf, &bitsleft, &ip, iend);
                uint32_t e = pre_table[bitbuf & 0x7FU];
                uint32_t nb = INF_BITS(e);
                if (nb == 0 || (int)nb > bitsleft) { free(dst); return ORI_ERR_CORRUPT_DATA; }
                uint32_t sym = INF_VAL(e);
                bitbuf >>= nb;
                bitsleft -= (int)nb;

                if (sym < 16) {
                    lens[idx++] = (uint8_t)sym;
                } else {
                    int rep = 0;
                    uint8_t val = 0;
                    if (sym == 16) {
                        if (idx == 0 || bitsleft < 2) { free(dst); return ORI_ERR_CORRUPT_DATA; }
                        val = lens[idx - 1];
                        rep = 3 + (int)(bitbuf & 3U);
                        bitbuf >>= 2;
                        bitsleft -= 2;
                    } else if (sym == 17) {
                        if (bitsleft < 3) { free(dst); return ORI_ERR_CORRUPT_DATA; }
                        rep = 3 + (int)(bitbuf & 7U);
                        bitbuf >>= 3;
                        bitsleft -= 3;
                    } else if (sym == 18) {
                        if (bitsleft < 7) { free(dst); return ORI_ERR_CORRUPT_DATA; }
                        rep = 11 + (int)(bitbuf & 0x7FU);
                        bitbuf >>= 7;
                        bitsleft -= 7;
                    } else {
                        free(dst);
                        return ORI_ERR_CORRUPT_DATA;
                    }
                    if (idx + rep > total) { free(dst); return ORI_ERR_CORRUPT_DATA; }
                    memset(lens + idx, val, (size_t)rep);
                    idx += rep;
                }
            }

            if (lens[256] == 0) { free(dst); return ORI_ERR_CORRUPT_DATA; }
            if (inf_build_table(lens, hlit, INF_LIT_ROOT_BITS, 0, dyn_lit_table, 2048) != 0) {
                free(dst);
                return ORI_ERR_CORRUPT_DATA;
            }
            if (inf_build_table(lens + hlit, hdist, INF_DIST_ROOT_BITS, 1, dyn_dist_table, 1024) != 0) {
                free(dst);
                return ORI_ERR_CORRUPT_DATA;
            }
            lit_table = dyn_lit_table;
            dist_table = dyn_dist_table;
        }

        /* Main Huffman symbol decode loop */
        const uint8_t *ifast_end = (src_len >= 8) ? (iend - 8) : src;

        for (;;) {
            /* Fast path: >= 8 input bytes available AND >= 288 output bytes capacity */
            if (ORI_LIKELY(ip <= ifast_end && out_pos + 288 <= cap)) {
                uint8_t *op = dst + out_pos;
                uint8_t *ofast_end = dst + cap - 288;

                while (ORI_LIKELY(ip <= ifast_end && op <= ofast_end)) {
                    /* Branchless 64-bit refill (brings bitsleft into [56, 63]) */
                    bitbuf |= ori_read64(ip) << bitsleft;
                    ip += (63 - bitsleft) >> 3;
                    bitsleft |= 56;

                    uint32_t e = lit_table[bitbuf & (INF_LIT_ROOT_SIZE - 1U)];
                    uint32_t kind = INF_KIND(e);

                    /* Fast literal unroll (most common case: 1-2 literals per refill) */
                    if (ORI_LIKELY(kind == INF_KIND_LITERAL)) {
                        *op++ = (uint8_t)INF_VAL(e);
                        uint32_t nb = INF_BITS(e);
                        bitbuf >>= nb;
                        bitsleft -= (int)nb;

                        e = lit_table[bitbuf & (INF_LIT_ROOT_SIZE - 1U)];
                        kind = INF_KIND(e);
                        if (kind == INF_KIND_LITERAL) {
                            *op++ = (uint8_t)INF_VAL(e);
                            nb = INF_BITS(e);
                            bitbuf >>= nb;
                            bitsleft -= (int)nb;
                            continue;
                        }
                    }

                    if (kind == INF_KIND_SUBTABLE) {
                        bitbuf >>= INF_LIT_ROOT_BITS;
                        bitsleft -= INF_LIT_ROOT_BITS;
                        uint32_t sub_mask = (1U << INF_BITS(e)) - 1U;
                        e = lit_table[INF_VAL(e) + (bitbuf & sub_mask)];
                        kind = INF_KIND(e);
                        if (kind == INF_KIND_LITERAL) {
                            *op++ = (uint8_t)INF_VAL(e);
                            uint32_t nb = INF_BITS(e);
                            bitbuf >>= nb;
                            bitsleft -= (int)nb;
                            continue;
                        }
                    }

                    if (ORI_UNLIKELY(kind == INF_KIND_EOB)) {
                        uint32_t nb = INF_BITS(e);
                        bitbuf >>= nb;
                        bitsleft -= (int)nb;
                        out_pos = (size_t)(op - dst);
                        goto block_done;
                    }

                    if (ORI_UNLIKELY(kind != INF_KIND_LENDIST)) {
                        free(dst);
                        return ORI_ERR_CORRUPT_DATA;
                    }

                    /* Match length */
                    uint32_t nb = INF_BITS(e);
                    uint32_t eb = INF_EXTRA(e);
                    bitbuf >>= nb;
                    bitsleft -= (int)nb;
                    size_t mlen = INF_VAL(e) + (size_t)(bitbuf & ((1U << eb) - 1U));
                    bitbuf >>= eb;
                    bitsleft -= (int)eb;

                    /* Distance code (we still have >= 56 - 20 = 36 bits, enough for 15+13 = 28 bits!) */
                    uint32_t de = dist_table[bitbuf & (INF_DIST_ROOT_SIZE - 1U)];
                    uint32_t dkind = INF_KIND(de);
                    if (dkind == INF_KIND_SUBTABLE) {
                        bitbuf >>= INF_DIST_ROOT_BITS;
                        bitsleft -= INF_DIST_ROOT_BITS;
                        uint32_t sub_mask = (1U << INF_BITS(de)) - 1U;
                        de = dist_table[INF_VAL(de) + (bitbuf & sub_mask)];
                        dkind = INF_KIND(de);
                    }
                    if (ORI_UNLIKELY(dkind != INF_KIND_LENDIST)) {
                        free(dst);
                        return ORI_ERR_CORRUPT_DATA;
                    }

                    uint32_t dnb = INF_BITS(de);
                    uint32_t deb = INF_EXTRA(de);
                    bitbuf >>= dnb;
                    bitsleft -= (int)dnb;
                    size_t dist = INF_VAL(de) + (size_t)(bitbuf & ((1U << deb) - 1U));
                    bitbuf >>= deb;
                    bitsleft -= (int)deb;

                    if (ORI_UNLIKELY(dist > (size_t)(op - dst))) {
                        free(dst);
                        return ORI_ERR_CORRUPT_DATA;
                    }

                    ori_copy_match_wild(op, op - dist, mlen);
                    op += mlen;
                }

                out_pos = (size_t)(op - dst);
            }

            /* Grow output buffer if close to end */
            if (out_pos + 288 > cap) {
                size_t new_cap = cap * 2;
                if (new_cap < out_pos + 4096) new_cap = out_pos + 4096;
                uint8_t *nd = (uint8_t *)realloc(dst, new_cap + 32);
                if (!nd) { free(dst); return ORI_ERR_ALLOC; }
                dst = nd;
                cap = new_cap;
                if (ip <= ifast_end) continue;
            }

            /* Careful bounds-checked tail loop (near end of input) */
            inf_fill_slow(&bitbuf, &bitsleft, &ip, iend);

            uint32_t e = lit_table[bitbuf & (INF_LIT_ROOT_SIZE - 1U)];
            uint32_t kind = INF_KIND(e);
            int total_nb = (int)INF_BITS(e);

            if (kind == INF_KIND_SUBTABLE) {
                if (bitsleft < INF_LIT_ROOT_BITS) { free(dst); return ORI_ERR_CORRUPT_DATA; }
                uint32_t sub_mask = (1U << INF_BITS(e)) - 1U;
                uint32_t se = lit_table[INF_VAL(e) + ((bitbuf >> INF_LIT_ROOT_BITS) & sub_mask)];
                kind = INF_KIND(se);
                total_nb = INF_LIT_ROOT_BITS + (int)INF_BITS(se);
                e = se;
            }

            if (kind == INF_KIND_INVALID || total_nb > bitsleft) {
                free(dst);
                return ORI_ERR_CORRUPT_DATA;
            }

            bitbuf >>= total_nb;
            bitsleft -= total_nb;

            if (kind == INF_KIND_LITERAL) {
                dst[out_pos++] = (uint8_t)INF_VAL(e);
                continue;
            }
            if (kind == INF_KIND_EOB) {
                goto block_done;
            }

            uint32_t eb = INF_EXTRA(e);
            if ((int)eb > bitsleft) { free(dst); return ORI_ERR_CORRUPT_DATA; }
            size_t mlen = INF_VAL(e) + (size_t)(bitbuf & ((1U << eb) - 1U));
            bitbuf >>= eb;
            bitsleft -= (int)eb;

            inf_fill_slow(&bitbuf, &bitsleft, &ip, iend);

            uint32_t de = dist_table[bitbuf & (INF_DIST_ROOT_SIZE - 1U)];
            uint32_t dkind = INF_KIND(de);
            int dtotal_nb = (int)INF_BITS(de);
            if (dkind == INF_KIND_SUBTABLE) {
                if (bitsleft < INF_DIST_ROOT_BITS) { free(dst); return ORI_ERR_CORRUPT_DATA; }
                uint32_t sub_mask = (1U << INF_BITS(de)) - 1U;
                uint32_t sde = dist_table[INF_VAL(de) + ((bitbuf >> INF_DIST_ROOT_BITS) & sub_mask)];
                dkind = INF_KIND(sde);
                dtotal_nb = INF_DIST_ROOT_BITS + (int)INF_BITS(sde);
                de = sde;
            }

            if (dkind != INF_KIND_LENDIST || dtotal_nb > bitsleft) {
                free(dst);
                return ORI_ERR_CORRUPT_DATA;
            }
            bitbuf >>= dtotal_nb;
            bitsleft -= dtotal_nb;

            uint32_t deb = INF_EXTRA(de);
            if ((int)deb > bitsleft) { free(dst); return ORI_ERR_CORRUPT_DATA; }
            size_t dist = INF_VAL(de) + (size_t)(bitbuf & ((1U << deb) - 1U));
            bitbuf >>= deb;
            bitsleft -= (int)deb;

            if (dist > out_pos) {
                free(dst);
                return ORI_ERR_CORRUPT_DATA;
            }
            ori_copy_match_safe(dst + out_pos, dst + out_pos - dist, mlen);
            out_pos += mlen;
        }

    block_done:;
    }

    /* Rewind whole unused bytes from bitbuf so GZIP trailer parser starts at exact byte */
    ip -= (bitsleft >> 3);
    if (consumed_bytes) {
        *consumed_bytes = (size_t)(ip - src);
    }
    *out_buf = dst;
    *out_len = out_pos;
    return ORI_OK;
}

ori_status_t ori_deflate_decompress_alloc(
    const uint8_t *src, size_t src_len,
    size_t expected_size_hint,
    uint8_t **out_buf, size_t *out_len
) {
    if (!src || !out_buf || !out_len || src_len == 0) {
        return ORI_ERR_INVALID_ARG;
    }
    *out_buf = NULL;
    *out_len = 0;
    return inflate_core(src, src_len, expected_size_hint, out_buf, out_len, NULL);
}

/* =========================================================================
 * RFC 1952 GZIP Compressor (Parallel pigz-style single member!) & Decompressor
 * ========================================================================= */

size_t ori_gzip_bound(size_t src_len) {
    return 18U + ori_deflate_bound(src_len) + 64U * 8U;
}

typedef struct {
    const uint8_t *src;
    size_t src_len;
    size_t chunk_size;
    size_t num_chunks;
    ori_level_t level;
    uint8_t **bufs;
    size_t *lens;
    uint32_t *crcs;
    size_t *raw_lens;
    ori_atomic_status_t status;
} gzip_par_ctx_t;

static void gzip_par_worker(size_t idx, void *vctx) {
    gzip_par_ctx_t *ctx = (gzip_par_ctx_t *)vctx;
    size_t off = idx * ctx->chunk_size;
    size_t len = ctx->src_len - off;
    if (len > ctx->chunk_size) len = ctx->chunk_size;

    ctx->raw_lens[idx] = len;
    ctx->crcs[idx] = ori_crc32(0, ctx->src + off, len);

    size_t bound = ori_deflate_bound(len) + 16;
    uint8_t *buf = (uint8_t *)malloc(bound);
    if (!buf) {
        ori_status_record(&ctx->status, ORI_ERR_ALLOC);
        return;
    }

    int is_last = (idx + 1 == ctx->num_chunks);
    size_t clen = 0;
    ori_status_t st = deflate_compress_internal(
        ctx->src + off, len, buf, bound, &clen, ctx->level,
        is_last, !is_last
    );
    if (st != ORI_OK) {
        free(buf);
        ori_status_record(&ctx->status, st);
        return;
    }
    ctx->bufs[idx] = buf;
    ctx->lens[idx] = clen;
}

ori_status_t ori_gzip_compress(
    const uint8_t *src, size_t src_len,
    uint8_t *dst, size_t dst_cap,
    size_t *out_len, ori_level_t level, int num_threads
) {
    if ((!src && src_len > 0) || !dst || !out_len) {
        return ORI_ERR_INVALID_ARG;
    }
    if (dst_cap < 20) {
        return ORI_ERR_OUTPUT_TOO_SMALL;
    }

    /* 10-byte RFC 1952 GZIP header */
    dst[0] = 0x1FU;
    dst[1] = 0x8BU;
    dst[2] = 0x08U; /* CM = DEFLATE */
    dst[3] = 0x00U; /* FLG = 0 */
    ori_write32(dst + 4, 0); /* MTIME = 0 (deterministic) */
    dst[8] = (level == ORI_LEVEL_MAX) ? 2U : ((level == ORI_LEVEL_FAST) ? 4U : 0U);
    dst[9] = 0x03U; /* OS = Unix */

    int threads = (num_threads <= 0) ? ori_default_thread_count() : num_threads;

    if (threads > 1 && src_len >= 512U * 1024U) {
        /* Parallel pigz-style single-member GZIP */
        size_t chunk_size = 512U * 1024U;
        if (src_len < 4U * 1024U * 1024U) chunk_size = 256U * 1024U;
        size_t num_chunks = (src_len + chunk_size - 1) / chunk_size;

        uint8_t **bufs = (uint8_t **)calloc(num_chunks, sizeof(uint8_t *));
        size_t *lens = (size_t *)calloc(num_chunks, sizeof(size_t));
        uint32_t *crcs = (uint32_t *)calloc(num_chunks, sizeof(uint32_t));
        size_t *raw_lens = (size_t *)calloc(num_chunks, sizeof(size_t));
        if (!bufs || !lens || !crcs || !raw_lens) {
            free(bufs); free(lens); free(crcs); free(raw_lens);
            return ORI_ERR_ALLOC;
        }

        gzip_par_ctx_t ctx = {
            .src = src,
            .src_len = src_len,
            .chunk_size = chunk_size,
            .num_chunks = num_chunks,
            .level = level,
            .bufs = bufs,
            .lens = lens,
            .crcs = crcs,
            .raw_lens = raw_lens,
            .status = ORI_OK
        };
        ori_pool_parallel_for(num_chunks, threads, gzip_par_worker, &ctx);

        ori_status_t st = ori_status_load(&ctx.status);
        size_t pos = 10;
        uint32_t total_crc = 0;

        if (st == ORI_OK) {
            for (size_t i = 0; i < num_chunks; i++) {
                if (pos + lens[i] + 8 > dst_cap) {
                    st = ORI_ERR_OUTPUT_TOO_SMALL;
                    break;
                }
                memcpy(dst + pos, bufs[i], lens[i]);
                pos += lens[i];
                total_crc = (i == 0) ? crcs[0] : ori_crc32_combine(total_crc, crcs[i], raw_lens[i]);
            }
        }

        for (size_t i = 0; i < num_chunks; i++) free(bufs[i]);
        free(bufs); free(lens); free(crcs); free(raw_lens);

        if (st != ORI_OK) return st;

        ori_write32(dst + pos, total_crc);
        ori_write32(dst + pos + 4, (uint32_t)(src_len & 0xFFFFFFFFU));
        *out_len = pos + 8;
        return ORI_OK;
    }

    /* Single-thread GZIP */
    size_t dlen = 0;
    ori_status_t st = ori_deflate_compress(src, src_len, dst + 10, dst_cap - 18, &dlen, level);
    if (st != ORI_OK) return st;

    uint32_t crc = ori_crc32(0, src, src_len);
    ori_write32(dst + 10 + dlen, crc);
    ori_write32(dst + 14 + dlen, (uint32_t)(src_len & 0xFFFFFFFFU));
    *out_len = 18 + dlen;
    return ORI_OK;
}

ori_status_t ori_gzip_decompress_alloc(
    const uint8_t *src, size_t src_len,
    size_t expected_size_hint,
    uint8_t **out_buf, size_t *out_len
) {
    if (!src || !out_buf || !out_len || src_len < 18) {
        return ORI_ERR_INVALID_ARG;
    }
    *out_buf = NULL;
    *out_len = 0;

    const uint8_t *ip = src;
    const uint8_t *iend = src + src_len;

    uint8_t *accum = NULL;
    size_t accum_len = 0;
    size_t accum_cap = 0;
    int member_count = 0;

    while (ip < iend) {
        if (ip + 18 > iend) {
            free(accum);
            return ORI_ERR_CORRUPT_DATA;
        }
        const uint8_t *hdr_start = ip;
        if (ip[0] != 0x1FU || ip[1] != 0x8BU) {
            free(accum);
            return ORI_ERR_CORRUPT_DATA;
        }
        if (ip[2] != 0x08U) {
            free(accum);
            return ORI_ERR_UNSUPPORTED;
        }
        uint8_t flg = ip[3];
        if (flg & 0xE0U) {
            free(accum);
            return ORI_ERR_CORRUPT_DATA;
        }
        ip += 10;

        if (flg & 0x04U) { /* FEXTRA */
            if (ip + 2 > iend) { free(accum); return ORI_ERR_CORRUPT_DATA; }
            uint16_t xlen = ori_read16(ip);
            ip += 2;
            if ((size_t)(iend - ip) < xlen) { free(accum); return ORI_ERR_CORRUPT_DATA; }
            ip += xlen;
        }
        if (flg & 0x08U) { /* FNAME */
            while (ip < iend && *ip != 0) ip++;
            if (ip >= iend) { free(accum); return ORI_ERR_CORRUPT_DATA; }
            ip++;
        }
        if (flg & 0x10U) { /* FCOMMENT */
            while (ip < iend && *ip != 0) ip++;
            if (ip >= iend) { free(accum); return ORI_ERR_CORRUPT_DATA; }
            ip++;
        }
        if (flg & 0x02U) { /* FHCRC */
            if (ip + 2 > iend) { free(accum); return ORI_ERR_CORRUPT_DATA; }
            uint16_t hcrc_exp = (uint16_t)(ori_crc32(0, hdr_start, (size_t)(ip - hdr_start)) & 0xFFFFU);
            uint16_t hcrc_act = ori_read16(ip);
            if (hcrc_act != hcrc_exp) { free(accum); return ORI_ERR_CHECKSUM_MISMATCH; }
            ip += 2;
        }

        if (ip + 8 > iend) { free(accum); return ORI_ERR_CORRUPT_DATA; }

        /* Use ISIZE from trailer as size hint for single-member streams */
        size_t hint = expected_size_hint;
        if (hint == 0 && member_count == 0) {
            uint32_t tail_isize = ori_read32(iend - 4);
            if (tail_isize > 0 && tail_isize <= 512U * 1024U * 1024U) {
                hint = tail_isize;
            }
        }

        uint8_t *mbuf = NULL;
        size_t mlen = 0;
        size_t consumed = 0;
        ori_status_t st = inflate_core(ip, (size_t)(iend - ip), hint, &mbuf, &mlen, &consumed);
        if (st != ORI_OK) {
            free(accum);
            return st;
        }
        ip += consumed;
        if (ip + 8 > iend) {
            free(mbuf);
            free(accum);
            return ORI_ERR_CORRUPT_DATA;
        }

        uint32_t exp_crc = ori_read32(ip);
        uint32_t exp_isize = ori_read32(ip + 4);
        ip += 8;

        uint32_t act_crc = ori_crc32(0, mbuf, mlen);
        if (act_crc != exp_crc || (uint32_t)(mlen & 0xFFFFFFFFU) != exp_isize) {
            free(mbuf);
            free(accum);
            return ORI_ERR_CHECKSUM_MISMATCH;
        }

        member_count++;
        if (member_count == 1 && ip == iend) {
            /* Zero-copy fast return for common single-member GZIP */
            *out_buf = mbuf;
            *out_len = mlen;
            return ORI_OK;
        }

        /* Multi-member concatenation */
        if (accum_len + mlen > accum_cap) {
            size_t new_cap = accum_cap * 2;
            if (new_cap < accum_len + mlen) new_cap = accum_len + mlen;
            uint8_t *na = (uint8_t *)realloc(accum, new_cap > 0 ? new_cap : 1);
            if (!na) { free(mbuf); free(accum); return ORI_ERR_ALLOC; }
            accum = na;
            accum_cap = new_cap;
        }
        if (mlen > 0) {
            memcpy(accum + accum_len, mbuf, mlen);
            accum_len += mlen;
        }
        free(mbuf);
    }

    *out_buf = accum;
    *out_len = accum_len;
    return ORI_OK;
}
