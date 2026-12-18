// A small FLAC frame encoder: 16-bit, fixed predictors, Rice-coded residuals.
// One frame per AAC packet, so every MP4 sample keeps its timestamp.
#ifndef KEYSTONE_FLAC_ENCODER_H
#define KEYSTONE_FLAC_ENCODER_H

#include <cstddef>
#include <cstdint>
#include <vector>

namespace ks {

using Bytes = std::vector<uint8_t>;

/// The STREAMINFO metadata block (34 bytes, no block header).
Bytes FLACStreamInfo(uint32_t sample_rate, uint32_t channels, uint32_t block_size);

/// Appends one FLAC frame holding `block_size` interleaved frames of `pcm` to `out`.
void AppendFLACFrame(const int16_t *pcm, uint32_t channels, uint32_t block_size, uint32_t frame_number, Bytes &out);

}  // namespace ks

#endif
