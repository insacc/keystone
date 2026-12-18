#include "FLACEncoder.h"

#include <algorithm>

namespace ks {
namespace {

constexpr uint32_t kBitsPerSample = 16;
constexpr uint32_t kMaxOrder = 4;
constexpr uint32_t kMaxPartitionOrder = 4;
constexpr uint32_t kMaxRiceParameter = 14;  // 15 is the escape code

class BitWriter {
public:
    explicit BitWriter(Bytes &out) : out_(out) {}

    void Write(uint64_t value, uint32_t bits) {
        while (bits > 0) {
            uint32_t take = std::min(bits, 8 - used_);
            uint32_t chunk = static_cast<uint32_t>(value >> (bits - take)) & ((1u << take) - 1);
            current_ = static_cast<uint8_t>(current_ | (chunk << (8 - used_ - take)));
            used_ += take;
            bits -= take;
            if (used_ == 8) Flush();
        }
    }

    void WriteUnary(uint32_t zeros) {
        for (; zeros >= 32; zeros -= 32) Write(0, 32);
        Write(1, zeros + 1);
    }

    void Align() {
        if (used_ > 0) Flush();
    }

private:
    void Flush() {
        out_.push_back(current_);
        current_ = 0;
        used_ = 0;
    }

    Bytes &out_;
    uint8_t current_ = 0;
    uint32_t used_ = 0;
};

uint8_t CRC8(const uint8_t *data, size_t size) {
    uint8_t crc = 0;
    for (size_t i = 0; i < size; ++i) {
        crc ^= data[i];
        for (int bit = 0; bit < 8; ++bit) crc = static_cast<uint8_t>((crc & 0x80) ? (crc << 1) ^ 0x07 : crc << 1);
    }
    return crc;
}

uint16_t CRC16(const uint8_t *data, size_t size) {
    uint16_t crc = 0;
    for (size_t i = 0; i < size; ++i) {
        crc = static_cast<uint16_t>(crc ^ (data[i] << 8));
        for (int bit = 0; bit < 8; ++bit) {
            crc = static_cast<uint16_t>((crc & 0x8000) ? (crc << 1) ^ 0x8005 : crc << 1);
        }
    }
    return crc;
}

/// FLAC numbers frames with UTF-8's variable-length scheme.
void AppendCodedNumber(uint32_t value, Bytes &out) {
    if (value < 0x80) {
        out.push_back(static_cast<uint8_t>(value));
        return;
    }
    uint32_t extra = 1;
    while (extra < 5 && value >= (1u << (5 * extra + 6))) ++extra;
    uint8_t lead = static_cast<uint8_t>(0xFF00 >> (extra + 1));
    out.push_back(static_cast<uint8_t>(lead | (value >> (6 * extra))));
    while (extra-- > 0) out.push_back(static_cast<uint8_t>(0x80 | ((value >> (6 * extra)) & 0x3F)));
}

uint32_t ZigZag(int32_t value) {
    return (static_cast<uint32_t>(value) << 1) ^ static_cast<uint32_t>(value >> 31);
}

struct Partitioning {
    uint32_t order = 0;
    uint64_t bits = UINT64_MAX;
    uint32_t parameters[1 << kMaxPartitionOrder] = {};
};

/// The cheapest Rice parameter for the residuals in [begin, end).
uint32_t BestParameter(const std::vector<uint32_t> &residual, size_t begin, size_t end, uint64_t &bits) {
    uint64_t sum = 0;
    for (size_t i = begin; i < end; ++i) sum += residual[i];
    uint64_t count = end - begin;
    uint32_t guess = 0;
    while (guess < kMaxRiceParameter && (count << (guess + 1)) <= sum) ++guess;
    uint32_t best = guess;
    bits = UINT64_MAX;
    for (uint32_t k = guess > 0 ? guess - 1 : 0; k <= std::min(guess + 1, kMaxRiceParameter); ++k) {
        uint64_t cost = count * (k + 1);
        for (size_t i = begin; i < end; ++i) cost += residual[i] >> k;
        if (cost < bits) {
            bits = cost;
            best = k;
        }
    }
    return best;
}

/// `residual` has one entry per sample; the first `order` are warm-up and unused.
Partitioning BestPartitioning(const std::vector<uint32_t> &residual, uint32_t order) {
    size_t size = residual.size();
    Partitioning best;
    for (uint32_t p = 0; p <= kMaxPartitionOrder; ++p) {
        size_t length = size >> p;
        if ((length << p) != size || length <= order) break;
        Partitioning candidate;
        candidate.order = p;
        candidate.bits = 6;
        for (size_t i = 0; i < (size_t{1} << p); ++i) {
            uint64_t bits = 0;
            candidate.parameters[i] = BestParameter(residual, i == 0 ? order : i * length, (i + 1) * length, bits);
            candidate.bits += 4 + bits;
        }
        if (candidate.bits < best.bits) best = candidate;
    }
    return best;
}

void WriteSubframe(const std::vector<int32_t> &samples, BitWriter &writer) {
    if (std::all_of(samples.begin(), samples.end(), [&](int32_t s) { return s == samples[0]; })) {
        writer.Write(0, 8);  // constant
        writer.Write(static_cast<uint16_t>(samples[0]), kBitsPerSample);
        return;
    }

    size_t size = samples.size();
    uint64_t best_bits = size * kBitsPerSample;
    uint32_t best_order = 0;
    bool fixed = false;
    std::vector<uint32_t> best_residual;
    Partitioning best_partitioning;
    std::vector<int32_t> difference = samples;
    for (uint32_t order = 0; order <= kMaxOrder && order < size; ++order) {
        if (order > 0) {  // each order is the difference of the one before
            for (size_t i = size - 1; i >= order; --i) difference[i] -= difference[i - 1];
        }
        std::vector<uint32_t> residual(size);
        for (size_t i = order; i < size; ++i) residual[i] = ZigZag(difference[i]);
        Partitioning partitioning = BestPartitioning(residual, order);
        if (partitioning.bits == UINT64_MAX) continue;
        uint64_t bits = partitioning.bits + order * kBitsPerSample;
        if (bits < best_bits) {
            best_bits = bits;
            best_order = order;
            best_residual = std::move(residual);
            best_partitioning = partitioning;
            fixed = true;
        }
    }

    if (!fixed) {
        writer.Write(1 << 1, 8);  // verbatim
        for (int32_t sample : samples) writer.Write(static_cast<uint16_t>(sample), kBitsPerSample);
        return;
    }
    writer.Write((8 | best_order) << 1, 8);
    for (uint32_t i = 0; i < best_order; ++i) writer.Write(static_cast<uint16_t>(samples[i]), kBitsPerSample);
    writer.Write(0, 2);  // Rice coding with 4-bit parameters
    writer.Write(best_partitioning.order, 4);
    size_t length = size >> best_partitioning.order;
    for (size_t p = 0; p < (size_t{1} << best_partitioning.order); ++p) {
        uint32_t k = best_partitioning.parameters[p];
        writer.Write(k, 4);
        for (size_t i = p == 0 ? best_order : p * length; i < (p + 1) * length; ++i) {
            writer.WriteUnary(best_residual[i] >> k);
            writer.Write(best_residual[i] & ((1u << k) - 1), k);
        }
    }
}

}  // namespace

Bytes FLACStreamInfo(uint32_t sample_rate, uint32_t channels, uint32_t block_size) {
    Bytes info;
    BitWriter writer(info);
    writer.Write(block_size, 16);
    writer.Write(block_size, 16);
    writer.Write(0, 24);  // frame sizes: unknown
    writer.Write(0, 24);
    writer.Write(sample_rate, 20);
    writer.Write(channels - 1, 3);
    writer.Write(kBitsPerSample - 1, 5);
    writer.Write(0, 36);  // total samples: unknown
    writer.Write(0, 64);  // MD5: none
    writer.Write(0, 64);
    return info;
}

void AppendFLACFrame(const int16_t *pcm, uint32_t channels, uint32_t block_size, uint32_t frame_number, Bytes &out) {
    size_t start = out.size();
    out.push_back(0xFF);
    out.push_back(0xF8);  // fixed block size
    out.push_back(0x70);  // 16-bit block size below; sample rate from STREAMINFO
    out.push_back(static_cast<uint8_t>(((channels - 1) << 4) | (4 << 1)));  // independent channels, 16 bits
    AppendCodedNumber(frame_number & 0x7FFFFFFF, out);
    out.push_back(static_cast<uint8_t>((block_size - 1) >> 8));
    out.push_back(static_cast<uint8_t>(block_size - 1));
    out.push_back(CRC8(out.data() + start, out.size() - start));

    BitWriter writer(out);
    std::vector<int32_t> samples(block_size);
    for (uint32_t channel = 0; channel < channels; ++channel) {
        for (uint32_t i = 0; i < block_size; ++i) samples[i] = pcm[i * channels + channel];
        WriteSubframe(samples, writer);
    }
    writer.Align();
    uint16_t crc = CRC16(out.data() + start, out.size() - start);
    out.push_back(static_cast<uint8_t>(crc >> 8));
    out.push_back(static_cast<uint8_t>(crc));
}

}  // namespace ks
