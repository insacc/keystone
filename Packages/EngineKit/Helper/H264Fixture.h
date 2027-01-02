#pragma once
#if KEYSTONE_H264_PROBE
#include <array>
#include <bit>
#include <cstdint>
#include <vector>

namespace fixture {
constexpr int width = 1280, height = 720, rate = 30, count = 90;
constexpr int blocks = width * height / 256;
using Bytes = std::vector<uint8_t>;

// Compact representation of a fixed Baseline/CAVLC stream. Expand once, outside
// the timed loop. Each access unit contains one entire picture (no B frames).
struct Bits {
    Bytes bytes;
    unsigned position = 0;
    void put(unsigned value, unsigned length = 1) {
        while (length) {
            if (position == 0) bytes.push_back(0);
            bytes.back() |= ((value >> --length) & 1) << (7 - position);
            position = (position + 1) % 8;
        }
    }
    void exponential(unsigned value) {
        unsigned length = std::bit_width(value + 1);
        put(value + 1, 2 * length - 1);
    }
    Bytes finish(uint8_t header) {
        put(1); // rbsp_stop_one_bit; unused bits are already zero
        Bytes result{header};
        int zeros = 0;
        for (auto byte : bytes) {
            if (zeros == 2 && byte <= 3) {
                result.push_back(3);
                zeros = 0;
            }
            result.push_back(byte);
            zeros = byte ? 0 : zeros + 1;
        }
        return result;
    }
};

inline Bytes sequence() {
    Bits bits;
    bits.put(0x42c01f, 24); // constrained baseline level 3.1
    bits.exponential(0);
    bits.exponential(0); // four-bit frame_num
    bits.exponential(2); // picture order from frame_num
    bits.exponential(1); // one reference
    bits.put(0);
    bits.exponential(width / 16 - 1);
    bits.exponential(height / 16 - 1);
    bits.put(0b1100, 4); // progressive, direct inference, no crop or VUI
    return bits.finish(0x67);
}

// PPS 0, SPS 0, CAVLC, no slice groups, default QP, deblocking control present.
inline const Bytes picture{0x68, 0xce, 0x3c, 0x80};
struct Frame {
    int timestamp;
    int luma;
    Bytes sample;
};
using Clip = std::array<Frame, count>;
inline Clip expand() {
    Clip clip;
    for (int index = 0; index < count; ++index) {
        Bits bits;
        bits.exponential(0);
        bits.exponential(index ? 0 : 2); // P or I
        bits.exponential(0);
        bits.put(index, 4);
        if (!index) bits.exponential(0); // idr_pic_id
        bits.put(0, index ? 3 : 2); // default references and marking
        bits.exponential(0);
        bits.exponential(1); // no deblocking
        int luma = 128;
        if (!index) {
            // Intra16 DC, zero residual (nC=0): uniform neutral background.
            for (int block = 0; block < blocks; ++block) bits.put(0b00100111, 8);
        } else {
            // A pulsing 16x16 tile (I_PCM); P-skip copies the remaining picture.
            luma = 32 + 2 * index;
            bits.exponential(0);
            bits.exponential(30);
            while (bits.position) bits.put(0);
            bits.bytes.insert(bits.bytes.end(), 256, luma);
            bits.bytes.insert(bits.bytes.end(), 128, 128);
            bits.exponential(blocks - 1);
        }
        auto unit = bits.finish(index ? 0x41 : 0x65);
        Bytes sample;
        for (int shift : {24, 16, 8, 0}) sample.push_back(unit.size() >> shift);
        sample.insert(sample.end(), unit.begin(), unit.end());
        clip[index] = {index, luma, std::move(sample)};
    }
    return clip;
}
inline bool valid(const Clip &clip) {
    for (int index = 0; index < count; ++index) {
        const auto &frame = clip[index];
        if (frame.timestamp != index || frame.sample.size() < (index ? 390 : 3600)) return false;
        size_t size = 0;
        for (int byte = 0; byte < 4; ++byte) size = size * 256 + frame.sample[byte];
        if (size + 4 != frame.sample.size() || frame.sample[4] != (index ? 0x41 : 0x65)) return false;
    }
    return true;
}
} // namespace fixture
#endif
