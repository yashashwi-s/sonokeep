/*
 * sk_vorbis.c — Self-contained C11 Ogg Vorbis I decoder (RFC 3533 + Vorbis I Spec)
 *
 * SPDX-License-Identifier: Apache-2.0
 *
 * Pure C11 + libc/libm, zero external dependencies, zero mutable global state.
 */

#define _POSIX_C_SOURCE 200809L

#include "CSonoKeepCodecs.h"

#include <limits.h>
#include <math.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

/* ============================================================================
 * Constants & Safety Caps
 * ============================================================================ */

#define SK_PI   3.14159265358979323846264338327950288
#define SK_LN10 2.30258509299404568401799145468436421

#define SK_VORBIS_MAX_CHANNELS       64
#define SK_VORBIS_MAX_SAMPLE_RATE    1000000
#define SK_VORBIS_MIN_BLOCKSIZE      64
#define SK_VORBIS_MAX_BLOCKSIZE      8192
#define SK_VORBIS_MAX_HEADER_PACKET  (16U * 1024U * 1024U)
#define SK_VORBIS_MAX_AUDIO_PACKET   (4U * 1024U * 1024U)
#define SK_VORBIS_MAX_CB_ENTRIES     (1U << 20)
#define SK_VORBIS_MAX_CB_LOOKUP2     (1U << 20)
#define SK_VORBIS_MAX_PAGES          2000000U
#define SK_VORBIS_MAX_FLOOR1_VALUES  65
#define SK_VORBIS_FAST_HUFF_BITS     10
#define SK_VORBIS_FAST_HUFF_SIZE     (1 << SK_VORBIS_FAST_HUFF_BITS)

/* ============================================================================
 * Utility Helpers
 * ============================================================================ */

static int sk_ilog(int32_t x) {
    int ret = 0;
    while (x > 0) {
        ret++;
        x >>= 1;
    }
    return ret;
}

static uint32_t sk_read_u32_le(const uint8_t *p) {
    return (uint32_t)p[0] |
           ((uint32_t)p[1] << 8) |
           ((uint32_t)p[2] << 16) |
           ((uint32_t)p[3] << 24);
}

static uint64_t sk_read_u64_le(const uint8_t *p) {
    return (uint64_t)sk_read_u32_le(p) |
           ((uint64_t)sk_read_u32_le(p + 4) << 32);
}

static float sk_float32_unpack(uint32_t x) {
    double mantissa = (double)(x & 0x1FFFFFU);
    uint32_t sign = x & 0x80000000U;
    int32_t exponent = (int32_t)((x & 0x7FE00000U) >> 21);
    if (sign != 0U) {
        mantissa = -mantissa;
    }
    return (float)ldexp(mantissa, exponent - 788);
}

static uint32_t sk_bit_reverse(uint32_t code, int len) {
    uint32_t rev = 0;
    for (int i = 0; i < len; i++) {
        rev = (rev << 1) | (code & 1U);
        code >>= 1;
    }
    return rev;
}

static uint32_t sk_lookup1_values(uint32_t entries, uint32_t dimensions) {
    if (dimensions == 0U || entries == 0U) {
        return 0U;
    }
    if (dimensions == 1U) {
        return entries;
    }
    uint32_t r = (uint32_t)floor(pow((double)entries, 1.0 / (double)dimensions));
    if (r == 0U) {
        r = 1U;
    }
    for (;;) {
        uint64_t acc = 1;
        bool overflow = false;
        uint64_t next = (uint64_t)r + 1ULL;
        for (uint32_t i = 0; i < dimensions; i++) {
            if (acc > (uint64_t)entries / next) {
                overflow = true;
                break;
            }
            acc *= next;
        }
        if (overflow || acc > (uint64_t)entries) {
            break;
        }
        r++;
    }
    while (r > 0U) {
        uint64_t acc = 1;
        bool overflow = false;
        for (uint32_t i = 0; i < dimensions; i++) {
            if (acc > (uint64_t)entries / (uint64_t)r) {
                overflow = true;
                break;
            }
            acc *= (uint64_t)r;
        }
        if (!overflow && acc <= (uint64_t)entries) {
            break;
        }
        r--;
    }
    return r;
}

static double sk_bark(double f) {
    return 13.1 * atan(0.00074 * f) +
           2.24 * atan(0.0000000185 * f * f) +
           0.0001 * f;
}

/* ============================================================================
 * LSB-First Bitstream Reader
 * ============================================================================ */

typedef struct {
    const uint8_t *data;
    size_t size;
    size_t byte_pos;
    uint64_t bit_buf;
    int bit_count;
    bool eof;
} SKBitReader;

static void sk_br_init(SKBitReader *br, const uint8_t *data, size_t size) {
    br->data = data;
    br->size = size;
    br->byte_pos = 0;
    br->bit_buf = 0;
    br->bit_count = 0;
    br->eof = false;
}

static void sk_br_fill(SKBitReader *br) {
    while (br->bit_count <= 56 && br->byte_pos < br->size) {
        br->bit_buf |= ((uint64_t)br->data[br->byte_pos++]) << br->bit_count;
        br->bit_count += 8;
    }
}

static size_t sk_br_bits_left(const SKBitReader *br) {
    if (br->eof) {
        return 0;
    }
    size_t rem_bytes = (br->byte_pos <= br->size) ? (br->size - br->byte_pos) : 0;
    return (size_t)br->bit_count + rem_bytes * 8U;
}

static uint32_t sk_br_read(SKBitReader *br, int n) {
    if (n <= 0) {
        return 0U;
    }
    if (n > 32) {
        br->eof = true;
        return 0U;
    }
    sk_br_fill(br);
    if (br->bit_count < n) {
        br->bit_count = 0;
        br->bit_buf = 0;
        br->byte_pos = br->size;
        br->eof = true;
        return 0U;
    }
    uint32_t val;
    if (n == 32) {
        val = (uint32_t)(br->bit_buf & 0xFFFFFFFFULL);
    } else {
        val = (uint32_t)(br->bit_buf & ((1ULL << n) - 1ULL));
    }
    br->bit_buf >>= n;
    br->bit_count -= n;
    return val;
}

static bool sk_br_skip_bytes(SKBitReader *br, uint64_t count) {
    if (count == 0ULL) {
        return true;
    }
    /* When byte-aligned, skip directly; otherwise read byte by byte. */
    if ((br->bit_count & 7) == 0) {
        size_t buffered_bytes = (size_t)(br->bit_count / 8);
        if (count <= buffered_bytes) {
            br->bit_buf >>= (count * 8U);
            br->bit_count -= (int)(count * 8U);
            return true;
        }
        count -= buffered_bytes;
        br->bit_buf = 0;
        br->bit_count = 0;
        if (count > (uint64_t)(br->size - br->byte_pos)) {
            br->byte_pos = br->size;
            br->eof = true;
            return false;
        }
        br->byte_pos += (size_t)count;
        return true;
    }
    for (uint64_t i = 0; i < count; i++) {
        (void)sk_br_read(br, 8);
        if (br->eof) {
            return false;
        }
    }
    return true;
}

/* ============================================================================
 * Vorbis Data Structures
 * ============================================================================ */

typedef struct {
    int32_t child[2]; /* >= 0: child node index; < 0: -(symbol + 1); INT32_MIN: empty */
} SKHuffNode;

typedef struct {
    uint32_t dimensions;
    uint32_t entries;
    uint32_t used_entries;

    /* Fast lookup table for codes <= SK_VORBIS_FAST_HUFF_BITS */
    int32_t fast_sym[SK_VORBIS_FAST_HUFF_SIZE];
    uint8_t fast_len[SK_VORBIS_FAST_HUFF_SIZE];

    /* Binary trie fallback for codes > SK_VORBIS_FAST_HUFF_BITS (or near EOF) */
    SKHuffNode *nodes;
    uint32_t node_count;

    /* VQ lookup */
    uint8_t lookup_type;
    float minimum_value;
    float delta_value;
    uint8_t sequence_p;
    uint32_t lookup_values;
    uint16_t *multiplicands;
} SKCodebook;

typedef struct {
    uint8_t order;
    uint16_t rate;
    uint16_t bark_map_size;
    uint8_t amplitude_bits;
    uint8_t amplitude_offset;
    uint8_t number_of_books;
    uint8_t book_list[16];
    int32_t *bark_map[2]; /* precomputed for blocksize_0 and blocksize_1 */
} SKFloor0;

typedef struct {
    uint8_t partitions;
    uint8_t partition_class_list[32];
    uint8_t maximum_class;
    uint8_t class_dimensions[16];
    uint8_t class_subclasses[16];
    uint8_t class_masterbooks[16];
    int16_t subclass_books[16][8];
    uint8_t multiplier;
    uint8_t rangebits;
    uint16_t values;
    uint16_t x_list[SK_VORBIS_MAX_FLOOR1_VALUES];
    uint8_t sorted_order[SK_VORBIS_MAX_FLOOR1_VALUES];
    uint8_t low_neighbor[SK_VORBIS_MAX_FLOOR1_VALUES];
    uint8_t high_neighbor[SK_VORBIS_MAX_FLOOR1_VALUES];
} SKFloor1;

typedef struct {
    uint16_t type;
    union {
        SKFloor0 f0;
        SKFloor1 f1;
    } u;
} SKFloor;

typedef struct {
    uint16_t type;
    uint32_t begin;
    uint32_t end;
    uint32_t partition_size;
    uint8_t classifications;
    uint8_t classbook;
    uint8_t cascade[64];
    int16_t books[64][8];
} SKResidue;

typedef struct {
    uint8_t submaps;
    uint16_t coupling_steps;
    uint8_t coupling_mag[256];
    uint8_t coupling_ang[256];
    uint8_t mux[SK_VORBIS_MAX_CHANNELS];
    uint8_t submap_floor[16];
    uint8_t submap_residue[16];
} SKMapping;

typedef struct {
    uint8_t blockflag;
    uint8_t mapping;
} SKMode;

/* Precomputed IMDCT tables for one blocksize N (M = N/4 complex FFT) */
typedef struct {
    int n;
    int m;
    int log2_m;
    float *pre_cos;   /* size M: cos(pi/(2M) * r) */
    float *pre_sin;   /* size M: sin(pi/(2M) * r) */
    float *post_cos;  /* size M: cos(pi/(2M) * (p + 0.25)) */
    float *post_sin;  /* size M: sin(pi/(2M) * (p + 0.25)) */
    float *fft_cos;   /* size M/2: cos(2*pi*k/M) */
    float *fft_sin;   /* size M/2: sin(2*pi*k/M) */
    uint16_t *bitrev; /* size M */
} SKImdctPlan;

/* Per-channel decoded floor state during packet decode */
typedef struct {
    bool nonzero;
    /* Floor 0 */
    uint32_t f0_amplitude;
    float f0_coeff[256];
    /* Floor 1 */
    int32_t f1_y[SK_VORBIS_MAX_FLOOR1_VALUES];
} SKFloorPacketState;

/* Ogg page index entry */
typedef struct {
    int64_t file_offset;
    int64_t granule_pos; /* -1 if 0xFFFFFFFFFFFFFFFFULL */
    uint8_t header_type;
} SKOggPageEntry;

/* Ogg page reader / packet assembler */
typedef struct {
    uint8_t page_seg_table[255];
    uint8_t page_buf[255 * 255];
    uint8_t page_seg_count;
    uint8_t page_seg_idx;
    size_t page_data_pos;
    size_t page_data_len;
    int64_t page_granule_pos;
    int64_t page_file_offset;
    uint8_t page_header_type;
    bool has_page;
    bool stream_eos;

    /* Damaged pages: which page number comes next (-1: unknown), and whether sound is missing before the current page */
    int64_t next_sequence;
    int64_t gap;                                /* 0, or the most packets that can be missing there */

    /* Reassembled packet buffer */
    uint8_t *pkt_buf;
    size_t pkt_cap;
    size_t pkt_len;
    bool pkt_last_on_page;
    int64_t pkt_page_granule;
    uint8_t pkt_page_header_type;
    int64_t pkt_page_offset;
} SKOggState;

/* One song of a chained file: its place in the file and in the sound. */
typedef struct {
    int64_t start;
    int64_t end;
    int64_t first_frame;
    int64_t frames;
} SKVorbisPart;

struct SKVorbisDecoder {
    FILE *fp;
    int64_t file_size;
    uint32_t serial_number;

    /* Stream parameters */
    int32_t sample_rate;
    int32_t channels;
    int32_t blocksize[2];
    int64_t total_frames;
    int64_t start_granule; /* usually 0; offset if stream begins > 0 */
    int64_t first_page_trim; /* leading samples to trim from first audio page */

    /* Ogg page index */
    SKOggPageEntry *pages;
    size_t page_count;
    size_t page_cap;
    size_t first_audio_page_idx;

    /* Ogg runtime demuxer state */
    SKOggState ogg;

    /* Vorbis setup */
    SKCodebook *codebooks;
    int codebook_count;
    SKFloor *floors;
    int floor_count;
    SKResidue *residues;
    int residue_count;
    SKMapping *mappings;
    int mapping_count;
    SKMode *modes;
    int mode_count;

    /* Precomputed DSP tables (instance-local, zero mutable globals) */
    float floor1_db_table[256];
    SKImdctPlan imdct[2];
    /* Windows:
     * win_short: length blocksize[0]
     * win_long[prev_flag][next_flag]: length blocksize[1]
     */
    float *win_short;
    float *win_long[2][2];

    /* Scratch buffers for decoding */
    float *ch_buf[SK_VORBIS_MAX_CHANNELS];      /* size blocksize[1] each */
    float *prev_buf[SK_VORBIS_MAX_CHANNELS];    /* size blocksize[1]/2 each */
    SKFloorPacketState floor_state[SK_VORBIS_MAX_CHANNELS];
    float *imdct_re;                            /* size blocksize[1]/4 */
    float *imdct_im;                            /* size blocksize[1]/4 */
    uint8_t *res_class_buf;
    size_t res_class_cap;
    float *vq_temp;
    size_t vq_temp_cap;

    /* Overlap-add & output FIFO state */
    bool has_prev;
    int32_t prev_blocksize;
    float *pcm_fifo;                            /* interleaved: max blocksize[1] frames */
    int64_t pcm_fifo_cap_frames;
    int64_t pcm_fifo_read;
    int64_t pcm_fifo_avail;
    int64_t silence;                            /* frames of silence before the FIFO, for lost pages */

    /* Position tracking */
    int64_t current_frame;
    int64_t pending_discard;                    /* samples to discard (first page trim / seek) */
    bool first_page_trim_done;
    bool eof;
    int64_t decoded_granule;                    /* granule position behind everything decoded so far */
    int64_t gap_open;                           /* `gap` of the pages just lost, until their length is known */
    int64_t damaged_places;
    bool has_decoded;

    /* A chained file: songs one after another, each a stream of its own. NULL when there is only one. */
    SKVorbisPart *parts;
    size_t part_count;
    size_t part_index;
};

/* ============================================================================
 * Ogg CRC-32 (RFC 3533, poly 0x04C11DB7, MSB-first, init 0, no final XOR)
 * ============================================================================ */

static const uint32_t k_ogg_crc_nibble[16] = {
    0x00000000U, 0x04C11DB7U, 0x09823B6EU, 0x0D4326D9U,
    0x130476DCU, 0x17C56B6BU, 0x1A864DB2U, 0x1E475005U,
    0x2608EDB8U, 0x22C9F00FU, 0x2F8AD6D6U, 0x2B4BCB61U,
    0x350C9B64U, 0x31CD86D3U, 0x3C8EA00AU, 0x384FBDBDU
};

static uint32_t sk_ogg_crc_update(uint32_t crc, const uint8_t *data, size_t len) {
    for (size_t i = 0; i < len; i++) {
        crc ^= ((uint32_t)data[i] << 24);
        crc = (crc << 4) ^ k_ogg_crc_nibble[crc >> 28];
        crc = (crc << 4) ^ k_ogg_crc_nibble[crc >> 28];
    }
    return crc;
}

/* ============================================================================
 * Ogg Page I/O and Packet Assembly
 * ============================================================================ */

static bool sk_ogg_read_page_header_at(FILE *fp,
                                       int64_t offset,
                                       uint8_t hdr_out[27],
                                       uint8_t seg_out[255],
                                       size_t *payload_len_out,
                                       int64_t *next_offset_out) {
    if (fseeko(fp, (off_t)offset, SEEK_SET) != 0) {
        return false;
    }
    if (fread(hdr_out, 1, 27, fp) != 27) {
        return false;
    }
    if (hdr_out[0] != 'O' || hdr_out[1] != 'g' || hdr_out[2] != 'g' || hdr_out[3] != 'S') {
        return false;
    }
    if (hdr_out[4] != 0) {
        return false;
    }
    uint8_t segs = hdr_out[26];
    if (segs > 0 && fread(seg_out, 1, segs, fp) != segs) {
        return false;
    }
    size_t payload_len = 0;
    for (uint8_t i = 0; i < segs; i++) {
        payload_len += seg_out[i];
    }
    if (payload_len_out != NULL) {
        *payload_len_out = payload_len;
    }
    if (next_offset_out != NULL) {
        *next_offset_out = offset + 27 + (int64_t)segs + (int64_t)payload_len;
    }
    return true;
}

/* Whether the page at `offset` is as it was written. */
static bool sk_ogg_page_is_whole(FILE *fp, int64_t offset, int64_t file_size) {
    uint8_t hdr[27];
    uint8_t segs[255];
    size_t left = 0;
    int64_t next_off = 0;
    if (!sk_ogg_read_page_header_at(fp, offset, hdr, segs, &left, &next_off) || next_off > file_size) {
        return false;
    }
    uint32_t expected_crc = sk_read_u32_le(hdr + 22);
    hdr[22] = hdr[23] = hdr[24] = hdr[25] = 0;
    uint32_t crc = sk_ogg_crc_update(0, hdr, 27);
    crc = sk_ogg_crc_update(crc, segs, hdr[26]);
    uint8_t buf[4096];
    while (left > 0) {
        size_t chunk = left < sizeof(buf) ? left : sizeof(buf);
        if (fread(buf, 1, chunk, fp) != chunk) {
            return false;
        }
        crc = sk_ogg_crc_update(crc, buf, chunk);
        left -= chunk;
    }
    return crc == expected_crc;
}

static bool sk_ogg_find_next_page(FILE *fp, int64_t file_size, int64_t start_offset, int64_t *found_offset) {
    uint8_t buf[4096];
    int64_t pos = start_offset;
    const int64_t limit = file_size;
    /* An unfinished download can have megabytes of zeros in the middle. Places that only look like a page are rare in real
     * files, and checking them is limited. */
    int candidates_left = 512;
    while (pos + 27 <= limit) {
        size_t to_read = (size_t)((limit - pos < (int64_t)sizeof(buf)) ? (limit - pos) : (int64_t)sizeof(buf));
        if (fseeko(fp, (off_t)pos, SEEK_SET) != 0) {
            return false;
        }
        size_t got = fread(buf, 1, to_read, fp);
        if (got < 4) {
            return false;
        }
        for (size_t i = 0; i + 4 <= got; i++) {
            if (buf[i] == 'O' && buf[i + 1] == 'g' && buf[i + 2] == 'g' && buf[i + 3] == 'S') {
                int64_t cand = pos + (int64_t)i;
                if (sk_ogg_page_is_whole(fp, cand, file_size)) {
                    *found_offset = cand;
                    return true;
                }
                if (--candidates_left == 0) {
                    return false;
                }
            }
        }
        if (got < sizeof(buf)) {
            break;
        }
        pos += (int64_t)(got - 3);
    }
    return false;
}

static void sk_ogg_reset_stream_state(SKOggState *ogg) {
    ogg->page_seg_count = 0;
    ogg->page_seg_idx = 0;
    ogg->page_data_pos = 0;
    ogg->page_data_len = 0;
    ogg->page_granule_pos = -1;
    ogg->page_file_offset = 0;
    ogg->page_header_type = 0;
    ogg->has_page = false;
    ogg->stream_eos = false;
    ogg->next_sequence = -1;
    ogg->gap = 0;
    ogg->pkt_len = 0;
    ogg->pkt_last_on_page = false;
    ogg->pkt_page_granule = -1;
    ogg->pkt_page_header_type = 0;
    ogg->pkt_page_offset = 0;
}

static void sk_ogg_note_gap(SKOggState *ogg, int64_t most_packets) {
    ogg->gap += most_packets > 0 ? most_packets : 1;
}

static bool sk_ogg_load_next_page(SKVorbisDecoder *dec, bool match_serial) {
    SKOggState *ogg = &dec->ogg;
    if (ogg->stream_eos) {
        return false;
    }
    for (;;) {
        int64_t cur_off = (int64_t)ftello(dec->fp);
        if (cur_off < 0 || cur_off + 27 > dec->file_size) {
            ogg->stream_eos = true;
            return false;
        }
        uint8_t hdr[27];
        size_t payload_len = 0;
        int64_t next_off = 0;
        if (!sk_ogg_read_page_header_at(dec->fp, cur_off, hdr, ogg->page_seg_table, &payload_len, &next_off)) {
            int64_t resync_off = 0;
            if (!sk_ogg_find_next_page(dec->fp, dec->file_size, cur_off + 1, &resync_off)) {
                ogg->stream_eos = true;
                return false;
            }
            if (!sk_ogg_read_page_header_at(dec->fp, resync_off, hdr, ogg->page_seg_table, &payload_len, &next_off)) {
                ogg->stream_eos = true;
                return false;
            }
            sk_ogg_note_gap(ogg, resync_off - cur_off);
            cur_off = resync_off;
        }
        const bool fits = next_off <= dec->file_size && payload_len <= sizeof(ogg->page_buf);
        uint32_t serial = sk_read_u32_le(hdr + 14);
        if (fits && match_serial && serial != dec->serial_number) {
            if (fseeko(dec->fp, (off_t)next_off, SEEK_SET) != 0) {
                ogg->stream_eos = true;
                return false;
            }
            continue;
        }
        bool is_whole = fits && (payload_len == 0 || fread(ogg->page_buf, 1, payload_len, dec->fp) == payload_len);
        if (is_whole && dec->modes != NULL) {
            uint32_t expected_crc = sk_read_u32_le(hdr + 22);
            hdr[22] = hdr[23] = hdr[24] = hdr[25] = 0;
            uint32_t crc = sk_ogg_crc_update(0, hdr, 27);
            crc = sk_ogg_crc_update(crc, ogg->page_seg_table, hdr[26]);
            is_whole = sk_ogg_crc_update(crc, ogg->page_buf, payload_len) == expected_crc;
        }
        if (!is_whole) {
            /* Damaged sound would be loud noise, and a damaged size would lose the pages behind it as well. */
            int64_t resync_off = 0;
            if (dec->modes == NULL ||
                !sk_ogg_find_next_page(dec->fp, dec->file_size, cur_off + 1, &resync_off) ||
                fseeko(dec->fp, (off_t)resync_off, SEEK_SET) != 0) {
                ogg->stream_eos = true;
                return false;
            }
            sk_ogg_note_gap(ogg, resync_off - cur_off);
            continue;
        }
        int64_t sequence = (int64_t)sk_read_u32_le(hdr + 18);
        int64_t missing_pages = ogg->next_sequence >= 0 ? sequence - ogg->next_sequence : 0;
        if (dec->modes != NULL && missing_pages > 0 && missing_pages < 100000) {
            sk_ogg_note_gap(ogg, missing_pages * 255);
        }
        ogg->next_sequence = sequence + 1;
        ogg->page_header_type = hdr[5];
        uint64_t gp_raw = sk_read_u64_le(hdr + 6);
        ogg->page_granule_pos = (gp_raw == 0xFFFFFFFFFFFFFFFFULL) ? -1 : (int64_t)gp_raw;
        ogg->page_seg_count = hdr[26];
        ogg->page_seg_idx = 0;
        ogg->page_data_pos = 0;
        ogg->page_data_len = payload_len;
        ogg->page_file_offset = cur_off;
        ogg->has_page = true;
        return true;
    }
}

static bool sk_ogg_append_pkt_bytes(SKOggState *ogg, const uint8_t *src, size_t len, size_t max_pkt_size) {
    if (len == 0) {
        return true;
    }
    if (ogg->pkt_len > max_pkt_size || len > max_pkt_size - ogg->pkt_len) {
        return false;
    }
    size_t needed = ogg->pkt_len + len;
    if (needed > ogg->pkt_cap) {
        size_t new_cap = ogg->pkt_cap == 0 ? 4096U : ogg->pkt_cap;
        while (new_cap < needed) {
            if (new_cap > max_pkt_size / 2U) {
                new_cap = max_pkt_size;
                break;
            }
            new_cap *= 2U;
        }
        uint8_t *nb = (uint8_t *)realloc(ogg->pkt_buf, new_cap);
        if (nb == NULL) {
            return false;
        }
        ogg->pkt_buf = nb;
        ogg->pkt_cap = new_cap;
    }
    memcpy(ogg->pkt_buf + ogg->pkt_len, src, len);
    ogg->pkt_len += len;
    return true;
}

/*
 * Read next complete packet from our logical bitstream.
 * Returns:
 *   1 if a packet was read (in dec->ogg.pkt_buf, length dec->ogg.pkt_len)
 *   0 on clean EOF
 *  -1 on error (corrupt / OOM / packet too large)
 */
static int sk_ogg_next_packet(SKVorbisDecoder *dec, size_t max_pkt_size, bool skip_leading_continued) {
    SKOggState *ogg = &dec->ogg;
    ogg->pkt_len = 0;
    bool in_packet = false;

    for (;;) {
        if (!ogg->has_page || ogg->page_seg_idx >= ogg->page_seg_count) {
            if (ogg->has_page && (ogg->page_header_type & 0x04U) != 0U) {
                ogg->stream_eos = true;
                ogg->has_page = false;
                return in_packet ? -1 : 0;
            }
            if (!sk_ogg_load_next_page(dec, true)) {
                return in_packet ? -1 : 0;
            }
            if (ogg->gap > 0) {
                /* Pages are missing before this one: what is left of a packet has no beginning or no end */
                dec->gap_open += ogg->gap;
                ogg->gap = 0;
                ogg->pkt_len = 0;
                in_packet = false;
                skip_leading_continued = true;
                dec->has_prev = false;
                dec->damaged_places++;
            }
            /* If we are starting a fresh packet on a page marked continued */
            if (!in_packet && (ogg->page_header_type & 0x01U) != 0U) {
                if (skip_leading_continued) {
                    /* Discard the continued packet fragment at the start of this page */
                    while (skip_leading_continued && ogg->page_seg_idx < ogg->page_seg_count) {
                        uint8_t lacing = ogg->page_seg_table[ogg->page_seg_idx++];
                        ogg->page_data_pos += lacing;
                        skip_leading_continued = lacing == 255;
                    }
                    continue;
                }
            }
            /* If we were in the middle of a packet, next page should have continued flag */
            if (in_packet && (ogg->page_header_type & 0x01U) == 0U) {
                /* Lost continuity: drop partial packet and start fresh */
                ogg->pkt_len = 0;
                in_packet = false;
            }
            skip_leading_continued = false;
        }

        while (ogg->page_seg_idx < ogg->page_seg_count) {
            uint8_t lacing = ogg->page_seg_table[ogg->page_seg_idx++];
            if (ogg->page_data_pos + lacing > ogg->page_data_len) {
                return -1;
            }
            if (!sk_ogg_append_pkt_bytes(ogg, ogg->page_buf + ogg->page_data_pos, lacing, max_pkt_size)) {
                return -1;
            }
            ogg->page_data_pos += lacing;
            in_packet = true;

            if (lacing < 255) {
                /* Packet complete! Check if any more packets finish on this page */
                bool more_complete_on_page = false;
                for (uint8_t k = ogg->page_seg_idx; k < ogg->page_seg_count; k++) {
                    if (ogg->page_seg_table[k] < 255) {
                        more_complete_on_page = true;
                        break;
                    }
                }
                ogg->pkt_last_on_page = !more_complete_on_page;
                ogg->pkt_page_granule = ogg->page_granule_pos;
                ogg->pkt_page_header_type = ogg->page_header_type;
                ogg->pkt_page_offset = ogg->page_file_offset;
                if (ogg->page_seg_idx >= ogg->page_seg_count && (ogg->page_header_type & 0x04U) != 0U) {
                    ogg->stream_eos = true;
                }
                return 1;
            }
        }
    }
}

/* ============================================================================
 * Codebook Parsing & Huffman Decoding
 * ============================================================================ */

static void sk_codebook_free(SKCodebook *cb) {
    free(cb->nodes);
    free(cb->multiplicands);
    memset(cb, 0, sizeof(*cb));
}

static bool sk_codebook_build_huffman(SKCodebook *cb, const uint8_t *lengths) {
    memset(cb->fast_sym, 0, sizeof(cb->fast_sym));
    memset(cb->fast_len, 0, sizeof(cb->fast_len));

    uint32_t used = 0;
    uint32_t single_sym = 0;
    uint8_t single_len = 0;
    for (uint32_t i = 0; i < cb->entries; i++) {
        if (lengths[i] > 0) {
            used++;
            single_sym = i;
            single_len = lengths[i];
        }
    }
    cb->used_entries = used;
    if (used == 0U) {
        return true;
    }

    /* Special case: single-entry codebook (Vorbis I spec errata allows length == 1) */
    if (used == 1U) {
        if (single_len != 1U) {
            return false;
        }
        cb->nodes = (SKHuffNode *)malloc(sizeof(SKHuffNode));
        if (cb->nodes == NULL) {
            return false;
        }
        cb->node_count = 1;
        cb->nodes[0].child[0] = -(int32_t)(single_sym + 1U);
        cb->nodes[0].child[1] = INT32_MIN;
        for (int k = 0; k < SK_VORBIS_FAST_HUFF_SIZE; k += 2) {
            cb->fast_sym[k] = (int32_t)single_sym;
            cb->fast_len[k] = 1;
        }
        return true;
    }

    /* Allocate binary trie: at most 2 * used - 1 internal/leaf nodes (actually internal <= used - 1,
     * plus leaves stored negatively in parent child pointers, so internal nodes <= used + 32). */
    uint32_t max_nodes = used + 64U;
    cb->nodes = (SKHuffNode *)malloc((size_t)max_nodes * sizeof(SKHuffNode));
    if (cb->nodes == NULL) {
        return false;
    }
    cb->node_count = 1;
    cb->nodes[0].child[0] = INT32_MIN;
    cb->nodes[0].child[1] = INT32_MIN;

    /* Canonical leftmost prefix assignment using marker[0..32] */
    uint64_t marker[33];
    marker[0] = 1ULL;
    for (int d = 1; d <= 32; d++) {
        marker[d] = 0ULL;
    }

    uint64_t kraft_sum = 0ULL;

    for (uint32_t i = 0; i < cb->entries; i++) {
        int L = (int)lengths[i];
        if (L == 0) {
            continue;
        }
        if (L > 32) {
            return false;
        }
        uint64_t code = marker[L];
        if (code >= (1ULL << L)) {
            return false; /* oversubscribed */
        }
        kraft_sum += (1ULL << (32 - L));
        if (kraft_sum > (1ULL << 32)) {
            return false;
        }

        /* Update markers at depth L and ancestors < L */
        for (int j = L; j >= 1; j--) {
            if (marker[j] != (code >> (L - j))) {
                break;
            }
            if ((marker[j] & 1ULL) != 0ULL) {
                marker[j] = marker[j - 1] << 1;
                break;
            } else {
                marker[j]++;
            }
        }
        /* Update descendant markers > L */
        for (int j = L + 1; j <= 32; j++) {
            if ((marker[j] >> (j - L)) == code) {
                marker[j] = marker[j - 1] << 1;
            } else {
                break;
            }
        }

        /* Populate fast table if L <= SK_VORBIS_FAST_HUFF_BITS */
        if (L <= SK_VORBIS_FAST_HUFF_BITS) {
            uint32_t rev = sk_bit_reverse((uint32_t)code, L);
            uint32_t step = 1U << L;
            for (uint32_t idx = rev; idx < SK_VORBIS_FAST_HUFF_SIZE; idx += step) {
                cb->fast_sym[idx] = (int32_t)i;
                cb->fast_len[idx] = (uint8_t)L;
            }
        }

        /* Insert into binary trie (MSB-first = bitstream read order) */
        int32_t node = 0;
        for (int b = L - 1; b >= 1; b--) {
            uint32_t bit = (uint32_t)((code >> b) & 1ULL);
            int32_t next = cb->nodes[node].child[bit];
            if (next == INT32_MIN) {
                if (cb->node_count >= max_nodes) {
                    uint32_t grown = max_nodes * 2U;
                    SKHuffNode *nn = (SKHuffNode *)realloc(cb->nodes, (size_t)grown * sizeof(SKHuffNode));
                    if (nn == NULL) {
                        return false;
                    }
                    cb->nodes = nn;
                    max_nodes = grown;
                }
                int32_t new_idx = (int32_t)cb->node_count++;
                cb->nodes[new_idx].child[0] = INT32_MIN;
                cb->nodes[new_idx].child[1] = INT32_MIN;
                cb->nodes[node].child[bit] = new_idx;
                node = new_idx;
            } else if (next < 0) {
                return false; /* prefix collision */
            } else {
                node = next;
            }
        }
        uint32_t last_bit = (uint32_t)(code & 1ULL);
        if (cb->nodes[node].child[last_bit] != INT32_MIN) {
            return false;
        }
        cb->nodes[node].child[last_bit] = -(int32_t)(i + 1U);
    }

    /* Check completeness (not underpopulated) */
    if (kraft_sum != (1ULL << 32)) {
        return false;
    }

    return true;
}

static bool sk_codebook_parse(SKBitReader *br, SKCodebook *cb) {
    memset(cb, 0, sizeof(*cb));
    uint32_t sync = sk_br_read(br, 24);
    if (br->eof || sync != 0x564342U) {
        return false;
    }
    cb->dimensions = sk_br_read(br, 16);
    cb->entries = sk_br_read(br, 24);
    if (br->eof || cb->entries > SK_VORBIS_MAX_CB_ENTRIES) {
        return false;
    }

    uint8_t *lengths = NULL;
    if (cb->entries > 0U) {
        lengths = (uint8_t *)calloc(cb->entries, sizeof(uint8_t));
        if (lengths == NULL) {
            return false;
        }
    }

    uint32_t ordered = sk_br_read(br, 1);
    if (br->eof) {
        free(lengths);
        return false;
    }

    if (ordered == 0U) {
        uint32_t sparse = sk_br_read(br, 1);
        if (br->eof) {
            free(lengths);
            return false;
        }
        for (uint32_t i = 0; i < cb->entries; i++) {
            if (sparse != 0U) {
                uint32_t flag = sk_br_read(br, 1);
                if (br->eof) {
                    free(lengths);
                    return false;
                }
                if (flag != 0U) {
                    lengths[i] = (uint8_t)(sk_br_read(br, 5) + 1U);
                } else {
                    lengths[i] = 0;
                }
            } else {
                lengths[i] = (uint8_t)(sk_br_read(br, 5) + 1U);
            }
            if (br->eof) {
                free(lengths);
                return false;
            }
        }
    } else {
        uint32_t cur_entry = 0;
        uint32_t cur_len = sk_br_read(br, 5) + 1U;
        if (br->eof) {
            free(lengths);
            return false;
        }
        while (cur_entry < cb->entries) {
            if (cur_len > 32U) {
                free(lengths);
                return false;
            }
            int bits = sk_ilog((int32_t)(cb->entries - cur_entry));
            uint32_t num = sk_br_read(br, bits);
            if (br->eof || num > cb->entries - cur_entry) {
                free(lengths);
                return false;
            }
            for (uint32_t j = 0; j < num; j++) {
                lengths[cur_entry + j] = (uint8_t)cur_len;
            }
            cur_entry += num;
            cur_len++;
        }
    }

    bool huff_ok = sk_codebook_build_huffman(cb, lengths);
    free(lengths);
    if (!huff_ok) {
        return false;
    }

    uint32_t lookup_type = sk_br_read(br, 4);
    if (br->eof || lookup_type > 2U) {
        return false;
    }
    cb->lookup_type = (uint8_t)lookup_type;

    if (lookup_type == 1U || lookup_type == 2U) {
        if (cb->dimensions == 0U) {
            return false;
        }
        cb->minimum_value = sk_float32_unpack(sk_br_read(br, 32));
        cb->delta_value = sk_float32_unpack(sk_br_read(br, 32));
        uint32_t value_bits = sk_br_read(br, 4) + 1U;
        cb->sequence_p = (uint8_t)sk_br_read(br, 1);
        if (br->eof) {
            return false;
        }
        uint64_t lookup_values = 0;
        if (lookup_type == 1U) {
            lookup_values = sk_lookup1_values(cb->entries, cb->dimensions);
        } else {
            lookup_values = (uint64_t)cb->entries * (uint64_t)cb->dimensions;
        }
        if (lookup_values > SK_VORBIS_MAX_CB_LOOKUP2) {
            return false;
        }
        /* Check remaining bits before allocating */
        if (lookup_values * (uint64_t)value_bits > (uint64_t)sk_br_bits_left(br)) {
            return false;
        }
        cb->lookup_values = (uint32_t)lookup_values;
        if (lookup_values > 0ULL) {
            cb->multiplicands = (uint16_t *)malloc((size_t)lookup_values * sizeof(uint16_t));
            if (cb->multiplicands == NULL) {
                return false;
            }
            for (uint64_t i = 0; i < lookup_values; i++) {
                cb->multiplicands[i] = (uint16_t)sk_br_read(br, (int)value_bits);
                if (br->eof) {
                    return false;
                }
            }
        }
    }

    return true;
}

static int32_t sk_codebook_decode_scalar(const SKCodebook *cb, SKBitReader *br) {
    if (cb->used_entries == 0U || cb->nodes == NULL || br->eof) {
        br->eof = true;
        return -1;
    }
    sk_br_fill(br);
    if (br->bit_count >= SK_VORBIS_FAST_HUFF_BITS) {
        uint32_t idx = (uint32_t)(br->bit_buf & (SK_VORBIS_FAST_HUFF_SIZE - 1U));
        uint8_t len = cb->fast_len[idx];
        if (len > 0U) {
            br->bit_buf >>= len;
            br->bit_count -= len;
            return cb->fast_sym[idx];
        }
    } else if (br->bit_count > 0) {
        uint32_t idx = (uint32_t)(br->bit_buf & (SK_VORBIS_FAST_HUFF_SIZE - 1U));
        uint8_t len = cb->fast_len[idx];
        if (len > 0U && (int)len <= br->bit_count) {
            br->bit_buf >>= len;
            br->bit_count -= len;
            return cb->fast_sym[idx];
        }
    }

    /* Bit-by-bit walk through binary trie */
    int32_t node = 0;
    for (;;) {
        uint32_t bit = sk_br_read(br, 1);
        if (br->eof) {
            return -1;
        }
        int32_t next = cb->nodes[node].child[bit];
        if (next == INT32_MIN) {
            br->eof = true;
            return -1;
        }
        if (next < 0) {
            return -(next + 1);
        }
        node = next;
    }
}

static bool sk_codebook_decode_vq(const SKCodebook *cb, SKBitReader *br, float *out) {
    if (cb->lookup_type == 0U || cb->dimensions == 0U || cb->multiplicands == NULL) {
        br->eof = true;
        return false;
    }
    int32_t sym = sk_codebook_decode_scalar(cb, br);
    if (sym < 0 || br->eof) {
        return false;
    }
    uint32_t offset = (uint32_t)sym;
    float last = 0.0f;

    if (cb->lookup_type == 1U) {
        if (cb->lookup_values == 0U) {
            return false;
        }
        uint32_t tmp = offset;
        for (uint32_t i = 0; i < cb->dimensions; i++) {
            uint32_t m_idx = tmp % cb->lookup_values;
            tmp /= cb->lookup_values;
            float val = (float)cb->multiplicands[m_idx] * cb->delta_value + cb->minimum_value + last;
            if (cb->sequence_p != 0U) {
                last = val;
            }
            out[i] = val;
        }
    } else {
        uint64_t base = (uint64_t)offset * (uint64_t)cb->dimensions;
        if (base + cb->dimensions > cb->lookup_values) {
            return false;
        }
        for (uint32_t i = 0; i < cb->dimensions; i++) {
            float val = (float)cb->multiplicands[base + i] * cb->delta_value + cb->minimum_value + last;
            if (cb->sequence_p != 0U) {
                last = val;
            }
            out[i] = val;
        }
    }
    return true;
}

/* ============================================================================
 * Floor 0 & Floor 1
 * ============================================================================ */

static bool sk_floor_parse(SKVorbisDecoder *dec, SKBitReader *br, SKFloor *fl) {
    memset(fl, 0, sizeof(*fl));
    uint32_t type = sk_br_read(br, 16);
    if (br->eof || type > 1U) {
        return false;
    }
    fl->type = (uint16_t)type;

    if (type == 0U) {
        SKFloor0 *f0 = &fl->u.f0;
        f0->order = (uint8_t)sk_br_read(br, 8);
        f0->rate = (uint16_t)sk_br_read(br, 16);
        f0->bark_map_size = (uint16_t)sk_br_read(br, 16);
        f0->amplitude_bits = (uint8_t)sk_br_read(br, 6);
        f0->amplitude_offset = (uint8_t)sk_br_read(br, 8);
        f0->number_of_books = (uint8_t)(sk_br_read(br, 4) + 1U);
        if (br->eof || f0->rate == 0U || f0->bark_map_size == 0U || f0->amplitude_bits > 32U) {
            return false;
        }
        for (int i = 0; i < f0->number_of_books; i++) {
            uint32_t b = sk_br_read(br, 8);
            if (br->eof || (int)b >= dec->codebook_count) {
                return false;
            }
            f0->book_list[i] = (uint8_t)b;
        }
        /* Precompute Bark maps for both block sizes */
        double bark_half_rate = sk_bark(0.5 * (double)f0->rate);
        if (bark_half_rate <= 0.0) {
            return false;
        }
        for (int bs = 0; bs < 2; bs++) {
            int n2 = dec->blocksize[bs] / 2;
            f0->bark_map[bs] = (int32_t *)malloc((size_t)(n2 + 1) * sizeof(int32_t));
            if (f0->bark_map[bs] == NULL) {
                return false;
            }
            for (int i = 0; i < n2; i++) {
                double f = ((double)f0->rate * (double)i) / (2.0 * (double)n2);
                int32_t foob = (int32_t)floor(sk_bark(f) * (double)f0->bark_map_size / bark_half_rate);
                if (foob < 0) {
                    foob = 0;
                }
                if (foob >= (int32_t)f0->bark_map_size) {
                    foob = (int32_t)f0->bark_map_size - 1;
                }
                f0->bark_map[bs][i] = foob;
            }
            f0->bark_map[bs][n2] = -1;
        }
        return true;
    } else {
        SKFloor1 *f1 = &fl->u.f1;
        f1->partitions = (uint8_t)sk_br_read(br, 5);
        int max_cls = -1;
        for (int i = 0; i < f1->partitions; i++) {
            f1->partition_class_list[i] = (uint8_t)sk_br_read(br, 4);
            if ((int)f1->partition_class_list[i] > max_cls) {
                max_cls = (int)f1->partition_class_list[i];
            }
        }
        if (br->eof) {
            return false;
        }
        f1->maximum_class = (max_cls < 0) ? 0 : (uint8_t)max_cls;
        for (int i = 0; i <= max_cls; i++) {
            f1->class_dimensions[i] = (uint8_t)(sk_br_read(br, 3) + 1U);
            f1->class_subclasses[i] = (uint8_t)sk_br_read(br, 2);
            if (f1->class_subclasses[i] != 0U) {
                uint32_t mb = sk_br_read(br, 8);
                if (br->eof || (int)mb >= dec->codebook_count) {
                    return false;
                }
                f1->class_masterbooks[i] = (uint8_t)mb;
            }
            int sub_cnt = 1 << f1->class_subclasses[i];
            for (int j = 0; j < sub_cnt; j++) {
                int32_t sb = (int32_t)sk_br_read(br, 8) - 1;
                if (br->eof || sb >= dec->codebook_count) {
                    return false;
                }
                f1->subclass_books[i][j] = (int16_t)sb;
            }
        }
        f1->multiplier = (uint8_t)(sk_br_read(br, 2) + 1U);
        f1->rangebits = (uint8_t)sk_br_read(br, 4);
        if (br->eof) {
            return false;
        }
        f1->x_list[0] = 0;
        f1->x_list[1] = (uint16_t)(1U << f1->rangebits);
        uint16_t values = 2;
        for (int i = 0; i < f1->partitions; i++) {
            uint8_t cls = f1->partition_class_list[i];
            for (int j = 0; j < f1->class_dimensions[cls]; j++) {
                if (values >= SK_VORBIS_MAX_FLOOR1_VALUES) {
                    return false;
                }
                f1->x_list[values++] = (uint16_t)sk_br_read(br, f1->rangebits);
                if (br->eof) {
                    return false;
                }
            }
        }
        f1->values = values;

        /* Verify all X values are strictly unique and build sorted order */
        for (uint16_t i = 0; i < values; i++) {
            f1->sorted_order[i] = (uint8_t)i;
            for (uint16_t j = 0; j < i; j++) {
                if (f1->x_list[i] == f1->x_list[j]) {
                    return false;
                }
            }
        }
        for (uint16_t i = 1; i < values; i++) {
            uint8_t key = f1->sorted_order[i];
            uint16_t key_x = f1->x_list[key];
            int j = (int)i - 1;
            while (j >= 0 && f1->x_list[f1->sorted_order[j]] > key_x) {
                f1->sorted_order[j + 1] = f1->sorted_order[j];
                j--;
            }
            f1->sorted_order[j + 1] = key;
        }

        /* Precompute low_neighbor and high_neighbor */
        for (uint16_t i = 2; i < values; i++) {
            uint16_t xi = f1->x_list[i];
            int best_lo = -1;
            int best_hi = -1;
            for (uint16_t j = 0; j < i; j++) {
                uint16_t xj = f1->x_list[j];
                if (xj < xi) {
                    if (best_lo < 0 || xj > f1->x_list[best_lo]) {
                        best_lo = (int)j;
                    }
                } else if (xj > xi) {
                    if (best_hi < 0 || xj < f1->x_list[best_hi]) {
                        best_hi = (int)j;
                    }
                }
            }
            if (best_lo < 0 || best_hi < 0) {
                return false;
            }
            f1->low_neighbor[i] = (uint8_t)best_lo;
            f1->high_neighbor[i] = (uint8_t)best_hi;
        }
        return true;
    }
}

static void sk_floor_free(SKFloor *fl) {
    if (fl->type == 0U) {
        free(fl->u.f0.bark_map[0]);
        free(fl->u.f0.bark_map[1]);
        fl->u.f0.bark_map[0] = NULL;
        fl->u.f0.bark_map[1] = NULL;
    }
}

static void sk_floor_packet_decode(SKVorbisDecoder *dec,
                                   SKBitReader *br,
                                   const SKFloor *fl,
                                   SKFloorPacketState *st) {
    st->nonzero = false;
    if (fl->type == 0U) {
        const SKFloor0 *f0 = &fl->u.f0;
        uint32_t amp = sk_br_read(br, f0->amplitude_bits);
        if (br->eof || amp == 0U) {
            return;
        }
        uint32_t book_idx = sk_br_read(br, sk_ilog((int32_t)f0->number_of_books));
        if (br->eof || book_idx >= f0->number_of_books) {
            return;
        }
        const SKCodebook *cb = &dec->codebooks[f0->book_list[book_idx]];
        if (cb->dimensions == 0U || cb->lookup_type == 0U) {
            return;
        }
        if (cb->dimensions > dec->vq_temp_cap) {
            return;
        }
        float last = 0.0f;
        int count = 0;
        while (count < (int)f0->order) {
            if (!sk_codebook_decode_vq(cb, br, dec->vq_temp)) {
                return;
            }
            for (uint32_t j = 0; j < cb->dimensions && count < (int)f0->order; j++) {
                st->f0_coeff[count++] = dec->vq_temp[j] + last;
            }
            last = st->f0_coeff[count - 1];
        }
        st->f0_amplitude = amp;
        st->nonzero = true;
    } else {
        const SKFloor1 *f1 = &fl->u.f1;
        uint32_t nonzero = sk_br_read(br, 1);
        if (br->eof || nonzero == 0U) {
            return;
        }
        static const int range_table[4] = { 256, 128, 86, 64 };
        int range = range_table[f1->multiplier - 1];
        int rbits = sk_ilog(range - 1);
        st->f1_y[0] = (int32_t)sk_br_read(br, rbits);
        st->f1_y[1] = (int32_t)sk_br_read(br, rbits);
        if (br->eof) {
            return;
        }
        int offset = 2;
        for (int i = 0; i < f1->partitions; i++) {
            uint8_t cls = f1->partition_class_list[i];
            int cdim = f1->class_dimensions[cls];
            int cbits = f1->class_subclasses[cls];
            int csub = (1 << cbits) - 1;
            int32_t cval = 0;
            if (cbits > 0) {
                cval = sk_codebook_decode_scalar(&dec->codebooks[f1->class_masterbooks[cls]], br);
                if (cval < 0 || br->eof) {
                    return;
                }
            }
            for (int j = 0; j < cdim; j++) {
                int16_t book = f1->subclass_books[cls][cval & csub];
                cval >>= cbits;
                if (book >= 0) {
                    int32_t val = sk_codebook_decode_scalar(&dec->codebooks[book], br);
                    if (val < 0 || br->eof) {
                        return;
                    }
                    st->f1_y[offset + j] = val;
                } else {
                    st->f1_y[offset + j] = 0;
                }
            }
            offset += cdim;
        }
        st->nonzero = true;
    }
}

static int64_t sk_render_point(int x0, int64_t y0, int x1, int64_t y1, int x) {
    int64_t dy = y1 - y0;
    int64_t adx = (int64_t)x1 - (int64_t)x0;
    if (adx == 0) {
        return y0;
    }
    int64_t ady = dy < 0 ? -dy : dy;
    int64_t err = ady * ((int64_t)x - (int64_t)x0);
    int64_t off = err / adx;
    return (dy < 0) ? (y0 - off) : (y0 + off);
}

static void sk_render_line(int x0, int64_t y0, int x1, int64_t y1, float *v, int limit, const float db_table[256]) {
    int64_t dy = y1 - y0;
    int64_t adx = (int64_t)x1 - (int64_t)x0;
    if (adx <= 0) {
        return;
    }
    int64_t ady = dy < 0 ? -dy : dy;
    int64_t base = dy / adx;
    int64_t sy = (dy < 0) ? (base - 1) : (base + 1);
    int x = x0;
    int64_t y = y0;
    int64_t err = 0;
    ady -= (base < 0 ? -base : base) * adx;

    int yc = y < 0 ? 0 : (y > 255 ? 255 : (int)y);
    if (x >= 0 && x < limit) {
        v[x] *= db_table[yc];
    }
    while (++x < x1 && x < limit) {
        err += ady;
        if (err >= adx) {
            err -= adx;
            y += sy;
        } else {
            y += base;
        }
        yc = y < 0 ? 0 : (y > 255 ? 255 : (int)y);
        if (x >= 0) {
            v[x] *= db_table[yc];
        }
    }
}

static void sk_floor_apply(const SKVorbisDecoder *dec,
                           const SKFloor *fl,
                           const SKFloorPacketState *st,
                           int blockflag,
                           float *out) {
    int n2 = dec->blocksize[blockflag] / 2;
    if (!st->nonzero) {
        memset(out, 0, (size_t)n2 * sizeof(float));
        return;
    }

    if (fl->type == 0U) {
        const SKFloor0 *f0 = &fl->u.f0;
        const int32_t *map = f0->bark_map[blockflag];
        double cos_coeff[256];
        for (int j = 0; j < f0->order; j++) {
            cos_coeff[j] = cos((double)st->f0_coeff[j]);
        }
        double amp_scale = (f0->amplitude_bits == 0U)
                               ? 0.0
                               : ((double)st->f0_amplitude * (double)f0->amplitude_offset) /
                                     (double)((1ULL << f0->amplitude_bits) - 1ULL);
        int i = 0;
        while (i < n2) {
            int32_t m = map[i];
            double omega = SK_PI * (double)m / (double)f0->bark_map_size;
            double cos_w = cos(omega);
            double p = 1.0;
            double q = 1.0;
            int order = (int)f0->order;
            if ((order & 1) != 0) {
                for (int j = 0; 2 * j + 1 < order; j++) {
                    p *= 2.0 * (cos_coeff[2 * j + 1] - cos_w);
                }
                for (int j = 0; 2 * j < order; j++) {
                    q *= 2.0 * (cos_coeff[2 * j] - cos_w);
                }
                p = p * p * (1.0 - cos_w * cos_w);
                q = q * q * 0.25;
            } else {
                for (int j = 0; 2 * j + 1 < order; j++) {
                    p *= 2.0 * (cos_coeff[2 * j + 1] - cos_w);
                }
                for (int j = 0; 2 * j < order; j++) {
                    q *= 2.0 * (cos_coeff[2 * j] - cos_w);
                }
                p = p * p * 0.5 * (1.0 - cos_w);
                q = q * q * 0.5 * (1.0 + cos_w);
            }
            double denom = sqrt(p + q);
            float lin = 0.0f;
            if (denom > 0.0) {
                double db = amp_scale / denom - (double)f0->amplitude_offset;
                lin = (float)exp(0.11512925 * db);
            }
            do {
                out[i] *= lin;
                i++;
            } while (i < n2 && map[i] == m);
        }
    } else {
        const SKFloor1 *f1 = &fl->u.f1;
        static const int range_table[4] = { 256, 128, 86, 64 };
        int64_t range = (int64_t)range_table[f1->multiplier - 1];
        int64_t final_y[SK_VORBIS_MAX_FLOOR1_VALUES];
        uint8_t step2_flag[SK_VORBIS_MAX_FLOOR1_VALUES];

        step2_flag[0] = 1;
        step2_flag[1] = 1;
        final_y[0] = (int64_t)st->f1_y[0];
        final_y[1] = (int64_t)st->f1_y[1];

        for (int i = 2; i < (int)f1->values; i++) {
            int lo = f1->low_neighbor[i];
            int hi = f1->high_neighbor[i];
            int64_t predicted = sk_render_point(f1->x_list[lo], final_y[lo], f1->x_list[hi], final_y[hi], f1->x_list[i]);
            int64_t val = (int64_t)st->f1_y[i];
            int64_t highroom = range - predicted;
            int64_t lowroom = predicted;
            int64_t room = (highroom < lowroom ? highroom : lowroom) * 2;
            if (val != 0) {
                step2_flag[lo] = 1;
                step2_flag[hi] = 1;
                step2_flag[i] = 1;
                if (val >= room) {
                    if (highroom > lowroom) {
                        final_y[i] = val - lowroom + predicted;
                    } else {
                        final_y[i] = predicted - val + highroom - 1;
                    }
                } else {
                    if ((val & 1) != 0) {
                        final_y[i] = predicted - ((val + 1) >> 1);
                    } else {
                        final_y[i] = predicted + (val >> 1);
                    }
                }
            } else {
                step2_flag[i] = 0;
                final_y[i] = predicted;
            }
        }

        int hx = 0;
        int lx = 0;
        int64_t ly = final_y[0] * (int64_t)f1->multiplier;
        for (int i = 1; i < (int)f1->values; i++) {
            int idx = f1->sorted_order[i];
            if (step2_flag[idx] != 0U) {
                int64_t hy = final_y[idx] * (int64_t)f1->multiplier;
                hx = f1->x_list[idx];
                sk_render_line(lx, ly, hx, hy, out, n2, dec->floor1_db_table);
                lx = hx;
                ly = hy;
            }
        }
        if (hx < n2) {
            sk_render_line(hx, ly, n2, ly, out, n2, dec->floor1_db_table);
        }
    }
}

/* ============================================================================
 * Residue Parsing & Decoding (Types 0, 1, 2)
 * ============================================================================ */

static bool sk_residue_parse(SKVorbisDecoder *dec, SKBitReader *br, SKResidue *res) {
    memset(res, 0, sizeof(*res));
    uint32_t type = sk_br_read(br, 16);
    if (br->eof || type > 2U) {
        return false;
    }
    res->type = (uint16_t)type;
    res->begin = sk_br_read(br, 24);
    res->end = sk_br_read(br, 24);
    res->partition_size = sk_br_read(br, 24) + 1U;
    res->classifications = (uint8_t)(sk_br_read(br, 6) + 1U);
    uint32_t cbook = sk_br_read(br, 8);
    if (br->eof || (int)cbook >= dec->codebook_count || res->end < res->begin) {
        return false;
    }
    res->classbook = (uint8_t)cbook;
    if (dec->codebooks[res->classbook].dimensions == 0U) {
        return false;
    }

    for (int i = 0; i < res->classifications; i++) {
        uint32_t low = sk_br_read(br, 3);
        uint32_t high = 0U;
        if (sk_br_read(br, 1) != 0U) {
            high = sk_br_read(br, 5);
        }
        if (br->eof) {
            return false;
        }
        res->cascade[i] = (uint8_t)((high << 3) | low);
    }

    for (int i = 0; i < res->classifications; i++) {
        for (int j = 0; j < 8; j++) {
            if (((res->cascade[i] >> j) & 1U) != 0U) {
                uint32_t b = sk_br_read(br, 8);
                if (br->eof || (int)b >= dec->codebook_count) {
                    return false;
                }
                res->books[i][j] = (int16_t)b;
            } else {
                res->books[i][j] = -1;
            }
        }
    }
    return true;
}

static bool sk_residue_decode(SKVorbisDecoder *dec,
                              SKBitReader *br,
                              const SKResidue *res,
                              int n2,
                              int ch,
                              const int *ch_indices,
                              const bool *do_not_decode) {
    if (ch <= 0 || n2 <= 0) {
        return true;
    }
    bool all_skip = true;
    for (int j = 0; j < ch; j++) {
        if (!do_not_decode[j]) {
            all_skip = false;
            break;
        }
    }
    if (all_skip) {
        return true;
    }

    uint32_t actual_size = (res->type == 2U) ? (uint32_t)(n2 * ch) : (uint32_t)n2;
    uint32_t limit_begin = (res->begin < actual_size) ? res->begin : actual_size;
    uint32_t limit_end = (res->end < actual_size) ? res->end : actual_size;
    if (limit_begin >= limit_end) {
        return true;
    }

    uint32_t n_to_read = limit_end - limit_begin;
    uint32_t parts_to_read = n_to_read / res->partition_size;
    if (parts_to_read == 0U) {
        return true;
    }

    int eff_ch = (res->type == 2U) ? 1 : ch;
    size_t cls_needed = (size_t)eff_ch * (size_t)parts_to_read;
    if (cls_needed > dec->res_class_cap) {
        uint8_t *nb = (uint8_t *)realloc(dec->res_class_buf, cls_needed);
        if (nb == NULL) {
            return false;
        }
        dec->res_class_buf = nb;
        dec->res_class_cap = cls_needed;
    }

    const SKCodebook *class_cb = &dec->codebooks[res->classbook];
    uint32_t classwords = class_cb->dimensions;
    if (classwords == 0U) {
        return false;
    }

    for (int pass = 0; pass < 8; pass++) {
        uint32_t pcount = 0;
        while (pcount < parts_to_read) {
            if (pass == 0) {
                for (int j = 0; j < eff_ch; j++) {
                    if (res->type != 2U && do_not_decode[j]) {
                        continue;
                    }
                    int32_t temp = sk_codebook_decode_scalar(class_cb, br);
                    if (temp < 0 || br->eof) {
                        return true; /* End of packet stops residue decode */
                    }
                    uint8_t *row = dec->res_class_buf + (size_t)j * (size_t)parts_to_read;
                    for (int i = (int)classwords - 1; i >= 0; i--) {
                        uint32_t idx = pcount + (uint32_t)i;
                        if (idx < parts_to_read) {
                            row[idx] = (uint8_t)(temp % res->classifications);
                        }
                        temp /= res->classifications;
                    }
                }
            }

            for (uint32_t i = 0; i < classwords && pcount < parts_to_read; i++, pcount++) {
                for (int j = 0; j < eff_ch; j++) {
                    if (res->type != 2U && do_not_decode[j]) {
                        continue;
                    }
                    uint8_t vqclass = dec->res_class_buf[(size_t)j * (size_t)parts_to_read + pcount];
                    if (vqclass >= res->classifications) {
                        return false;
                    }
                    int16_t vqbook = res->books[vqclass][pass];
                    if (vqbook < 0) {
                        continue;
                    }
                    const SKCodebook *cb = &dec->codebooks[vqbook];
                    if (cb->dimensions == 0U || cb->lookup_type == 0U || cb->dimensions > dec->vq_temp_cap) {
                        return false;
                    }
                    uint32_t offset = limit_begin + pcount * res->partition_size;

                    if (res->type == 0U) {
                        float *vec = dec->ch_buf[ch_indices[j]];
                        uint32_t step = res->partition_size / cb->dimensions;
                        for (uint32_t s = 0; s < step; s++) {
                            if (!sk_codebook_decode_vq(cb, br, dec->vq_temp)) {
                                return true;
                            }
                            for (uint32_t d = 0; d < cb->dimensions; d++) {
                                uint32_t pos = offset + s + d * step;
                                if (pos < (uint32_t)n2) {
                                    vec[pos] += dec->vq_temp[d];
                                }
                            }
                        }
                    } else if (res->type == 1U) {
                        float *vec = dec->ch_buf[ch_indices[j]];
                        uint32_t k = 0;
                        while (k < res->partition_size) {
                            if (!sk_codebook_decode_vq(cb, br, dec->vq_temp)) {
                                return true;
                            }
                            for (uint32_t d = 0; d < cb->dimensions && k < res->partition_size; d++, k++) {
                                uint32_t pos = offset + k;
                                if (pos < (uint32_t)n2) {
                                    vec[pos] += dec->vq_temp[d];
                                }
                            }
                        }
                    } else {
                        /* Type 2: interleaved across all ch channels */
                        uint32_t k = 0;
                        while (k < res->partition_size) {
                            if (!sk_codebook_decode_vq(cb, br, dec->vq_temp)) {
                                return true;
                            }
                            for (uint32_t d = 0; d < cb->dimensions && k < res->partition_size; d++, k++) {
                                uint32_t pos = offset + k;
                                uint32_t c = pos % (uint32_t)ch;
                                uint32_t s = pos / (uint32_t)ch;
                                if (s < (uint32_t)n2) {
                                    dec->ch_buf[ch_indices[c]][s] += dec->vq_temp[d];
                                }
                            }
                        }
                    }
                }
            }
        }
    }
    return true;
}

/* ============================================================================
 * Fast O(N log N) IMDCT & Vorbis Windowing
 * ============================================================================ */

static void sk_imdct_plan_free(SKImdctPlan *plan) {
    free(plan->pre_cos);
    free(plan->pre_sin);
    free(plan->post_cos);
    free(plan->post_sin);
    free(plan->fft_cos);
    free(plan->fft_sin);
    free(plan->bitrev);
    memset(plan, 0, sizeof(*plan));
}

static bool sk_imdct_plan_init(SKImdctPlan *plan, int n) {
    memset(plan, 0, sizeof(*plan));
    int m = n / 4;
    if (m < 16 || (m & (m - 1)) != 0) {
        return false;
    }
    int log2_m = 0;
    while ((1 << log2_m) < m) {
        log2_m++;
    }
    plan->n = n;
    plan->m = m;
    plan->log2_m = log2_m;

    plan->pre_cos = (float *)malloc((size_t)m * sizeof(float));
    plan->pre_sin = (float *)malloc((size_t)m * sizeof(float));
    plan->post_cos = (float *)malloc((size_t)m * sizeof(float));
    plan->post_sin = (float *)malloc((size_t)m * sizeof(float));
    plan->fft_cos = (float *)malloc((size_t)(m / 2) * sizeof(float));
    plan->fft_sin = (float *)malloc((size_t)(m / 2) * sizeof(float));
    plan->bitrev = (uint16_t *)malloc((size_t)m * sizeof(uint16_t));

    if (!plan->pre_cos || !plan->pre_sin || !plan->post_cos || !plan->post_sin ||
        !plan->fft_cos || !plan->fft_sin || !plan->bitrev) {
        sk_imdct_plan_free(plan);
        return false;
    }

    for (int r = 0; r < m; r++) {
        double a = (SK_PI / (2.0 * (double)m)) * (double)r;
        plan->pre_cos[r] = (float)cos(a);
        plan->pre_sin[r] = (float)sin(a);

        double b = (SK_PI / (2.0 * (double)m)) * ((double)r + 0.25);
        plan->post_cos[r] = (float)cos(b);
        plan->post_sin[r] = (float)sin(b);

        uint32_t rev = sk_bit_reverse((uint32_t)r, log2_m);
        plan->bitrev[r] = (uint16_t)rev;
    }

    for (int k = 0; k < m / 2; k++) {
        double a = (2.0 * SK_PI * (double)k) / (double)m;
        plan->fft_cos[k] = (float)cos(a);
        plan->fft_sin[k] = (float)sin(a);
    }

    return true;
}

/*
 * Exact Vorbis I IMDCT:
 *   y[n] = sum_{k=0}^{N/2-1} X[k] * cos((2*pi/N) * (n + 0.5 + N/4) * (k + 0.5))
 * Computed in O(N log N) via one M = N/4 unnormalized inverse complex FFT.
 * `buf` holds X[0..N/2-1] on input and receives y[0..N-1] on output.
 */
static void sk_imdct_execute(const SKImdctPlan *plan, float *buf, float *re, float *im) {
    int m = plan->m;
    int two_m = 2 * m;

    /* 1. Pre-twiddle and bit-reverse store */
    for (int r = 0; r < m; r++) {
        float x_re = buf[2 * r];
        float x_im = -buf[two_m - 1 - 2 * r];
        float c = plan->pre_cos[r];
        float s = plan->pre_sin[r];
        uint16_t dst = plan->bitrev[r];
        re[dst] = x_re * c - x_im * s;
        im[dst] = x_re * s + x_im * c;
    }

    /* 2. Radix-2 Cooley-Tukey unnormalized inverse FFT (+i exponent) */
    for (int len = 2; len <= m; len <<= 1) {
        int half = len >> 1;
        int stride = m / len;
        for (int start = 0; start < m; start += len) {
            for (int k = 0; k < half; k++) {
                float wr = plan->fft_cos[k * stride];
                float wi = plan->fft_sin[k * stride];
                int i0 = start + k;
                int i1 = i0 + half;
                float tr = re[i1] * wr - im[i1] * wi;
                float ti = re[i1] * wi + im[i1] * wr;
                re[i1] = re[i0] - tr;
                im[i1] = im[i0] - ti;
                re[i0] += tr;
                im[i0] += ti;
            }
        }
    }

    /* 3. Post-twiddle and symmetric unpack into y[0..4M-1] */
    int half_m = m >> 1;
    int three_m = 3 * m;
    for (int p = 0; p < half_m; p++) {
        float c0 = plan->post_cos[p];
        float s0 = plan->post_sin[p];
        float f0_re = re[p] * c0 - im[p] * s0;
        float f0_im = re[p] * s0 + im[p] * c0;

        int m_even = 2 * p;
        buf[three_m + m_even] = -f0_re;
        buf[three_m - 1 - m_even] = -f0_re;
        buf[m + m_even] = -f0_im;
        buf[m - 1 - m_even] = f0_im;

        int p1 = m - 1 - p;
        float c1 = plan->post_cos[p1];
        float s1 = plan->post_sin[p1];
        float f1_re = re[p1] * c1 - im[p1] * s1;
        float f1_im = re[p1] * s1 + im[p1] * c1;

        int m_odd = 2 * p + 1;
        buf[three_m + m_odd] = -f1_im;
        buf[three_m - 1 - m_odd] = -f1_im;
        buf[m + m_odd] = -f1_re;
        buf[m - 1 - m_odd] = f1_re;
    }
}

static float *sk_vorbis_build_window(int n, int blocksize_0, int is_long, int prev_flag, int next_flag) {
    float *w = (float *)calloc((size_t)n, sizeof(float));
    if (w == NULL) {
        return NULL;
    }
    int left_start, left_end, left_n;
    int right_start, right_end, right_n;

    if (is_long != 0 && prev_flag == 0) {
        left_start = n / 4 - blocksize_0 / 4;
        left_end = n / 4 + blocksize_0 / 4;
        left_n = blocksize_0 / 2;
    } else {
        left_start = 0;
        left_end = n / 2;
        left_n = n / 2;
    }

    if (is_long != 0 && next_flag == 0) {
        right_start = (3 * n) / 4 - blocksize_0 / 4;
        right_end = (3 * n) / 4 + blocksize_0 / 4;
        right_n = blocksize_0 / 2;
    } else {
        right_start = n / 2;
        right_end = n;
        right_n = n / 2;
    }

    for (int i = left_start; i < left_end; i++) {
        double s = sin((((double)(i - left_start) + 0.5) / (double)left_n) * (SK_PI * 0.5));
        w[i] = (float)sin((SK_PI * 0.5) * s * s);
    }
    for (int i = left_end; i < right_start; i++) {
        w[i] = 1.0f;
    }
    for (int i = right_start; i < right_end; i++) {
        double s = sin((((double)(i - right_start) + 0.5) / (double)right_n) * (SK_PI * 0.5) + (SK_PI * 0.5));
        w[i] = (float)sin((SK_PI * 0.5) * s * s);
    }

    return w;
}

/* ============================================================================
 * Vorbis Header Parsing
 * ============================================================================ */

static bool sk_parse_ident_header(SKVorbisDecoder *dec, const uint8_t *pkt, size_t len) {
    if (len < 30 || pkt[0] != 1 || memcmp(pkt + 1, "vorbis", 6) != 0) {
        return false;
    }
    SKBitReader br;
    sk_br_init(&br, pkt + 7, len - 7);
    uint32_t version = sk_br_read(&br, 32);
    uint32_t channels = sk_br_read(&br, 8);
    uint32_t sample_rate = sk_br_read(&br, 32);
    (void)sk_br_read(&br, 32); /* bitrate_max */
    (void)sk_br_read(&br, 32); /* bitrate_nom */
    (void)sk_br_read(&br, 32); /* bitrate_min */
    uint32_t bs0_exp = sk_br_read(&br, 4);
    uint32_t bs1_exp = sk_br_read(&br, 4);
    uint32_t framing = sk_br_read(&br, 1);

    if (br.eof || version != 0U || framing != 1U) {
        return false;
    }
    if (channels == 0U || channels > SK_VORBIS_MAX_CHANNELS) {
        return false;
    }
    if (sample_rate == 0U || sample_rate > SK_VORBIS_MAX_SAMPLE_RATE) {
        return false;
    }
    if (bs0_exp < 6U || bs0_exp > 13U || bs1_exp < 6U || bs1_exp > 13U || bs0_exp > bs1_exp) {
        return false;
    }

    dec->channels = (int32_t)channels;
    dec->sample_rate = (int32_t)sample_rate;
    dec->blocksize[0] = 1 << bs0_exp;
    dec->blocksize[1] = 1 << bs1_exp;
    return true;
}

static bool sk_parse_comment_header(const uint8_t *pkt, size_t len) {
    if (len < 15 || pkt[0] != 3 || memcmp(pkt + 1, "vorbis", 6) != 0) {
        return false;
    }
    SKBitReader br;
    sk_br_init(&br, pkt + 7, len - 7);
    uint32_t vendor_len = sk_br_read(&br, 32);
    if (br.eof || !sk_br_skip_bytes(&br, vendor_len)) {
        return false;
    }
    uint32_t comment_count = sk_br_read(&br, 32);
    if (br.eof) {
        return false;
    }
    for (uint32_t i = 0; i < comment_count; i++) {
        uint32_t clen = sk_br_read(&br, 32);
        if (br.eof || !sk_br_skip_bytes(&br, clen)) {
            return false;
        }
    }
    uint32_t framing = sk_br_read(&br, 1);
    if (br.eof || framing != 1U) {
        return false;
    }
    return true;
}

static bool sk_parse_setup_header(SKVorbisDecoder *dec, const uint8_t *pkt, size_t len) {
    if (len < 8 || pkt[0] != 5 || memcmp(pkt + 1, "vorbis", 6) != 0) {
        return false;
    }
    SKBitReader br;
    sk_br_init(&br, pkt + 7, len - 7);

    /* 1. Codebooks */
    dec->codebook_count = (int)sk_br_read(&br, 8) + 1;
    if (br.eof) {
        return false;
    }
    dec->codebooks = (SKCodebook *)calloc((size_t)dec->codebook_count, sizeof(SKCodebook));
    if (dec->codebooks == NULL) {
        return false;
    }
    uint32_t max_cb_dim = 1U;
    for (int i = 0; i < dec->codebook_count; i++) {
        if (!sk_codebook_parse(&br, &dec->codebooks[i])) {
            return false;
        }
        if (dec->codebooks[i].dimensions > max_cb_dim) {
            max_cb_dim = dec->codebooks[i].dimensions;
        }
    }
    dec->vq_temp_cap = max_cb_dim;
    dec->vq_temp = (float *)malloc(dec->vq_temp_cap * sizeof(float));
    if (dec->vq_temp == NULL) {
        return false;
    }

    /* 2. Time domain transforms */
    int time_count = (int)sk_br_read(&br, 6) + 1;
    if (br.eof) {
        return false;
    }
    for (int i = 0; i < time_count; i++) {
        uint32_t t = sk_br_read(&br, 16);
        if (br.eof || t != 0U) {
            return false;
        }
    }

    /* 3. Floors */
    dec->floor_count = (int)sk_br_read(&br, 6) + 1;
    if (br.eof) {
        return false;
    }
    dec->floors = (SKFloor *)calloc((size_t)dec->floor_count, sizeof(SKFloor));
    if (dec->floors == NULL) {
        return false;
    }
    for (int i = 0; i < dec->floor_count; i++) {
        if (!sk_floor_parse(dec, &br, &dec->floors[i])) {
            return false;
        }
    }

    /* 4. Residues */
    dec->residue_count = (int)sk_br_read(&br, 6) + 1;
    if (br.eof) {
        return false;
    }
    dec->residues = (SKResidue *)calloc((size_t)dec->residue_count, sizeof(SKResidue));
    if (dec->residues == NULL) {
        return false;
    }
    for (int i = 0; i < dec->residue_count; i++) {
        if (!sk_residue_parse(dec, &br, &dec->residues[i])) {
            return false;
        }
    }

    /* 5. Mappings */
    dec->mapping_count = (int)sk_br_read(&br, 6) + 1;
    if (br.eof) {
        return false;
    }
    dec->mappings = (SKMapping *)calloc((size_t)dec->mapping_count, sizeof(SKMapping));
    if (dec->mappings == NULL) {
        return false;
    }
    int ch_bits = sk_ilog(dec->channels - 1);
    for (int i = 0; i < dec->mapping_count; i++) {
        SKMapping *mp = &dec->mappings[i];
        uint32_t mtype = sk_br_read(&br, 16);
        if (br.eof || mtype != 0U) {
            return false;
        }
        mp->submaps = (sk_br_read(&br, 1) != 0U) ? (uint8_t)(sk_br_read(&br, 4) + 1U) : 1U;
        if (sk_br_read(&br, 1) != 0U) {
            mp->coupling_steps = (uint16_t)(sk_br_read(&br, 8) + 1U);
            for (int j = 0; j < mp->coupling_steps; j++) {
                uint32_t mag = sk_br_read(&br, ch_bits);
                uint32_t ang = sk_br_read(&br, ch_bits);
                if (br.eof || mag == ang || (int)mag >= dec->channels || (int)ang >= dec->channels) {
                    return false;
                }
                mp->coupling_mag[j] = (uint8_t)mag;
                mp->coupling_ang[j] = (uint8_t)ang;
            }
        } else {
            mp->coupling_steps = 0;
        }
        uint32_t reserved = sk_br_read(&br, 2);
        if (br.eof || reserved != 0U) {
            return false;
        }
        if (mp->submaps > 1U) {
            for (int j = 0; j < dec->channels; j++) {
                uint32_t mux = sk_br_read(&br, 4);
                if (br.eof || mux >= mp->submaps) {
                    return false;
                }
                mp->mux[j] = (uint8_t)mux;
            }
        } else {
            memset(mp->mux, 0, sizeof(mp->mux));
        }
        for (int j = 0; j < mp->submaps; j++) {
            (void)sk_br_read(&br, 8); /* time placeholder */
            uint32_t fl = sk_br_read(&br, 8);
            uint32_t rs = sk_br_read(&br, 8);
            if (br.eof || (int)fl >= dec->floor_count || (int)rs >= dec->residue_count) {
                return false;
            }
            mp->submap_floor[j] = (uint8_t)fl;
            mp->submap_residue[j] = (uint8_t)rs;
        }
    }

    /* 6. Modes */
    dec->mode_count = (int)sk_br_read(&br, 6) + 1;
    if (br.eof) {
        return false;
    }
    dec->modes = (SKMode *)calloc((size_t)dec->mode_count, sizeof(SKMode));
    if (dec->modes == NULL) {
        return false;
    }
    for (int i = 0; i < dec->mode_count; i++) {
        uint32_t bf = sk_br_read(&br, 1);
        uint32_t wt = sk_br_read(&br, 16);
        uint32_t tt = sk_br_read(&br, 16);
        uint32_t mp = sk_br_read(&br, 8);
        if (br.eof || wt != 0U || tt != 0U || (int)mp >= dec->mapping_count) {
            return false;
        }
        dec->modes[i].blockflag = (uint8_t)bf;
        dec->modes[i].mapping = (uint8_t)mp;
    }

    /* 7. Framing bit */
    uint32_t framing = sk_br_read(&br, 1);
    if (br.eof || framing != 1U) {
        return false;
    }

    return true;
}

/* ============================================================================
 * Audio Packet Decoding & Overlap-Add
 * ============================================================================ */

static bool sk_decode_audio_packet(SKVorbisDecoder *dec, const uint8_t *pkt, size_t len, int64_t *out_frames_produced) {
    *out_frames_produced = 0;
    if (len == 0U) {
        return true; /* Empty packet: skip */
    }
    SKBitReader br;
    sk_br_init(&br, pkt, len);

    /* 1. Packet type == 0 (audio) */
    uint32_t pkt_type = sk_br_read(&br, 1);
    if (br.eof || pkt_type != 0U) {
        return false;
    }

    /* 2. Mode & window flags */
    int mode_bits = sk_ilog(dec->mode_count - 1);
    uint32_t mode_num = sk_br_read(&br, mode_bits);
    if (br.eof || (int)mode_num >= dec->mode_count) {
        return false;
    }
    const SKMode *mode = &dec->modes[mode_num];
    int blockflag = (int)mode->blockflag;
    int n = dec->blocksize[blockflag];
    int n2 = n / 2;

    int prev_flag = 0;
    int next_flag = 0;
    if (blockflag != 0) {
        prev_flag = (int)sk_br_read(&br, 1);
        next_flag = (int)sk_br_read(&br, 1);
        if (br.eof) {
            return false;
        }
    }

    const SKMapping *mp = &dec->mappings[mode->mapping];
    bool no_residue[SK_VORBIS_MAX_CHANNELS];

    /* 3. Floor decode */
    for (int ch = 0; ch < dec->channels; ch++) {
        uint8_t submap = mp->mux[ch];
        uint8_t fl_idx = mp->submap_floor[submap];
        sk_floor_packet_decode(dec, &br, &dec->floors[fl_idx], &dec->floor_state[ch]);
        no_residue[ch] = !dec->floor_state[ch].nonzero;
    }

    /* 4. Nonzero vector propagate across coupled pairs */
    for (int i = 0; i < mp->coupling_steps; i++) {
        uint8_t m = mp->coupling_mag[i];
        uint8_t a = mp->coupling_ang[i];
        if (!no_residue[m] || !no_residue[a]) {
            no_residue[m] = false;
            no_residue[a] = false;
        }
    }

    /* 5. Zero spectrum buffers & decode residues per submap */
    for (int ch = 0; ch < dec->channels; ch++) {
        memset(dec->ch_buf[ch], 0, (size_t)n2 * sizeof(float));
    }
    for (int s = 0; s < mp->submaps; s++) {
        int ch_list[SK_VORBIS_MAX_CHANNELS];
        bool skip_list[SK_VORBIS_MAX_CHANNELS];
        int sub_ch = 0;
        for (int ch = 0; ch < dec->channels; ch++) {
            if (mp->mux[ch] == s) {
                ch_list[sub_ch] = ch;
                skip_list[sub_ch] = no_residue[ch];
                sub_ch++;
            }
        }
        if (sub_ch > 0) {
            uint8_t res_idx = mp->submap_residue[s];
            if (!sk_residue_decode(dec, &br, &dec->residues[res_idx], n2, sub_ch, ch_list, skip_list)) {
                return false;
            }
        }
    }

    /* 6. Inverse polar channel coupling (in reverse order) */
    for (int i = (int)mp->coupling_steps - 1; i >= 0; i--) {
        float *mag = dec->ch_buf[mp->coupling_mag[i]];
        float *ang = dec->ch_buf[mp->coupling_ang[i]];
        for (int k = 0; k < n2; k++) {
            float m_val = mag[k];
            float a_val = ang[k];
            float new_m, new_a;
            if (m_val >= 0.0f) {
                if (a_val > 0.0f) {
                    new_m = m_val;
                    new_a = m_val - a_val;
                } else {
                    new_a = m_val;
                    new_m = m_val + a_val;
                }
            } else {
                if (a_val > 0.0f) {
                    new_m = m_val;
                    new_a = m_val + a_val;
                } else {
                    new_a = m_val;
                    new_m = m_val - a_val;
                }
            }
            mag[k] = new_m;
            ang[k] = new_a;
        }
    }

    /* 7. Dot product with floor curve, IMDCT, and windowing */
    const float *win = (blockflag == 0) ? dec->win_short : dec->win_long[prev_flag][next_flag];
    for (int ch = 0; ch < dec->channels; ch++) {
        uint8_t submap = mp->mux[ch];
        uint8_t fl_idx = mp->submap_floor[submap];
        float *buf = dec->ch_buf[ch];
        if (!dec->floor_state[ch].nonzero) {
            memset(buf, 0, (size_t)n * sizeof(float));
        } else {
            sk_floor_apply(dec, &dec->floors[fl_idx], &dec->floor_state[ch], blockflag, buf);
            sk_imdct_execute(&dec->imdct[blockflag], buf, dec->imdct_re, dec->imdct_im);
            for (int k = 0; k < n; k++) {
                buf[k] *= win[k];
            }
        }
    }

    /* 8. Overlap-add with previous block */
    if (dec->has_prev) {
        int prev_n = dec->prev_blocksize;
        int out_frames = (prev_n + n) / 4;
        int prev_half = prev_n / 2;

        /* Align previous right half [0..prev_half-1] and current left half [0..n/2-1]:
         *   prev_n == n: out[k] = prev[k] + cur[k]
         *   prev_n < n:  prev contributes to k = [0 .. prev_half-1];
         *                cur starts at cur[(n - prev_n)/4 + k] for k = [0 .. out_frames-1]
         *   prev_n > n:  prev contributes to k = [0 .. out_frames-1];
         *                cur starts at k = (prev_n - n)/4 for cur[0 .. n/2-1]
         */
        int cur_skip = (n > prev_n) ? ((n - prev_n) / 4) : 0;
        int cur_delay = (prev_n > n) ? ((prev_n - n) / 4) : 0;

        dec->pcm_fifo_read = 0;
        dec->pcm_fifo_avail = out_frames;
        int channels = dec->channels;

        for (int ch = 0; ch < channels; ch++) {
            const float *pbuf = dec->prev_buf[ch];
            const float *cbuf = dec->ch_buf[ch];
            float *dst = dec->pcm_fifo + ch;
            for (int k = 0; k < out_frames; k++) {
                float s = 0.0f;
                if (k < prev_half) {
                    s += pbuf[k];
                }
                if (k >= cur_delay) {
                    int ci = cur_skip + (k - cur_delay);
                    if (ci < n2) {
                        s += cbuf[ci];
                    }
                }
                dst[(size_t)k * (size_t)channels] = s;
            }
        }
        *out_frames_produced = out_frames;
    } else {
        dec->pcm_fifo_read = 0;
        dec->pcm_fifo_avail = 0;
        *out_frames_produced = 0;
    }

    /* Save right half of current block as overlap for next block */
    for (int ch = 0; ch < dec->channels; ch++) {
        memcpy(dec->prev_buf[ch], dec->ch_buf[ch] + n2, (size_t)n2 * sizeof(float));
    }
    dec->prev_blocksize = n;
    dec->has_prev = true;
    return true;
}

/* The block size of an audio packet by its first bytes, 0 if it is none. */
static int32_t sk_packet_blocksize(const SKVorbisDecoder *dec, const uint8_t *pkt, size_t len) {
    SKBitReader br;
    sk_br_init(&br, pkt, len);
    uint32_t type = sk_br_read(&br, 1);
    uint32_t mode = sk_br_read(&br, sk_ilog(dec->mode_count - 1));
    return (br.eof || type != 0U || (int)mode >= dec->mode_count) ? 0 : dec->blocksize[dec->modes[mode].blockflag];
}

/*
 * After lost pages, with the first whole packet behind them in the buffer: how long the missing sound was. The page says
 * where its last packet ends, and its packets say how long they are.
 */
static int64_t sk_missing_frames(SKVorbisDecoder *dec) {
    const SKOggState *ogg = &dec->ogg;
    int32_t previous = sk_packet_blocksize(dec, ogg->pkt_buf, ogg->pkt_len);
    if (previous == 0 || ogg->page_granule_pos < 0) {
        return -1;
    }
    int64_t frames = 0;
    size_t start = ogg->page_data_pos;
    size_t len = 0;
    for (unsigned int i = ogg->page_seg_idx; i < ogg->page_seg_count; i++) {
        len += ogg->page_seg_table[i];
        if (ogg->page_seg_table[i] < 255) {
            int32_t size = sk_packet_blocksize(dec, ogg->page_buf + start, len);
            if (size > 0) {
                frames += (previous + size) / 4;
                previous = size;
            }
            start += len;
            len = 0;
        }
    }
    int64_t position = ogg->page_granule_pos - frames;
    int64_t missing = position > dec->decoded_granule ? position - dec->decoded_granule : 0;
    int64_t most = dec->gap_open * (int64_t)dec->blocksize[1];
    return missing < most ? missing : most;
}

/* Decodes the next packet into the FIFO. Returns 1, 0 at the end, or -1 when the file ends in a packet. */
static int sk_decode_next(SKVorbisDecoder *dec) {
    int result = sk_ogg_next_packet(dec, SK_VORBIS_MAX_AUDIO_PACKET, false);
    if (result != 1) {
        return result;
    }
    if (dec->gap_open > 0) {
        int64_t missing = sk_missing_frames(dec);
        if (missing >= 0) {
            dec->silence = missing;
            dec->decoded_granule += missing;
            dec->gap_open = 0;
        }
    }
    int64_t produced = 0;
    if (sk_decode_audio_packet(dec, dec->ogg.pkt_buf, dec->ogg.pkt_len, &produced)) {
        dec->decoded_granule += produced;
        dec->has_decoded = true;
    }
    /* A packet that is no sound is passed over, as other players do. */
    return 1;
}

/* Lets go of up to `count` decoded frames. Returns how many there were. */
static int64_t sk_drop_frames(SKVorbisDecoder *dec, int64_t count) {
    int64_t quiet = dec->silence < count ? dec->silence : count;
    dec->silence -= quiet;
    int64_t heard = dec->pcm_fifo_avail < count - quiet ? dec->pcm_fifo_avail : count - quiet;
    dec->pcm_fifo_read += heard;
    dec->pcm_fifo_avail -= heard;
    return quiet + heard;
}

/* ============================================================================
 * Page Index Builder & Initial Granule Calibration
 * ============================================================================ */

static bool sk_append_page_index(SKVorbisDecoder *dec, int64_t offset, int64_t granule, uint8_t htype) {
    if (dec->page_count >= SK_VORBIS_MAX_PAGES) {
        return false;
    }
    if (dec->page_count >= dec->page_cap) {
        size_t new_cap = (dec->page_cap == 0) ? 256U : (dec->page_cap * 2U);
        if (new_cap > SK_VORBIS_MAX_PAGES) {
            new_cap = SK_VORBIS_MAX_PAGES;
        }
        SKOggPageEntry *np = (SKOggPageEntry *)realloc(dec->pages, new_cap * sizeof(SKOggPageEntry));
        if (np == NULL) {
            return false;
        }
        dec->pages = np;
        dec->page_cap = new_cap;
    }
    dec->pages[dec->page_count].file_offset = offset;
    dec->pages[dec->page_count].granule_pos = granule;
    dec->pages[dec->page_count].header_type = htype;
    dec->page_count++;
    return true;
}

static bool sk_build_page_index(SKVorbisDecoder *dec, int64_t start_offset) {
    int64_t off = start_offset;
    int64_t last_off = start_offset;
    uint8_t hdr[27];
    uint8_t segs[255];
    bool past_first_pages = false;
    bool ended = false;

    while (off + 27 <= dec->file_size) {
        size_t payload_len = 0;
        int64_t next_off = 0;
        if (!sk_ogg_read_page_header_at(dec->fp, off, hdr, segs, &payload_len, &next_off) || next_off > dec->file_size) {
            /* This page or the one before says a wrong size, or the file was cut off here. The next whole page is
             * searched right behind the beginning of the last one. */
            if (!sk_ogg_find_next_page(dec->fp, dec->file_size, last_off + 1, &off) ||
                !sk_ogg_read_page_header_at(dec->fp, off, hdr, segs, &payload_len, &next_off)) {
                break;
            }
        }
        last_off = off;
        uint32_t serial = sk_read_u32_le(hdr + 14);
        uint8_t htype = hdr[5];
        if ((htype & 0x06U) != 0U && past_first_pages && !sk_ogg_page_is_whole(dec->fp, off, dec->file_size)) {
            htype &= 0x01U; /* A damaged page is no beginning and no end. */
        }
        if ((htype & 0x02U) == 0U) {
            past_first_pages = true;
        } else if (past_first_pages) {
            dec->file_size = off; /* The next song of a chained file begins here. */
            break;
        }
        if (serial == dec->serial_number && !ended) {
            uint64_t gp_raw = sk_read_u64_le(hdr + 6);
            int64_t gp = (gp_raw == 0xFFFFFFFFFFFFFFFFULL) ? -1 : (int64_t)gp_raw;
            if (!sk_append_page_index(dec, off, gp, htype)) {
                return false;
            }
            ended = (htype & 0x04U) != 0U; /* EOS for this logical Vorbis bitstream */
        }
        off = next_off;
    }
    return dec->page_count > 0;
}

/*
 * Inspect the first audio page (without permanently changing stream position)
 * to compute any Vorbis leading trim (when first audio page is non-EOS and
 * granule_pos < decoded samples on that page) or non-zero start_granule.
 */
static void sk_calibrate_initial_granule(SKVorbisDecoder *dec) {
    dec->start_granule = 0;
    dec->first_page_trim = 0;
    dec->gap_open = 0;

    if (dec->first_audio_page_idx >= dec->page_count) {
        return;
    }
    int64_t audio_start_off = dec->pages[dec->first_audio_page_idx].file_offset;
    if (fseeko(dec->fp, (off_t)audio_start_off, SEEK_SET) != 0) {
        return;
    }
    sk_ogg_reset_stream_state(&dec->ogg);

    bool prev_valid = false;
    int prev_bs = 0;
    int64_t produced = 0;
    int64_t first_gp = -1;
    uint8_t first_htype = 0;

    while (sk_ogg_next_packet(dec, SK_VORBIS_MAX_AUDIO_PACKET, false) == 1) {
        if (dec->ogg.pkt_len > 0) {
            SKBitReader br;
            sk_br_init(&br, dec->ogg.pkt_buf, dec->ogg.pkt_len);
            uint32_t ptype = sk_br_read(&br, 1);
            int mbits = sk_ilog(dec->mode_count - 1);
            uint32_t mnum = sk_br_read(&br, mbits);
            if (!br.eof && ptype == 0U && (int)mnum < dec->mode_count) {
                int bs = dec->blocksize[dec->modes[mnum].blockflag];
                if (prev_valid) {
                    produced += (int64_t)(prev_bs + bs) / 4;
                }
                prev_bs = bs;
                prev_valid = true;
            }
        }
        if (dec->ogg.pkt_last_on_page && dec->ogg.pkt_page_granule >= 0) {
            first_gp = dec->ogg.pkt_page_granule;
            first_htype = dec->ogg.pkt_page_header_type;
            break;
        }
    }

    /* Non-EOS first audio page: if granule_pos < produced, trim (produced - first_gp)
     * leading samples; if granule_pos > produced, stream has a non-zero start granule. */
    if (first_gp >= 0 && (first_htype & 0x04U) == 0U) {
        if (dec->gap_open > 0 && first_gp > produced && (first_gp - produced) / dec->blocksize[1] < dec->gap_open) {
            /* The song begins with damaged pages: what they held is played as silence. */
        } else if (first_gp < produced) {
            dec->first_page_trim = produced - first_gp;
        } else if (first_gp > produced) {
            dec->start_granule = first_gp - produced;
        }
    }

    /* Rewind back to the start of audio */
    (void)fseeko(dec->fp, (off_t)audio_start_off, SEEK_SET);
    sk_ogg_reset_stream_state(&dec->ogg);
    dec->gap_open = 0;
    dec->damaged_places = 0;
}

/* ============================================================================
 * Public API Implementation
 * ============================================================================ */

/* Everything but the open file and the list of parts. */
static void sk_vorbis_free_contents(SKVorbisDecoder *dec) {
    free(dec->pages);
    free(dec->ogg.pkt_buf);
    if (dec->codebooks != NULL) {
        for (int i = 0; i < dec->codebook_count; i++) {
            sk_codebook_free(&dec->codebooks[i]);
        }
        free(dec->codebooks);
    }
    if (dec->floors != NULL) {
        for (int i = 0; i < dec->floor_count; i++) {
            sk_floor_free(&dec->floors[i]);
        }
        free(dec->floors);
    }
    free(dec->residues);
    free(dec->mappings);
    free(dec->modes);
    sk_imdct_plan_free(&dec->imdct[0]);
    sk_imdct_plan_free(&dec->imdct[1]);
    free(dec->win_short);
    for (int p = 0; p < 2; p++) {
        for (int n = 0; n < 2; n++) {
            free(dec->win_long[p][n]);
        }
    }
    for (int ch = 0; ch < SK_VORBIS_MAX_CHANNELS; ch++) {
        free(dec->ch_buf[ch]);
        free(dec->prev_buf[ch]);
    }
    free(dec->imdct_re);
    free(dec->imdct_im);
    free(dec->res_class_buf);
    free(dec->vq_temp);
    free(dec->pcm_fifo);
}

static void sk_vorbis_free_part(SKVorbisDecoder *dec) {
    sk_vorbis_free_contents(dec);
    free(dec);
}

void sk_vorbis_close(SKVorbisDecoder *dec) {
    if (dec == NULL) {
        return;
    }
    if (dec->fp != NULL) {
        fclose(dec->fp);
    }
    free(dec->parts);
    sk_vorbis_free_part(dec);
}

/* Opens the first Vorbis stream between two places of the file. The caller keeps `fp`, also when this fails. */
static SKVorbisDecoder *sk_vorbis_open_part(FILE *fp, int64_t start_offset, int64_t end_offset, SKCodecInfo *out_info, SKCodecError *out_err) {
    SKVorbisDecoder *dec = (SKVorbisDecoder *)calloc(1, sizeof(SKVorbisDecoder));
    if (dec == NULL) {
        if (out_err != NULL) {
            *out_err = SK_CODEC_ERR_OOM;
        }
        return NULL;
    }
    dec->fp = fp;
    dec->file_size = end_offset;

    /* Compute Floor 1 inverse dB table (Vorbis I Spec Section 7.2.4) */
    for (int i = 0; i < 256; i++) {
        dec->floor1_db_table[i] = (float)exp((double)(i - 255) * (140.0 / 256.0) * (SK_LN10 / 20.0));
    }

    /* Locate first BOS page containing a Vorbis identification header */
    int64_t bos_offset = 0;
    bool found_vorbis_bos = false;
    {
        int64_t scan_off = 0;
        if (!sk_ogg_find_next_page(fp, end_offset, start_offset, &scan_off)) {
            sk_vorbis_free_part(dec);
            if (out_err != NULL) {
                *out_err = SK_CODEC_ERR_FORMAT;
            }
            return NULL;
        }
        int64_t off = scan_off;
        for (int tries = 0; tries < 64 && off + 27 <= end_offset; tries++) {
            uint8_t hdr[27];
            uint8_t segs[255];
            size_t plen = 0;
            int64_t next_off = 0;
            if (!sk_ogg_read_page_header_at(fp, off, hdr, segs, &plen, &next_off) || next_off > end_offset) {
                break;
            }
            if ((hdr[5] & 0x02U) == 0U) {
                break; /* Past BOS pages */
            }
            if (plen >= 30) {
                uint8_t ident_probe[30];
                if (fread(ident_probe, 1, 30, fp) == 30 &&
                    ident_probe[0] == 1 &&
                    memcmp(ident_probe + 1, "vorbis", 6) == 0) {
                    dec->serial_number = sk_read_u32_le(hdr + 14);
                    bos_offset = off;
                    found_vorbis_bos = true;
                    break;
                }
            }
            off = next_off;
        }
    }

    if (!found_vorbis_bos) {
        sk_vorbis_free_part(dec);
        if (out_err != NULL) {
            *out_err = SK_CODEC_ERR_FORMAT;
        }
        return NULL;
    }

    /* Build Ogg page index for this logical Vorbis bitstream */
    if (!sk_build_page_index(dec, bos_offset)) {
        sk_vorbis_free_part(dec);
        if (out_err != NULL) {
            *out_err = SK_CODEC_ERR_CORRUPT;
        }
        return NULL;
    }

    /* Seek to BOS page and parse the 3 Vorbis header packets */
    if (fseeko(dec->fp, (off_t)bos_offset, SEEK_SET) != 0) {
        sk_vorbis_free_part(dec);
        if (out_err != NULL) {
            *out_err = SK_CODEC_ERR_IO;
        }
        return NULL;
    }
    sk_ogg_reset_stream_state(&dec->ogg);

    /* Packet 0: Identification header */
    if (sk_ogg_next_packet(dec, SK_VORBIS_MAX_HEADER_PACKET, false) != 1 ||
        !sk_parse_ident_header(dec, dec->ogg.pkt_buf, dec->ogg.pkt_len)) {
        sk_vorbis_free_part(dec);
        if (out_err != NULL) {
            *out_err = SK_CODEC_ERR_FORMAT;
        }
        return NULL;
    }

    /* Packet 1: Comment header */
    if (sk_ogg_next_packet(dec, SK_VORBIS_MAX_HEADER_PACKET, false) != 1 ||
        !sk_parse_comment_header(dec->ogg.pkt_buf, dec->ogg.pkt_len)) {
        sk_vorbis_free_part(dec);
        if (out_err != NULL) {
            *out_err = SK_CODEC_ERR_CORRUPT;
        }
        return NULL;
    }

    /* Packet 2: Setup header */
    if (sk_ogg_next_packet(dec, SK_VORBIS_MAX_HEADER_PACKET, false) != 1 ||
        !sk_parse_setup_header(dec, dec->ogg.pkt_buf, dec->ogg.pkt_len)) {
        sk_vorbis_free_part(dec);
        if (out_err != NULL) {
            *out_err = SK_CODEC_ERR_CORRUPT;
        }
        return NULL;
    }

    /* Record the index of the first audio page (page immediately after setup header's final page) */
    int64_t setup_end_page_off = dec->ogg.pkt_page_offset;
    dec->first_audio_page_idx = dec->page_count;
    for (size_t i = 0; i < dec->page_count; i++) {
        if (dec->pages[i].file_offset > setup_end_page_off) {
            dec->first_audio_page_idx = i;
            break;
        }
    }

    /* Initialize IMDCT plans, windows, and scratch buffers */
    if (!sk_imdct_plan_init(&dec->imdct[0], dec->blocksize[0]) ||
        !sk_imdct_plan_init(&dec->imdct[1], dec->blocksize[1])) {
        sk_vorbis_free_part(dec);
        if (out_err != NULL) {
            *out_err = SK_CODEC_ERR_OOM;
        }
        return NULL;
    }

    dec->win_short = sk_vorbis_build_window(dec->blocksize[0], dec->blocksize[0], 0, 0, 0);
    if (dec->win_short == NULL) {
        sk_vorbis_free_part(dec);
        if (out_err != NULL) {
            *out_err = SK_CODEC_ERR_OOM;
        }
        return NULL;
    }
    for (int p = 0; p < 2; p++) {
        for (int n = 0; n < 2; n++) {
            dec->win_long[p][n] = sk_vorbis_build_window(dec->blocksize[1], dec->blocksize[0], 1, p, n);
            if (dec->win_long[p][n] == NULL) {
                sk_vorbis_free_part(dec);
                if (out_err != NULL) {
                    *out_err = SK_CODEC_ERR_OOM;
                }
                return NULL;
            }
        }
    }

    for (int ch = 0; ch < dec->channels; ch++) {
        dec->ch_buf[ch] = (float *)calloc((size_t)dec->blocksize[1], sizeof(float));
        dec->prev_buf[ch] = (float *)calloc((size_t)(dec->blocksize[1] / 2), sizeof(float));
        if (dec->ch_buf[ch] == NULL || dec->prev_buf[ch] == NULL) {
            sk_vorbis_free_part(dec);
            if (out_err != NULL) {
                *out_err = SK_CODEC_ERR_OOM;
            }
            return NULL;
        }
    }

    dec->imdct_re = (float *)calloc((size_t)(dec->blocksize[1] / 4), sizeof(float));
    dec->imdct_im = (float *)calloc((size_t)(dec->blocksize[1] / 4), sizeof(float));
    dec->pcm_fifo_cap_frames = dec->blocksize[1];
    dec->pcm_fifo = (float *)calloc((size_t)dec->pcm_fifo_cap_frames * (size_t)dec->channels, sizeof(float));
    if (dec->imdct_re == NULL || dec->imdct_im == NULL || dec->pcm_fifo == NULL) {
        sk_vorbis_free_part(dec);
        if (out_err != NULL) {
            *out_err = SK_CODEC_ERR_OOM;
        }
        return NULL;
    }

    /* Calibrate first audio page leading trim / start granule */
    sk_calibrate_initial_granule(dec);

    /* Compute total_frames from final Ogg page granule_position */
    int64_t final_granule = -1;
    for (size_t i = dec->page_count; i > dec->first_audio_page_idx; i--) {
        if (dec->pages[i - 1].granule_pos >= 0) {
            if (final_granule < 0) {
                final_granule = dec->pages[i - 1].granule_pos;
            }
            /* A damaged page can name any time. */
            if (sk_ogg_page_is_whole(fp, dec->pages[i - 1].file_offset, end_offset)) {
                final_granule = dec->pages[i - 1].granule_pos;
                break;
            }
        }
    }
    if (final_granule >= dec->start_granule) {
        dec->total_frames = final_granule - dec->start_granule;
    } else {
        dec->total_frames = 0;
    }

    /* Position cleanly at the first audio page */
    dec->has_prev = false;
    dec->prev_blocksize = 0;
    dec->pcm_fifo_read = 0;
    dec->pcm_fifo_avail = 0;
    dec->current_frame = 0;
    dec->pending_discard = dec->first_page_trim;
    dec->decoded_granule = dec->start_granule - dec->first_page_trim;
    dec->first_page_trim_done = true;
    dec->eof = (dec->first_audio_page_idx >= dec->page_count || dec->total_frames == 0);

    if (!dec->eof) {
        if (fseeko(dec->fp, (off_t)dec->pages[dec->first_audio_page_idx].file_offset, SEEK_SET) != 0) {
            sk_vorbis_free_part(dec);
            if (out_err != NULL) {
                *out_err = SK_CODEC_ERR_IO;
            }
            return NULL;
        }
        sk_ogg_reset_stream_state(&dec->ogg);
    }

    if (out_info != NULL) {
        memset(out_info, 0, sizeof(*out_info));
        out_info->sample_rate = dec->sample_rate;
        out_info->channels = dec->channels;
        out_info->bit_depth = 32;
        out_info->total_frames = dec->total_frames;
        snprintf(out_info->codec_name, sizeof(out_info->codec_name), "%s", "Ogg Vorbis");
    }

    return dec;
}

/* Where the song that begins at `offset` ends: at the first page of the next one, or at the end of the file. */
static int64_t sk_ogg_end_of_song(FILE *fp, int64_t file_size, int64_t offset) {
    uint8_t hdr[27];
    uint8_t segs[255];
    bool past_first_pages = false;
    int64_t last_off = offset;
    while (offset + 27 <= file_size) {
        int64_t next_off = 0;
        if (!sk_ogg_read_page_header_at(fp, offset, hdr, segs, NULL, &next_off) || next_off > file_size) {
            if (!sk_ogg_find_next_page(fp, file_size, last_off + 1, &offset) ||
                !sk_ogg_read_page_header_at(fp, offset, hdr, segs, NULL, &next_off)) {
                break;
            }
        }
        last_off = offset;
        if ((hdr[5] & 0x02U) == 0U) {
            past_first_pages = true;
        } else if (past_first_pages && sk_ogg_page_is_whole(fp, offset, file_size)) {
            return offset;
        }
        offset = next_off;
    }
    return file_size;
}

/*
 * Lists the songs of a chained file behind the first one. Songs of another rate or channel count, and ones that cannot
 * be read, are left out of the length and of the sound.
 */
static void sk_vorbis_find_parts(SKVorbisDecoder *dec, int64_t file_size) {
    int64_t start = dec->file_size;
    size_t cap = 0;
    while (start < file_size) {
        int64_t end = sk_ogg_end_of_song(dec->fp, file_size, start);
        SKCodecInfo info;
        SKVorbisDecoder *part = sk_vorbis_open_part(dec->fp, start, end, &info, NULL);
        if (part != NULL) {
            sk_vorbis_free_part(part);
            if (info.sample_rate == dec->sample_rate && info.channels == dec->channels && info.total_frames > 0) {
                if (dec->part_count + 1 >= cap) {
                    cap = cap == 0 ? 8U : cap * 2U;
                    SKVorbisPart *np = (SKVorbisPart *)realloc(dec->parts, cap * sizeof(SKVorbisPart));
                    if (np == NULL) {
                        break;
                    }
                    dec->parts = np;
                }
                if (dec->part_count == 0) {
                    dec->parts[0] = (SKVorbisPart){ 0, dec->file_size, 0, dec->total_frames };
                    dec->part_count = 1;
                }
                SKVorbisPart last = dec->parts[dec->part_count - 1];
                int64_t next_first_frame = (last.frames > INT64_MAX - last.first_frame)
                                               ? INT64_MAX
                                               : (last.first_frame + last.frames);
                dec->parts[dec->part_count++] = (SKVorbisPart){ start, end, next_first_frame, info.total_frames };
            }
        }
        start = end;
    }
    /* Opening the others has moved the place in the file. */
    if (!dec->eof) {
        (void)fseeko(dec->fp, (off_t)dec->pages[dec->first_audio_page_idx].file_offset, SEEK_SET);
    }
}

/* Makes the decoder one for another song of a chained file, at its beginning. */
static bool sk_vorbis_enter_part(SKVorbisDecoder *dec, size_t index) {
    SKVorbisDecoder *part = sk_vorbis_open_part(dec->fp, dec->parts[index].start, dec->parts[index].end, NULL, NULL);
    if (part == NULL) {
        return false;
    }
    part->parts = dec->parts;
    part->part_count = dec->part_count;
    part->part_index = index;
    part->damaged_places = dec->damaged_places;
    sk_vorbis_free_contents(dec);
    *dec = *part;
    free(part);
    return true;
}

SKVorbisDecoder *sk_vorbis_open_file(const char *path, SKCodecInfo *out_info, SKCodecError *out_err) {
    if (out_err != NULL) {
        *out_err = SK_CODEC_OK;
    }
    if (path == NULL) {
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
    if (file_size < 58 || fseeko(fp, 0, SEEK_SET) != 0) {
        fclose(fp);
        if (out_err != NULL) {
            *out_err = SK_CODEC_ERR_FORMAT;
        }
        return NULL;
    }

    SKVorbisDecoder *dec = sk_vorbis_open_part(fp, 0, file_size, out_info, out_err);
    if (dec == NULL) {
        fclose(fp);
        return NULL;
    }
    if (dec->file_size < file_size) {
        sk_vorbis_find_parts(dec, file_size);
        if (dec->part_count > 0 && out_info != NULL) {
            SKVorbisPart last = dec->parts[dec->part_count - 1];
            out_info->total_frames = (last.frames > INT64_MAX - last.first_frame)
                                         ? INT64_MAX
                                         : (last.first_frame + last.frames);
        }
    }
    return dec;
}

static int64_t sk_vorbis_read_part(SKVorbisDecoder *dec, float *interleaved_out, int64_t max_frames, SKCodecError *out_err) {
    if (out_err != NULL) {
        *out_err = SK_CODEC_OK;
    }
    if (dec == NULL || max_frames < 0 || (max_frames > 0 && interleaved_out == NULL)) {
        if (out_err != NULL) {
            *out_err = SK_CODEC_ERR_INVALID_ARG;
        }
        return -1;
    }
    if (max_frames == 0 || dec->eof) {
        return 0;
    }

    int64_t frames_written = 0;
    int32_t channels = dec->channels;

    while (frames_written < max_frames) {
        /* Stop if we have reached total_frames (trims final page samples past final granule_pos) */
        if (dec->total_frames > 0 && dec->current_frame >= dec->total_frames) {
            dec->eof = true;
            break;
        }

        /* Drain pending discard samples from FIFO first */
        if (dec->pending_discard > 0) {
            dec->pending_discard -= sk_drop_frames(dec, dec->pending_discard);
        }

        /* Copy available PCM from FIFO to caller */
        int64_t want = max_frames - frames_written;
        if (dec->total_frames > 0 && want > dec->total_frames - dec->current_frame) {
            want = dec->total_frames - dec->current_frame;
        }
        float *out = interleaved_out + (size_t)frames_written * (size_t)channels;
        int64_t take = 0;
        if (dec->silence > 0) {
            take = (dec->silence < want) ? dec->silence : want;
            memset(out, 0, (size_t)take * (size_t)channels * sizeof(float));
        } else if (dec->pcm_fifo_avail > 0) {
            take = (dec->pcm_fifo_avail < want) ? dec->pcm_fifo_avail : want;
            memcpy(out, dec->pcm_fifo + (size_t)dec->pcm_fifo_read * (size_t)channels,
                   (size_t)take * (size_t)channels * sizeof(float));
        }
        if (take > 0) {
            (void)sk_drop_frames(dec, take);
            dec->current_frame += take;
            frames_written += take;
            continue;
        }

        /* Decode next audio packet */
        int pkt_res = sk_decode_next(dec);
        if (pkt_res <= 0) {
            dec->eof = true;
            if (frames_written == 0 && (pkt_res < 0 || !dec->has_decoded)) {
                if (out_err != NULL) {
                    *out_err = SK_CODEC_ERR_CORRUPT;
                }
                return -1;
            }
            break;
        }
    }

    return frames_written;
}

/* Puts the decoder at the beginning of a page, with nothing decoded. */
static bool sk_vorbis_go_to_page(SKVorbisDecoder *dec, size_t index) {
    if (fseeko(dec->fp, (off_t)dec->pages[index].file_offset, SEEK_SET) != 0) {
        return false;
    }
    sk_ogg_reset_stream_state(&dec->ogg);
    dec->has_prev = false;
    dec->prev_blocksize = 0;
    dec->pcm_fifo_read = 0;
    dec->pcm_fifo_avail = 0;
    dec->silence = 0;
    dec->gap_open = 0;
    dec->pending_discard = 0;
    dec->eof = false;
    return true;
}

static SKCodecError sk_vorbis_rewind(SKVorbisDecoder *dec) {
    if (!sk_vorbis_go_to_page(dec, dec->first_audio_page_idx)) {
        return SK_CODEC_ERR_IO;
    }
    dec->decoded_granule = dec->start_granule - dec->first_page_trim;
    return SK_CODEC_OK;
}

/* Decodes the packets up to the end of a page, so that the next frame is the one at its granule position. */
static SKCodecError sk_vorbis_enter_page(SKVorbisDecoder *dec, size_t anchor_idx) {
    int64_t anchor_offset = dec->pages[anchor_idx].file_offset;
    if (!sk_ogg_page_is_whole(dec->fp, anchor_offset, dec->file_size)) {
        return SK_CODEC_ERR_SEEK;
    }
    /* Walk back while header_type has continued flag (0x01) so we start on a page that begins with a fresh packet. */
    size_t start_idx = anchor_idx;
    while (start_idx > dec->first_audio_page_idx &&
           (dec->pages[start_idx].header_type & 0x01U) != 0U) {
        start_idx--;
    }
    if (!sk_vorbis_go_to_page(dec, start_idx)) {
        return SK_CODEC_ERR_IO;
    }
    bool skip_continued = (start_idx > dec->first_audio_page_idx) &&
                          ((dec->pages[start_idx].header_type & 0x01U) != 0U);
    for (;;) {
        if (sk_ogg_next_packet(dec, SK_VORBIS_MAX_AUDIO_PACKET, skip_continued) <= 0 ||
            dec->ogg.pkt_page_offset > anchor_offset) {
            return SK_CODEC_ERR_SEEK;
        }
        skip_continued = false;
        int64_t produced = 0;
        dec->has_decoded |= sk_decode_audio_packet(dec, dec->ogg.pkt_buf, dec->ogg.pkt_len, &produced);
        if (dec->ogg.pkt_page_offset == anchor_offset && dec->ogg.pkt_last_on_page) {
            break;
        }
    }
    /* What these packets gave is before the page's end */
    dec->pcm_fifo_read = 0;
    dec->pcm_fifo_avail = 0;
    dec->gap_open = 0;
    dec->decoded_granule = dec->pages[anchor_idx].granule_pos;
    return dec->has_prev ? SK_CODEC_OK : SK_CODEC_ERR_SEEK;
}

static SKCodecError sk_vorbis_seek_part(SKVorbisDecoder *dec, int64_t target_frame) {
    if (dec == NULL) {
        return SK_CODEC_ERR_INVALID_ARG;
    }
    if (target_frame < 0 || target_frame > dec->total_frames) {
        return SK_CODEC_ERR_SEEK;
    }
    if (dec->first_audio_page_idx >= dec->page_count) {
        dec->eof = true;
        dec->current_frame = dec->total_frames;
        return SK_CODEC_OK;
    }
    if (target_frame == dec->total_frames) {
        dec->eof = true;
        dec->current_frame = dec->total_frames;
        dec->pcm_fifo_read = 0;
        dec->pcm_fifo_avail = 0;
        dec->silence = 0;
        dec->pending_discard = 0;
        return SK_CODEC_OK;
    }

    int64_t target_granule = target_frame + dec->start_granule;

    /* The last non-EOS audio page whose granule_pos is valid and <= target_granule. The decoder's overlap state behind it
     * is the same as in one pass. If that page or the one it continues is damaged, one before it does. */
    size_t anchor_idx = dec->page_count; /* sentinel: none found */
    if (target_frame > 0) {
        for (size_t i = dec->first_audio_page_idx; i < dec->page_count; i++) {
            if ((dec->pages[i].header_type & 0x04U) != 0U || dec->pages[i].granule_pos > target_granule) {
                break; /* Do not anchor on EOS page (its granule may be trimmed) */
            }
            if (dec->pages[i].granule_pos >= 0) {
                anchor_idx = i;
            }
        }
    }
    SKCodecError err = SK_CODEC_ERR_SEEK;
    int64_t rem_discard = 0;
    while (anchor_idx < dec->page_count && err != SK_CODEC_OK) {
        err = sk_vorbis_enter_page(dec, anchor_idx);
        rem_discard = target_granule - dec->pages[anchor_idx].granule_pos;
        if (err == SK_CODEC_OK) {
            break;
        }
        while (anchor_idx > dec->first_audio_page_idx && dec->pages[--anchor_idx].granule_pos < 0) {
        }
        if (dec->pages[anchor_idx].granule_pos < 0 || anchor_idx == dec->first_audio_page_idx) {
            break;
        }
    }
    if (err != SK_CODEC_OK) {
        /* Restart cleanly from frame 0 */
        err = sk_vorbis_rewind(dec);
        if (err != SK_CODEC_OK) {
            return err;
        }
        rem_discard = dec->first_page_trim + target_frame;
    }

    /* Advance immediately so current_frame equals target_frame and the FIFO is ready */
    while (rem_discard > 0) {
        int64_t dropped = sk_drop_frames(dec, rem_discard);
        rem_discard -= dropped;
        if (dropped == 0 && sk_decode_next(dec) <= 0) {
            dec->eof = true;
            break;
        }
    }

    dec->current_frame = target_frame;
    return SK_CODEC_OK;
}

int64_t sk_vorbis_read_f32(SKVorbisDecoder *dec, float *interleaved_out, int64_t max_frames, SKCodecError *out_err) {
    int64_t frames = sk_vorbis_read_part(dec, interleaved_out, max_frames, out_err);
    while (frames >= 0 && frames < max_frames && dec->eof && dec->part_index + 1 < dec->part_count) {
        if (!sk_vorbis_enter_part(dec, dec->part_index + 1)) {
            if (frames == 0) {
                if (out_err != NULL) {
                    *out_err = SK_CODEC_ERR_CORRUPT;
                }
                return -1;
            }
            break;
        }
        int64_t more = sk_vorbis_read_part(dec, interleaved_out + (size_t)frames * (size_t)dec->channels, max_frames - frames, out_err);
        if (more < 0) {
            return frames > 0 ? frames : more;
        }
        frames += more;
    }
    return frames;
}

SKCodecError sk_vorbis_seek(SKVorbisDecoder *dec, int64_t target_frame) {
    if (dec == NULL || dec->part_count == 0) {
        return sk_vorbis_seek_part(dec, target_frame);
    }
    if (target_frame < 0) {
        return SK_CODEC_ERR_SEEK;
    }
    size_t index = dec->part_count - 1;
    while (index > 0 && target_frame < dec->parts[index].first_frame) {
        index--;
    }
    if (index != dec->part_index && !sk_vorbis_enter_part(dec, index)) {
        return SK_CODEC_ERR_CORRUPT;
    }
    return sk_vorbis_seek_part(dec, target_frame - dec->parts[index].first_frame);
}

int64_t sk_vorbis_damaged_places(const SKVorbisDecoder *dec) {
    return dec == NULL ? 0 : dec->damaged_places;
}
