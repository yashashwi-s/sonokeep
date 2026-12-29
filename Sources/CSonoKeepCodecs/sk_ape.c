/*
 * sk_ape.c — Clean-room Monkey's Audio (APE v3.97–v3.99+) Decoder
 *
 * SPDX-License-Identifier: Apache-2.0
 *
 * Pure C11 + libc only, zero external dependencies, zero global mutable state.
 * Supports:
 *   - APE v3.98+ (APE_DESCRIPTOR + APE_HEADER + seektable)
 *   - APE v3.97  (legacy 32-byte header + optional peak/seeklen/wavhdr + seektable)
 *   - Optional leading ID3v2 tags and trailing APEv2 / ID3v1 tags
 *   - 8-bit unsigned centered, 16-bit signed, and 24-bit signed PCM
 *   - Mono and Stereo (including pseudo-stereo and silence frame flags)
 *   - Compression levels 1000 (Fast), 2000 (Normal), 3000 (High),
 *     4000 (Extra High), 5000 (Insane)
 *   - Frame-level CRC-32 verification and frame-accurate seeking
 *   - Both roundings found in 24-bit files (see "24-bit rounding" below)
 */

#define _POSIX_C_SOURCE 200809L

#include "CSonoKeepCodecs.h"

#include <limits.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

/* -------------------------------------------------------------------------- */
/* Constants & Compile-Time Tables (Zero Global Mutable State)                */
/* -------------------------------------------------------------------------- */

#define APE_MIN_VERSION             3970
#define APE_NEW_FORMAT_VERSION      3980
#define APE_PIVOT_CODING_VERSION    3990

#define APE_COMP_FAST               1000
#define APE_COMP_NORMAL             2000
#define APE_COMP_HIGH               3000
#define APE_COMP_EXTRA_HIGH         4000
#define APE_COMP_INSANE             5000

/* Legacy format flags */
#define APE_FLAG_8_BIT              0x0001U
#define APE_FLAG_CRC                0x0002U
#define APE_FLAG_HAS_PEAK_LEVEL     0x0004U
#define APE_FLAG_24_BIT             0x0008U
#define APE_FLAG_HAS_SEEK_ELEMENTS  0x0010U
#define APE_FLAG_CREATE_WAV_HEADER  0x0020U

/* Frame special flags */
#define APE_FRAMECODE_MONO_SILENCE    0x0001U
#define APE_FRAMECODE_STEREO_SILENCE  0x0003U
#define APE_FRAMECODE_PSEUDO_STEREO   0x0004U

/* Range coder constants */
#define APE_RC_CODE_BITS            32
#define APE_RC_TOP_VALUE            (1U << (APE_RC_CODE_BITS - 1))
#define APE_RC_EXTRA_BITS           ((APE_RC_CODE_BITS - 2) % 8 + 1)
#define APE_RC_BOTTOM_VALUE         (APE_RC_TOP_VALUE >> 8)

/* Allocation and sanity caps */
#define APE_MAX_SAMPLE_RATE         1000000U
#define APE_MAX_TOTAL_FRAMES        10000000U
#define APE_MAX_BLOCKS_PER_FRAME    (4U * 1024U * 1024U)
#define APE_MAX_FRAME_BYTES         (64U * 1024U * 1024U)
#define APE_MAX_NN_STAGES           3
#define APE_NN_WINDOW_ELEMS         1024
#define APE_FRAME_TAIL_PAD          16U
#define APE_SEEK_DISCARD_CHUNK      4096
#define APE_ROUNDING_LOOK_AHEAD     16384U
#define APE_MAX_DAMAGED_IN_A_ROW    3

/* Cumulative frequency tables for overflow symbols (v3.97/v3.98 and v3.99+) */
static const uint32_t k_counts_3970[22] = {
    0,     14824, 28224, 39348, 47855, 53994, 58171, 60926,
    62682, 63786, 64463, 64878, 65126, 65276, 65365, 65419,
    65450, 65469, 65480, 65487, 65491, 65493,
};

static const uint16_t k_counts_diff_3970[21] = {
    14824, 13400, 11124, 8507, 6139, 4177, 2755, 1756,
    1104,  677,   415,   248,  150,  89,   54,   31,
    19,    11,    7,     4,    2,
};

static const uint32_t k_counts_3980[22] = {
    0,     19578, 36160, 48417, 56323, 60899, 63265, 64435,
    64971, 65232, 65351, 65416, 65447, 65466, 65476, 65482,
    65485, 65488, 65490, 65491, 65492, 65493,
};

static const uint16_t k_counts_diff_3980[21] = {
    19578, 16582, 12257, 7906, 4576, 2366, 1170, 536,
    261,   119,   65,    31,   19,   10,   6,    3,
    3,     2,     1,     1,    1,
};

/* Standard IEEE 802.3 CRC-32 table (polynomial 0xEDB88320) */
static const uint32_t k_crc32_table[256] = {
    0x00000000U, 0x77073096U, 0xEE0E612CU, 0x990951BAU, 0x076DC419U, 0x706AF48FU, 0xE963A535U, 0x9E6495A3U,
    0x0EDB8832U, 0x79DCB8A4U, 0xE0D5E91EU, 0x97D2D988U, 0x09B64C2BU, 0x7EB17CBDU, 0xE7B82D07U, 0x90BF1D91U,
    0x1DB71064U, 0x6AB020F2U, 0xF3B97148U, 0x84BE41DEU, 0x1ADAD47DU, 0x6DDDE4EBU, 0xF4D4B551U, 0x83D385C7U,
    0x136C9856U, 0x646BA8C0U, 0xFD62F97AU, 0x8A65C9ECU, 0x14015C4FU, 0x63066CD9U, 0xFA0F3D63U, 0x8D080DF5U,
    0x3B6E20C8U, 0x4C69105EU, 0xD56041E4U, 0xA2677172U, 0x3C03E4D1U, 0x4B04D447U, 0xD20D85FDU, 0xA50AB56BU,
    0x35B5A8FAU, 0x42B2986CU, 0xDBBBC9D6U, 0xACBCF940U, 0x32D86CE3U, 0x45DF5C75U, 0xDCD60DCFU, 0xABD13D59U,
    0x26D930ACU, 0x51DE003AU, 0xC8D75180U, 0xBFD06116U, 0x21B4F4B5U, 0x56B3C423U, 0xCFBA9599U, 0xB8BDA50FU,
    0x2802B89EU, 0x5F058808U, 0xC60CD9B2U, 0xB10BE924U, 0x2F6F7C87U, 0x58684C11U, 0xC1611DABU, 0xB6662D3DU,
    0x76DC4190U, 0x01DB7106U, 0x98D220BCU, 0xEFD5102AU, 0x71B18589U, 0x06B6B51FU, 0x9FBFE4A5U, 0xE8B8D433U,
    0x7807C9A2U, 0x0F00F934U, 0x9609A88EU, 0xE10E9818U, 0x7F6A0DBBU, 0x086D3D2DU, 0x91646C97U, 0xE6635C01U,
    0x6B6B51F4U, 0x1C6C6162U, 0x856530D8U, 0xF262004EU, 0x6C0695EDU, 0x1B01A57BU, 0x8208F4C1U, 0xF50FC457U,
    0x65B0D9C6U, 0x12B7E950U, 0x8BBEB8EAU, 0xFCB9887CU, 0x62DD1DDFU, 0x15DA2D49U, 0x8CD37CF3U, 0xFBD44C65U,
    0x4DB26158U, 0x3AB551CEU, 0xA3BC0074U, 0xD4BB30E2U, 0x4ADFA541U, 0x3DD895D7U, 0xA4D1C46DU, 0xD3D6F4FBU,
    0x4369E96AU, 0x346ED9FCU, 0xAD678846U, 0xDA60B8D0U, 0x44042D73U, 0x33031DE5U, 0xAA0A4C5FU, 0xDD0D7CC9U,
    0x5005713CU, 0x270241AAU, 0xBE0B1010U, 0xC90C2086U, 0x5768B525U, 0x206F85B3U, 0xB966D409U, 0xCE61E49FU,
    0x5EDEF90EU, 0x29D9C998U, 0xB0D09822U, 0xC7D7A8B4U, 0x59B33D17U, 0x2EB40D81U, 0xB7BD5C3BU, 0xC0BA6CADU,
    0xEDB88320U, 0x9ABFB3B6U, 0x03B6E20CU, 0x74B1D29AU, 0xEAD54739U, 0x9DD277AFU, 0x04DB2615U, 0x73DC1683U,
    0xE3630B12U, 0x94643B84U, 0x0D6D6A3EU, 0x7A6A5AA8U, 0xE40ECF0BU, 0x9309FF9DU, 0x0A00AE27U, 0x7D079EB1U,
    0xF00F9344U, 0x8708A3D2U, 0x1E01F268U, 0x6906C2FEU, 0xF762575DU, 0x806567CBU, 0x196C3671U, 0x6E6B06E7U,
    0xFED41B76U, 0x89D32BE0U, 0x10DA7A5AU, 0x67DD4ACCU, 0xF9B9DF6FU, 0x8EBEEFF9U, 0x17B7BE43U, 0x60B08ED5U,
    0xD6D6A3E8U, 0xA1D1937EU, 0x38D8C2C4U, 0x4FDFF252U, 0xD1BB67F1U, 0xA6BC5767U, 0x3FB506DDU, 0x48B2364BU,
    0xD80D2BDAU, 0xAF0A1B4CU, 0x36034AF6U, 0x41047A60U, 0xDF60EFC3U, 0xA867DF55U, 0x316E8EEFU, 0x4669BE79U,
    0xCB61B38CU, 0xBC66831AU, 0x256FD2A0U, 0x5268E236U, 0xCC0C7795U, 0xBB0B4703U, 0x220216B9U, 0x5505262FU,
    0xC5BA3BBEU, 0xB2BD0B28U, 0x2BB45A92U, 0x5CB36A04U, 0xC2D7FFA7U, 0xB5D0CF31U, 0x2CD99E8BU, 0x5BDEAE1DU,
    0x9B64C2B0U, 0xEC63F226U, 0x756AA39CU, 0x026D930AU, 0x9C0906A9U, 0xEB0E363FU, 0x72076785U, 0x05005713U,
    0x95BF4A82U, 0xE2B87A14U, 0x7BB12BAEU, 0x0CB61B38U, 0x92D28E9BU, 0xE5D5BE0DU, 0x7CDCEFB7U, 0x0BDBDF21U,
    0x86D3D2D4U, 0xF1D4E242U, 0x68DDB3F8U, 0x1FDA836EU, 0x81BE16CDU, 0xF6B9265BU, 0x6FB077E1U, 0x18B74777U,
    0x88085AE6U, 0xFF0F6A70U, 0x66063BCAU, 0x11010B5CU, 0x8F659EFFU, 0xF862AE69U, 0x616BFFD3U, 0x166CCF45U,
    0xA00AE278U, 0xD70DD2EEU, 0x4E048354U, 0x3903B3C2U, 0xA7672661U, 0xD06016F7U, 0x4969474DU, 0x3E6E77DBU,
    0xAED16A4AU, 0xD9D65ADCU, 0x40DF0B66U, 0x37D83BF0U, 0xA9BCAE53U, 0xDEBB9EC5U, 0x47B2CF7FU, 0x30B5FFE9U,
    0xBDBDF21CU, 0xCABAC28AU, 0x53B39330U, 0x24B4A3A6U, 0xBAD03605U, 0xCDD70693U, 0x54DE5729U, 0x23D967BFU,
    0xB3667A2EU, 0xC4614AB8U, 0x5D681B02U, 0x2A6F2B94U, 0xB40BBE37U, 0xC30C8EA1U, 0x5A05DF1BU, 0x2D02EF8DU,
};

/* -------------------------------------------------------------------------- */
/* Helpers                                                                    */
/* -------------------------------------------------------------------------- */

static inline uint16_t read_le16(const uint8_t *p) {
    return (uint16_t)((uint16_t)p[0] | ((uint16_t)p[1] << 8));
}

static inline uint32_t read_le32(const uint8_t *p) {
    return (uint32_t)p[0]
         | ((uint32_t)p[1] << 8)
         | ((uint32_t)p[2] << 16)
         | ((uint32_t)p[3] << 24);
}

static inline uint32_t read_be32(const uint8_t *p) {
    return ((uint32_t)p[0] << 24)
         | ((uint32_t)p[1] << 16)
         | ((uint32_t)p[2] << 8)
         | (uint32_t)p[3];
}

static inline uint32_t crc32_byte(uint32_t crc, uint8_t b) {
    return k_crc32_table[(crc ^ b) & 0xFFU] ^ (crc >> 8);
}

static inline uint32_t crc32_sample(uint32_t crc, int32_t sample, int bits) {
    if (bits == 16) {
        uint32_t u = (uint32_t)sample;
        crc = crc32_byte(crc, (uint8_t)(u & 0xFFU));
        crc = crc32_byte(crc, (uint8_t)((u >> 8) & 0xFFU));
    } else if (bits == 24) {
        uint32_t u = (uint32_t)sample;
        crc = crc32_byte(crc, (uint8_t)(u & 0xFFU));
        crc = crc32_byte(crc, (uint8_t)((u >> 8) & 0xFFU));
        crc = crc32_byte(crc, (uint8_t)((u >> 16) & 0xFFU));
    } else {
        uint8_t u8 = (uint8_t)((uint32_t)sample + 128U);
        crc = crc32_byte(crc, u8);
    }
    return crc;
}

static inline int32_t ape_sign(int32_t x) {
    return (x > 0) ? 1 : ((x < 0) ? -1 : 0);
}

static inline int16_t ape_clip16(int32_t x) {
    if (x > 32767) return 32767;
    if (x < -32768) return -32768;
    return (int16_t)x;
}

static void set_err(SKCodecError *out_err, SKCodecError err) {
    if (out_err != NULL) {
        *out_err = err;
    }
}

/* -------------------------------------------------------------------------- */
/* Range Decoder & Entropy Decoding                                           */
/* -------------------------------------------------------------------------- */

typedef struct {
    const uint8_t *ptr;
    const uint8_t *end;
    uint32_t low;
    uint32_t range;
    uint32_t help;
    uint32_t buffer;
    int eof_bytes;
    int error;
} APERangeCoder;

typedef struct {
    uint32_t k;
    uint32_t ksum;
} APERiceState;

static void rc_start_decoding(APERangeCoder *rc, const uint8_t *data, size_t len) {
    rc->ptr = data;
    rc->end = data + len;
    rc->help = 0;
    rc->eof_bytes = 0;
    rc->error = 0;

    /* Skip leading dummy byte */
    if (rc->ptr < rc->end) {
        rc->ptr++;
    } else {
        rc->error = 1;
        rc->buffer = 0;
        rc->low = 0;
        rc->range = 0;
        return;
    }

    uint8_t b = (rc->ptr < rc->end) ? *rc->ptr++ : 0;
    rc->buffer = (uint32_t)b;
    rc->low = rc->buffer >> (8 - APE_RC_EXTRA_BITS);
    rc->range = 1U << APE_RC_EXTRA_BITS;
}

static inline void rc_normalize(APERangeCoder *rc) {
    if (rc->error) {
        return;
    }
    if (rc->range == 0) {
        rc->error = 1;
        return;
    }
    while (rc->range <= APE_RC_BOTTOM_VALUE) {
        uint8_t b = 0;
        if (rc->ptr < rc->end) {
            b = *rc->ptr++;
        } else {
            rc->eof_bytes++;
            if (rc->eof_bytes > (int)APE_FRAME_TAIL_PAD) {
                rc->error = 1;
                return;
            }
        }
        rc->buffer = (rc->buffer << 8) | (uint32_t)b;
        rc->low = (rc->low << 8) | ((rc->buffer >> 1) & 0xFFU);
        rc->range <<= 8;
    }
}

static inline uint32_t rc_decode_culfreq(APERangeCoder *rc, uint32_t tot_f) {
    if (tot_f == 0 || rc->error) {
        rc->error = 1;
        return 0;
    }
    rc_normalize(rc);
    if (rc->error) {
        return 0;
    }
    rc->help = rc->range / tot_f;
    if (rc->help == 0) {
        rc->error = 1;
        return 0;
    }
    uint32_t cf = rc->low / rc->help;
    if (cf >= tot_f) {
        rc->error = 1;
        return 0;
    }
    return cf;
}

static inline uint32_t rc_decode_culshift(APERangeCoder *rc, int shift) {
    if (shift < 0 || shift > 16 || rc->error) {
        rc->error = 1;
        return 0;
    }
    rc_normalize(rc);
    if (rc->error) {
        return 0;
    }
    rc->help = rc->range >> shift;
    if (rc->help == 0) {
        rc->error = 1;
        return 0;
    }
    uint32_t cf = rc->low / rc->help;
    uint32_t limit = 1U << shift;
    if (cf >= limit) {
        rc->error = 1;
        return 0;
    }
    return cf;
}

static inline void rc_decode_update(APERangeCoder *rc, uint32_t sy_f, uint32_t lt_f) {
    rc->low -= rc->help * lt_f;
    rc->range = rc->help * sy_f;
}

static inline uint32_t rc_decode_bits(APERangeCoder *rc, int bits) {
    if (bits <= 0) {
        return 0;
    }
    uint32_t sym = rc_decode_culshift(rc, bits);
    if (rc->error) {
        return 0;
    }
    rc_decode_update(rc, 1U, sym);
    return sym;
}

static inline uint32_t rc_get_symbol(APERangeCoder *rc,
                                     const uint32_t *counts,
                                     const uint16_t *counts_diff) {
    uint32_t cf = rc_decode_culshift(rc, 16);
    if (rc->error) {
        return 0;
    }
    if (cf > 65492U) {
        if (cf > 65535U) {
            rc->error = 1;
            return 0;
        }
        uint32_t sym = cf - 65535U + 63U;
        rc_decode_update(rc, 1U, cf);
        return sym;
    }
    uint32_t sym = 0;
    while (sym < 20U && counts[sym + 1U] <= cf) {
        sym++;
    }
    rc_decode_update(rc, (uint32_t)counts_diff[sym], counts[sym]);
    return sym;
}

static inline void rice_update_ksum(APERiceState *rice, uint32_t x) {
    uint32_t half_x = (x >> 1) + (x & 1U);
    uint64_t decay = ((uint64_t)rice->ksum + 16ULL) >> 5;
    int64_t next = (int64_t)rice->ksum + (int64_t)half_x - (int64_t)decay;
    if (next < 0) {
        next = 0;
    } else if (next > 0xFFFFFFFFLL) {
        next = 0xFFFFFFFFLL;
    }
    rice->ksum = (uint32_t)next;
}

static inline int32_t unsigned_to_signed_residual(uint32_t x) {
    if (x & 1U) {
        return (int32_t)((x >> 1) + 1U);
    }
    return (int32_t)(0U - (x >> 1));
}

static int32_t decode_value_3990(APERangeCoder *rc, APERiceState *rice) {
    uint32_t pivot = rice->ksum >> 5;
    if (pivot == 0) {
        pivot = 1;
    }

    uint32_t overflow = rc_get_symbol(rc, k_counts_3980, k_counts_diff_3980);
    if (rc->error) {
        return 0;
    }
    if (overflow == 63U) {
        uint32_t hi = rc_decode_bits(rc, 16);
        uint32_t lo = rc_decode_bits(rc, 16);
        if (rc->error) {
            return 0;
        }
        overflow = (hi << 16) | lo;
    }

    uint32_t base = 0;
    if (pivot < 0x10000U) {
        base = rc_decode_culfreq(rc, pivot);
        if (rc->error) {
            return 0;
        }
        rc_decode_update(rc, 1U, base);
    } else {
        int pbits = 0;
        uint32_t t = pivot;
        while (t > 0) {
            t >>= 1;
            pbits++;
        }
        int split_shift = pbits - 16;
        uint32_t split = 1U << split_shift;
        uint32_t pivot_a = (pivot / split) + 1U;
        uint32_t base_hi = rc_decode_culfreq(rc, pivot_a);
        if (rc->error) {
            return 0;
        }
        rc_decode_update(rc, 1U, base_hi);
        uint32_t base_lo = rc_decode_culfreq(rc, split);
        if (rc->error) {
            return 0;
        }
        rc_decode_update(rc, 1U, base_lo);
        uint64_t b64 = (uint64_t)base_lo + (uint64_t)base_hi * (uint64_t)split;
        if (b64 > 0xFFFFFFFFULL) {
            rc->error = 1;
            return 0;
        }
        base = (uint32_t)b64;
    }

    uint64_t x64 = (uint64_t)base + (uint64_t)overflow * (uint64_t)pivot;
    if (x64 > 0xFFFFFFFFULL) {
        rc->error = 1;
        return 0;
    }
    uint32_t x = (uint32_t)x64;
    rice_update_ksum(rice, x);
    return unsigned_to_signed_residual(x);
}

static int32_t decode_value_3900(APERangeCoder *rc, APERiceState *rice) {
    uint32_t overflow = rc_get_symbol(rc, k_counts_3970, k_counts_diff_3970);
    if (rc->error) {
        return 0;
    }

    uint32_t tmpk;
    if (overflow == 63U) {
        tmpk = rc_decode_bits(rc, 5);
        if (rc->error) {
            return 0;
        }
        overflow = 0;
    } else {
        tmpk = (rice->k < 1U) ? 0U : (rice->k - 1U);
    }

    if (tmpk > 31U) {
        rc->error = 1;
        return 0;
    }

    uint32_t x = 0;
    if (tmpk <= 16U) {
        if (tmpk > 0U) {
            x = rc_decode_bits(rc, (int)tmpk);
        }
    } else {
        uint32_t lo = rc_decode_bits(rc, 16);
        uint32_t hi = rc_decode_bits(rc, (int)(tmpk - 16U));
        x = lo | (hi << 16);
    }
    if (rc->error) {
        return 0;
    }

    uint64_t x64 = (uint64_t)x + ((uint64_t)overflow << tmpk);
    if (x64 > 0xFFFFFFFFULL) {
        rc->error = 1;
        return 0;
    }
    x = (uint32_t)x64;

    rice_update_ksum(rice, x);
    if (rice->k > 0U && rice->ksum < (16U << rice->k)) {
        rice->k--;
    } else if (rice->k < 24U && rice->ksum >= (16U << (rice->k + 1U))) {
        rice->k++;
    }

    return unsigned_to_signed_residual(x);
}

/* -------------------------------------------------------------------------- */
/* Adaptive NNFilter (Orders 16, 32, 64, 256, 1280)                           */
/* -------------------------------------------------------------------------- */

typedef struct {
    int order;
    int fracbits;
    int pos;
    int32_t avg;
    int16_t *coeffs;  /* [order] */
    int16_t *delay;   /* [order + APE_NN_WINDOW_ELEMS] */
    int16_t *adapt;   /* [order + APE_NN_WINDOW_ELEMS] */
} APENNFilter;

static bool nn_alloc(APENNFilter *nn, int order, int fracbits) {
    memset(nn, 0, sizeof(*nn));
    nn->order = order;
    nn->fracbits = fracbits;
    size_t buf_elems = (size_t)order + APE_NN_WINDOW_ELEMS;
    nn->coeffs = (int16_t *)calloc((size_t)order, sizeof(int16_t));
    nn->delay = (int16_t *)calloc(buf_elems, sizeof(int16_t));
    nn->adapt = (int16_t *)calloc(buf_elems, sizeof(int16_t));
    if (!nn->coeffs || !nn->delay || !nn->adapt) {
        free(nn->coeffs);
        free(nn->delay);
        free(nn->adapt);
        memset(nn, 0, sizeof(*nn));
        return false;
    }
    return true;
}

static void nn_free(APENNFilter *nn) {
    free(nn->coeffs);
    free(nn->delay);
    free(nn->adapt);
    memset(nn, 0, sizeof(*nn));
}

static void nn_reset(APENNFilter *nn) {
    if (nn->order <= 0) {
        return;
    }
    size_t buf_elems = (size_t)nn->order + APE_NN_WINDOW_ELEMS;
    memset(nn->coeffs, 0, (size_t)nn->order * sizeof(int16_t));
    memset(nn->delay, 0, buf_elems * sizeof(int16_t));
    memset(nn->adapt, 0, buf_elems * sizeof(int16_t));
    nn->pos = 0;
    nn->avg = 0;
}

/*
 * 24-bit rounding
 *
 * Loud 24-bit audio overflows the 32-bit sums of the format. Most encoders let them wrap around, and a decoder has
 * to wrap in the same places. Some versions of Monkey's Audio computed the same sums in 64 bits instead. Nothing in
 * the header tells the two apart, but the samples do: the wrong choice leaves the 24-bit range or fails the frame's
 * CRC. `wide` selects the 64-bit sums, and `differs` is set where the two give different results.
 */
static inline int32_t nn_decompress_sample(APENNFilter *nn, int32_t in, bool v3980_plus,
                                           bool wide, bool *differs) {
    const int order = nn->order;
    const int pos = nn->pos;
    int16_t *d = &nn->delay[pos];
    int16_t *a = &nn->adapt[pos];
    int16_t *c = nn->coeffs;

    uint32_t udot = 0;
    for (int i = 0; i < order; i++) {
        udot += (uint32_t)((int32_t)d[i] * (int32_t)c[i]);
    }

    const uint32_t half = 1U << (nn->fracbits - 1);
    int32_t pred = (int32_t)(udot + half) >> nn->fracbits;
    if ((int32_t)udot > INT32_MAX - (int32_t)half) {
        *differs = true;
        if (wide) {
            pred = (int32_t)(((int64_t)(int32_t)udot + (int64_t)half) >> nn->fracbits);
        }
    }
    int32_t res = (int32_t)((uint32_t)in + (uint32_t)pred);

    if (in > 0) {
        for (int i = 0; i < order; i++) {
            c[i] = (int16_t)((uint16_t)c[i] + (uint16_t)a[i]);
        }
    } else if (in < 0) {
        for (int i = 0; i < order; i++) {
            c[i] = (int16_t)((uint16_t)c[i] - (uint16_t)a[i]);
        }
    }

    int idx = pos + order;
    nn->delay[idx] = ape_clip16(res);

    if (v3980_plus) {
        uint32_t uabs = (res < 0) ? (0U - (uint32_t)res) : (uint32_t)res;
        int64_t abs64 = (int64_t)uabs;
        int64_t avg64 = (int64_t)nn->avg;
        int16_t ad;
        if (abs64 > avg64 * 3) {
            ad = (int16_t)(ape_sign(res) * 32);
        } else if (abs64 > (avg64 * 4) / 3) {
            ad = (int16_t)(ape_sign(res) * 16);
        } else if (abs64 > 0) {
            ad = (int16_t)(ape_sign(res) * 8);
        } else {
            ad = 0;
        }
        nn->adapt[idx] = ad;
        nn->adapt[idx - 1] = (int16_t)(nn->adapt[idx - 1] >> 1);
        nn->adapt[idx - 2] = (int16_t)(nn->adapt[idx - 2] >> 1);
        nn->adapt[idx - 8] = (int16_t)(nn->adapt[idx - 8] >> 1);

        int64_t next_avg = avg64 + (abs64 - avg64) / 16;
        if (next_avg > INT32_MAX) next_avg = INT32_MAX;
        if (next_avg < 0) next_avg = 0;
        nn->avg = (int32_t)next_avg;
    } else {
        nn->adapt[idx] = (int16_t)(ape_sign(res) * 4);
        nn->adapt[idx - 4] = (int16_t)(nn->adapt[idx - 4] >> 1);
        nn->adapt[idx - 8] = (int16_t)(nn->adapt[idx - 8] >> 1);
    }

    nn->pos = pos + 1;
    if (nn->pos >= APE_NN_WINDOW_ELEMS) {
        memmove(nn->delay, nn->delay + APE_NN_WINDOW_ELEMS, (size_t)order * sizeof(int16_t));
        memmove(nn->adapt, nn->adapt + APE_NN_WINDOW_ELEMS, (size_t)order * sizeof(int16_t));
        nn->pos = 0;
    }

    return res;
}

/* -------------------------------------------------------------------------- */
/* Adaptive FIR Predictor (v3.950+, 64-bit UB-free arithmetic)                */
/* -------------------------------------------------------------------------- */

typedef struct {
    int32_t lastA[2];
    int32_t filterA[2];
    int32_t filterB[2];
    int32_t coeffsA[2][4];
    int32_t coeffsB[2][5];
    int32_t delayA[2][4];
    int32_t adaptA[2][4];
    int32_t delayB[2][5];
    int32_t adaptB[2][5];
} APEPredictor;

static void predictor_reset(APEPredictor *p) {
    memset(p, 0, sizeof(*p));
    for (int ch = 0; ch < 2; ch++) {
        p->coeffsA[ch][0] = 360;
        p->coeffsA[ch][1] = 317;
        p->coeffsA[ch][2] = -109;
        p->coeffsA[ch][3] = 98;
    }
}

/* The scaled prediction, summed in 32 bits with wrap-around or in 64 bits. */
static inline int32_t predictor_scale(int64_t predA, int64_t predB, bool wide, bool *differs) {
    int32_t predA32 = (int32_t)(uint32_t)(uint64_t)predA;
    int32_t predB32 = (int32_t)(uint32_t)(uint64_t)predB;
    int32_t narrow = (int32_t)((uint32_t)predA32 + (uint32_t)(predB32 >> 1)) >> 10;
    int32_t full = (int32_t)(uint32_t)(uint64_t)((predA + (predB >> 1)) >> 10);
    if (narrow != full) {
        *differs = true;
    }
    return wide ? full : narrow;
}

static inline int32_t predictor_decode_mono(APEPredictor *p, int32_t in, bool wide, bool *differs) {
    int32_t dA0 = p->lastA[0];
    int32_t dA1 = (int32_t)((uint32_t)dA0 - (uint32_t)p->delayA[0][0]);
    p->delayA[0][3] = p->delayA[0][2];
    p->delayA[0][2] = p->delayA[0][1];
    p->delayA[0][1] = dA1;
    p->delayA[0][0] = dA0;

    p->adaptA[0][3] = p->adaptA[0][2];
    p->adaptA[0][2] = p->adaptA[0][1];
    p->adaptA[0][1] = ape_sign(dA1);
    p->adaptA[0][0] = ape_sign(dA0);

    int64_t predA = (int64_t)p->delayA[0][0] * (int64_t)p->coeffsA[0][0]
                  + (int64_t)p->delayA[0][1] * (int64_t)p->coeffsA[0][1]
                  + (int64_t)p->delayA[0][2] * (int64_t)p->coeffsA[0][2]
                  + (int64_t)p->delayA[0][3] * (int64_t)p->coeffsA[0][3];

    int32_t curA = (int32_t)((uint32_t)in + (uint32_t)predictor_scale(predA, 0, wide, differs));
    p->lastA[0] = curA;

    int32_t out = (int32_t)((uint32_t)curA + (uint32_t)(int32_t)(((int64_t)p->filterA[0] * 31) >> 5));
    p->filterA[0] = out;

    if (in > 0) {
        for (int i = 0; i < 4; i++) {
            p->coeffsA[0][i] = (int32_t)((uint32_t)p->coeffsA[0][i] + (uint32_t)p->adaptA[0][i]);
        }
    } else if (in < 0) {
        for (int i = 0; i < 4; i++) {
            p->coeffsA[0][i] = (int32_t)((uint32_t)p->coeffsA[0][i] - (uint32_t)p->adaptA[0][i]);
        }
    }

    return out;
}

static inline void predictor_decode_stereo(APEPredictor *p,
                                           int32_t inX, int32_t inY,
                                           int32_t *outX, int32_t *outY,
                                           bool wide, bool *differs) {
    /* Channel 0: X (predicted first, using previous Y in filterA[1]) */
    int32_t dA0 = p->lastA[0];
    int32_t dA1 = (int32_t)((uint32_t)dA0 - (uint32_t)p->delayA[0][0]);
    p->delayA[0][3] = p->delayA[0][2];
    p->delayA[0][2] = p->delayA[0][1];
    p->delayA[0][1] = dA1;
    p->delayA[0][0] = dA0;

    p->adaptA[0][3] = p->adaptA[0][2];
    p->adaptA[0][2] = p->adaptA[0][1];
    p->adaptA[0][1] = ape_sign(dA1);
    p->adaptA[0][0] = ape_sign(dA0);

    int64_t predA = (int64_t)p->delayA[0][0] * (int64_t)p->coeffsA[0][0]
                  + (int64_t)p->delayA[0][1] * (int64_t)p->coeffsA[0][1]
                  + (int64_t)p->delayA[0][2] * (int64_t)p->coeffsA[0][2]
                  + (int64_t)p->delayA[0][3] * (int64_t)p->coeffsA[0][3];

    int32_t curB0 = (int32_t)((uint32_t)p->filterA[1] - (uint32_t)(int32_t)(((int64_t)p->filterB[0] * 31) >> 5));
    p->filterB[0] = p->filterA[1];
    int32_t dB1 = (int32_t)((uint32_t)curB0 - (uint32_t)p->delayB[0][0]);
    p->delayB[0][4] = p->delayB[0][3];
    p->delayB[0][3] = p->delayB[0][2];
    p->delayB[0][2] = p->delayB[0][1];
    p->delayB[0][1] = dB1;
    p->delayB[0][0] = curB0;

    p->adaptB[0][4] = p->adaptB[0][3];
    p->adaptB[0][3] = p->adaptB[0][2];
    p->adaptB[0][2] = p->adaptB[0][1];
    p->adaptB[0][1] = ape_sign(dB1);
    p->adaptB[0][0] = ape_sign(curB0);

    int64_t predB = (int64_t)p->delayB[0][0] * (int64_t)p->coeffsB[0][0]
                  + (int64_t)p->delayB[0][1] * (int64_t)p->coeffsB[0][1]
                  + (int64_t)p->delayB[0][2] * (int64_t)p->coeffsB[0][2]
                  + (int64_t)p->delayB[0][3] * (int64_t)p->coeffsB[0][3]
                  + (int64_t)p->delayB[0][4] * (int64_t)p->coeffsB[0][4];

    int32_t curA0 = (int32_t)((uint32_t)inX + (uint32_t)predictor_scale(predA, predB, wide, differs));
    p->lastA[0] = curA0;
    int32_t x_val = (int32_t)((uint32_t)curA0 + (uint32_t)(int32_t)(((int64_t)p->filterA[0] * 31) >> 5));
    p->filterA[0] = x_val;
    *outX = x_val;

    if (inX > 0) {
        for (int i = 0; i < 4; i++) {
            p->coeffsA[0][i] = (int32_t)((uint32_t)p->coeffsA[0][i] + (uint32_t)p->adaptA[0][i]);
        }
        for (int i = 0; i < 5; i++) {
            p->coeffsB[0][i] = (int32_t)((uint32_t)p->coeffsB[0][i] + (uint32_t)p->adaptB[0][i]);
        }
    } else if (inX < 0) {
        for (int i = 0; i < 4; i++) {
            p->coeffsA[0][i] = (int32_t)((uint32_t)p->coeffsA[0][i] - (uint32_t)p->adaptA[0][i]);
        }
        for (int i = 0; i < 5; i++) {
            p->coeffsB[0][i] = (int32_t)((uint32_t)p->coeffsB[0][i] - (uint32_t)p->adaptB[0][i]);
        }
    }

    /* Channel 1: Y (predicted second, using current X in filterA[0]) */
    dA0 = p->lastA[1];
    dA1 = (int32_t)((uint32_t)dA0 - (uint32_t)p->delayA[1][0]);
    p->delayA[1][3] = p->delayA[1][2];
    p->delayA[1][2] = p->delayA[1][1];
    p->delayA[1][1] = dA1;
    p->delayA[1][0] = dA0;

    p->adaptA[1][3] = p->adaptA[1][2];
    p->adaptA[1][2] = p->adaptA[1][1];
    p->adaptA[1][1] = ape_sign(dA1);
    p->adaptA[1][0] = ape_sign(dA0);

    predA = (int64_t)p->delayA[1][0] * (int64_t)p->coeffsA[1][0]
          + (int64_t)p->delayA[1][1] * (int64_t)p->coeffsA[1][1]
          + (int64_t)p->delayA[1][2] * (int64_t)p->coeffsA[1][2]
          + (int64_t)p->delayA[1][3] * (int64_t)p->coeffsA[1][3];

    int32_t curB1 = (int32_t)((uint32_t)p->filterA[0] - (uint32_t)(int32_t)(((int64_t)p->filterB[1] * 31) >> 5));
    p->filterB[1] = p->filterA[0];
    dB1 = (int32_t)((uint32_t)curB1 - (uint32_t)p->delayB[1][0]);
    p->delayB[1][4] = p->delayB[1][3];
    p->delayB[1][3] = p->delayB[1][2];
    p->delayB[1][2] = p->delayB[1][1];
    p->delayB[1][1] = dB1;
    p->delayB[1][0] = curB1;

    p->adaptB[1][4] = p->adaptB[1][3];
    p->adaptB[1][3] = p->adaptB[1][2];
    p->adaptB[1][2] = p->adaptB[1][1];
    p->adaptB[1][1] = ape_sign(dB1);
    p->adaptB[1][0] = ape_sign(curB1);

    predB = (int64_t)p->delayB[1][0] * (int64_t)p->coeffsB[1][0]
          + (int64_t)p->delayB[1][1] * (int64_t)p->coeffsB[1][1]
          + (int64_t)p->delayB[1][2] * (int64_t)p->coeffsB[1][2]
          + (int64_t)p->delayB[1][3] * (int64_t)p->coeffsB[1][3]
          + (int64_t)p->delayB[1][4] * (int64_t)p->coeffsB[1][4];

    int32_t curA1 = (int32_t)((uint32_t)inY + (uint32_t)predictor_scale(predA, predB, wide, differs));
    p->lastA[1] = curA1;
    int32_t y_val = (int32_t)((uint32_t)curA1 + (uint32_t)(int32_t)(((int64_t)p->filterA[1] * 31) >> 5));
    p->filterA[1] = y_val;
    *outY = y_val;

    if (inY > 0) {
        for (int i = 0; i < 4; i++) {
            p->coeffsA[1][i] = (int32_t)((uint32_t)p->coeffsA[1][i] + (uint32_t)p->adaptA[1][i]);
        }
        for (int i = 0; i < 5; i++) {
            p->coeffsB[1][i] = (int32_t)((uint32_t)p->coeffsB[1][i] + (uint32_t)p->adaptB[1][i]);
        }
    } else if (inY < 0) {
        for (int i = 0; i < 4; i++) {
            p->coeffsA[1][i] = (int32_t)((uint32_t)p->coeffsA[1][i] - (uint32_t)p->adaptA[1][i]);
        }
        for (int i = 0; i < 5; i++) {
            p->coeffsB[1][i] = (int32_t)((uint32_t)p->coeffsB[1][i] - (uint32_t)p->adaptB[1][i]);
        }
    }
}

/* -------------------------------------------------------------------------- */
/* Decoder Structure                                                          */
/* -------------------------------------------------------------------------- */

/* Everything that decoding a block changes, so a passage can be decoded again with the other rounding. */
typedef struct {
    APERangeCoder rc;
    APERiceState rice[2];
    APEPredictor predictor;
    APENNFilter nn[2][APE_MAX_NN_STAGES];
    uint32_t crc;
} APESnapshot;

struct SKAPEDecoder {
    FILE *fp;
    uint64_t file_size;
    uint64_t seek_base;
    uint64_t audio_end;

    /* Stream parameters */
    uint16_t file_version;
    uint16_t compression_type;
    uint16_t format_flags;
    uint16_t bits_per_sample;
    uint16_t channels;
    uint32_t sample_rate;
    uint32_t blocks_per_frame;
    uint32_t final_frame_blocks;
    uint32_t total_ape_frames;
    int64_t readable_pcm_frames; /* less than the declared total when the file was cut off */
    int64_t total_pcm_frames;
    float pcm_scale;

    /* Seektable (one byte offset per APE frame). In the file it has 32 bits and starts again at 0 every 4 GB. */
    uint64_t *seektable;

    /* Reusable byte-swapped frame buffer */
    uint8_t *frame_buf;
    size_t frame_buf_cap;

    /* Current playback and frame state */
    int64_t current_pcm_frame;
    uint32_t current_ape_frame;
    bool frame_active;
    bool frame_silence;
    bool frame_pseudo_stereo;
    uint32_t frame_flags;
    uint32_t expected_crc;
    uint32_t running_crc;
    uint32_t frame_blocks_total;
    uint32_t frame_blocks_decoded;

    /* Active frame DSP state */
    APERangeCoder rc;
    APERiceState rice[2];
    APEPredictor predictor;
    int nn_stages;
    APENNFilter nn[2][APE_MAX_NN_STAGES];

    /* 24-bit rounding: which one this file uses, once a loud passage has shown it */
    bool wide_sums;
    bool sums_known;
    APESnapshot *snapshot;

    /* Damaged data: the rest of the frame is silent. A file that is damaged everywhere ends with an error. */
    bool frame_damaged;
    int damaged_in_a_row;
    int64_t damaged_places;
};

/* -------------------------------------------------------------------------- */
/* Container Tag Detection (ID3v2, APEv2, ID3v1)                              */
/* -------------------------------------------------------------------------- */

static bool read_exact(FILE *fp, void *buf, size_t n) {
    return fread(buf, 1, n, fp) == n;
}

static bool seek_abs(FILE *fp, uint64_t offset) {
    if (offset > (uint64_t)INT64_MAX) {
        return false;
    }
    return fseeko(fp, (off_t)offset, SEEK_SET) == 0;
}

static uint64_t skip_leading_id3v2(FILE *fp, uint64_t file_size) {
    uint64_t pos = 0;
    for (int iter = 0; iter < 8; iter++) {
        if (file_size < pos + 10U) {
            break;
        }
        uint8_t hdr[10];
        if (!seek_abs(fp, pos) || !read_exact(fp, hdr, 10)) {
            break;
        }
        if (hdr[0] != 'I' || hdr[1] != 'D' || hdr[2] != '3') {
            break;
        }
        if (hdr[3] == 0xFF || hdr[4] == 0xFF) {
            break;
        }
        if ((hdr[6] & 0x80U) || (hdr[7] & 0x80U) || (hdr[8] & 0x80U) || (hdr[9] & 0x80U)) {
            break;
        }
        uint64_t tag_size = ((uint64_t)(hdr[6] & 0x7FU) << 21)
                          | ((uint64_t)(hdr[7] & 0x7FU) << 14)
                          | ((uint64_t)(hdr[8] & 0x7FU) << 7)
                          | (uint64_t)(hdr[9] & 0x7FU);
        uint64_t total = 10U + tag_size + ((hdr[5] & 0x10U) ? 10U : 0U);
        if (total > file_size - pos) {
            break;
        }
        pos += total;
    }
    return pos;
}

static uint64_t trim_trailing_tags(FILE *fp, uint64_t end_pos, uint64_t min_pos) {
    /* Optional trailing ID3v1 tag (128 bytes) */
    if (end_pos >= min_pos + 128U) {
        uint8_t id3v1[3];
        if (seek_abs(fp, end_pos - 128U) && read_exact(fp, id3v1, 3)) {
            if (id3v1[0] == 'T' && id3v1[1] == 'A' && id3v1[2] == 'G') {
                end_pos -= 128U;
            }
        }
    }

    /* Optional trailing APEv2 (or APEv1) tag footer (32 bytes) */
    if (end_pos >= min_pos + 32U) {
        uint8_t footer[32];
        if (seek_abs(fp, end_pos - 32U) && read_exact(fp, footer, 32)) {
            if (memcmp(footer, "APETAGEX", 8) == 0) {
                uint32_t ver = read_le32(footer + 8);
                uint32_t tag_size = read_le32(footer + 12);
                uint32_t flags = read_le32(footer + 20);
                if ((ver == 1000U || ver == 2000U) && tag_size >= 32U) {
                    uint64_t total = (uint64_t)tag_size + ((flags & 0x80000000U) ? 32U : 0U);
                    if (total <= end_pos - min_pos) {
                        end_pos -= total;
                    }
                }
            }
        }
    }

    return end_pos;
}

/* -------------------------------------------------------------------------- */
/* Frame Setup & Chunked Decoding                                             */
/* -------------------------------------------------------------------------- */

static SKCodecError ape_start_frame(SKAPEDecoder *dec, uint32_t frame_idx) {
    if (frame_idx >= dec->total_ape_frames) {
        return SK_CODEC_ERR_CORRUPT;
    }

    dec->current_ape_frame = frame_idx;
    dec->frame_blocks_total = (frame_idx + 1U == dec->total_ape_frames)
                            ? dec->final_frame_blocks
                            : dec->blocks_per_frame;
    dec->frame_blocks_decoded = 0;
    dec->frame_damaged = false;

    uint64_t st0 = dec->seektable[0];
    uint64_t st_cur = dec->seektable[frame_idx];
    if (st_cur < st0) {
        return SK_CODEC_ERR_CORRUPT;
    }

    uint64_t audio_start = dec->seek_base + (uint64_t)st0;
    uint64_t rel_start = (uint64_t)(st_cur - st0);
    uint32_t skip = (uint32_t)(rel_start & 3U);
    uint64_t word_rel_start = rel_start & ~(uint64_t)3U;
    uint64_t file_start = audio_start + word_rel_start;

    uint64_t file_end;
    if (frame_idx + 1U < dec->total_ape_frames) {
        uint64_t st_next = dec->seektable[frame_idx + 1U];
        if (st_next < st_cur) {
            return SK_CODEC_ERR_CORRUPT;
        }
        uint64_t rel_next = (uint64_t)(st_next - st0);
        uint64_t word_rel_end = (rel_next + 3U) & ~(uint64_t)3U;
        file_end = audio_start + word_rel_end;
        /* Include one extra word for range coder lookahead safety if available */
        if (file_end + 4U <= dec->file_size) {
            file_end += 4U;
        }
    } else {
        file_end = dec->audio_end;
        /* Align end up to 4-byte boundary within file_size */
        if (file_end > audio_start) {
            uint64_t rel_end = file_end - audio_start;
            uint64_t aligned_end = audio_start + ((rel_end + 3U) & ~(uint64_t)3U);
            file_end = (aligned_end <= dec->file_size) ? aligned_end : dec->file_size;
        }
    }

    if (file_start >= dec->file_size || file_end <= file_start) {
        return SK_CODEC_ERR_CORRUPT;
    }
    if (file_end > dec->file_size) {
        file_end = dec->file_size;
    }

    uint64_t raw_bytes = file_end - file_start;
    if (raw_bytes > APE_MAX_FRAME_BYTES) {
        return SK_CODEC_ERR_CORRUPT;
    }

    size_t aligned_bytes = ((size_t)raw_bytes + 3U) & ~(size_t)3U;
    size_t needed_cap = aligned_bytes + APE_FRAME_TAIL_PAD;
    if (needed_cap > dec->frame_buf_cap) {
        uint8_t *nbuf = (uint8_t *)realloc(dec->frame_buf, needed_cap);
        if (!nbuf) {
            return SK_CODEC_ERR_OOM;
        }
        dec->frame_buf = nbuf;
        dec->frame_buf_cap = needed_cap;
    }

    if (!seek_abs(dec->fp, file_start)) {
        return SK_CODEC_ERR_IO;
    }
    size_t nread = fread(dec->frame_buf, 1, (size_t)raw_bytes, dec->fp);
    if (nread < (size_t)skip + 4U) {
        return SK_CODEC_ERR_CORRUPT;
    }

    /* Zero any partial trailing word + tail padding */
    memset(dec->frame_buf + nread, 0, needed_cap - nread);

    /* Byte-swap every 32-bit little-endian word into big-endian logical byte order */
    size_t swap_len = (nread + 3U) & ~(size_t)3U;
    for (size_t i = 0; i < swap_len; i += 4U) {
        uint8_t b0 = dec->frame_buf[i + 0];
        uint8_t b1 = dec->frame_buf[i + 1];
        uint8_t b2 = dec->frame_buf[i + 2];
        uint8_t b3 = dec->frame_buf[i + 3];
        dec->frame_buf[i + 0] = b3;
        dec->frame_buf[i + 1] = b2;
        dec->frame_buf[i + 2] = b1;
        dec->frame_buf[i + 3] = b0;
    }

    const uint8_t *p = dec->frame_buf + skip;
    size_t avail = swap_len - (size_t)skip;
    if (avail < 4U) {
        return SK_CODEC_ERR_CORRUPT;
    }

    uint32_t raw_crc = read_be32(p);
    p += 4;
    avail -= 4;

    uint32_t flags = 0;
    if (raw_crc & 0x80000000U) {
        if (avail < 4U) {
            return SK_CODEC_ERR_CORRUPT;
        }
        flags = read_be32(p);
        p += 4;
        avail -= 4;
        raw_crc &= 0x7FFFFFFFU;
    }

    dec->frame_flags = flags;
    dec->expected_crc = raw_crc;
    dec->running_crc = 0xFFFFFFFFU;

    if (dec->channels == 1) {
        dec->frame_silence = (flags & APE_FRAMECODE_MONO_SILENCE) != 0U;
        dec->frame_pseudo_stereo = false;
    } else {
        dec->frame_silence = (flags & APE_FRAMECODE_STEREO_SILENCE) == APE_FRAMECODE_STEREO_SILENCE;
        dec->frame_pseudo_stereo = !dec->frame_silence && ((flags & APE_FRAMECODE_PSEUDO_STEREO) != 0U);
    }

    if (!dec->frame_silence) {
        if (avail < 2U) {
            return SK_CODEC_ERR_CORRUPT;
        }
        rc_start_decoding(&dec->rc, p, avail);
        if (dec->rc.error) {
            return SK_CODEC_ERR_CORRUPT;
        }

        for (int ch = 0; ch < 2; ch++) {
            dec->rice[ch].k = 10U;
            dec->rice[ch].ksum = (1U << 10) * 16U;
            for (int s = 0; s < dec->nn_stages; s++) {
                nn_reset(&dec->nn[ch][s]);
            }
        }
        predictor_reset(&dec->predictor);
    }

    dec->frame_active = true;
    return SK_CODEC_OK;
}

static SKCodecError ape_note_damage(SKAPEDecoder *dec) {
    dec->frame_damaged = true;
    dec->sums_known = false; /* what a damaged frame said about it counts for nothing */
    dec->damaged_places++;
    if (++dec->damaged_in_a_row < APE_MAX_DAMAGED_IN_A_ROW) {
        return SK_CODEC_OK;
    }
    dec->frame_active = false;
    return SK_CODEC_ERR_CORRUPT;
}

/* Like ape_start_frame, but a damaged frame is silent, so that the rest of the song is still heard in its place */
static SKCodecError ape_enter_frame(SKAPEDecoder *dec, uint32_t frame_idx) {
    SKCodecError err = ape_start_frame(dec, frame_idx);
    if (err != SK_CODEC_ERR_CORRUPT || frame_idx >= dec->total_ape_frames) {
        return err;
    }
    dec->frame_active = true;
    return ape_note_damage(dec);
}

typedef struct {
    uint32_t crc;
    bool differs;       /* the two 24-bit roundings gave different results */
    bool out_of_range;  /* a sample did not fit the file's bit depth */
} APEPass;

/* Decodes `count` blocks of the current frame. `interleaved_out` may be NULL. Returns false on damaged data. */
static inline bool ape_decode_pass(SKAPEDecoder *dec,
                                   float *interleaved_out,
                                   uint32_t count,
                                   bool wide,
                                   APEPass *pass) {
    const int bits = (int)dec->bits_per_sample;
    const float scale = dec->pcm_scale;
    const bool use_pivot = (dec->file_version >= APE_PIVOT_CODING_VERSION);
    const bool nn_v3980 = (dec->file_version >= APE_NEW_FORMAT_VERSION);
    const int nn_stages = dec->nn_stages;
    const int32_t top = (int32_t)((1U << (bits - 1)) - 1U);
    const int32_t bottom = -top - 1;

    uint32_t crc = pass->crc;
    bool differs = false;
    bool out_of_range = false;

    if (dec->channels == 1 || dec->frame_pseudo_stereo) {
        for (uint32_t i = 0; i < count; i++) {
            int32_t res = use_pivot
                        ? decode_value_3990(&dec->rc, &dec->rice[0])
                        : decode_value_3900(&dec->rc, &dec->rice[0]);
            if (dec->rc.error) {
                return false;
            }
            for (int s = 0; s < nn_stages; s++) {
                res = nn_decompress_sample(&dec->nn[0][s], res, nn_v3980, wide, &differs);
            }
            int32_t sample = predictor_decode_mono(&dec->predictor, res, wide, &differs);
            out_of_range |= sample > top || sample < bottom;
            crc = crc32_sample(crc, sample, bits);
            if (dec->frame_pseudo_stereo) {
                crc = crc32_sample(crc, sample, bits);
                if (interleaved_out != NULL) {
                    float f = (float)sample * scale;
                    interleaved_out[i * 2U + 0U] = f;
                    interleaved_out[i * 2U + 1U] = f;
                }
            } else if (interleaved_out != NULL) {
                interleaved_out[i] = (float)sample * scale;
            }
        }
    } else {
        for (uint32_t i = 0; i < count; i++) {
            int32_t resX = use_pivot
                         ? decode_value_3990(&dec->rc, &dec->rice[0])
                         : decode_value_3900(&dec->rc, &dec->rice[0]);
            int32_t resY = use_pivot
                         ? decode_value_3990(&dec->rc, &dec->rice[1])
                         : decode_value_3900(&dec->rc, &dec->rice[1]);
            if (dec->rc.error) {
                return false;
            }
            for (int s = 0; s < nn_stages; s++) {
                resX = nn_decompress_sample(&dec->nn[0][s], resX, nn_v3980, wide, &differs);
                resY = nn_decompress_sample(&dec->nn[1][s], resY, nn_v3980, wide, &differs);
            }
            int32_t x_val = 0, y_val = 0;
            predictor_decode_stereo(&dec->predictor, resX, resY, &x_val, &y_val, wide, &differs);

            /* Exact Monkey's Audio mid-side inverse reconstruction */
            int32_t left = (int32_t)((uint32_t)y_val - (uint32_t)(x_val / 2));
            int32_t right = (int32_t)((uint32_t)left + (uint32_t)x_val);
            out_of_range |= left > top || left < bottom || right > top || right < bottom;

            crc = crc32_sample(crc, left, bits);
            crc = crc32_sample(crc, right, bits);
            if (interleaved_out != NULL) {
                interleaved_out[i * 2U + 0U] = (float)left * scale;
                interleaved_out[i * 2U + 1U] = (float)right * scale;
            }
        }
    }

    pass->crc = crc;
    pass->differs |= differs;
    pass->out_of_range |= out_of_range;
    return true;
}

static void nn_copy(APENNFilter *to, const APENNFilter *from) {
    size_t buf_elems = (size_t)from->order + APE_NN_WINDOW_ELEMS;
    memcpy(to->coeffs, from->coeffs, (size_t)from->order * sizeof(int16_t));
    memcpy(to->delay, from->delay, buf_elems * sizeof(int16_t));
    memcpy(to->adapt, from->adapt, buf_elems * sizeof(int16_t));
    to->pos = from->pos;
    to->avg = from->avg;
}

static void ape_snapshot_free(APESnapshot *snapshot) {
    if (snapshot == NULL) {
        return;
    }
    for (int ch = 0; ch < 2; ch++) {
        for (int s = 0; s < APE_MAX_NN_STAGES; s++) {
            nn_free(&snapshot->nn[ch][s]);
        }
    }
    free(snapshot);
}

static bool ape_snapshot_save(SKAPEDecoder *dec) {
    if (dec->snapshot == NULL) {
        APESnapshot *snapshot = (APESnapshot *)calloc(1, sizeof(APESnapshot));
        if (snapshot == NULL) {
            return false;
        }
        for (int ch = 0; ch < (int)dec->channels; ch++) {
            for (int s = 0; s < dec->nn_stages; s++) {
                if (!nn_alloc(&snapshot->nn[ch][s], dec->nn[ch][s].order, dec->nn[ch][s].fracbits)) {
                    ape_snapshot_free(snapshot);
                    return false;
                }
            }
        }
        dec->snapshot = snapshot;
    }
    APESnapshot *to = dec->snapshot;
    to->rc = dec->rc;
    to->rice[0] = dec->rice[0];
    to->rice[1] = dec->rice[1];
    to->predictor = dec->predictor;
    to->crc = dec->running_crc;
    for (int ch = 0; ch < (int)dec->channels; ch++) {
        for (int s = 0; s < dec->nn_stages; s++) {
            nn_copy(&to->nn[ch][s], &dec->nn[ch][s]);
        }
    }
    return true;
}

static void ape_snapshot_restore(SKAPEDecoder *dec) {
    const APESnapshot *from = dec->snapshot;
    dec->rc = from->rc;
    dec->rice[0] = from->rice[0];
    dec->rice[1] = from->rice[1];
    dec->predictor = from->predictor;
    dec->running_crc = from->crc;
    for (int ch = 0; ch < (int)dec->channels; ch++) {
        for (int s = 0; s < dec->nn_stages; s++) {
            nn_copy(&dec->nn[ch][s], &from->nn[ch][s]);
        }
    }
}

/*
 * Finds the rounding of a 24-bit file. Called with a snapshot from just before the first block where the two differ.
 * A short look ahead is almost always enough, because the wrong one soon leaves the 24-bit range, which the original
 * samples never do. Otherwise the CRC of the whole frame decides.
 */
static void ape_find_rounding(SKAPEDecoder *dec) {
    const uint32_t rest = dec->frame_blocks_total - dec->frame_blocks_decoded;
    const uint32_t ahead = rest < APE_ROUNDING_LOOK_AHEAD ? rest : APE_ROUNDING_LOOK_AHEAD;
    bool possible[2] = {false, false};
    for (int wide = 0; wide < 2; wide++) {
        ape_snapshot_restore(dec);
        APEPass pass = { .crc = dec->running_crc };
        possible[wide] = ape_decode_pass(dec, NULL, ahead, wide != 0, &pass) && !pass.out_of_range;
        if (possible[wide] && ahead == rest) {
            possible[wide] = ((pass.crc ^ 0xFFFFFFFFU) >> 1) == dec->expected_crc;
        }
    }
    if (possible[0] && possible[1] && ahead < rest) {
        for (int wide = 0; wide < 2; wide++) {
            ape_snapshot_restore(dec);
            APEPass pass = { .crc = dec->running_crc };
            possible[wide] = ape_decode_pass(dec, NULL, rest, wide != 0, &pass)
                          && ((pass.crc ^ 0xFFFFFFFFU) >> 1) == dec->expected_crc;
        }
    }
    if (possible[0] != possible[1]) {
        dec->wide_sums = possible[1];
        dec->sums_known = true;
    }
    ape_snapshot_restore(dec);
}

static SKCodecError ape_decode_blocks(SKAPEDecoder *dec,
                                      float *interleaved_out,
                                      uint32_t count,
                                      bool discard) {
    const int bits = (int)dec->bits_per_sample;
    const int channels = (int)dec->channels;
    float *out = discard ? NULL : interleaved_out;
    APEPass pass = { .crc = dec->running_crc };

    if (dec->frame_damaged) {
        if (!discard) {
            memset(interleaved_out, 0, (size_t)count * (size_t)channels * sizeof(float));
        }
    } else if (dec->frame_silence) {
        if (!discard) {
            memset(interleaved_out, 0, (size_t)count * (size_t)channels * sizeof(float));
        }
        uint8_t zero_byte = (bits == 8) ? 0x80U : 0x00U;
        size_t total_bytes = (size_t)count * (size_t)channels * (size_t)(bits / 8);
        for (size_t i = 0; i < total_bytes; i++) {
            pass.crc = crc32_byte(pass.crc, zero_byte);
        }
    } else {
        const bool undecided = bits == 24 && !dec->sums_known && ape_snapshot_save(dec);
        bool ok = ape_decode_pass(dec, out, count, dec->wide_sums, &pass);
        if (undecided && pass.differs) {
            ape_find_rounding(dec);
            pass = (APEPass){ .crc = dec->running_crc };
            ok = ape_decode_pass(dec, out, count, dec->wide_sums, &pass);
        }
        /* After a wrong bit the decoder gives loud noise, which soon leaves the range that real samples keep to */
        if (!ok || pass.out_of_range) {
            if (!discard) {
                memset(interleaved_out, 0, (size_t)count * (size_t)channels * sizeof(float));
            }
            SKCodecError err = ape_note_damage(dec);
            if (err != SK_CODEC_OK) {
                return err;
            }
        }
    }

    dec->running_crc = pass.crc;
    dec->frame_blocks_decoded += count;
    dec->current_pcm_frame += (int64_t)count;

    if (dec->frame_blocks_decoded >= dec->frame_blocks_total) {
        dec->frame_active = false;
        if (dec->frame_damaged) {
            return SK_CODEC_OK;
        }
        uint32_t actual_crc = (pass.crc ^ 0xFFFFFFFFU) >> 1;
        bool skip_silence_zero_crc = (dec->frame_silence && dec->expected_crc == 0U);
        if (!skip_silence_zero_crc && actual_crc != dec->expected_crc) {
            return ape_note_damage(dec);
        }
        dec->damaged_in_a_row = 0;
    }

    return SK_CODEC_OK;
}

/* -------------------------------------------------------------------------- */
/* NNFilter Pipeline Setup                                                    */
/* -------------------------------------------------------------------------- */

static SKCodecError ape_setup_nn_filters(SKAPEDecoder *dec) {
    /* Decoder applies NNFilter stages in reverse encoder order (smallest -> largest) */
    int orders[APE_MAX_NN_STAGES] = {0, 0, 0};
    int fracbits[APE_MAX_NN_STAGES] = {0, 0, 0};
    int count = 0;

    switch (dec->compression_type) {
        case APE_COMP_FAST:
            count = 0;
            break;
        case APE_COMP_NORMAL:
            count = 1;
            orders[0] = 16;   fracbits[0] = 11;
            break;
        case APE_COMP_HIGH:
            count = 1;
            orders[0] = 64;   fracbits[0] = 11;
            break;
        case APE_COMP_EXTRA_HIGH:
            count = 2;
            orders[0] = 32;   fracbits[0] = 10;
            orders[1] = 256;  fracbits[1] = 13;
            break;
        case APE_COMP_INSANE:
            count = 3;
            orders[0] = 16;   fracbits[0] = 11;
            orders[1] = 256;  fracbits[1] = 13;
            orders[2] = 1280; fracbits[2] = 15;
            break;
        default:
            return SK_CODEC_ERR_UNSUPPORTED;
    }

    dec->nn_stages = count;
    for (int ch = 0; ch < (int)dec->channels; ch++) {
        for (int s = 0; s < count; s++) {
            if (!nn_alloc(&dec->nn[ch][s], orders[s], fracbits[s])) {
                return SK_CODEC_ERR_OOM;
            }
        }
    }
    return SK_CODEC_OK;
}

/* -------------------------------------------------------------------------- */
/* Public API                                                                 */
/* -------------------------------------------------------------------------- */

SKAPEDecoder *sk_ape_open_file(const char *path, SKCodecInfo *out_info, SKCodecError *out_err) {
    if (path == NULL) {
        set_err(out_err, SK_CODEC_ERR_INVALID_ARG);
        return NULL;
    }

    FILE *fp = fopen(path, "rb");
    if (!fp) {
        set_err(out_err, SK_CODEC_ERR_IO);
        return NULL;
    }

    if (fseeko(fp, 0, SEEK_END) != 0) {
        fclose(fp);
        set_err(out_err, SK_CODEC_ERR_IO);
        return NULL;
    }
    off_t fsz = ftello(fp);
    if (fsz < 32) {
        fclose(fp);
        set_err(out_err, SK_CODEC_ERR_FORMAT);
        return NULL;
    }
    uint64_t file_size = (uint64_t)fsz;

    uint64_t mac_offset = skip_leading_id3v2(fp, file_size);
    if (file_size < mac_offset + 32U) {
        fclose(fp);
        set_err(out_err, SK_CODEC_ERR_FORMAT);
        return NULL;
    }

    uint8_t magic_ver[6];
    if (!seek_abs(fp, mac_offset) || !read_exact(fp, magic_ver, 6)) {
        fclose(fp);
        set_err(out_err, SK_CODEC_ERR_IO);
        return NULL;
    }
    if (memcmp(magic_ver, "MAC ", 4) != 0) {
        fclose(fp);
        set_err(out_err, SK_CODEC_ERR_FORMAT);
        return NULL;
    }

    uint16_t file_version = read_le16(magic_ver + 4);
    if (file_version < APE_MIN_VERSION) {
        fclose(fp);
        set_err(out_err, SK_CODEC_ERR_UNSUPPORTED);
        return NULL;
    }

    SKAPEDecoder *dec = (SKAPEDecoder *)calloc(1, sizeof(SKAPEDecoder));
    if (!dec) {
        fclose(fp);
        set_err(out_err, SK_CODEC_ERR_OOM);
        return NULL;
    }
    dec->fp = fp;
    dec->file_size = file_size;
    dec->file_version = file_version;

    uint64_t seektable_pos = 0;
    uint32_t seektable_len = 0;
    uint64_t expected_first_rel = 0;
    uint64_t audiodata_bytes = 0;
    uint32_t wavtail_bytes = 0;

    if (file_version >= APE_NEW_FORMAT_VERSION) {
        /* v3.98+ APE_DESCRIPTOR (52+ bytes) + APE_HEADER (24+ bytes) */
        if (file_size < mac_offset + 52U) {
            sk_ape_close(dec);
            set_err(out_err, SK_CODEC_ERR_FORMAT);
            return NULL;
        }
        uint8_t desc[52];
        if (!seek_abs(fp, mac_offset) || !read_exact(fp, desc, 52)) {
            sk_ape_close(dec);
            set_err(out_err, SK_CODEC_ERR_IO);
            return NULL;
        }

        uint32_t descriptor_bytes = read_le32(desc + 8);
        uint32_t header_bytes = read_le32(desc + 12);
        uint32_t seektable_bytes = read_le32(desc + 16);
        uint32_t wavheader_bytes = read_le32(desc + 20);
        uint32_t audiodata_lo = read_le32(desc + 24);
        uint32_t audiodata_hi = read_le32(desc + 28);
        wavtail_bytes = read_le32(desc + 32);

        if (descriptor_bytes < 52U || header_bytes < 24U) {
            sk_ape_close(dec);
            set_err(out_err, SK_CODEC_ERR_FORMAT);
            return NULL;
        }
        if ((uint64_t)descriptor_bytes + (uint64_t)header_bytes > file_size - mac_offset) {
            sk_ape_close(dec);
            set_err(out_err, SK_CODEC_ERR_FORMAT);
            return NULL;
        }

        uint8_t hdr[24];
        if (!seek_abs(fp, mac_offset + (uint64_t)descriptor_bytes) || !read_exact(fp, hdr, 24)) {
            sk_ape_close(dec);
            set_err(out_err, SK_CODEC_ERR_IO);
            return NULL;
        }

        dec->compression_type = read_le16(hdr + 0);
        dec->format_flags = read_le16(hdr + 2);
        dec->blocks_per_frame = read_le32(hdr + 4);
        dec->final_frame_blocks = read_le32(hdr + 8);
        dec->total_ape_frames = read_le32(hdr + 12);
        dec->bits_per_sample = read_le16(hdr + 16);
        dec->channels = read_le16(hdr + 18);
        dec->sample_rate = read_le32(hdr + 20);

        seektable_pos = mac_offset + (uint64_t)descriptor_bytes + (uint64_t)header_bytes;
        seektable_len = seektable_bytes / 4U;
        expected_first_rel = (uint64_t)descriptor_bytes + (uint64_t)header_bytes
                           + (uint64_t)seektable_bytes + (uint64_t)wavheader_bytes;
        audiodata_bytes = (uint64_t)audiodata_lo | ((uint64_t)audiodata_hi << 32);
    } else {
        /* v3.97 legacy 32-byte header */
        uint8_t hdr[32];
        if (!seek_abs(fp, mac_offset) || !read_exact(fp, hdr, 32)) {
            sk_ape_close(dec);
            set_err(out_err, SK_CODEC_ERR_IO);
            return NULL;
        }

        dec->compression_type = read_le16(hdr + 6);
        dec->format_flags = read_le16(hdr + 8);
        dec->channels = read_le16(hdr + 10);
        dec->sample_rate = read_le32(hdr + 12);
        uint32_t wavheader_bytes = read_le32(hdr + 16);
        wavtail_bytes = read_le32(hdr + 20);
        dec->total_ape_frames = read_le32(hdr + 24);
        dec->final_frame_blocks = read_le32(hdr + 28);
        dec->blocks_per_frame = 73728U * 4U; /* 294912 for v3.950-v3.979 */

        if (dec->format_flags & APE_FLAG_8_BIT) {
            dec->bits_per_sample = 8;
        } else if (dec->format_flags & APE_FLAG_24_BIT) {
            dec->bits_per_sample = 24;
        } else {
            dec->bits_per_sample = 16;
        }

        uint64_t pos = mac_offset + 32U;
        if (dec->format_flags & APE_FLAG_HAS_PEAK_LEVEL) {
            if (pos + 4U > file_size) {
                sk_ape_close(dec);
                set_err(out_err, SK_CODEC_ERR_FORMAT);
                return NULL;
            }
            pos += 4U;
        }
        if (dec->format_flags & APE_FLAG_HAS_SEEK_ELEMENTS) {
            uint8_t sl[4];
            if (pos + 4U > file_size || !seek_abs(fp, pos) || !read_exact(fp, sl, 4)) {
                sk_ape_close(dec);
                set_err(out_err, SK_CODEC_ERR_FORMAT);
                return NULL;
            }
            seektable_len = read_le32(sl);
            pos += 4U;
        } else {
            seektable_len = dec->total_ape_frames;
        }
        if (!(dec->format_flags & APE_FLAG_CREATE_WAV_HEADER)) {
            if ((uint64_t)wavheader_bytes > file_size - pos) {
                sk_ape_close(dec);
                set_err(out_err, SK_CODEC_ERR_FORMAT);
                return NULL;
            }
            pos += (uint64_t)wavheader_bytes;
        }

        seektable_pos = pos;
        expected_first_rel = (pos - mac_offset) + (uint64_t)seektable_len * 4U;
    }

    /* Validate stream parameters strictly */
    if (dec->channels < 1 || dec->channels > 2) {
        sk_ape_close(dec);
        set_err(out_err, SK_CODEC_ERR_UNSUPPORTED);
        return NULL;
    }
    if (dec->bits_per_sample != 8 && dec->bits_per_sample != 16 && dec->bits_per_sample != 24) {
        sk_ape_close(dec);
        set_err(out_err, SK_CODEC_ERR_UNSUPPORTED);
        return NULL;
    }
    if (dec->sample_rate == 0 || dec->sample_rate > APE_MAX_SAMPLE_RATE) {
        sk_ape_close(dec);
        set_err(out_err, SK_CODEC_ERR_FORMAT);
        return NULL;
    }
    if (dec->total_ape_frames == 0 || dec->total_ape_frames > APE_MAX_TOTAL_FRAMES) {
        sk_ape_close(dec);
        set_err(out_err, SK_CODEC_ERR_FORMAT);
        return NULL;
    }
    if (dec->blocks_per_frame == 0 || dec->blocks_per_frame > APE_MAX_BLOCKS_PER_FRAME) {
        sk_ape_close(dec);
        set_err(out_err, SK_CODEC_ERR_FORMAT);
        return NULL;
    }
    if (dec->final_frame_blocks == 0 || dec->final_frame_blocks > dec->blocks_per_frame) {
        sk_ape_close(dec);
        set_err(out_err, SK_CODEC_ERR_FORMAT);
        return NULL;
    }
    if (seektable_len < dec->total_ape_frames) {
        sk_ape_close(dec);
        set_err(out_err, SK_CODEC_ERR_FORMAT);
        return NULL;
    }

    uint64_t seektable_read_bytes = (uint64_t)dec->total_ape_frames * 4U;
    if (seektable_pos > file_size || seektable_read_bytes > file_size - seektable_pos) {
        sk_ape_close(dec);
        set_err(out_err, SK_CODEC_ERR_CORRUPT);
        return NULL;
    }

    dec->seektable = (uint64_t *)malloc((size_t)seektable_read_bytes * 2U);
    if (!dec->seektable) {
        sk_ape_close(dec);
        set_err(out_err, SK_CODEC_ERR_OOM);
        return NULL;
    }
    if (!seek_abs(fp, seektable_pos) || !read_exact(fp, (uint8_t *)dec->seektable + seektable_read_bytes, (size_t)seektable_read_bytes)) {
        sk_ape_close(dec);
        set_err(out_err, SK_CODEC_ERR_IO);
        return NULL;
    }

    /* The 32-bit values were read into the second half and are widened from the front */
    const uint8_t *raw_st = (const uint8_t *)dec->seektable + seektable_read_bytes;
    uint64_t wrapped = 0;
    for (uint32_t i = 0; i < dec->total_ape_frames; i++) {
        uint64_t entry = wrapped + read_le32(raw_st + (size_t)i * 4U);
        if (i > 0U && entry < dec->seektable[i - 1U] && file_size - wrapped > UINT32_MAX) {
            wrapped += (uint64_t)UINT32_MAX + 1U;
            entry += (uint64_t)UINT32_MAX + 1U;
        }
        dec->seektable[i] = entry;
    }

    /* Determine whether seektable offsets are relative to mac_offset or file start */
    if (mac_offset > 0 && dec->seektable[0] >= expected_first_rel + mac_offset) {
        dec->seek_base = 0;
    } else {
        dec->seek_base = mac_offset;
    }

    /* Validate seektable monotonicity and bounds */
    uint64_t first_audio_pos = dec->seek_base + dec->seektable[0];
    if (first_audio_pos >= file_size) {
        sk_ape_close(dec);
        set_err(out_err, SK_CODEC_ERR_CORRUPT);
        return NULL;
    }
    uint32_t whole_ape_frames = dec->total_ape_frames;
    for (uint32_t i = 1; i < dec->total_ape_frames; i++) {
        if (dec->seektable[i] < dec->seektable[i - 1U]) {
            sk_ape_close(dec);
            set_err(out_err, SK_CODEC_ERR_CORRUPT);
            return NULL;
        }
        if (whole_ape_frames == dec->total_ape_frames &&
            dec->seek_base + dec->seektable[i] >= file_size) {
            /* The file was cut off inside the frame before this one */
            whole_ape_frames = i - 1U;
        }
    }
    if (whole_ape_frames == 0U) {
        sk_ape_close(dec);
        set_err(out_err, SK_CODEC_ERR_CORRUPT);
        return NULL;
    }

    /* Compute end of audio data, stripping trailing ID3v1/APEv2 tags and wavtail */
    uint64_t trimmed_end = trim_trailing_tags(fp, file_size, first_audio_pos);
    if (wavtail_bytes > 0 && (uint64_t)wavtail_bytes < trimmed_end - first_audio_pos) {
        trimmed_end -= (uint64_t)wavtail_bytes;
    }
    if (audiodata_bytes > 0 && first_audio_pos + audiodata_bytes <= trimmed_end) {
        dec->audio_end = first_audio_pos + audiodata_bytes;
    } else {
        dec->audio_end = trimmed_end;
    }

    /* Compute total PCM frames (check overflow) */
    uint64_t total_pcm = (uint64_t)(dec->total_ape_frames - 1U) * (uint64_t)dec->blocks_per_frame
                       + (uint64_t)dec->final_frame_blocks;
    if (total_pcm > (uint64_t)INT64_MAX) {
        sk_ape_close(dec);
        set_err(out_err, SK_CODEC_ERR_FORMAT);
        return NULL;
    }
    dec->total_pcm_frames = (int64_t)total_pcm;
    dec->readable_pcm_frames = (whole_ape_frames < dec->total_ape_frames)
                             ? (int64_t)whole_ape_frames * (int64_t)dec->blocks_per_frame
                             : dec->total_pcm_frames;

    if (dec->bits_per_sample == 8) {
        dec->pcm_scale = 1.0f / 128.0f;
    } else if (dec->bits_per_sample == 16) {
        dec->pcm_scale = 1.0f / 32768.0f;
    } else {
        dec->pcm_scale = 1.0f / 8388608.0f;
    }

    SKCodecError nn_err = ape_setup_nn_filters(dec);
    if (nn_err != SK_CODEC_OK) {
        sk_ape_close(dec);
        set_err(out_err, nn_err);
        return NULL;
    }

    dec->current_pcm_frame = 0;
    dec->current_ape_frame = 0;
    dec->frame_active = false;

    if (out_info != NULL) {
        memset(out_info, 0, sizeof(*out_info));
        out_info->sample_rate = (int32_t)dec->sample_rate;
        out_info->channels = (int32_t)dec->channels;
        out_info->bit_depth = (int32_t)dec->bits_per_sample;
        out_info->total_frames = dec->total_pcm_frames;
        snprintf(out_info->codec_name, sizeof(out_info->codec_name), "Monkey's Audio");
    }

    set_err(out_err, SK_CODEC_OK);
    return dec;
}

int64_t sk_ape_read_f32(SKAPEDecoder *dec,
                        float *interleaved_out,
                        int64_t max_frames,
                        SKCodecError *out_err) {
    if (dec == NULL || (max_frames > 0 && interleaved_out == NULL) || max_frames < 0) {
        set_err(out_err, SK_CODEC_ERR_INVALID_ARG);
        return -1;
    }
    if (max_frames == 0 || dec->current_pcm_frame >= dec->readable_pcm_frames) {
        set_err(out_err, SK_CODEC_OK);
        return 0;
    }

    int64_t frames_written = 0;
    while (frames_written < max_frames && dec->current_pcm_frame < dec->readable_pcm_frames) {
        if (!dec->frame_active) {
            uint32_t next_frame = (uint32_t)((uint64_t)dec->current_pcm_frame / (uint64_t)dec->blocks_per_frame);
            SKCodecError err = ape_enter_frame(dec, next_frame);
            if (err != SK_CODEC_OK) {
                set_err(out_err, err);
                return -1;
            }
        }

        uint32_t frame_rem = dec->frame_blocks_total - dec->frame_blocks_decoded;
        int64_t req_rem = max_frames - frames_written;
        uint32_t to_decode = (req_rem < (int64_t)frame_rem) ? (uint32_t)req_rem : frame_rem;
        if (dec->bits_per_sample == 24 && !dec->sums_known && to_decode > APE_SEEK_DISCARD_CHUNK) {
            to_decode = APE_SEEK_DISCARD_CHUNK;
        }

        float *dst = interleaved_out + (size_t)frames_written * (size_t)dec->channels;
        SKCodecError err = ape_decode_blocks(dec, dst, to_decode, false);
        if (err != SK_CODEC_OK) {
            set_err(out_err, err);
            return -1;
        }
        frames_written += (int64_t)to_decode;
    }

    set_err(out_err, SK_CODEC_OK);
    return frames_written;
}

SKCodecError sk_ape_seek(SKAPEDecoder *dec, int64_t target_frame) {
    if (dec == NULL || target_frame < 0 || target_frame > dec->total_pcm_frames) {
        return SK_CODEC_ERR_INVALID_ARG;
    }

    if (target_frame >= dec->readable_pcm_frames) {
        dec->current_pcm_frame = dec->readable_pcm_frames;
        dec->frame_active = false;
        return SK_CODEC_OK;
    }

    uint32_t ape_frame_idx = (uint32_t)((uint64_t)target_frame / (uint64_t)dec->blocks_per_frame);
    uint32_t intra_offset = (uint32_t)((uint64_t)target_frame % (uint64_t)dec->blocks_per_frame);

    dec->damaged_in_a_row = 0;
    SKCodecError err = ape_enter_frame(dec, ape_frame_idx);
    if (err != SK_CODEC_OK) {
        dec->frame_active = false;
        return (err == SK_CODEC_ERR_IO) ? SK_CODEC_ERR_SEEK : err;
    }

    dec->current_pcm_frame = (int64_t)ape_frame_idx * (int64_t)dec->blocks_per_frame;

    uint32_t remaining = intra_offset;
    while (remaining > 0U) {
        uint32_t chunk = (remaining > APE_SEEK_DISCARD_CHUNK) ? APE_SEEK_DISCARD_CHUNK : remaining;
        err = ape_decode_blocks(dec, NULL, chunk, true);
        if (err != SK_CODEC_OK) {
            dec->frame_active = false;
            return err;
        }
        remaining -= chunk;
    }

    return SK_CODEC_OK;
}

int64_t sk_ape_damaged_places(const SKAPEDecoder *dec) {
    return dec != NULL ? dec->damaged_places : 0;
}

void sk_ape_close(SKAPEDecoder *dec) {
    if (dec == NULL) {
        return;
    }
    if (dec->fp != NULL) {
        fclose(dec->fp);
    }
    free(dec->seektable);
    free(dec->frame_buf);
    for (int ch = 0; ch < 2; ch++) {
        for (int s = 0; s < APE_MAX_NN_STAGES; s++) {
            nn_free(&dec->nn[ch][s]);
        }
    }
    ape_snapshot_free(dec->snapshot);
    free(dec);
}
