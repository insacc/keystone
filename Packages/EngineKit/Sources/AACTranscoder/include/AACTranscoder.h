// Turns AAC audio in fragmented MP4 (what Media Source Extensions pages append)
// into FLAC in fragmented MP4, with the same timestamps. The official CEF builds
// cannot decode AAC but can decode FLAC; macOS decodes the AAC (AudioToolbox).
//
// Runs in the sandboxed renderer helper: its input comes from web pages.
// One transcoder per SourceBuffer. Not thread-safe.
#ifndef KEYSTONE_AAC_TRANSCODER_H
#define KEYSTONE_AAC_TRANSCODER_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Loads macOS's AAC decoder into the process. Chromium's renderer sandbox blocks
/// loading it, but not using it, so renderers call this before entering the sandbox.
void KSAACTranscoderPrepareProcess(void);

typedef struct KSAACTranscoder KSAACTranscoder;

KSAACTranscoder *KSAACTranscoderCreate(void);
void KSAACTranscoderDestroy(KSAACTranscoder *transcoder);

/// Feeds bytes, which may start and end anywhere in a segment. On success `*output`
/// and `*output_size` describe whatever is ready (possibly nothing), valid until the
/// next call. Returns false when the stream is not AAC this can convert.
bool KSAACTranscoderAppend(KSAACTranscoder *transcoder, const uint8_t *data, size_t size,
                           const uint8_t **output, size_t *output_size);

/// Drops a partly received segment, as SourceBuffer.abort() does. Keeps the track setup.
void KSAACTranscoderReset(KSAACTranscoder *transcoder);

#ifdef __cplusplus
}
#endif

#endif
