#ifndef ORIPACK_INTERNAL_H
#define ORIPACK_INTERNAL_H

#include "include/oripack_core.h"

#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>

/* Lock-free first-error status slot shared across parallel worker threads */
typedef _Atomic int ori_atomic_status_t;

static inline void ori_status_record(ori_atomic_status_t *slot, ori_status_t st) {
    if (st == ORI_OK) return;
    int expected = (int)ORI_OK;
    atomic_compare_exchange_strong_explicit(
        slot, &expected, (int)st, memory_order_release, memory_order_relaxed
    );
}

static inline ori_status_t ori_status_load(const ori_atomic_status_t *slot) {
    return (ori_status_t)atomic_load_explicit((ori_atomic_status_t *)slot, memory_order_acquire);
}

#if defined(__aarch64__) || defined(_M_ARM64)
#include <arm_neon.h>
#include <arm_acle.h>
#define ORI_ARM64 1
#else
#define ORI_ARM64 0
#endif

#define ORI_CACHELINE 128

#if defined(__GNUC__) || defined(__clang__)
#define ORI_ALWAYS_INLINE static inline __attribute__((always_inline))
#define ORI_LIKELY(x)     __builtin_expect(!!(x), 1)
#define ORI_UNLIKELY(x)   __builtin_expect(!!(x), 0)
#else
#define ORI_ALWAYS_INLINE static inline
#define ORI_LIKELY(x)     (x)
#define ORI_UNLIKELY(x)   (x)
#endif

/* Unaligned little-endian loads & stores (zero-overhead on ARM64) */
ORI_ALWAYS_INLINE uint16_t ori_read16(const void *p) {
    uint16_t v;
    memcpy(&v, p, sizeof(v));
    return v;
}

ORI_ALWAYS_INLINE uint32_t ori_read32(const void *p) {
    uint32_t v;
    memcpy(&v, p, sizeof(v));
    return v;
}

ORI_ALWAYS_INLINE uint64_t ori_read64(const void *p) {
    uint64_t v;
    memcpy(&v, p, sizeof(v));
    return v;
}

ORI_ALWAYS_INLINE void ori_write16(void *p, uint16_t v) {
    memcpy(p, &v, sizeof(v));
}

ORI_ALWAYS_INLINE void ori_write32(void *p, uint32_t v) {
    memcpy(p, &v, sizeof(v));
}

ORI_ALWAYS_INLINE void ori_write64(void *p, uint64_t v) {
    memcpy(p, &v, sizeof(v));
}

/*
 * High-speed ARM64 hybrid scalar + NEON match-length scanner.
 * First checks two 64-bit scalar words (avoiding NEON->GPR cross-domain latency
 * for the common case where mismatches occur within 16 bytes), then switches
 * to 16-byte NEON vector compares for long matches.
 */
ORI_ALWAYS_INLINE size_t ori_match_len(
    const uint8_t *p1,
    const uint8_t *p2,
    const uint8_t *p2_end
) {
    const uint8_t *start = p2;

    if (ORI_LIKELY(p2 + 8 <= p2_end)) {
        uint64_t diff = ori_read64(p1) ^ ori_read64(p2);
        if (diff != 0) {
            return (size_t)(__builtin_ctzll(diff) >> 3);
        }
        p1 += 8;
        p2 += 8;
    }

    if (p2 + 8 <= p2_end) {
        uint64_t diff = ori_read64(p1) ^ ori_read64(p2);
        if (diff != 0) {
            return (size_t)(p2 - start) + (size_t)(__builtin_ctzll(diff) >> 3);
        }
        p1 += 8;
        p2 += 8;
    }

#if ORI_ARM64
    while (p2 + 16 <= p2_end) {
        uint8x16_t v1 = vld1q_u8(p1);
        uint8x16_t v2 = vld1q_u8(p2);
        uint64x2_t x  = vreinterpretq_u64_u8(veorq_u8(v1, v2));
        uint64_t lo = vgetq_lane_u64(x, 0);
        if (lo != 0) {
            return (size_t)(p2 - start) + (size_t)(__builtin_ctzll(lo) >> 3);
        }
        uint64_t hi = vgetq_lane_u64(x, 1);
        if (hi != 0) {
            return (size_t)(p2 - start) + 8 + (size_t)(__builtin_ctzll(hi) >> 3);
        }
        p1 += 16;
        p2 += 16;
    }
#endif

    while (p2 + 8 <= p2_end) {
        uint64_t diff = ori_read64(p1) ^ ori_read64(p2);
        if (diff != 0) {
            return (size_t)(p2 - start) + (size_t)(__builtin_ctzll(diff) >> 3);
        }
        p1 += 8;
        p2 += 8;
    }

    while (p2 < p2_end && *p1 == *p2) {
        p1++;
        p2++;
    }

    return (size_t)(p2 - start);
}

/*
 * Fast 8-byte wild-copy (caller guarantees at least 8 bytes slop past dst_end).
 */
ORI_ALWAYS_INLINE void ori_wildcopy8(uint8_t *dst, const uint8_t *src, uint8_t *dst_end) {
    do {
        ori_write64(dst, ori_read64(src));
        dst += 8;
        src += 8;
    } while (dst < dst_end);
}

/*
 * Fast 16-byte NEON wild-copy (caller guarantees at least 16 bytes slop past dst_end
 * and non-overlapping or offset >= 16).
 */
ORI_ALWAYS_INLINE void ori_wildcopy16(uint8_t *dst, const uint8_t *src, uint8_t *dst_end) {
#if ORI_ARM64
    do {
        vst1q_u8(dst, vld1q_u8(src));
        dst += 16;
        src += 16;
    } while (dst < dst_end);
#else
    ori_wildcopy8(dst, src, dst_end);
#endif
}

/*
 * Fast overlapping match copy when caller guarantees >= 16 bytes writable slop
 * past dst + len. Handles small offsets (< 8) via pattern doubling into a 64-bit
 * register before wild-copying.
 */
ORI_ALWAYS_INLINE void ori_copy_match_wild(uint8_t *dst, const uint8_t *src, size_t len) {
    size_t offset = (size_t)(dst - src);
    uint8_t *end = dst + len;

    if (ORI_LIKELY(offset >= 16)) {
        ori_wildcopy16(dst, src, end);
        return;
    }
    if (offset >= 8) {
        ori_wildcopy8(dst, src, end);
        return;
    }

    /* Small overlapping offset (1..7): seed first 8 bytes safely, then wildcopy8 */
    if (offset == 1) {
        uint64_t rep = (uint64_t)src[0] * 0x0101010101010101ULL;
        do {
            ori_write64(dst, rep);
            dst += 8;
        } while (dst < end);
        return;
    }
    if (offset == 2) {
        uint16_t v = ori_read16(src);
        uint64_t rep = (uint64_t)v * 0x0001000100010001ULL;
        do {
            ori_write64(dst, rep);
            dst += 8;
        } while (dst < end);
        return;
    }
    if (offset == 4) {
        uint32_t v = ori_read32(src);
        uint64_t rep = (uint64_t)v | ((uint64_t)v << 32);
        do {
            ori_write64(dst, rep);
            dst += 8;
        } while (dst < end);
        return;
    }

    /* Offsets 3, 5, 6, 7: seed one period, double until period >= 8, then wildcopy8 */
    for (size_t i = 0; i < offset; i++) {
        dst[i] = src[i];
    }
    size_t period = offset;
    while (period < 8) {
        for (size_t i = 0; i < period; i++) {
            dst[period + i] = dst[i];
        }
        period <<= 1;
    }
    src = dst;
    dst += period;
    while (dst < end) {
        ori_write64(dst, ori_read64(src));
        dst += 8;
        src += 8;
    }
}

/* Safe exact match copy without requiring slop (for tail of buffer) */
ORI_ALWAYS_INLINE void ori_copy_match_safe(uint8_t *dst, const uint8_t *src, size_t len) {
    size_t offset = (size_t)(dst - src);
    if (offset >= len) {
        memcpy(dst, src, len);
        return;
    }
    for (size_t i = 0; i < len; i++) {
        dst[i] = src[i];
    }
}

/* Internal CRC-32 GF(2) combine for parallel GZIP / streaming checksums */
uint32_t ori_crc32_combine(uint32_t crc1, uint32_t crc2, size_t len2);

/* Internal length-limited canonical Huffman (Package-Merge, exact <= max_bits) */
void ori_build_limited_huffman(
    const uint32_t *freqs,
    int num_syms,
    int max_bits,
    uint8_t *out_lengths
);

/* Internal canonical code assignment (MSB-first values for bit-reversed DEFLATE/BWT) */
void ori_assign_canonical_codes(
    const uint8_t *lengths,
    int num_syms,
    uint16_t *out_codes
);

/* Bit reversal for up to 15-bit Huffman codes */
ORI_ALWAYS_INLINE uint16_t ori_bitrev16(uint16_t v, int bits) {
#if defined(__clang__) && ORI_ARM64
    uint32_t r = __builtin_bitreverse32((uint32_t)v);
    return (uint16_t)(r >> (32 - bits));
#else
    v = (uint16_t)(((v & 0xAAAAU) >> 1) | ((v & 0x5555U) << 1));
    v = (uint16_t)(((v & 0xCCCCU) >> 2) | ((v & 0x3333U) << 2));
    v = (uint16_t)(((v & 0xF0F0U) >> 4) | ((v & 0x0F0FU) << 4));
    v = (uint16_t)((v >> 8) | (v << 8));
    return (uint16_t)(v >> (16 - bits));
#endif
}

#endif /* ORIPACK_INTERNAL_H */
