#include "ori_internal.h"
#include <pthread.h>

/* =========================================================================
 * 1. Hardware ARMv8 IEEE 802.3 CRC-32 (`__crc32d`/`__crc32w`/`__crc32h`/`__crc32b`)
 *    NOTE: `__crc32d` is IEEE 802.3 (0xEDB88320, used by GZIP/ZIP).
 *          `__crc32cd` is CRC-32C Castagnoli (NOT IEEE 802.3).
 *    Uses 4-way interleaved streams + GF(2) matrix combine on large buffers
 *    to saturate Apple Silicon M2 Pro CRC execution pipelines (~15+ GB/s).
 * ========================================================================= */

#define IEEE_CRC32_POLY 0xEDB88320U

static uint32_t gf2_matrix_times(const uint32_t *mat, uint32_t vec) {
    uint32_t sum = 0;
    while (vec) {
        if (vec & 1U) {
            sum ^= *mat;
        }
        vec >>= 1;
        mat++;
    }
    return sum;
}

static void gf2_matrix_square(uint32_t *square, const uint32_t *mat) {
    for (int n = 0; n < 32; n++) {
        square[n] = gf2_matrix_times(mat, mat[n]);
    }
}

uint32_t ori_crc32_combine(uint32_t crc1, uint32_t crc2, size_t len2) {
    if (len2 == 0) {
        return crc1;
    }

    uint32_t odd[32];
    uint32_t even[32];

    odd[0] = IEEE_CRC32_POLY;
    uint32_t row = 1;
    for (int n = 1; n < 32; n++) {
        odd[n] = row;
        row <<= 1;
    }

    gf2_matrix_square(even, odd);
    gf2_matrix_square(odd, even);

    do {
        gf2_matrix_square(even, odd);
        if (len2 & 1U) {
            crc1 = gf2_matrix_times(even, crc1);
        }
        len2 >>= 1;
        if (len2 == 0) {
            break;
        }
        gf2_matrix_square(odd, even);
        if (len2 & 1U) {
            crc1 = gf2_matrix_times(odd, crc1);
        }
        len2 >>= 1;
    } while (len2 != 0);

    return crc1 ^ crc2;
}

#if ORI_ARM64

/* Precomputed GF(2) shift operator for 4096 bytes (zeroing 4096 bytes in IEEE CRC-32) */
static uint32_t g_shift_4096[32];
static pthread_once_t g_shift_4096_once = PTHREAD_ONCE_INIT;

static void init_shift_4096_impl(void) {
    uint32_t odd[32], even[32];
    odd[0] = IEEE_CRC32_POLY;
    uint32_t row = 1;
    for (int n = 1; n < 32; n++) {
        odd[n] = row;
        row <<= 1;
    }
    /* Compute operator for 1 byte (8 bits) -> square repeatedly to 4096 bytes */
    gf2_matrix_square(even, odd); /* 2 bits */
    gf2_matrix_square(odd, even); /* 4 bits */
    gf2_matrix_square(even, odd); /* 8 bits = 1 byte */
    /* 1 -> 2 -> 4 -> 8 -> 16 -> 32 -> 64 -> 128 -> 256 -> 512 -> 1024 -> 2048 -> 4096 (12 squarings) */
    for (int i = 0; i < 6; i++) {
        gf2_matrix_square(odd, even);
        gf2_matrix_square(even, odd);
    }
    memcpy(g_shift_4096, even, sizeof(g_shift_4096));
}

static void init_shift_4096(void) {
    pthread_once(&g_shift_4096_once, init_shift_4096_impl);
}

uint32_t ori_crc32(uint32_t seed, const uint8_t *data, size_t len) {
    if (!data || len == 0) {
        return seed;
    }

    uint32_t crc = ~seed;

    /* 4-way interleaved pipeline for buffers >= 16 KiB */
    if (len >= 16384) {
        init_shift_4096();
        while (len >= 16384) {
            const uint8_t *p0 = data;
            const uint8_t *p1 = data + 4096;
            const uint8_t *p2 = data + 8192;
            const uint8_t *p3 = data + 12288;
            uint32_t c0 = crc;
            uint32_t c1 = 0;
            uint32_t c2 = 0;
            uint32_t c3 = 0;

            for (size_t i = 0; i < 4096; i += 32) {
                c0 = __crc32d(c0, ori_read64(p0 + i));
                c1 = __crc32d(c1, ori_read64(p1 + i));
                c2 = __crc32d(c2, ori_read64(p2 + i));
                c3 = __crc32d(c3, ori_read64(p3 + i));

                c0 = __crc32d(c0, ori_read64(p0 + i + 8));
                c1 = __crc32d(c1, ori_read64(p1 + i + 8));
                c2 = __crc32d(c2, ori_read64(p2 + i + 8));
                c3 = __crc32d(c3, ori_read64(p3 + i + 8));

                c0 = __crc32d(c0, ori_read64(p0 + i + 16));
                c1 = __crc32d(c1, ori_read64(p1 + i + 16));
                c2 = __crc32d(c2, ori_read64(p2 + i + 16));
                c3 = __crc32d(c3, ori_read64(p3 + i + 16));

                c0 = __crc32d(c0, ori_read64(p0 + i + 24));
                c1 = __crc32d(c1, ori_read64(p1 + i + 24));
                c2 = __crc32d(c2, ori_read64(p2 + i + 24));
                c3 = __crc32d(c3, ori_read64(p3 + i + 24));
            }

            c0 = gf2_matrix_times(g_shift_4096, c0) ^ c1;
            c0 = gf2_matrix_times(g_shift_4096, c0) ^ c2;
            crc = gf2_matrix_times(g_shift_4096, c0) ^ c3;

            data += 16384;
            len -= 16384;
        }
    }

    while (len >= 32) {
        crc = __crc32d(crc, ori_read64(data));
        crc = __crc32d(crc, ori_read64(data + 8));
        crc = __crc32d(crc, ori_read64(data + 16));
        crc = __crc32d(crc, ori_read64(data + 24));
        data += 32;
        len -= 32;
    }
    while (len >= 8) {
        crc = __crc32d(crc, ori_read64(data));
        data += 8;
        len -= 8;
    }
    if (len >= 4) {
        crc = __crc32w(crc, ori_read32(data));
        data += 4;
        len -= 4;
    }
    if (len >= 2) {
        crc = __crc32h(crc, ori_read16(data));
        data += 2;
        len -= 2;
    }
    if (len >= 1) {
        crc = __crc32b(crc, *data);
    }

    return ~crc;
}

#else

/* Portable fallback if compiled on non-ARM64 */
static uint32_t g_crc_table[256];
static int g_crc_table_ready = 0;

static void init_crc_table(void) {
    if (g_crc_table_ready) return;
    for (uint32_t i = 0; i < 256; i++) {
        uint32_t c = i;
        for (int k = 0; k < 8; k++) {
            c = (c & 1U) ? (IEEE_CRC32_POLY ^ (c >> 1)) : (c >> 1);
        }
        g_crc_table[i] = c;
    }
    g_crc_table_ready = 1;
}

uint32_t ori_crc32(uint32_t seed, const uint8_t *data, size_t len) {
    if (!data || len == 0) return seed;
    init_crc_table();
    uint32_t crc = ~seed;
    for (size_t i = 0; i < len; i++) {
        crc = g_crc_table[(crc ^ data[i]) & 0xFFU] ^ (crc >> 8);
    }
    return ~crc;
}

#endif

/* =========================================================================
 * 2. Clean-Room Spec-Exact XXH32
 * ========================================================================= */

#define XXH32_PRIME1 0x9E3779B1U
#define XXH32_PRIME2 0x85EBCA77U
#define XXH32_PRIME3 0xC2B2AE3DU
#define XXH32_PRIME4 0x27D4EB2FU
#define XXH32_PRIME5 0x165667B1U

ORI_ALWAYS_INLINE uint32_t ori_rotl32(uint32_t x, int r) {
    return (x << r) | (x >> (32 - r));
}

ORI_ALWAYS_INLINE uint32_t xxh32_round(uint32_t acc, uint32_t input) {
    acc += input * XXH32_PRIME2;
    acc = ori_rotl32(acc, 13);
    acc *= XXH32_PRIME1;
    return acc;
}

uint32_t ori_xxh32(const uint8_t *data, size_t len, uint32_t seed) {
    const uint8_t *p = data;
    const uint8_t *end = data ? (data + len) : NULL;
    uint32_t h32;

    if (len >= 16) {
        const uint8_t *limit = end - 16;
        uint32_t v1 = seed + XXH32_PRIME1 + XXH32_PRIME2;
        uint32_t v2 = seed + XXH32_PRIME2;
        uint32_t v3 = seed;
        uint32_t v4 = seed - XXH32_PRIME1;

        do {
            v1 = xxh32_round(v1, ori_read32(p));      p += 4;
            v2 = xxh32_round(v2, ori_read32(p));      p += 4;
            v3 = xxh32_round(v3, ori_read32(p));      p += 4;
            v4 = xxh32_round(v4, ori_read32(p));      p += 4;
        } while (p <= limit);

        h32 = ori_rotl32(v1, 1) + ori_rotl32(v2, 7) +
              ori_rotl32(v3, 12) + ori_rotl32(v4, 18);
    } else {
        h32 = seed + XXH32_PRIME5;
    }

    h32 += (uint32_t)len;

    while (p && p + 4 <= end) {
        h32 += ori_read32(p) * XXH32_PRIME3;
        h32 = ori_rotl32(h32, 17) * XXH32_PRIME4;
        p += 4;
    }
    while (p && p < end) {
        h32 += (uint32_t)(*p++) * XXH32_PRIME5;
        h32 = ori_rotl32(h32, 11) * XXH32_PRIME1;
    }

    h32 ^= h32 >> 15;
    h32 *= XXH32_PRIME2;
    h32 ^= h32 >> 13;
    h32 *= XXH32_PRIME3;
    h32 ^= h32 >> 16;

    return h32;
}

/* =========================================================================
 * 3. Clean-Room Spec-Exact XXH64
 * ========================================================================= */

#define XXH64_PRIME1 0x9E3779B185EBCA87ULL
#define XXH64_PRIME2 0xC2B2AE3D27D4EB4FULL
#define XXH64_PRIME3 0x165667B19E3779F9ULL
#define XXH64_PRIME4 0x85EBCA77C2B2AE63ULL
#define XXH64_PRIME5 0x27D4EB2F165667C5ULL

ORI_ALWAYS_INLINE uint64_t ori_rotl64(uint64_t x, int r) {
    return (x << r) | (x >> (64 - r));
}

ORI_ALWAYS_INLINE uint64_t xxh64_round(uint64_t acc, uint64_t input) {
    acc += input * XXH64_PRIME2;
    acc = ori_rotl64(acc, 31);
    acc *= XXH64_PRIME1;
    return acc;
}

ORI_ALWAYS_INLINE uint64_t xxh64_merge_round(uint64_t acc, uint64_t val) {
    val = xxh64_round(0, val);
    acc ^= val;
    acc = acc * XXH64_PRIME1 + XXH64_PRIME4;
    return acc;
}

uint64_t ori_xxh64(const uint8_t *data, size_t len, uint64_t seed) {
    const uint8_t *p = data;
    const uint8_t *end = data ? (data + len) : NULL;
    uint64_t h64;

    if (len >= 32) {
        const uint8_t *limit = end - 32;
        uint64_t v1 = seed + XXH64_PRIME1 + XXH64_PRIME2;
        uint64_t v2 = seed + XXH64_PRIME2;
        uint64_t v3 = seed;
        uint64_t v4 = seed - XXH64_PRIME1;

        do {
            v1 = xxh64_round(v1, ori_read64(p)); p += 8;
            v2 = xxh64_round(v2, ori_read64(p)); p += 8;
            v3 = xxh64_round(v3, ori_read64(p)); p += 8;
            v4 = xxh64_round(v4, ori_read64(p)); p += 8;
        } while (p <= limit);

        h64 = ori_rotl64(v1, 1) + ori_rotl64(v2, 7) +
              ori_rotl64(v3, 12) + ori_rotl64(v4, 18);
        h64 = xxh64_merge_round(h64, v1);
        h64 = xxh64_merge_round(h64, v2);
        h64 = xxh64_merge_round(h64, v3);
        h64 = xxh64_merge_round(h64, v4);
    } else {
        h64 = seed + XXH64_PRIME5;
    }

    h64 += (uint64_t)len;

    while (p && p + 8 <= end) {
        uint64_t k1 = xxh64_round(0, ori_read64(p));
        h64 ^= k1;
        h64 = ori_rotl64(h64, 27) * XXH64_PRIME1 + XXH64_PRIME4;
        p += 8;
    }
    if (p && p + 4 <= end) {
        h64 ^= (uint64_t)ori_read32(p) * XXH64_PRIME1;
        h64 = ori_rotl64(h64, 23) * XXH64_PRIME2 + XXH64_PRIME3;
        p += 4;
    }
    while (p && p < end) {
        h64 ^= (uint64_t)(*p++) * XXH64_PRIME5;
        h64 = ori_rotl64(h64, 11) * XXH64_PRIME1;
    }

    h64 ^= h64 >> 33;
    h64 *= XXH64_PRIME2;
    h64 ^= h64 >> 29;
    h64 *= XXH64_PRIME3;
    h64 ^= h64 >> 32;

    return h64;
}
