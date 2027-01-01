#ifndef CSONOKEEP_CODECS_H
#define CSONOKEEP_CODECS_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef enum {
    SK_CODEC_OK = 0,
    SK_CODEC_ERR_INVALID_ARG = -1,
    SK_CODEC_ERR_IO = -2,
    SK_CODEC_ERR_FORMAT = -3,
    SK_CODEC_ERR_UNSUPPORTED = -4,
    SK_CODEC_ERR_CORRUPT = -5,
    SK_CODEC_ERR_OOM = -6,
    SK_CODEC_ERR_SEEK = -7
} SKCodecError;

typedef struct {
    int32_t sample_rate;
    int32_t channels;
    int32_t bit_depth;
    int64_t total_frames;
    char codec_name[32];
    int32_t is_float; /* the file stores floating-point samples */
    uint32_t channel_mask; /* WavPack: which speakers the channels are for, as in a WAVE file; 0 if the file does not say */
} SKCodecInfo;

typedef struct SKVorbisDecoder SKVorbisDecoder;
typedef struct SKWavPackDecoder SKWavPackDecoder;
typedef struct SKAPEDecoder SKAPEDecoder;

/* Ogg Vorbis I (.ogg) */
SKVorbisDecoder *sk_vorbis_open_file(const char *path, SKCodecInfo *out_info, SKCodecError *out_err);
int64_t sk_vorbis_read_f32(SKVorbisDecoder *dec, float *interleaved_out, int64_t max_frames, SKCodecError *out_err);
SKCodecError sk_vorbis_seek(SKVorbisDecoder *dec, int64_t target_frame);
/* How many damaged places have been read so far. They are played as silence, everything behind them stays in its place. */
int64_t sk_vorbis_damaged_places(const SKVorbisDecoder *dec);
void sk_vorbis_close(SKVorbisDecoder *dec);

/* WavPack v4/v5 (.wv) */
SKWavPackDecoder *sk_wavpack_open_file(const char *path, SKCodecInfo *out_info, SKCodecError *out_err);
int64_t sk_wavpack_read_f32(SKWavPackDecoder *dec, float *interleaved_out, int64_t max_frames, SKCodecError *out_err);
SKCodecError sk_wavpack_seek(SKWavPackDecoder *dec, int64_t target_frame);
int64_t sk_wavpack_damaged_places(const SKWavPackDecoder *dec);
void sk_wavpack_close(SKWavPackDecoder *dec);

/* Monkey's Audio (.ape v3.97-v3.99+) */
SKAPEDecoder *sk_ape_open_file(const char *path, SKCodecInfo *out_info, SKCodecError *out_err);
int64_t sk_ape_read_f32(SKAPEDecoder *dec, float *interleaved_out, int64_t max_frames, SKCodecError *out_err);
SKCodecError sk_ape_seek(SKAPEDecoder *dec, int64_t target_frame);
int64_t sk_ape_damaged_places(const SKAPEDecoder *dec);
void sk_ape_close(SKAPEDecoder *dec);

#ifdef __cplusplus
}
#endif

#endif /* CSONOKEEP_CODECS_H */
