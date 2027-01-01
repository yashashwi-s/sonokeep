/*
 * sk_wavpack.c — Clean-room C11 WavPack v4/v5 lossless & hybrid decoder.
 *
 * SPDX-License-Identifier: Apache-2.0
 *
 * Self-contained implementation using only C11 + libc/libm, zero external
 * dependencies, and zero global mutable state.
 */

#define _POSIX_C_SOURCE 200809L

#include "CSonoKeepCodecs.h"

#include <math.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

/* -------------------------------------------------------------------------
 * Format constants & safety caps
 * ------------------------------------------------------------------------- */

#define SK_WP_HEADER_SIZE          32u
#define SK_WP_MAX_BLOCK_BYTES      (16u * 1024u * 1024u)
#define SK_WP_MAX_BLOCK_SAMPLES    262144u
#define SK_WP_MAX_CHANNELS         32
#define SK_WP_MAX_DECORR_PASSES    16
#define SK_WP_MAX_INDEX_ENTRIES    1048576u
#define SK_WP_MAX_SCAN_BYTES       (2u * 1024u * 1024u)
#define SK_WP_LIMIT_ONES           16u

/* Block header flags */
#define WP_BYTES_STORED_MASK       0x00000003u
#define WP_MONO_FLAG               0x00000004u
#define WP_HYBRID_FLAG             0x00000008u
#define WP_JOINT_STEREO            0x00000010u
#define WP_CROSS_DECORR            0x00000020u
#define WP_HYBRID_SHAPE            0x00000040u
#define WP_FLOAT_DATA              0x00000080u
#define WP_INT32_DATA              0x00000100u
#define WP_HYBRID_BITRATE          0x00000200u
#define WP_HYBRID_BALANCE          0x00000400u
#define WP_INITIAL_BLOCK           0x00000800u
#define WP_FINAL_BLOCK             0x00001000u
#define WP_SHIFT_LSB               13u
#define WP_SHIFT_MASK              (0x1Fu << WP_SHIFT_LSB)
#define WP_MAG_LSB                 18u
#define WP_MAG_MASK                (0x1Fu << WP_MAG_LSB)
#define WP_SRATE_LSB               23u
#define WP_SRATE_MASK              (0x0Fu << WP_SRATE_LSB)
#define WP_FALSE_STEREO            0x40000000u
#define WP_DSD_FLAG                0x80000000u

#define WP_MONO_DATA               (WP_MONO_FLAG | WP_FALSE_STEREO)

/* Metadata sub-block IDs */
#define WP_ID_UNIQUE               0x3Fu
#define WP_ID_OPTIONAL_DATA        0x20u
#define WP_ID_ODD_SIZE             0x40u
#define WP_ID_LARGE                0x80u

#define WP_ID_DECORR_TERMS         0x02u
#define WP_ID_DECORR_WEIGHTS       0x03u
#define WP_ID_DECORR_SAMPLES       0x04u
#define WP_ID_ENTROPY_VARS         0x05u
#define WP_ID_HYBRID_PROFILE       0x06u
#define WP_ID_SHAPING_WEIGHTS      0x07u
#define WP_ID_FLOAT_INFO           0x08u
#define WP_ID_INT32_INFO           0x09u
#define WP_ID_WV_BITSTREAM         0x0Au
#define WP_ID_WVX_BITSTREAM        0x0Cu
#define WP_ID_WVX_NEW_BITSTREAM    0x2Cu /* WavPack 5.5+: starts with extra 5-bit fields */
#define WP_ID_CHANNEL_INFO         0x0Du
#define WP_ID_SAMPLE_RATE          0x27u

/* Float info flags */
#define WP_FLOAT_SHIFT_ONES        0x01u
#define WP_FLOAT_SHIFT_SAME        0x02u
#define WP_FLOAT_SHIFT_SENT        0x04u
#define WP_FLOAT_ZEROS_SENT        0x08u
#define WP_FLOAT_NEG_ZEROS         0x10u
#define WP_FLOAT_EXCEPTIONS        0x20u

/* -------------------------------------------------------------------------
 * Immutable lookup tables (zero mutable globals)
 * ------------------------------------------------------------------------- */

static const int32_t s_wp_sample_rates[15] = {
    6000, 8000, 9600, 11025, 12000, 16000, 22050, 24000,
    32000, 44100, 48000, 64000, 88200, 96000, 192000
};

static const uint8_t s_wp_exp2_table[256] = {
    0x00, 0x01, 0x01, 0x02, 0x03, 0x03, 0x04, 0x05, 0x06, 0x06, 0x07, 0x08, 0x08, 0x09, 0x0a, 0x0b,
    0x0b, 0x0c, 0x0d, 0x0e, 0x0e, 0x0f, 0x10, 0x10, 0x11, 0x12, 0x13, 0x13, 0x14, 0x15, 0x16, 0x16,
    0x17, 0x18, 0x19, 0x19, 0x1a, 0x1b, 0x1c, 0x1d, 0x1d, 0x1e, 0x1f, 0x20, 0x20, 0x21, 0x22, 0x23,
    0x24, 0x24, 0x25, 0x26, 0x27, 0x28, 0x28, 0x29, 0x2a, 0x2b, 0x2c, 0x2c, 0x2d, 0x2e, 0x2f, 0x30,
    0x30, 0x31, 0x32, 0x33, 0x34, 0x35, 0x35, 0x36, 0x37, 0x38, 0x39, 0x3a, 0x3a, 0x3b, 0x3c, 0x3d,
    0x3e, 0x3f, 0x40, 0x41, 0x41, 0x42, 0x43, 0x44, 0x45, 0x46, 0x47, 0x48, 0x48, 0x49, 0x4a, 0x4b,
    0x4c, 0x4d, 0x4e, 0x4f, 0x50, 0x51, 0x51, 0x52, 0x53, 0x54, 0x55, 0x56, 0x57, 0x58, 0x59, 0x5a,
    0x5b, 0x5c, 0x5d, 0x5e, 0x5e, 0x5f, 0x60, 0x61, 0x62, 0x63, 0x64, 0x65, 0x66, 0x67, 0x68, 0x69,
    0x6a, 0x6b, 0x6c, 0x6d, 0x6e, 0x6f, 0x70, 0x71, 0x72, 0x73, 0x74, 0x75, 0x76, 0x77, 0x78, 0x79,
    0x7a, 0x7b, 0x7c, 0x7d, 0x7e, 0x7f, 0x80, 0x81, 0x82, 0x83, 0x84, 0x85, 0x87, 0x88, 0x89, 0x8a,
    0x8b, 0x8c, 0x8d, 0x8e, 0x8f, 0x90, 0x91, 0x92, 0x93, 0x95, 0x96, 0x97, 0x98, 0x99, 0x9a, 0x9b,
    0x9c, 0x9d, 0x9f, 0xa0, 0xa1, 0xa2, 0xa3, 0xa4, 0xa5, 0xa6, 0xa8, 0xa9, 0xaa, 0xab, 0xac, 0xad,
    0xaf, 0xb0, 0xb1, 0xb2, 0xb3, 0xb4, 0xb6, 0xb7, 0xb8, 0xb9, 0xba, 0xbc, 0xbd, 0xbe, 0xbf, 0xc0,
    0xc2, 0xc3, 0xc4, 0xc5, 0xc6, 0xc8, 0xc9, 0xca, 0xcb, 0xcd, 0xce, 0xcf, 0xd0, 0xd2, 0xd3, 0xd4,
    0xd6, 0xd7, 0xd8, 0xd9, 0xdb, 0xdc, 0xdd, 0xde, 0xe0, 0xe1, 0xe2, 0xe4, 0xe5, 0xe6, 0xe8, 0xe9,
    0xea, 0xec, 0xed, 0xee, 0xf0, 0xf1, 0xf2, 0xf4, 0xf5, 0xf6, 0xf8, 0xf9, 0xfa, 0xfc, 0xfd, 0xff
};

static const uint8_t s_wp_log2_table[256] = {
    0x00, 0x01, 0x03, 0x04, 0x06, 0x07, 0x09, 0x0a, 0x0b, 0x0d, 0x0e, 0x10, 0x11, 0x12, 0x14, 0x15,
    0x16, 0x18, 0x19, 0x1a, 0x1c, 0x1d, 0x1e, 0x20, 0x21, 0x22, 0x24, 0x25, 0x26, 0x28, 0x29, 0x2a,
    0x2c, 0x2d, 0x2e, 0x2f, 0x31, 0x32, 0x33, 0x34, 0x36, 0x37, 0x38, 0x39, 0x3b, 0x3c, 0x3d, 0x3e,
    0x3f, 0x41, 0x42, 0x43, 0x44, 0x45, 0x47, 0x48, 0x49, 0x4a, 0x4b, 0x4d, 0x4e, 0x4f, 0x50, 0x51,
    0x52, 0x54, 0x55, 0x56, 0x57, 0x58, 0x59, 0x5a, 0x5c, 0x5d, 0x5e, 0x5f, 0x60, 0x61, 0x62, 0x63,
    0x64, 0x66, 0x67, 0x68, 0x69, 0x6a, 0x6b, 0x6c, 0x6d, 0x6e, 0x6f, 0x70, 0x71, 0x72, 0x74, 0x75,
    0x76, 0x77, 0x78, 0x79, 0x7a, 0x7b, 0x7c, 0x7d, 0x7e, 0x7f, 0x80, 0x81, 0x82, 0x83, 0x84, 0x85,
    0x86, 0x87, 0x88, 0x89, 0x8a, 0x8b, 0x8c, 0x8d, 0x8e, 0x8f, 0x90, 0x91, 0x92, 0x93, 0x94, 0x95,
    0x96, 0x97, 0x98, 0x99, 0x9a, 0x9b, 0x9b, 0x9c, 0x9d, 0x9e, 0x9f, 0xa0, 0xa1, 0xa2, 0xa3, 0xa4,
    0xa5, 0xa6, 0xa7, 0xa8, 0xa9, 0xa9, 0xaa, 0xab, 0xac, 0xad, 0xae, 0xaf, 0xb0, 0xb1, 0xb2, 0xb2,
    0xb3, 0xb4, 0xb5, 0xb6, 0xb7, 0xb8, 0xb9, 0xb9, 0xba, 0xbb, 0xbc, 0xbd, 0xbe, 0xbf, 0xc0, 0xc0,
    0xc1, 0xc2, 0xc3, 0xc4, 0xc5, 0xc6, 0xc6, 0xc7, 0xc8, 0xc9, 0xca, 0xcb, 0xcb, 0xcc, 0xcd, 0xce,
    0xcf, 0xd0, 0xd0, 0xd1, 0xd2, 0xd3, 0xd4, 0xd4, 0xd5, 0xd6, 0xd7, 0xd8, 0xd8, 0xd9, 0xda, 0xdb,
    0xdc, 0xdc, 0xdd, 0xde, 0xdf, 0xe0, 0xe0, 0xe1, 0xe2, 0xe3, 0xe4, 0xe4, 0xe5, 0xe6, 0xe7, 0xe7,
    0xe8, 0xe9, 0xea, 0xea, 0xeb, 0xec, 0xed, 0xee, 0xee, 0xef, 0xf0, 0xf1, 0xf1, 0xf2, 0xf3, 0xf4,
    0xf4, 0xf5, 0xf6, 0xf7, 0xf7, 0xf8, 0xf9, 0xf9, 0xfa, 0xfb, 0xfc, 0xfc, 0xfd, 0xfe, 0xff, 0xff
};

/* -------------------------------------------------------------------------
 * Portable UB-free integer helpers
 * ------------------------------------------------------------------------- */

static inline uint16_t wp_read_le16(const uint8_t *p) {
    return (uint16_t)((uint16_t)p[0] | ((uint16_t)p[1] << 8));
}

static inline int16_t wp_read_le16s(const uint8_t *p) {
    return (int16_t)wp_read_le16(p);
}

static inline uint32_t wp_read_le32(const uint8_t *p) {
    return (uint32_t)p[0]
         | ((uint32_t)p[1] << 8)
         | ((uint32_t)p[2] << 16)
         | ((uint32_t)p[3] << 24);
}

/* UB-free arithmetic right shift for 32-bit and 64-bit signed integers */
static inline int32_t wp_asr32(int32_t v, unsigned int shift) {
    if (v >= 0) {
        return (int32_t)((uint32_t)v >> shift);
    }
    return (int32_t)(~((~(uint32_t)v) >> shift));
}

static inline int64_t wp_asr64(int64_t v, unsigned int shift) {
    if (v >= 0) {
        return (int64_t)((uint64_t)v >> shift);
    }
    return (int64_t)(~((~(uint64_t)v) >> shift));
}

static inline int32_t wp_add32_wrap(int32_t a, int32_t b) {
    return (int32_t)((uint32_t)a + (uint32_t)b);
}

static inline int32_t wp_sub32_wrap(int32_t a, int32_t b) {
    return (int32_t)((uint32_t)a - (uint32_t)b);
}

static inline uint32_t wp_count_bits(uint32_t v) {
    uint32_t n = 0;
    while (v != 0u) {
        v >>= 1;
        n++;
    }
    return n;
}

static int32_t wp_exp2s(int32_t log_val) {
    bool neg = (log_val < 0);
    uint32_t ulog = neg ? (uint32_t)(-(int64_t)log_val) : (uint32_t)log_val;
    uint32_t value = (uint32_t)s_wp_exp2_table[ulog & 0xFFu] | 0x100u;
    uint32_t shift = ulog >> 8;
    uint32_t result;

    if (shift <= 9u) {
        result = value >> (9u - shift);
    } else if (shift < 31u) {
        result = value << (shift - 9u);
    } else {
        result = 0x7FFFFFFFu;
    }

    if (neg) {
        return (int32_t)(0u - result);
    }
    return (int32_t)result;
}

static int32_t wp_log2(uint32_t value) {
    if (value == 0u) {
        return 0;
    }
    value += value >> 9; /* round large values to the 9 bits the table looks at */
    uint32_t nbits = wp_count_bits(value);
    uint32_t idx;
    if (nbits < 9u) {
        idx = (value << (9u - nbits)) & 0xFFu;
    } else {
        idx = (value >> (nbits - 9u)) & 0xFFu;
    }
    return (int32_t)((nbits << 8) + s_wp_log2_table[idx]);
}

static int32_t wp_restore_weight(int8_t weight) {
    int32_t result = (int32_t)weight * 8;
    if (result > 0) {
        result += (result + 64) >> 7;
    }
    return result;
}

static inline int32_t wp_apply_weight(int32_t weight, int32_t sample) {
    int64_t prod = (int64_t)weight * (int64_t)sample + 512;
    return (int32_t)wp_asr64(prod, 10u);
}

static inline void wp_update_weight(int32_t *weight, int32_t delta, int32_t source, int32_t result) {
    if (source != 0 && result != 0) {
        if ((source ^ result) >= 0) {
            *weight = wp_add32_wrap(*weight, delta);
        } else {
            *weight = wp_sub32_wrap(*weight, delta);
        }
    }
}

static inline void wp_update_weight_clip(int32_t *weight, int32_t delta, int32_t source, int32_t result) {
    if (source != 0 && result != 0) {
        if ((source ^ result) >= 0) {
            int32_t w = wp_add32_wrap(*weight, delta);
            *weight = (w > 1024) ? 1024 : w;
        } else {
            int32_t w = wp_sub32_wrap(*weight, delta);
            *weight = (w < -1024) ? -1024 : w;
        }
    }
}

/* -------------------------------------------------------------------------
 * LSB-first Bitstream Reader with strict bounds checking
 * ------------------------------------------------------------------------- */

typedef struct {
    const uint8_t *ptr;
    const uint8_t *end;
    uint64_t sr;
    unsigned int bc;
    bool overflow;
} SKWPBitReader;

static void wp_bs_init(SKWPBitReader *bs, const uint8_t *data, size_t len) {
    bs->ptr = data;
    bs->end = data + len;
    bs->sr = 0;
    bs->bc = 0;
    bs->overflow = false;
}

static inline void wp_bs_refill(SKWPBitReader *bs, unsigned int need) {
    while (bs->bc < need && bs->ptr < bs->end) {
        bs->sr |= (uint64_t)(*bs->ptr++) << bs->bc;
        bs->bc += 8u;
    }
}

static inline uint32_t wp_bs_read_bit(SKWPBitReader *bs) {
    if (bs->bc == 0u) {
        wp_bs_refill(bs, 32u);
        if (bs->bc == 0u) {
            bs->overflow = true;
            return 0u;
        }
    }
    uint32_t bit = (uint32_t)(bs->sr & 1u);
    bs->sr >>= 1;
    bs->bc--;
    return bit;
}

static inline uint32_t wp_bs_read_bits(SKWPBitReader *bs, unsigned int n) {
    if (n == 0u) {
        return 0u;
    }
    if (n > 32u) {
        bs->overflow = true;
        return 0u;
    }
    if (bs->bc < n) {
        wp_bs_refill(bs, n);
        if (bs->bc < n) {
            bs->overflow = true;
            uint32_t avail = (uint32_t)bs->sr;
            bs->sr = 0;
            bs->bc = 0;
            return avail;
        }
    }
    uint32_t mask = (n == 32u) ? 0xFFFFFFFFu : ((1u << n) - 1u);
    uint32_t val = (uint32_t)(bs->sr & mask);
    bs->sr >>= n;
    bs->bc -= n;
    return val;
}

/* Read count of consecutive 1-bits stopped by a 0-bit (capped at max_ones). */
static inline uint32_t wp_bs_read_unary(SKWPBitReader *bs, uint32_t max_ones, bool *hit_cap) {
    uint32_t count = 0;
    *hit_cap = false;
    while (count < max_ones) {
        if (bs->bc == 0u) {
            wp_bs_refill(bs, 32u);
            if (bs->bc == 0u) {
                bs->overflow = true;
                return count;
            }
        }
        if ((bs->sr & 1u) == 0u) {
            bs->sr >>= 1;
            bs->bc--;
            return count;
        }
        bs->sr >>= 1;
        bs->bc--;
        count++;
    }
    *hit_cap = true;
    return count;
}

/* Elias-gamma extended count (for zeros_acc and ones_count escape >= 16). */
static bool wp_bs_read_egc(SKWPBitReader *bs, uint32_t *out_val) {
    bool hit_cap = false;
    uint32_t t = wp_bs_read_unary(bs, 33u, &hit_cap);
    if (hit_cap || t > 32u || bs->overflow) {
        return false;
    }
    if (t == 0u) {
        *out_val = 0u;
    } else if (t == 1u) {
        *out_val = 1u;
    } else {
        uint32_t extra = wp_bs_read_bits(bs, t - 1u);
        if (bs->overflow) {
            return false;
        }
        *out_val = (1u << (t - 1u)) + extra;
    }
    return true;
}

/* Truncated binary code in [0, maxcode]. */
static uint32_t wp_bs_read_code(SKWPBitReader *bs, uint32_t maxcode) {
    if (maxcode == 0u) {
        return 0u;
    }
    uint32_t bitcount = wp_count_bits(maxcode);
    uint32_t extras = (bitcount == 32u)
        ? (0u - maxcode - 1u)
        : ((1u << bitcount) - maxcode - 1u);
    uint32_t code = wp_bs_read_bits(bs, bitcount - 1u);
    if (code >= extras) {
        uint32_t bit = wp_bs_read_bit(bs);
        code = (code << 1) - extras + bit;
    }
    return code;
}

/* -------------------------------------------------------------------------
 * WavPack block structures
 * ------------------------------------------------------------------------- */

typedef struct {
    uint32_t ck_size;
    uint16_t version;
    int64_t total_samples; /* -1 if unknown */
    int64_t block_index;
    uint32_t block_samples;
    uint32_t flags;
    uint32_t crc;
} SKWPHeader;

typedef struct {
    int32_t term;
    int32_t delta;
    int32_t weight_a;
    int32_t weight_b;
    int32_t samples_a[8];
    int32_t samples_b[8];
} SKWPDecorrPass;

typedef struct {
    uint32_t median[2][3];
    uint32_t zeros_acc;
    int holding_one;
    int holding_zero;
    /* Hybrid parameters */
    int32_t slow_level[2];
    uint32_t bitrate_acc[2];
    int32_t bitrate_delta[2];
    uint32_t error_limit[2];
} SKWPEntropyState;

typedef struct {
    bool has_decorr_terms;
    int num_terms;
    SKWPDecorrPass passes[SK_WP_MAX_DECORR_PASSES];

    SKWPEntropyState entropy;

    bool has_float_info;
    uint8_t float_flags;
    uint8_t float_shift;
    uint8_t float_max_exp;
    uint8_t float_norm_exp;

    bool has_int32_info;
    uint8_t int32_sent_bits;
    uint8_t int32_zeros;
    uint8_t int32_ones;
    uint8_t int32_dups;

    const uint8_t *wv_data;
    size_t wv_len;

    bool has_wvx;
    uint32_t wvx_crc;
    const uint8_t *wvx_data;
    size_t wvx_len;
    bool wvx_is_new;

    bool has_channel_info;
    int32_t total_channels;
    uint32_t channel_mask;

    bool has_sample_rate;
    int32_t custom_sample_rate;
} SKWPBlockMeta;

typedef struct {
    int64_t file_offset;
    int64_t sample_index;
    uint32_t block_samples;
} SKWPBlockEntry;

struct SKWavPackDecoder {
    FILE *fp;
    int64_t file_size;

    SKCodecInfo info;
    uint32_t first_flags;
    bool has_total_samples;

    SKWPBlockEntry *index;
    size_t index_count;
    size_t index_cap;

    size_t next_block_idx;
    int64_t current_frame;

    float *pcm_buf;
    size_t pcm_cap_floats;
    size_t pcm_frames_total;
    size_t pcm_frames_consumed;

    uint8_t *raw_block;
    size_t raw_block_cap;
    int32_t *chan_buf;
    size_t chan_buf_cap;

    int64_t damaged_places;
};

/* -------------------------------------------------------------------------
 * Header & sub-block parsing
 * ------------------------------------------------------------------------- */

static bool wp_parse_header(const uint8_t buf[SK_WP_HEADER_SIZE], SKWPHeader *hdr) {
    if (buf[0] != 'w' || buf[1] != 'v' || buf[2] != 'p' || buf[3] != 'k') {
        return false;
    }
    uint32_t ck_size = wp_read_le32(buf + 4);
    uint16_t version = wp_read_le16(buf + 8);
    if (ck_size < 24u || ck_size > SK_WP_MAX_BLOCK_BYTES) {
        return false;
    }
    if (version < 0x0402u || version > 0x0410u) {
        return false;
    }

    uint8_t block_index_u8 = buf[10];
    uint8_t total_samples_u8 = buf[11];
    uint32_t total_samples_lo = wp_read_le32(buf + 12);
    uint32_t block_index_lo = wp_read_le32(buf + 16);
    uint32_t block_samples = wp_read_le32(buf + 20);
    uint32_t flags = wp_read_le32(buf + 24);
    uint32_t crc = wp_read_le32(buf + 28);

    if (block_samples > SK_WP_MAX_BLOCK_SAMPLES) {
        return false;
    }

    hdr->ck_size = ck_size;
    hdr->version = version;
    if (total_samples_lo == 0xFFFFFFFFu && total_samples_u8 == 0u) {
        hdr->total_samples = -1;
    } else {
        hdr->total_samples = ((int64_t)total_samples_u8 << 32) | (int64_t)total_samples_lo;
    }
    hdr->block_index = ((int64_t)block_index_u8 << 32) | (int64_t)block_index_lo;
    hdr->block_samples = block_samples;
    hdr->flags = flags;
    hdr->crc = crc;
    return true;
}

static bool wp_valid_decorr_term(int32_t term, bool is_mono) {
    if (term >= 1 && term <= 8) {
        return true;
    }
    if (term == 17 || term == 18) {
        return true;
    }
    if (!is_mono && (term == -1 || term == -2 || term == -3)) {
        return true;
    }
    return false;
}

static SKCodecError wp_parse_subblocks(
    const uint8_t *payload,
    size_t payload_len,
    uint32_t flags,
    SKWPBlockMeta *meta
) {
    memset(meta, 0, sizeof(*meta));

    bool is_mono = (flags & WP_MONO_DATA) != 0u;
    size_t pos = 0;

    /* Deferred pointers so sub-blocks work regardless of ordering */
    const uint8_t *weights_data = NULL;
    size_t weights_len = 0;
    const uint8_t *samples_data = NULL;
    size_t samples_len = 0;

    while (pos < payload_len) {
        uint8_t id = payload[pos++];
        uint8_t meta_id = id & WP_ID_UNIQUE;
        bool is_odd = (id & WP_ID_ODD_SIZE) != 0u;
        bool is_large = (id & WP_ID_LARGE) != 0u;

        uint32_t word_count = 0;
        if (is_large) {
            if (pos + 3u > payload_len) {
                return SK_CODEC_ERR_CORRUPT;
            }
            word_count = (uint32_t)payload[pos]
                       | ((uint32_t)payload[pos + 1u] << 8)
                       | ((uint32_t)payload[pos + 2u] << 16);
            pos += 3u;
        } else {
            if (pos + 1u > payload_len) {
                return SK_CODEC_ERR_CORRUPT;
            }
            word_count = payload[pos++];
        }

        size_t total_bytes = (size_t)word_count * 2u;
        if (total_bytes > payload_len - pos) {
            return SK_CODEC_ERR_CORRUPT;
        }
        size_t actual_bytes = (is_odd && total_bytes > 0u) ? (total_bytes - 1u) : total_bytes;
        const uint8_t *sub = payload + pos;
        pos += total_bytes;

        switch (meta_id) {
            case WP_ID_DECORR_TERMS: {
                if (actual_bytes > SK_WP_MAX_DECORR_PASSES) {
                    return SK_CODEC_ERR_CORRUPT;
                }
                meta->has_decorr_terms = true;
                meta->num_terms = (int)actual_bytes;
                for (size_t i = 0; i < actual_bytes; i++) {
                    int32_t term = (int32_t)(sub[i] & 0x1Fu) - 5;
                    int32_t delta = (int32_t)((sub[i] >> 5) & 0x07u);
                    if (!wp_valid_decorr_term(term, is_mono)) {
                        return SK_CODEC_ERR_CORRUPT;
                    }
                    meta->passes[i].term = term;
                    meta->passes[i].delta = delta;
                }
                break;
            }

            case WP_ID_DECORR_WEIGHTS: {
                weights_data = sub;
                weights_len = actual_bytes;
                break;
            }

            case WP_ID_DECORR_SAMPLES: {
                samples_data = sub;
                samples_len = actual_bytes;
                break;
            }

            case WP_ID_ENTROPY_VARS: {
                size_t needed = is_mono ? 6u : 12u;
                if (actual_bytes < needed) {
                    return SK_CODEC_ERR_CORRUPT;
                }
                for (int i = 0; i < 3; i++) {
                    int32_t v = wp_exp2s((int32_t)wp_read_le16s(sub + (size_t)i * 2u));
                    meta->entropy.median[0][i] = (v < 0) ? 0u : (uint32_t)v;
                }
                if (!is_mono) {
                    for (int i = 0; i < 3; i++) {
                        int32_t v = wp_exp2s((int32_t)wp_read_le16s(sub + 6u + (size_t)i * 2u));
                        meta->entropy.median[1][i] = (v < 0) ? 0u : (uint32_t)v;
                    }
                }
                break;
            }

            case WP_ID_HYBRID_PROFILE: {
                size_t off = 0;
                if (flags & WP_HYBRID_BITRATE) {
                    if (off + 2u > actual_bytes) {
                        return SK_CODEC_ERR_CORRUPT;
                    }
                    meta->entropy.slow_level[0] = wp_exp2s((int32_t)wp_read_le16s(sub + off));
                    off += 2u;
                    if (!is_mono) {
                        if (off + 2u > actual_bytes) {
                            return SK_CODEC_ERR_CORRUPT;
                        }
                        meta->entropy.slow_level[1] = wp_exp2s((int32_t)wp_read_le16s(sub + off));
                        off += 2u;
                    }
                }
                if (off + 2u > actual_bytes) {
                    return SK_CODEC_ERR_CORRUPT;
                }
                meta->entropy.bitrate_acc[0] = (uint32_t)wp_read_le16(sub + off) << 16;
                off += 2u;
                if (!is_mono) {
                    if (off + 2u > actual_bytes) {
                        return SK_CODEC_ERR_CORRUPT;
                    }
                    meta->entropy.bitrate_acc[1] = (uint32_t)wp_read_le16(sub + off) << 16;
                    off += 2u;
                }
                if (off + 2u <= actual_bytes) {
                    meta->entropy.bitrate_delta[0] = wp_exp2s((int32_t)wp_read_le16s(sub + off));
                    off += 2u;
                    if (!is_mono && off + 2u <= actual_bytes) {
                        meta->entropy.bitrate_delta[1] = wp_exp2s((int32_t)wp_read_le16s(sub + off));
                        off += 2u;
                    }
                }
                break;
            }

            case WP_ID_SHAPING_WEIGHTS: {
                /* Noise shaping weights are not required for lossy .wv decoding. */
                break;
            }

            case WP_ID_FLOAT_INFO: {
                if (actual_bytes != 4u) {
                    return SK_CODEC_ERR_CORRUPT;
                }
                meta->has_float_info = true;
                meta->float_flags = sub[0];
                meta->float_shift = sub[1];
                meta->float_max_exp = sub[2];
                meta->float_norm_exp = sub[3];
                if (meta->float_shift > 31u) {
                    return SK_CODEC_ERR_CORRUPT;
                }
                break;
            }

            case WP_ID_INT32_INFO: {
                if (actual_bytes != 4u) {
                    return SK_CODEC_ERR_CORRUPT;
                }
                meta->has_int32_info = true;
                meta->int32_sent_bits = sub[0];
                meta->int32_zeros = sub[1];
                meta->int32_ones = sub[2];
                meta->int32_dups = sub[3];
                if (meta->int32_sent_bits > 31u || meta->int32_zeros > 31u ||
                    meta->int32_ones > 31u || meta->int32_dups > 31u) {
                    return SK_CODEC_ERR_CORRUPT;
                }
                break;
            }

            case WP_ID_WV_BITSTREAM: {
                meta->wv_data = sub;
                meta->wv_len = actual_bytes;
                break;
            }

            case WP_ID_WVX_BITSTREAM:
            case WP_ID_WVX_NEW_BITSTREAM: {
                if (actual_bytes < 4u) {
                    return SK_CODEC_ERR_CORRUPT;
                }
                meta->has_wvx = true;
                meta->wvx_is_new = (meta_id == WP_ID_WVX_NEW_BITSTREAM);
                meta->wvx_crc = wp_read_le32(sub);
                meta->wvx_data = sub + 4u;
                meta->wvx_len = actual_bytes - 4u;
                break;
            }

            case WP_ID_CHANNEL_INFO: {
                if (actual_bytes < 1u || actual_bytes > 7u) {
                    return SK_CODEC_ERR_CORRUPT;
                }
                int32_t ch = (int32_t)sub[0];
                uint32_t mask = 0;
                size_t mask_bytes = (actual_bytes - 1u < 4u) ? (actual_bytes - 1u) : 4u;
                for (size_t i = 0; i < mask_bytes; i++) {
                    mask |= (uint32_t)sub[1u + i] << (8u * i);
                }
                if (actual_bytes >= 6u) {
                    ch |= (int32_t)(sub[5] & 0x0Fu) << 8;
                }
                meta->has_channel_info = true;
                meta->total_channels = ch;
                meta->channel_mask = mask;
                break;
            }

            case WP_ID_SAMPLE_RATE: {
                if (actual_bytes < 1u || actual_bytes > 4u) {
                    return SK_CODEC_ERR_CORRUPT;
                }
                uint32_t sr = 0;
                for (size_t i = 0; i < actual_bytes; i++) {
                    sr |= (uint32_t)sub[i] << (8u * i);
                }
                if (sr == 0u || sr > 16777215u) {
                    return SK_CODEC_ERR_CORRUPT;
                }
                meta->has_sample_rate = true;
                meta->custom_sample_rate = (int32_t)sr;
                break;
            }

            default:
                /* Ignore optional/informational metadata sub-blocks */
                break;
        }
    }

    /* Populate decorrelation weights */
    if (weights_data != NULL && meta->num_terms > 0) {
        size_t wpos = 0;
        for (int i = 0; i < meta->num_terms; i++) {
            if (wpos < weights_len) {
                meta->passes[i].weight_a = wp_restore_weight((int8_t)weights_data[wpos++]);
            }
            if (!is_mono && wpos < weights_len) {
                meta->passes[i].weight_b = wp_restore_weight((int8_t)weights_data[wpos++]);
            }
        }
    }

    /* Populate decorrelation initial samples */
    if (samples_data != NULL && meta->num_terms > 0) {
        size_t spos = 0;
        for (int i = 0; i < meta->num_terms; i++) {
            SKWPDecorrPass *p = &meta->passes[i];
            if (p->term > 8) {
                if (spos + 4u > samples_len) {
                    break;
                }
                p->samples_a[0] = wp_exp2s((int32_t)wp_read_le16s(samples_data + spos));
                p->samples_a[1] = wp_exp2s((int32_t)wp_read_le16s(samples_data + spos + 2u));
                spos += 4u;
                if (!is_mono) {
                    if (spos + 4u > samples_len) {
                        break;
                    }
                    p->samples_b[0] = wp_exp2s((int32_t)wp_read_le16s(samples_data + spos));
                    p->samples_b[1] = wp_exp2s((int32_t)wp_read_le16s(samples_data + spos + 2u));
                    spos += 4u;
                }
            } else if (p->term < 0) {
                if (spos + 4u > samples_len) {
                    break;
                }
                p->samples_a[0] = wp_exp2s((int32_t)wp_read_le16s(samples_data + spos));
                p->samples_b[0] = wp_exp2s((int32_t)wp_read_le16s(samples_data + spos + 2u));
                spos += 4u;
            } else {
                for (int m = 0; m < p->term; m++) {
                    if (spos + 2u > samples_len) {
                        break;
                    }
                    p->samples_a[m] = wp_exp2s((int32_t)wp_read_le16s(samples_data + spos));
                    spos += 2u;
                    if (!is_mono) {
                        if (spos + 2u > samples_len) {
                            break;
                        }
                        p->samples_b[m] = wp_exp2s((int32_t)wp_read_le16s(samples_data + spos));
                        spos += 2u;
                    }
                }
            }
        }
    }

    return SK_CODEC_OK;
}

/* -------------------------------------------------------------------------
 * Entropy decoder (Golomb-Rice / Elias-gamma zero-run / Hybrid)
 * ------------------------------------------------------------------------- */

static inline uint32_t wp_get_med(const SKWPEntropyState *e, int ch, int idx) {
    return (e->median[ch][idx] >> 4) + 1u;
}

static inline void wp_inc_med(SKWPEntropyState *e, int ch, int idx) {
    static const uint32_t k_div[3] = { 128u, 64u, 32u };
    uint32_t m = e->median[ch][idx];
    uint32_t inc = ((m + k_div[idx]) / k_div[idx]) * 5u;
    e->median[ch][idx] = (m <= 0xFFFFFFFFu - inc) ? (m + inc) : 0xFFFFFFFFu;
}

static inline void wp_dec_med(SKWPEntropyState *e, int ch, int idx) {
    static const uint32_t k_div[3] = { 128u, 64u, 32u };
    uint32_t m = e->median[ch][idx];
    uint32_t dec = ((m + (k_div[idx] - 2u)) / k_div[idx]) * 2u;
    e->median[ch][idx] = (m >= dec) ? (m - dec) : 0u;
}

static void wp_update_error_limit(SKWPEntropyState *e, uint32_t flags, bool is_mono) {
    e->bitrate_acc[0] += (uint32_t)e->bitrate_delta[0];
    int32_t br0 = (int32_t)(e->bitrate_acc[0] >> 16);

    if (is_mono) {
        if (flags & WP_HYBRID_BITRATE) {
            int32_t sl0 = wp_asr32(wp_add32_wrap(e->slow_level[0], 0x80), 8u);
            if (sl0 - br0 > -0x100) {
                int32_t lim = wp_exp2s(sl0 - br0 + 0x100);
                e->error_limit[0] = (lim > 0) ? (uint32_t)lim : 0u;
            } else {
                e->error_limit[0] = 0u;
            }
        } else {
            int32_t lim = (br0 > 0) ? wp_exp2s(br0) : 0;
            e->error_limit[0] = (lim > 0) ? (uint32_t)lim : 0u;
        }
    } else {
        e->bitrate_acc[1] += (uint32_t)e->bitrate_delta[1];
        int32_t br1 = (int32_t)(e->bitrate_acc[1] >> 16);

        if (flags & WP_HYBRID_BITRATE) {
            int32_t sl0 = wp_asr32(wp_add32_wrap(e->slow_level[0], 0x80), 8u);
            int32_t sl1 = wp_asr32(wp_add32_wrap(e->slow_level[1], 0x80), 8u);

            if (flags & WP_HYBRID_BALANCE) {
                int32_t balance = wp_asr32(sl1 - sl0 + br1 + 1, 1u);
                if (balance > br0) {
                    br1 = br0 * 2;
                    br0 = 0;
                } else if (-balance > br0) {
                    br0 = br0 * 2;
                    br1 = 0;
                } else {
                    br1 = br0 + balance;
                    br0 = br0 - balance;
                }
            }

            if (sl0 - br0 > -0x100) {
                int32_t lim = wp_exp2s(sl0 - br0 + 0x100);
                e->error_limit[0] = (lim > 0) ? (uint32_t)lim : 0u;
            } else {
                e->error_limit[0] = 0u;
            }
            if (sl1 - br1 > -0x100) {
                int32_t lim = wp_exp2s(sl1 - br1 + 0x100);
                e->error_limit[1] = (lim > 0) ? (uint32_t)lim : 0u;
            } else {
                e->error_limit[1] = 0u;
            }
        } else {
            int32_t lim0 = (br0 > 0) ? wp_exp2s(br0) : 0;
            int32_t lim1 = (br1 > 0) ? wp_exp2s(br1) : 0;
            e->error_limit[0] = (lim0 > 0) ? (uint32_t)lim0 : 0u;
            e->error_limit[1] = (lim1 > 0) ? (uint32_t)lim1 : 0u;
        }
    }
}

/* Let the running loudness estimate of a hybrid channel fade by one sample */
static inline void wp_decay_level(SKWPEntropyState *e, int ch) {
    e->slow_level[ch] = wp_sub32_wrap(e->slow_level[ch],
                                      wp_asr32(wp_add32_wrap(e->slow_level[ch], 0x80), 8u));
}

static bool wp_decode_word(
    SKWPBitReader *bs,
    SKWPEntropyState *e,
    uint32_t flags,
    int ch,
    bool is_mono,
    int32_t *out_sample
) {
    /* Zero-run check when both channel-0 medians are < 2 and no bits held */
    if ((e->median[0][0] & ~1u) == 0u &&
        e->holding_zero == 0 &&
        e->holding_one == 0 &&
        (e->median[1][0] & ~1u) == 0u) {
        if (e->zeros_acc > 0u) {
            e->zeros_acc--;
            if (e->zeros_acc > 0u) {
                wp_decay_level(e, ch);
                *out_sample = 0;
                return true;
            }
        } else {
            uint32_t zrun = 0;
            if (!wp_bs_read_egc(bs, &zrun)) {
                return false;
            }
            if (zrun > 0u) {
                e->zeros_acc = zrun;
                wp_decay_level(e, ch);
                memset(e->median, 0, sizeof(e->median));
                *out_sample = 0;
                return true;
            }
        }
    }

    uint32_t ones_count = 0;
    if (e->holding_zero) {
        ones_count = 0u;
        e->holding_zero = 0;
    } else {
        bool hit_cap = false;
        uint32_t next_ones = wp_bs_read_unary(bs, SK_WP_LIMIT_ONES, &hit_cap);
        if (bs->overflow) {
            return false;
        }
        if (hit_cap) {
            /* WavPack writes a 0-bit terminator after LIMIT_ONES before the Elias-gamma escape */
            if (wp_bs_read_bit(bs) != 0u || bs->overflow) {
                return false;
            }
            uint32_t extra = 0;
            if (!wp_bs_read_egc(bs, &extra)) {
                return false;
            }
            next_ones += extra;
        }

        if (e->holding_one) {
            e->holding_one = (int)(next_ones & 1u);
            ones_count = (next_ones >> 1) + 1u;
        } else {
            e->holding_one = (int)(next_ones & 1u);
            ones_count = next_ones >> 1;
        }
        e->holding_zero = !e->holding_one;
    }

    /* The hybrid bitrate only moves on for frames that carry data, not inside silent runs */
    if ((flags & WP_HYBRID_FLAG) && ch == 0) {
        wp_update_error_limit(e, flags, is_mono);
    }

    uint32_t low = 0;
    uint32_t high = 0;

    if (ones_count == 0u) {
        low = 0u;
        high = wp_get_med(e, ch, 0) - 1u;
        wp_dec_med(e, ch, 0);
    } else {
        low = wp_get_med(e, ch, 0);
        wp_inc_med(e, ch, 0);
        if (ones_count == 1u) {
            high = low + wp_get_med(e, ch, 1) - 1u;
            wp_dec_med(e, ch, 1);
        } else {
            low += wp_get_med(e, ch, 1);
            wp_inc_med(e, ch, 1);
            if (ones_count == 2u) {
                high = low + wp_get_med(e, ch, 2) - 1u;
                wp_dec_med(e, ch, 2);
            } else {
                uint32_t med2 = wp_get_med(e, ch, 2);
                uint64_t low64 = (uint64_t)low + (uint64_t)(ones_count - 2u) * (uint64_t)med2;
                if (low64 > 0xFFFFFFFEULL) {
                    return false;
                }
                low = (uint32_t)low64;
                uint64_t high64 = low64 + (uint64_t)med2 - 1ULL;
                high = (high64 > 0xFFFFFFFFULL) ? 0xFFFFFFFFu : (uint32_t)high64;
                wp_inc_med(e, ch, 2);
            }
        }
    }

    uint32_t mag = 0;
    uint32_t err_lim = (flags & WP_HYBRID_FLAG) ? e->error_limit[ch] : 0u;

    if (err_lim == 0u) {
        uint32_t code = wp_bs_read_code(bs, high - low);
        if (bs->overflow) {
            return false;
        }
        mag = low + code;
    } else {
        uint32_t lo = low;
        uint32_t hi = high;
        uint32_t mid = lo + ((hi - lo + 1u) >> 1);
        while ((hi - lo) > err_lim) {
            if (wp_bs_read_bit(bs)) {
                lo = mid;
            } else {
                hi = mid - 1u;
            }
            if (bs->overflow) {
                return false;
            }
            mid = lo + ((hi - lo + 1u) >> 1);
        }
        mag = mid;
    }

    if ((flags & WP_HYBRID_FLAG) && (flags & WP_HYBRID_BITRATE)) {
        wp_decay_level(e, ch);
        e->slow_level[ch] = wp_add32_wrap(e->slow_level[ch], wp_log2(mag));
    }

    uint32_t sign = wp_bs_read_bit(bs);
    if (bs->overflow) {
        return false;
    }
    *out_sample = sign ? (int32_t)(~mag) : (int32_t)mag;
    return true;
}

static SKCodecError wp_decode_entropy_block(
    const SKWPHeader *hdr,
    SKWPBlockMeta *meta,
    int32_t *out_samples
) {
    bool is_mono = (hdr->flags & WP_MONO_DATA) != 0u;
    size_t n_frames = hdr->block_samples;
    size_t n_words = is_mono ? n_frames : (n_frames * 2u);

    if (meta->wv_data == NULL || meta->wv_len == 0u) {
        /* Possible pure silence block — zero-fill and let CRC validate */
        memset(out_samples, 0, n_words * sizeof(int32_t));
        return SK_CODEC_OK;
    }

    SKWPBitReader bs;
    wp_bs_init(&bs, meta->wv_data, meta->wv_len);

    if (is_mono) {
        for (size_t i = 0; i < n_frames; i++) {
            if (!wp_decode_word(&bs, &meta->entropy, hdr->flags, 0, true, &out_samples[i])) {
                return SK_CODEC_ERR_CORRUPT;
            }
        }
    } else {
        for (size_t i = 0; i < n_frames; i++) {
            if (!wp_decode_word(&bs, &meta->entropy, hdr->flags, 0, false, &out_samples[i * 2u])) {
                return SK_CODEC_ERR_CORRUPT;
            }
            if (!wp_decode_word(&bs, &meta->entropy, hdr->flags, 1, false, &out_samples[i * 2u + 1u])) {
                return SK_CODEC_ERR_CORRUPT;
            }
        }
    }

    return SK_CODEC_OK;
}

/* -------------------------------------------------------------------------
 * Decorrelation filters (all WavPack terms: 1..8, 17, 18, -1, -2, -3)
 * ------------------------------------------------------------------------- */

static void wp_decorr_mono_pass(SKWPDecorrPass *p, int32_t *samples, size_t n_frames) {
    int32_t weight = p->weight_a;
    int32_t delta = p->delta;

    if (p->term == 17) {
        int32_t s0 = p->samples_a[0];
        int32_t s1 = p->samples_a[1];
        for (size_t i = 0; i < n_frames; i++) {
            int32_t sam = wp_sub32_wrap(wp_add32_wrap(s0, s0), s1);
            int32_t orig = samples[i];
            int32_t val = wp_add32_wrap(wp_apply_weight(weight, sam), orig);
            samples[i] = val;
            wp_update_weight(&weight, delta, sam, orig);
            s1 = s0;
            s0 = val;
        }
        p->samples_a[0] = s0;
        p->samples_a[1] = s1;
    } else if (p->term == 18) {
        int32_t s0 = p->samples_a[0];
        int32_t s1 = p->samples_a[1];
        for (size_t i = 0; i < n_frames; i++) {
            int32_t sam = wp_add32_wrap(s0, wp_asr32(wp_sub32_wrap(s0, s1), 1u));
            int32_t orig = samples[i];
            int32_t val = wp_add32_wrap(wp_apply_weight(weight, sam), orig);
            samples[i] = val;
            wp_update_weight(&weight, delta, sam, orig);
            s1 = s0;
            s0 = val;
        }
        p->samples_a[0] = s0;
        p->samples_a[1] = s1;
    } else if (p->term >= 1 && p->term <= 8) {
        unsigned int m = 0u;
        unsigned int k = (unsigned int)p->term & 7u;
        for (size_t i = 0; i < n_frames; i++) {
            int32_t sam = p->samples_a[m];
            int32_t orig = samples[i];
            int32_t val = wp_add32_wrap(wp_apply_weight(weight, sam), orig);
            samples[i] = val;
            p->samples_a[k] = val;
            wp_update_weight(&weight, delta, sam, orig);
            m = (m + 1u) & 7u;
            k = (k + 1u) & 7u;
        }
    }

    p->weight_a = weight;
}

static void wp_decorr_stereo_pass(SKWPDecorrPass *p, int32_t *samples, size_t n_frames) {
    int32_t wa = p->weight_a;
    int32_t wb = p->weight_b;
    int32_t delta = p->delta;

    switch (p->term) {
        case 17: {
            int32_t a0 = p->samples_a[0], a1 = p->samples_a[1];
            int32_t b0 = p->samples_b[0], b1 = p->samples_b[1];
            for (size_t i = 0; i < n_frames; i++) {
                int32_t sam_a = wp_sub32_wrap(wp_add32_wrap(a0, a0), a1);
                int32_t orig_a = samples[i * 2u];
                int32_t val_a = wp_add32_wrap(wp_apply_weight(wa, sam_a), orig_a);
                samples[i * 2u] = val_a;
                wp_update_weight(&wa, delta, sam_a, orig_a);
                a1 = a0;
                a0 = val_a;

                int32_t sam_b = wp_sub32_wrap(wp_add32_wrap(b0, b0), b1);
                int32_t orig_b = samples[i * 2u + 1u];
                int32_t val_b = wp_add32_wrap(wp_apply_weight(wb, sam_b), orig_b);
                samples[i * 2u + 1u] = val_b;
                wp_update_weight(&wb, delta, sam_b, orig_b);
                b1 = b0;
                b0 = val_b;
            }
            p->samples_a[0] = a0; p->samples_a[1] = a1;
            p->samples_b[0] = b0; p->samples_b[1] = b1;
            break;
        }

        case 18: {
            int32_t a0 = p->samples_a[0], a1 = p->samples_a[1];
            int32_t b0 = p->samples_b[0], b1 = p->samples_b[1];
            for (size_t i = 0; i < n_frames; i++) {
                int32_t sam_a = wp_add32_wrap(a0, wp_asr32(wp_sub32_wrap(a0, a1), 1u));
                int32_t orig_a = samples[i * 2u];
                int32_t val_a = wp_add32_wrap(wp_apply_weight(wa, sam_a), orig_a);
                samples[i * 2u] = val_a;
                wp_update_weight(&wa, delta, sam_a, orig_a);
                a1 = a0;
                a0 = val_a;

                int32_t sam_b = wp_add32_wrap(b0, wp_asr32(wp_sub32_wrap(b0, b1), 1u));
                int32_t orig_b = samples[i * 2u + 1u];
                int32_t val_b = wp_add32_wrap(wp_apply_weight(wb, sam_b), orig_b);
                samples[i * 2u + 1u] = val_b;
                wp_update_weight(&wb, delta, sam_b, orig_b);
                b1 = b0;
                b0 = val_b;
            }
            p->samples_a[0] = a0; p->samples_a[1] = a1;
            p->samples_b[0] = b0; p->samples_b[1] = b1;
            break;
        }

        case -1: {
            int32_t prev_b = p->samples_a[0];
            for (size_t i = 0; i < n_frames; i++) {
                int32_t orig_a = samples[i * 2u];
                int32_t val_a = wp_add32_wrap(wp_apply_weight(wa, prev_b), orig_a);
                samples[i * 2u] = val_a;
                wp_update_weight_clip(&wa, delta, prev_b, orig_a);

                int32_t orig_b = samples[i * 2u + 1u];
                int32_t val_b = wp_add32_wrap(wp_apply_weight(wb, val_a), orig_b);
                samples[i * 2u + 1u] = val_b;
                wp_update_weight_clip(&wb, delta, val_a, orig_b);

                prev_b = val_b;
            }
            p->samples_a[0] = prev_b;
            break;
        }

        case -2: {
            int32_t prev_a = p->samples_b[0];
            for (size_t i = 0; i < n_frames; i++) {
                int32_t orig_b = samples[i * 2u + 1u];
                int32_t val_b = wp_add32_wrap(wp_apply_weight(wb, prev_a), orig_b);
                samples[i * 2u + 1u] = val_b;
                wp_update_weight_clip(&wb, delta, prev_a, orig_b);

                int32_t orig_a = samples[i * 2u];
                int32_t val_a = wp_add32_wrap(wp_apply_weight(wa, val_b), orig_a);
                samples[i * 2u] = val_a;
                wp_update_weight_clip(&wa, delta, val_b, orig_a);

                prev_a = val_a;
            }
            p->samples_b[0] = prev_a;
            break;
        }

        case -3: {
            int32_t prev_b = p->samples_a[0];
            int32_t prev_a = p->samples_b[0];
            for (size_t i = 0; i < n_frames; i++) {
                int32_t orig_a = samples[i * 2u];
                int32_t val_a = wp_add32_wrap(wp_apply_weight(wa, prev_b), orig_a);
                samples[i * 2u] = val_a;
                wp_update_weight_clip(&wa, delta, prev_b, orig_a);

                int32_t orig_b = samples[i * 2u + 1u];
                int32_t val_b = wp_add32_wrap(wp_apply_weight(wb, prev_a), orig_b);
                samples[i * 2u + 1u] = val_b;
                wp_update_weight_clip(&wb, delta, prev_a, orig_b);

                prev_b = val_b;
                prev_a = val_a;
            }
            p->samples_a[0] = prev_b;
            p->samples_b[0] = prev_a;
            break;
        }

        default: {
            if (p->term >= 1 && p->term <= 8) {
                unsigned int m = 0u;
                unsigned int k = (unsigned int)p->term & 7u;
                for (size_t i = 0; i < n_frames; i++) {
                    int32_t sam_a = p->samples_a[m];
                    int32_t orig_a = samples[i * 2u];
                    int32_t val_a = wp_add32_wrap(wp_apply_weight(wa, sam_a), orig_a);
                    samples[i * 2u] = val_a;
                    p->samples_a[k] = val_a;
                    wp_update_weight(&wa, delta, sam_a, orig_a);

                    int32_t sam_b = p->samples_b[m];
                    int32_t orig_b = samples[i * 2u + 1u];
                    int32_t val_b = wp_add32_wrap(wp_apply_weight(wb, sam_b), orig_b);
                    samples[i * 2u + 1u] = val_b;
                    p->samples_b[k] = val_b;
                    wp_update_weight(&wb, delta, sam_b, orig_b);

                    m = (m + 1u) & 7u;
                    k = (k + 1u) & 7u;
                }
            }
            break;
        }
    }

    p->weight_a = wa;
    p->weight_b = wb;
}

/* -------------------------------------------------------------------------
 * Float32 and Int32 reconstruction (including WVX_BITSTREAM)
 * ------------------------------------------------------------------------- */

/* The 5-bit fields that start the extra-bits stream since WavPack 5.5 (zero in older files) */
typedef struct {
    uint32_t min_shifted_zeros;
    uint32_t max_shifted_ones;
    uint32_t int32_max_width;
} SKWPExtraFields;

static uint32_t wp_reconstruct_float_bits(
    int32_t outval,
    const SKWPBlockMeta *meta,
    const SKWPExtraFields *extra,
    SKWPBitReader *wvx,
    bool has_wvx
) {
    uint8_t fflags = meta->float_flags;
    uint32_t exp = meta->float_max_exp;

    if (outval == 0) {
        if (!has_wvx || (fflags & WP_FLOAT_ZEROS_SENT) == 0u) {
            return 0u;
        }
        if (wp_bs_read_bit(wvx)) {
            /* Too quiet for the shared scale: sent on its own */
            uint32_t mantissa = wp_bs_read_bits(wvx, 23u);
            uint32_t own_exp = (exp >= 25u) ? wp_bs_read_bits(wvx, 8u) : 0u;
            return (wp_bs_read_bit(wvx) << 31) | (own_exp << 23) | mantissa;
        }
        return (fflags & WP_FLOAT_NEG_ZEROS) ? (wp_bs_read_bit(wvx) << 31) : 0u;
    }

    uint32_t mag = (uint32_t)outval << meta->float_shift;
    uint32_t sign = mag >> 31;
    if (sign) {
        mag = 0u - mag;
    }

    if (has_wvx && mag == 0x01000000u) {
        /* Infinity, or "not a number" with its own bits */
        uint32_t mantissa = wp_bs_read_bit(wvx) ? wp_bs_read_bits(wvx, 23u) : 0u;
        return (sign << 31) | (255u << 23) | mantissa;
    }
    if (mag >= 0x01000000u) {
        /* Lossy files can overshoot the shared scale */
        while (mag >= 0x01000000u) {
            mag >>= 1;
            exp++;
        }
        if (exp > 254u) {
            exp = 254u;
            mag = 0x007FFFFFu;
        }
        return (sign << 31) | (exp << 23) | (mag & 0x007FFFFFu);
    }

    /* Scale up until the top mantissa bit is set, or the exponent runs out (tiny values) */
    unsigned int shift_count = 0u;
    if (exp > 0u) {
        while ((mag & 0x00800000u) == 0u && --exp > 0u) {
            mag <<= 1;
            shift_count++;
        }
    }
    shift_count &= 31u;

    if (shift_count > 0u) {
        uint32_t fill = (1u << shift_count) - 1u;
        if (fflags & WP_FLOAT_SHIFT_ONES) {
            mag |= fill;
        } else if (has_wvx && (fflags & WP_FLOAT_SHIFT_SAME) && wp_bs_read_bit(wvx)) {
            mag |= fill;
        } else if (has_wvx && (fflags & WP_FLOAT_SHIFT_SENT)) {
            uint32_t zeros = 0u;
            if (extra->max_shifted_ones > 0u && shift_count > extra->max_shifted_ones) {
                zeros = shift_count - extra->max_shifted_ones;
            }
            if (extra->min_shifted_zeros > zeros) {
                zeros = (extra->min_shifted_zeros > shift_count) ? shift_count : extra->min_shifted_zeros;
            }
            if (shift_count > zeros) {
                mag |= (wp_bs_read_bits(wvx, shift_count - zeros) << zeros) & fill;
            }
        }
    }

    return (sign << 31) | (exp << 23) | (mag & 0x007FFFFFu);
}

static inline float wp_bits_to_f32(uint32_t bits, uint8_t norm_exp) {
    float f = 0.0f;
    memcpy(&f, &bits, sizeof(f));
    if (norm_exp != 0u && norm_exp != 127u && isfinite(f) && f != 0.0f) {
        f = ldexpf(f, 127 - (int)norm_exp);
    }
    return f;
}

/* -------------------------------------------------------------------------
 * Single sub-block decode -> write channels into interleaved float32 output
 * ------------------------------------------------------------------------- */

static SKCodecError wp_ensure_raw_buf(SKWavPackDecoder *dec, size_t need) {
    if (need <= dec->raw_block_cap) {
        return SK_CODEC_OK;
    }
    uint8_t *p = (uint8_t *)realloc(dec->raw_block, need);
    if (p == NULL) {
        return SK_CODEC_ERR_OOM;
    }
    dec->raw_block = p;
    dec->raw_block_cap = need;
    return SK_CODEC_OK;
}

static SKCodecError wp_ensure_chan_buf(SKWavPackDecoder *dec, size_t need_words) {
    if (need_words <= dec->chan_buf_cap) {
        return SK_CODEC_OK;
    }
    if (need_words > SIZE_MAX / sizeof(int32_t)) {
        return SK_CODEC_ERR_OOM;
    }
    int32_t *p = (int32_t *)realloc(dec->chan_buf, need_words * sizeof(int32_t));
    if (p == NULL) {
        return SK_CODEC_ERR_OOM;
    }
    dec->chan_buf = p;
    dec->chan_buf_cap = need_words;
    return SK_CODEC_OK;
}

static SKCodecError wp_ensure_pcm_buf(SKWavPackDecoder *dec, size_t need_floats) {
    if (need_floats <= dec->pcm_cap_floats) {
        return SK_CODEC_OK;
    }
    if (need_floats > SIZE_MAX / sizeof(float)) {
        return SK_CODEC_ERR_OOM;
    }
    float *p = (float *)realloc(dec->pcm_buf, need_floats * sizeof(float));
    if (p == NULL) {
        return SK_CODEC_ERR_OOM;
    }
    dec->pcm_buf = p;
    dec->pcm_cap_floats = need_floats;
    return SK_CODEC_OK;
}

static SKCodecError wp_decode_single_block(
    SKWavPackDecoder *dec,
    const SKWPHeader *hdr,
    const uint8_t *payload,
    size_t payload_len,
    int32_t ch_offset,
    int32_t total_channels
) {
    SKWPBlockMeta meta;
    SKCodecError err = wp_parse_subblocks(payload, payload_len, hdr->flags, &meta);
    if (err != SK_CODEC_OK) {
        return err;
    }

    bool is_encoded_mono = (hdr->flags & WP_MONO_DATA) != 0u;
    bool is_false_stereo = (hdr->flags & WP_FALSE_STEREO) != 0u &&
                           (hdr->flags & WP_MONO_FLAG) == 0u;
    int32_t block_out_channels = (hdr->flags & WP_MONO_FLAG) ? 1 : 2;
    size_t n_frames = hdr->block_samples;

    if (ch_offset + block_out_channels > total_channels) {
        return SK_CODEC_ERR_CORRUPT;
    }

    size_t n_words = is_encoded_mono ? n_frames : (n_frames * 2u);
    err = wp_ensure_chan_buf(dec, n_words);
    if (err != SK_CODEC_OK) {
        return err;
    }

    int32_t *buf = dec->chan_buf;

    /* 1. Entropy decode */
    err = wp_decode_entropy_block(hdr, &meta, buf);
    if (err != SK_CODEC_OK) {
        return err;
    }

    /* 2. Inverse decorrelation passes (applied in reverse order of sub-block) */
    if (is_encoded_mono) {
        for (int p = meta.num_terms - 1; p >= 0; p--) {
            wp_decorr_mono_pass(&meta.passes[p], buf, n_frames);
        }
    } else {
        for (int p = meta.num_terms - 1; p >= 0; p--) {
            wp_decorr_stereo_pass(&meta.passes[p], buf, n_frames);
        }
    }

    /* 3. Joint-stereo inverse (L = R + mid where R = side - (mid >> 1)) */
    if (!is_encoded_mono && (hdr->flags & WP_JOINT_STEREO)) {
        for (size_t i = 0; i < n_frames; i++) {
            int32_t mid = buf[i * 2u];
            int32_t side = buf[i * 2u + 1u];
            int32_t right = wp_sub32_wrap(side, wp_asr32(mid, 1u));
            int32_t left = wp_add32_wrap(right, mid);
            buf[i * 2u] = left;
            buf[i * 2u + 1u] = right;
        }
    }

    /* 4. Verify primary block CRC (before float/int32/left_shift fixup) */
    uint32_t crc = 0xFFFFFFFFu;
    for (size_t i = 0; i < n_words; i++) {
        crc = crc * 3u + (uint32_t)buf[i];
    }
    if (crc != hdr->crc) {
        return SK_CODEC_ERR_CORRUPT;
    }

    /* 5. Reconstruct final Float32 PCM & verify WVX CRC if present */
    SKWPBitReader wvx;
    SKWPExtraFields extra = { 0u, 0u, 0u };
    memset(&wvx, 0, sizeof(wvx));
    if (meta.has_wvx) {
        wp_bs_init(&wvx, meta.wvx_data, meta.wvx_len);
        if (meta.wvx_is_new) {
            if (hdr->flags & WP_FLOAT_DATA) {
                extra.min_shifted_zeros = wp_bs_read_bits(&wvx, 5u);
                extra.max_shifted_ones = wp_bs_read_bits(&wvx, 5u);
            } else if (hdr->flags & WP_INT32_DATA) {
                extra.int32_max_width = wp_bs_read_bits(&wvx, 5u);
            }
        }
    }

    float *out = dec->pcm_buf;
    size_t stride = (size_t)total_channels;

    if (hdr->flags & WP_FLOAT_DATA) {
        if (!meta.has_float_info) {
            return SK_CODEC_ERR_CORRUPT;
        }
        uint32_t crc_x = 0xFFFFFFFFu;
        if (is_encoded_mono) {
            for (size_t i = 0; i < n_frames; i++) {
                uint32_t bits = wp_reconstruct_float_bits(buf[i], &meta, &extra, &wvx, meta.has_wvx);
                crc_x = crc_x * 3u + (bits & 0x7FFFFFu);
                crc_x = crc_x * 3u + ((bits >> 23) & 0xFFu);
                crc_x = crc_x * 3u + (bits >> 31);
                float fv = wp_bits_to_f32(bits, meta.float_norm_exp);
                out[i * stride + (size_t)ch_offset] = fv;
                if (is_false_stereo) {
                    out[i * stride + (size_t)ch_offset + 1u] = fv;
                }
            }
        } else {
            for (size_t i = 0; i < n_frames; i++) {
                uint32_t bits_l = wp_reconstruct_float_bits(buf[i * 2u], &meta, &extra, &wvx, meta.has_wvx);
                uint32_t bits_r = wp_reconstruct_float_bits(buf[i * 2u + 1u], &meta, &extra, &wvx, meta.has_wvx);
                crc_x = crc_x * 3u + (bits_l & 0x7FFFFFu);
                crc_x = crc_x * 3u + ((bits_l >> 23) & 0xFFu);
                crc_x = crc_x * 3u + (bits_l >> 31);
                crc_x = crc_x * 3u + (bits_r & 0x7FFFFFu);
                crc_x = crc_x * 3u + ((bits_r >> 23) & 0xFFu);
                crc_x = crc_x * 3u + (bits_r >> 31);
                out[i * stride + (size_t)ch_offset] = wp_bits_to_f32(bits_l, meta.float_norm_exp);
                out[i * stride + (size_t)ch_offset + 1u] = wp_bits_to_f32(bits_r, meta.float_norm_exp);
            }
        }
        if (meta.has_wvx && (wvx.overflow || crc_x != meta.wvx_crc)) {
            return SK_CODEC_ERR_CORRUPT;
        }
        return SK_CODEC_OK;
    }

    /* Integer PCM (8, 16, 24, or 32-bit, optionally with INT32_DATA or left_shift) */
    unsigned int left_shift = (hdr->flags & WP_SHIFT_MASK) >> WP_SHIFT_LSB;
    uint32_t bytes_stored = (hdr->flags & WP_BYTES_STORED_MASK) + 1u;
    float scale;
    switch (bytes_stored) {
        case 1u: scale = 1.0f / 128.0f; break;
        case 2u: scale = 1.0f / 32768.0f; break;
        case 3u: scale = 1.0f / 8388608.0f; break;
        default: scale = 1.0f / 2147483648.0f; break;
    }

    /* Lossy means hybrid: the exact remainder lives in a separate .wvc file we don't read */
    bool is_lossy = (hdr->flags & WP_HYBRID_FLAG) != 0u;

    if ((hdr->flags & WP_INT32_DATA) && meta.has_int32_info) {
        unsigned int sbits = meta.int32_sent_bits;
        unsigned int zeros = meta.int32_zeros;
        unsigned int ones = meta.int32_ones;
        unsigned int dups = meta.int32_dups;

        if (meta.has_wvx || (sbits == 0u && zeros + ones + dups > 0u)) {
            /* Lossy 32-bit audio is limited to its range after at least 8 bits of plain shift */
            while (!meta.has_wvx && is_lossy && bytes_stored == 4u && left_shift < 8u) {
                if (zeros > 0u) {
                    zeros--;
                } else if (ones > 0u) {
                    ones--;
                } else if (dups > 0u) {
                    dups--;
                } else {
                    break;
                }
                left_shift++;
            }

            uint32_t crc_x = 0xFFFFFFFFu;
            for (size_t i = 0; i < n_words; i++) {
                uint32_t u = (uint32_t)buf[i];
                if (sbits > 0u) {
                    unsigned int take = sbits;
                    if (extra.int32_max_width > 0u) {
                        unsigned int width = wp_count_bits((u >> 31) ? ~u : u) + sbits;
                        unsigned int over = (width > extra.int32_max_width) ? (width - extra.int32_max_width) : 0u;
                        take = (over < sbits) ? (sbits - over) : 0u;
                    }
                    u = ((u << take) | wp_bs_read_bits(&wvx, take)) << (sbits - take);
                }
                if (zeros > 0u) {
                    u <<= zeros;
                } else if (ones > 0u) {
                    u = (u << ones) | ((1u << ones) - 1u);
                } else if (dups > 0u) {
                    uint32_t fill = (u & 1u) ? ((1u << dups) - 1u) : 0u;
                    u = (u << dups) | fill;
                }
                buf[i] = (int32_t)u;
                crc_x = crc_x * 3u + (u & 0xFFFFu);
                crc_x = crc_x * 3u + ((u >> 16) & 0xFFFFu);
            }
            if (meta.has_wvx && (wvx.overflow || crc_x != meta.wvx_crc)) {
                return SK_CODEC_ERR_CORRUPT;
            }
        } else {
            left_shift += sbits + zeros + ones + dups;
        }
    }
    left_shift &= 31u;

    if (is_lossy) {
        /* Lossy samples can overshoot full scale: hold them at the loudest value the format has */
        unsigned int unused_bits = 32u - bytes_stored * 8u;
        int32_t highest = (0x7FFFFFFF >> unused_bits) >> left_shift;
        int32_t lowest = -highest - 1;
        for (size_t i = 0; i < n_words; i++) {
            if (buf[i] > highest) {
                buf[i] = highest;
            } else if (buf[i] < lowest) {
                buf[i] = lowest;
            }
        }
    }
    if (left_shift > 0u) {
        for (size_t i = 0; i < n_words; i++) {
            buf[i] = (int32_t)((uint32_t)buf[i] << left_shift);
        }
    }

    if (is_encoded_mono) {
        for (size_t i = 0; i < n_frames; i++) {
            float fv = (float)buf[i] * scale;
            out[i * stride + (size_t)ch_offset] = fv;
            if (is_false_stereo) {
                out[i * stride + (size_t)ch_offset + 1u] = fv;
            }
        }
    } else {
        for (size_t i = 0; i < n_frames; i++) {
            out[i * stride + (size_t)ch_offset] = (float)buf[i * 2u] * scale;
            out[i * stride + (size_t)ch_offset + 1u] = (float)buf[i * 2u + 1u] * scale;
        }
    }

    return SK_CODEC_OK;
}

/* Decode an entire multichannel block group (INITIAL_BLOCK .. FINAL_BLOCK) */
static SKCodecError wp_decode_block_group(SKWavPackDecoder *dec, size_t block_idx) {
    if (block_idx >= dec->index_count) {
        dec->pcm_frames_total = 0;
        dec->pcm_frames_consumed = 0;
        return SK_CODEC_OK;
    }

    const SKWPBlockEntry *entry = &dec->index[block_idx];
    if (fseeko(dec->fp, entry->file_offset, SEEK_SET) != 0) {
        return SK_CODEC_ERR_IO;
    }

    size_t expected_frames = entry->block_samples;
    int32_t total_channels = dec->info.channels;
    if (expected_frames == 0u || total_channels <= 0) {
        return SK_CODEC_ERR_CORRUPT;
    }
    if (expected_frames > SIZE_MAX / (size_t)total_channels) {
        return SK_CODEC_ERR_OOM;
    }

    SKCodecError err = wp_ensure_pcm_buf(dec, expected_frames * (size_t)total_channels);
    if (err != SK_CODEC_OK) {
        return err;
    }

    int32_t ch_offset = 0;
    int sub_count = 0;

    for (;;) {
        uint8_t hdr_bytes[SK_WP_HEADER_SIZE];
        if (fread(hdr_bytes, 1u, SK_WP_HEADER_SIZE, dec->fp) != SK_WP_HEADER_SIZE) {
            return SK_CODEC_ERR_CORRUPT;
        }

        SKWPHeader hdr;
        if (!wp_parse_header(hdr_bytes, &hdr)) {
            return SK_CODEC_ERR_CORRUPT;
        }
        if (hdr.flags & WP_DSD_FLAG) {
            return SK_CODEC_ERR_UNSUPPORTED;
        }
        if (hdr.block_samples != entry->block_samples) {
            return SK_CODEC_ERR_CORRUPT;
        }

        size_t payload_len = (size_t)(hdr.ck_size - 24u);
        err = wp_ensure_raw_buf(dec, payload_len);
        if (err != SK_CODEC_OK) {
            return err;
        }
        if (payload_len > 0u && fread(dec->raw_block, 1u, payload_len, dec->fp) != payload_len) {
            return SK_CODEC_ERR_CORRUPT;
        }

        err = wp_decode_single_block(
            dec, &hdr, dec->raw_block, payload_len, ch_offset, total_channels
        );
        if (err != SK_CODEC_OK) {
            return err;
        }

        int32_t block_ch = (hdr.flags & WP_MONO_FLAG) ? 1 : 2;
        ch_offset += block_ch;
        sub_count++;

        if ((hdr.flags & WP_FINAL_BLOCK) != 0u) {
            break;
        }
        if (sub_count >= SK_WP_MAX_CHANNELS || ch_offset >= total_channels) {
            return SK_CODEC_ERR_CORRUPT;
        }
    }

    if (ch_offset != total_channels) {
        return SK_CODEC_ERR_CORRUPT;
    }

    dec->pcm_frames_total = expected_frames;
    dec->pcm_frames_consumed = 0;
    dec->next_block_idx = block_idx + 1u;
    return SK_CODEC_OK;
}

/* Like wp_decode_block_group, but a damaged stretch is silent, so that the rest of the song is still heard in its place */
static SKCodecError wp_load_block_group(SKWavPackDecoder *dec, size_t block_idx) {
    SKCodecError err = wp_decode_block_group(dec, block_idx);
    if (err != SK_CODEC_ERR_CORRUPT || block_idx >= dec->index_count) {
        return err;
    }
    size_t frames = dec->index[block_idx].block_samples;
    size_t channels = (size_t)dec->info.channels;
    err = wp_ensure_pcm_buf(dec, frames * channels);
    if (err != SK_CODEC_OK) {
        return err;
    }
    memset(dec->pcm_buf, 0, frames * channels * sizeof(float));
    dec->pcm_frames_total = frames;
    dec->pcm_frames_consumed = 0;
    dec->next_block_idx = block_idx + 1u;
    dec->damaged_places++;
    return SK_CODEC_OK;
}

/* -------------------------------------------------------------------------
 * File scanning & seek index construction
 * ------------------------------------------------------------------------- */

static SKCodecError wp_index_append(SKWavPackDecoder *dec, int64_t offset, int64_t sample_idx, uint32_t samples) {
    if (dec->index_count >= SK_WP_MAX_INDEX_ENTRIES) {
        return SK_CODEC_ERR_UNSUPPORTED;
    }
    if (dec->index_count == dec->index_cap) {
        size_t new_cap = (dec->index_cap == 0u) ? 64u : (dec->index_cap * 2u);
        if (new_cap > SK_WP_MAX_INDEX_ENTRIES) {
            new_cap = SK_WP_MAX_INDEX_ENTRIES;
        }
        SKWPBlockEntry *p = (SKWPBlockEntry *)realloc(dec->index, new_cap * sizeof(SKWPBlockEntry));
        if (p == NULL) {
            return SK_CODEC_ERR_OOM;
        }
        dec->index = p;
        dec->index_cap = new_cap;
    }
    dec->index[dec->index_count].file_offset = offset;
    dec->index[dec->index_count].sample_index = sample_idx;
    dec->index[dec->index_count].block_samples = samples;
    dec->index_count++;
    return SK_CODEC_OK;
}

/* Scan forward from current file offset to find the first valid "wvpk" header */
static SKCodecError wp_find_first_header(FILE *fp, int64_t file_size, int64_t *out_offset, SKWPHeader *out_hdr) {
    if (file_size < (int64_t)SK_WP_HEADER_SIZE) {
        return SK_CODEC_ERR_FORMAT;
    }

    int64_t start_offset = 0;

    /* Skip leading ID3v2 tag if present */
    uint8_t prefix[10];
    if (fseeko(fp, 0, SEEK_SET) != 0) {
        return SK_CODEC_ERR_IO;
    }
    if (fread(prefix, 1u, 10u, fp) == 10u &&
        prefix[0] == 'I' && prefix[1] == 'D' && prefix[2] == '3' &&
        (prefix[6] & 0x80u) == 0u && (prefix[7] & 0x80u) == 0u &&
        (prefix[8] & 0x80u) == 0u && (prefix[9] & 0x80u) == 0u) {
        uint32_t tag_size = ((uint32_t)prefix[6] << 21)
                          | ((uint32_t)prefix[7] << 14)
                          | ((uint32_t)prefix[8] << 7)
                          | (uint32_t)prefix[9];
        int64_t id3_end = 10 + (int64_t)tag_size + ((prefix[5] & 0x10u) ? 10 : 0);
        if (id3_end > 0 && id3_end + (int64_t)SK_WP_HEADER_SIZE <= file_size) {
            start_offset = id3_end;
        }
    }

    int64_t scan_limit = start_offset + (int64_t)SK_WP_MAX_SCAN_BYTES;
    if (scan_limit > file_size - (int64_t)SK_WP_HEADER_SIZE) {
        scan_limit = file_size - (int64_t)SK_WP_HEADER_SIZE;
    }

    uint8_t buf[4096];
    int64_t pos = start_offset;
    while (pos <= scan_limit) {
        if (fseeko(fp, pos, SEEK_SET) != 0) {
            return SK_CODEC_ERR_IO;
        }
        size_t to_read = sizeof(buf);
        if (pos + (int64_t)to_read > file_size) {
            to_read = (size_t)(file_size - pos);
        }
        if (to_read < SK_WP_HEADER_SIZE) {
            break;
        }
        size_t n = fread(buf, 1u, to_read, fp);
        if (n < SK_WP_HEADER_SIZE) {
            break;
        }

        size_t limit = n - SK_WP_HEADER_SIZE;
        for (size_t i = 0; i <= limit; i++) {
            if (buf[i] == 'w' && buf[i + 1u] == 'v' && buf[i + 2u] == 'p' && buf[i + 3u] == 'k') {
                SKWPHeader hdr;
                if (wp_parse_header(buf + i, &hdr)) {
                    int64_t cand = pos + (int64_t)i;
                    if (hdr.flags & WP_DSD_FLAG) {
                        return SK_CODEC_ERR_UNSUPPORTED;
                    }
                    if (cand + 8 + (int64_t)hdr.ck_size > file_size) {
                        return SK_CODEC_ERR_CORRUPT;
                    }
                    *out_offset = cand;
                    *out_hdr = hdr;
                    return SK_CODEC_OK;
                }
            }
        }

        pos += (int64_t)(n - SK_WP_HEADER_SIZE + 1u);
    }

    return SK_CODEC_ERR_FORMAT;
}

static SKCodecError wp_build_index(SKWavPackDecoder *dec) {
    int64_t offset = 0;
    SKWPHeader first_hdr;
    SKCodecError err = wp_find_first_header(dec->fp, dec->file_size, &offset, &first_hdr);
    if (err != SK_CODEC_OK) {
        return err;
    }

    bool got_stream_info = false;
    int32_t first_group_channels = 0;
    int32_t info_channels = 0;
    uint32_t info_mask = 0;
    int32_t sample_rate = 0;
    int32_t bit_depth = 0;
    int64_t header_total_samples = -1;
    bool in_first_group = false;
    bool group_is_open = false;

    while (offset + (int64_t)SK_WP_HEADER_SIZE <= dec->file_size) {
        uint8_t hdr_bytes[SK_WP_HEADER_SIZE];
        if (fseeko(dec->fp, offset, SEEK_SET) != 0) {
            return SK_CODEC_ERR_IO;
        }
        if (fread(hdr_bytes, 1u, SK_WP_HEADER_SIZE, dec->fp) != SK_WP_HEADER_SIZE) {
            break;
        }

        /* Stop cleanly at trailing APEv2 or ID3v1 tag */
        if (memcmp(hdr_bytes, "APETAGEX", 8u) == 0 || memcmp(hdr_bytes, "TAG", 3u) == 0) {
            break;
        }

        SKWPHeader hdr;
        if (!wp_parse_header(hdr_bytes, &hdr)) {
            if (dec->index_count == 0u) {
                return SK_CODEC_ERR_CORRUPT;
            }
            break;
        }
        if (hdr.flags & WP_DSD_FLAG) {
            return SK_CODEC_ERR_UNSUPPORTED;
        }

        int64_t next_offset = offset + 8 + (int64_t)hdr.ck_size;
        if (next_offset > dec->file_size) {
            /* The file was cut off inside this block: play what came before it */
            break;
        }

        if (hdr.block_samples > 0u) {
            bool is_initial = (hdr.flags & WP_INITIAL_BLOCK) != 0u;
            bool is_final = (hdr.flags & WP_FINAL_BLOCK) != 0u;

            if (!got_stream_info && is_initial) {
                /* Inspect first block group's sub-blocks for sample rate / channels */
                size_t payload_len = (size_t)(hdr.ck_size - 24u);
                err = wp_ensure_raw_buf(dec, payload_len);
                if (err != SK_CODEC_OK) {
                    return err;
                }
                if (payload_len > 0u && fread(dec->raw_block, 1u, payload_len, dec->fp) != payload_len) {
                    return SK_CODEC_ERR_CORRUPT;
                }

                SKWPBlockMeta meta;
                err = wp_parse_subblocks(dec->raw_block, payload_len, hdr.flags, &meta);
                if (err != SK_CODEC_OK) {
                    return err;
                }

                uint32_t srate_idx = (hdr.flags & WP_SRATE_MASK) >> WP_SRATE_LSB;
                if (meta.has_sample_rate) {
                    sample_rate = meta.custom_sample_rate;
                } else if (srate_idx < 15u) {
                    sample_rate = s_wp_sample_rates[srate_idx];
                } else {
                    return SK_CODEC_ERR_CORRUPT;
                }

                if (meta.has_channel_info) {
                    info_channels = meta.total_channels;
                    info_mask = meta.channel_mask;
                }

                if (hdr.flags & WP_FLOAT_DATA) {
                    bit_depth = 32;
                } else {
                    bit_depth = (int32_t)(((hdr.flags & WP_BYTES_STORED_MASK) + 1u) * 8u);
                }

                header_total_samples = hdr.total_samples;
                dec->first_flags = hdr.flags;
                first_group_channels = (hdr.flags & WP_MONO_FLAG) ? 1 : 2;
                in_first_group = !is_final;
                if (is_final) {
                    got_stream_info = true;
                }
            } else if (in_first_group) {
                first_group_channels += (hdr.flags & WP_MONO_FLAG) ? 1 : 2;
                if (is_final) {
                    in_first_group = false;
                    got_stream_info = true;
                }
            }

            if (is_initial) {
                err = wp_index_append(dec, offset, hdr.block_index, hdr.block_samples);
                if (err != SK_CODEC_OK) {
                    return err;
                }
            }
            group_is_open = !is_final;
        }

        offset = next_offset;
    }

    if (group_is_open && dec->index_count > 0u) {
        /* Surround audio spreads one stretch of time over several blocks, and the last ones are missing */
        dec->index_count--;
    }
    if (dec->index_count == 0u || !got_stream_info) {
        return SK_CODEC_ERR_CORRUPT;
    }

    int32_t channels = (info_channels > 0) ? info_channels : first_group_channels;
    if (channels <= 0 || channels > SK_WP_MAX_CHANNELS || sample_rate <= 0) {
        return SK_CODEC_ERR_CORRUPT;
    }

    const SKWPBlockEntry *last = &dec->index[dec->index_count - 1u];
    int64_t indexed_total = last->sample_index + (int64_t)last->block_samples;

    dec->info.sample_rate = sample_rate;
    dec->info.channels = channels;
    dec->info.channel_mask = info_mask;
    dec->info.bit_depth = bit_depth;
    dec->info.is_float = (dec->first_flags & WP_FLOAT_DATA) ? 1 : 0;
    if (header_total_samples >= 0) {
        dec->has_total_samples = true;
        dec->info.total_frames = header_total_samples;
    } else {
        dec->has_total_samples = false;
        dec->info.total_frames = indexed_total;
    }
    memset(dec->info.codec_name, 0, sizeof(dec->info.codec_name));
    memcpy(dec->info.codec_name, "WavPack", 7u);

    /* A file that cannot be decoded at all fails on open. With a good second block only the first one is damaged. */
    err = wp_decode_block_group(dec, 0u);
    if (err == SK_CODEC_ERR_CORRUPT && dec->index_count > 1u && wp_decode_block_group(dec, 1u) == SK_CODEC_OK) {
        err = wp_load_block_group(dec, 0u);
    }
    if (err != SK_CODEC_OK) {
        return err;
    }
    dec->current_frame = 0;

    return SK_CODEC_OK;
}

/* -------------------------------------------------------------------------
 * Public C API
 * ------------------------------------------------------------------------- */

SKWavPackDecoder *sk_wavpack_open_file(const char *path, SKCodecInfo *out_info, SKCodecError *out_err) {
    if (out_err != NULL) {
        *out_err = SK_CODEC_OK;
    }
    if (path == NULL || path[0] == '\0') {
        if (out_err != NULL) {
            *out_err = SK_CODEC_ERR_INVALID_ARG;
        }
        return NULL;
    }

    FILE *fp = fopen(path, "rb");
    if (fp == NULL) {
        if (out_err != NULL) {
            *out_err = SK_CODEC_ERR_IO;
        }
        return NULL;
    }

    if (fseeko(fp, 0, SEEK_END) != 0) {
        fclose(fp);
        if (out_err != NULL) {
            *out_err = SK_CODEC_ERR_IO;
        }
        return NULL;
    }
    int64_t file_size = (int64_t)ftello(fp);
    if (file_size < 0 || fseeko(fp, 0, SEEK_SET) != 0) {
        fclose(fp);
        if (out_err != NULL) {
            *out_err = SK_CODEC_ERR_IO;
        }
        return NULL;
    }

    SKWavPackDecoder *dec = (SKWavPackDecoder *)calloc(1u, sizeof(SKWavPackDecoder));
    if (dec == NULL) {
        fclose(fp);
        if (out_err != NULL) {
            *out_err = SK_CODEC_ERR_OOM;
        }
        return NULL;
    }

    dec->fp = fp;
    dec->file_size = file_size;

    SKCodecError err = wp_build_index(dec);
    if (err != SK_CODEC_OK) {
        sk_wavpack_close(dec);
        if (out_err != NULL) {
            *out_err = err;
        }
        return NULL;
    }

    if (out_info != NULL) {
        *out_info = dec->info;
    }
    if (out_err != NULL) {
        *out_err = SK_CODEC_OK;
    }
    return dec;
}

int64_t sk_wavpack_read_f32(
    SKWavPackDecoder *dec,
    float *interleaved_out,
    int64_t max_frames,
    SKCodecError *out_err
) {
    if (out_err != NULL) {
        *out_err = SK_CODEC_OK;
    }
    if (dec == NULL || (max_frames > 0 && interleaved_out == NULL) || max_frames < 0) {
        if (out_err != NULL) {
            *out_err = SK_CODEC_ERR_INVALID_ARG;
        }
        return (int64_t)SK_CODEC_ERR_INVALID_ARG;
    }
    if (max_frames == 0) {
        return 0;
    }

    int64_t frames_written = 0;
    size_t channels = (size_t)dec->info.channels;

    while (frames_written < max_frames) {
        if (dec->pcm_frames_consumed >= dec->pcm_frames_total) {
            if (dec->next_block_idx >= dec->index_count) {
                break;
            }
            SKCodecError err = wp_load_block_group(dec, dec->next_block_idx);
            if (err != SK_CODEC_OK) {
                if (out_err != NULL) {
                    *out_err = err;
                }
                return (frames_written > 0) ? frames_written : (int64_t)err;
            }
            if (dec->pcm_frames_total == 0u) {
                break;
            }
        }

        size_t avail = dec->pcm_frames_total - dec->pcm_frames_consumed;
        size_t want = (size_t)(max_frames - frames_written);
        size_t take = (avail < want) ? avail : want;

        memcpy(
            interleaved_out + (size_t)frames_written * channels,
            dec->pcm_buf + dec->pcm_frames_consumed * channels,
            take * channels * sizeof(float)
        );

        dec->pcm_frames_consumed += take;
        dec->current_frame += (int64_t)take;
        frames_written += (int64_t)take;
    }

    return frames_written;
}

SKCodecError sk_wavpack_seek(SKWavPackDecoder *dec, int64_t target_frame) {
    if (dec == NULL || target_frame < 0) {
        return SK_CODEC_ERR_INVALID_ARG;
    }
    if (dec->index_count == 0u) {
        return SK_CODEC_ERR_SEEK;
    }

    const SKWPBlockEntry *last = &dec->index[dec->index_count - 1u];
    int64_t end_frame = last->sample_index + (int64_t)last->block_samples;

    if (target_frame >= end_frame) {
        dec->next_block_idx = dec->index_count;
        dec->pcm_frames_total = 0;
        dec->pcm_frames_consumed = 0;
        dec->current_frame = end_frame;
        return SK_CODEC_OK;
    }

    /* Binary search for the block containing target_frame */
    size_t lo = 0;
    size_t hi = dec->index_count;
    while (lo + 1u < hi) {
        size_t mid = lo + ((hi - lo) >> 1);
        if (dec->index[mid].sample_index <= target_frame) {
            lo = mid;
        } else {
            hi = mid;
        }
    }

    const SKWPBlockEntry *entry = &dec->index[lo];
    SKCodecError err = wp_load_block_group(dec, lo);
    if (err != SK_CODEC_OK) {
        return err;
    }

    int64_t offset_in_block = target_frame - entry->sample_index;
    if (offset_in_block < 0) {
        offset_in_block = 0;
    }
    if ((size_t)offset_in_block > dec->pcm_frames_total) {
        offset_in_block = (int64_t)dec->pcm_frames_total;
    }

    dec->pcm_frames_consumed = (size_t)offset_in_block;
    dec->current_frame = entry->sample_index + offset_in_block;
    return SK_CODEC_OK;
}

int64_t sk_wavpack_damaged_places(const SKWavPackDecoder *dec) {
    return dec != NULL ? dec->damaged_places : 0;
}

void sk_wavpack_close(SKWavPackDecoder *dec) {
    if (dec == NULL) {
        return;
    }
    if (dec->fp != NULL) {
        fclose(dec->fp);
    }
    free(dec->index);
    free(dec->pcm_buf);
    free(dec->raw_block);
    free(dec->chan_buf);
    free(dec);
}
