#include "AACTranscoder.h"

#include <AudioToolbox/AudioToolbox.h>

#include <algorithm>
#include <cstring>
#include <initializer_list>
#include <memory>
#include <optional>
#include <utility>
#include <vector>

#include "FLACEncoder.h"

using ks::Bytes;

namespace {

constexpr uint64_t kMaxBoxSize = 64 << 20;
constexpr size_t kMaxSamplesPerFragment = 1 << 16;
constexpr OSStatus kNoMoreInput = 'done';

constexpr uint32_t Tag(const char (&name)[5]) {
    return (uint32_t(uint8_t(name[0])) << 24) | (uint32_t(uint8_t(name[1])) << 16)
        | (uint32_t(uint8_t(name[2])) << 8) | uint32_t(uint8_t(name[3]));
}

#pragma mark - Reading

/// A bounds-checked big-endian reader. After a read past the end, `ok` is false and reads return 0.
struct Reader {
    const uint8_t *data;
    size_t size;
    size_t position = 0;
    bool ok = true;

    size_t Remaining() const { return size - position; }

    uint64_t Read(size_t bytes) {
        if (!ok || Remaining() < bytes) {
            ok = false;
            return 0;
        }
        uint64_t value = 0;
        for (size_t i = 0; i < bytes; ++i) value = (value << 8) | data[position++];
        return value;
    }
    uint32_t U32() { return static_cast<uint32_t>(Read(4)); }

    void Skip(size_t bytes) {
        if (!ok || Remaining() < bytes) {
            ok = false;
            return;
        }
        position += bytes;
    }
};

struct Box {
    uint32_t type = 0;
    const uint8_t *start = nullptr;  // including the header
    size_t total = 0;
    Reader body{nullptr, 0};
};

/// The next child box, or nothing at the end or when malformed (then `reader.ok` is false).
std::optional<Box> NextBox(Reader &reader) {
    if (!reader.ok || reader.Remaining() == 0) return std::nullopt;
    Box box;
    box.start = reader.data + reader.position;
    size_t begin = reader.position;
    uint64_t total = reader.U32();
    box.type = reader.U32();
    if (total == 1) total = reader.Read(8);
    size_t header = reader.position - begin;
    if (!reader.ok || total < header || total - header > reader.Remaining()) {
        reader.ok = false;
        return std::nullopt;
    }
    box.total = static_cast<size_t>(total);
    box.body = Reader{box.start + header, box.total - header};
    reader.Skip(box.total - header);
    return box;
}

std::optional<Box> Find(Reader reader, uint32_t type) {
    while (auto box = NextBox(reader)) {
        if (box->type == type) return box;
    }
    return std::nullopt;
}

std::optional<Box> FindPath(Reader reader, std::initializer_list<uint32_t> path) {
    std::optional<Box> box;
    for (uint32_t type : path) {
        box = Find(reader, type);
        if (!box) return std::nullopt;
        reader = box->body;
    }
    return box;
}

#pragma mark - Writing

void Put(Bytes &out, uint64_t value, size_t bytes) {
    while (bytes-- > 0) out.push_back(static_cast<uint8_t>(value >> (8 * bytes)));
}

void Put(Bytes &out, const Bytes &bytes) { out.insert(out.end(), bytes.begin(), bytes.end()); }

/// Writes a box header now and its size when it goes out of scope.
class BoxWriter {
public:
    BoxWriter(Bytes &out, uint32_t type) : out_(out), start_(out.size()) {
        Put(out, 0, 4);
        Put(out, type, 4);
    }
    ~BoxWriter() {
        size_t size = out_.size() - start_;
        for (int i = 0; i < 4; ++i) out_[start_ + i] = static_cast<uint8_t>(size >> (8 * (3 - i)));
    }
    BoxWriter(const BoxWriter &) = delete;
    BoxWriter &operator=(const BoxWriter &) = delete;

private:
    Bytes &out_;
    size_t start_;
};

#pragma mark - Decoder

struct Packet {
    const uint8_t *data;
    uint32_t size;
};

/// AAC packets in, 16-bit PCM out: always `frames_per_packet()` frames for each packet.
class Decoder {
public:
    Decoder() = default;
    Decoder(const Decoder &) = delete;
    Decoder &operator=(const Decoder &) = delete;
    ~Decoder() {
        if (converter_) AudioConverterDispose(converter_);
    }

    /// `cookie` is the ES_Descriptor from the track's esds box.
    bool Open(const Bytes &cookie, uint32_t track_channels, uint32_t track_rate) {
        AudioFormatInfo info = {};
        info.mASBD.mFormatID = kAudioFormatMPEG4AAC;
        info.mASBD.mChannelsPerFrame = track_channels;
        info.mASBD.mSampleRate = track_rate;
        info.mMagicCookie = cookie.data();
        info.mMagicCookieSize = static_cast<UInt32>(cookie.size());

        // HE-AAC describes itself as several formats, best first. Take the best one.
        AudioFormatListItem formats[8] = {};
        UInt32 size = sizeof(formats);
        if (AudioFormatGetProperty(kAudioFormatProperty_FormatList, sizeof(info), &info, &size, formats) != noErr
            || size < sizeof(formats[0])) {
            return false;
        }
        UInt32 best = 0;
        UInt32 best_size = sizeof(best);
        if (AudioFormatGetProperty(kAudioFormatProperty_FirstPlayableFormatFromList, size, formats, &best_size, &best)
                != noErr || best >= size / sizeof(formats[0])) {
            return false;
        }
        AudioStreamBasicDescription input = formats[best].mASBD;
        channels_ = input.mChannelsPerFrame;
        sample_rate_ = static_cast<uint32_t>(input.mSampleRate);
        frames_per_packet_ = input.mFramesPerPacket;
        if (channels_ < 1 || channels_ > 2 || sample_rate_ < 7000 || sample_rate_ > 65535
            || frames_per_packet_ < 16 || frames_per_packet_ > 4096) {
            return false;
        }

        AudioStreamBasicDescription output = {};
        output.mFormatID = kAudioFormatLinearPCM;
        output.mFormatFlags = kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked;
        output.mSampleRate = input.mSampleRate;
        output.mChannelsPerFrame = channels_;
        output.mBitsPerChannel = 16;
        output.mBytesPerFrame = output.mBytesPerPacket = 2 * channels_;
        output.mFramesPerPacket = 1;
        if (AudioConverterNew(&input, &output, &converter_) != noErr) return false;
        UInt32 prime = kConverterPrimeMethod_None;
        AudioConverterSetProperty(converter_, kAudioConverterPrimeMethod, sizeof(prime), &prime);
        return AudioConverterSetProperty(converter_, kAudioConverterDecompressionMagicCookie,
                                         static_cast<UInt32>(cookie.size()), cookie.data()) == noErr;
    }

    uint32_t channels() const { return channels_; }
    uint32_t sample_rate() const { return sample_rate_; }
    uint32_t frames_per_packet() const { return frames_per_packet_; }

    void Reset() { AudioConverterReset(converter_); }

    /// Decodes one packet into `pcm` (interleaved). A damaged packet becomes silence.
    void Decode(Packet packet, std::vector<int16_t> &pcm) {
        pcm.assign(size_t{frames_per_packet_} * channels_, 0);
        input_ = packet;
        pending_ = true;
        UInt32 frames = frames_per_packet_;
        AudioBufferList buffers = {};
        buffers.mNumberBuffers = 1;
        buffers.mBuffers[0].mNumberChannels = channels_;
        buffers.mBuffers[0].mDataByteSize = static_cast<UInt32>(pcm.size() * sizeof(int16_t));
        buffers.mBuffers[0].mData = pcm.data();
        OSStatus status = AudioConverterFillComplexBuffer(converter_, &Decoder::Provide, this, &frames, &buffers, nullptr);
        if (status != noErr && status != kNoMoreInput) {
            std::fill(pcm.begin(), pcm.end(), int16_t{0});
            AudioConverterReset(converter_);
        } else if (frames < frames_per_packet_) {
            // The decoder is warming up: what it has belongs at the end of the packet's time.
            size_t have = size_t{frames} * channels_;
            std::memmove(pcm.data() + (pcm.size() - have), pcm.data(), have * sizeof(int16_t));
            std::fill(pcm.begin(), pcm.end() - static_cast<ptrdiff_t>(have), int16_t{0});
        }
    }

private:
    static OSStatus Provide(AudioConverterRef, UInt32 *packets, AudioBufferList *buffers,
                            AudioStreamPacketDescription **descriptions, void *context) {
        auto *self = static_cast<Decoder *>(context);
        if (!self->pending_) {
            *packets = 0;
            return kNoMoreInput;
        }
        self->pending_ = false;
        *packets = 1;
        buffers->mNumberBuffers = 1;
        buffers->mBuffers[0].mNumberChannels = self->channels_;
        buffers->mBuffers[0].mDataByteSize = self->input_.size;
        buffers->mBuffers[0].mData = const_cast<uint8_t *>(self->input_.data);
        if (descriptions) {
            self->description_ = {0, 0, self->input_.size};
            *descriptions = &self->description_;
        }
        return noErr;
    }

    AudioConverterRef converter_ = nullptr;
    uint32_t channels_ = 0;
    uint32_t sample_rate_ = 0;
    uint32_t frames_per_packet_ = 0;
    Packet input_ = {};
    bool pending_ = false;
    AudioStreamPacketDescription description_ = {};
};

#pragma mark - MP4 structures

struct Track {
    uint32_t id = 0;
    uint32_t timescale = 0;
    uint32_t default_duration = 0;
    uint32_t default_size = 0;
};

struct Sample {
    uint64_t offset = 0;  // from the start of the moof box
    uint32_t size = 0;
    uint32_t duration = 0;
};

struct Fragment {
    uint64_t start = 0;  // stream position of the moof box
    uint32_t sequence = 0;
    uint64_t decode_time = 0;
    std::vector<Sample> samples;
};

/// Reads one MPEG-4 descriptor header.
bool ReadDescriptor(Reader &reader, uint8_t expected) {
    if (reader.Read(1) != expected) return false;
    for (int i = 0; i < 4; ++i) {
        if (!(reader.Read(1) & 0x80)) break;
    }
    return reader.ok;
}

/// The ES_Descriptor of an mp4a sample entry, which AudioToolbox takes as its "magic cookie".
std::optional<Bytes> ReadCookie(Reader entry, uint32_t &channels, uint32_t &rate) {
    entry.Skip(8);
    uint32_t version = static_cast<uint32_t>(entry.Read(2));
    entry.Skip(6);
    channels = static_cast<uint32_t>(entry.Read(2));
    entry.Skip(6);
    rate = entry.U32() >> 16;
    if (!entry.ok || version != 0) return std::nullopt;
    auto esds = Find(entry, Tag("esds"));
    if (!esds || esds->body.size <= 4) return std::nullopt;
    Reader body = esds->body;
    body.Skip(4);
    Reader check = body;
    if (!ReadDescriptor(check, 0x03)) return std::nullopt;
    check.Skip(2);
    uint64_t flags = check.Read(1);
    if (flags & 0xE0) return std::nullopt;  // optional fields no MP4 uses
    if (!ReadDescriptor(check, 0x04)) return std::nullopt;
    if (check.Read(1) != 0x40) return std::nullopt;  // MPEG-4 audio
    return Bytes(body.data + body.position, body.data + body.size);
}

void WriteFLACDescription(Bytes &out, const Decoder &decoder) {
    BoxWriter stsd(out, Tag("stsd"));
    Put(out, 0, 4);
    Put(out, 1, 4);
    BoxWriter entry(out, Tag("fLaC"));
    Put(out, 0, 6);
    Put(out, 1, 2);  // data reference
    Put(out, 0, 8);
    Put(out, decoder.channels(), 2);
    Put(out, 16, 2);
    Put(out, 0, 4);
    Put(out, uint64_t{decoder.sample_rate()} << 16, 4);
    BoxWriter config(out, Tag("dfLa"));
    Put(out, 0, 4);
    Bytes info = ks::FLACStreamInfo(decoder.sample_rate(), decoder.channels(), decoder.frames_per_packet());
    Put(out, 0x80, 1);  // last metadata block, STREAMINFO
    Put(out, info.size(), 3);
    Put(out, info);
}

/// Copies a box, replacing the sample description inside it.
void CopyWithFLACDescription(const Box &box, const Decoder &decoder, Bytes &out) {
    switch (box.type) {
        case Tag("stsd"):
            WriteFLACDescription(out, decoder);
            return;
        case Tag("moov"):
        case Tag("trak"):
        case Tag("mdia"):
        case Tag("minf"):
        case Tag("stbl"): {
            BoxWriter writer(out, box.type);
            Reader children = box.body;
            while (auto child = NextBox(children)) CopyWithFLACDescription(*child, decoder, out);
            return;
        }
        default:
            out.insert(out.end(), box.start, box.start + box.total);
    }
}

}  // namespace

#pragma mark - Transcoder

struct KSAACTranscoder {
    bool Append(const uint8_t *data, size_t size) {
        output_.clear();
        if (failed_) return false;
        input_.insert(input_.end(), data, data + size);
        size_t consumed = 0;
        while (!failed_) {
            Reader reader{input_.data() + consumed, input_.size() - consumed};
            if (reader.Remaining() < 8) break;
            uint64_t total = reader.U32();
            uint32_t type = reader.U32();
            if (total == 1) {
                if (reader.Remaining() < 8) break;
                total = reader.Read(8);
            }
            if (total < reader.position || total > kMaxBoxSize) {
                failed_ = true;
                break;
            }
            if (total > input_.size() - consumed) break;  // wait for the rest
            Reader whole{input_.data() + consumed, static_cast<size_t>(total)};
            if (auto box = NextBox(whole)) failed_ = !Handle(type, *box);
            consumed += static_cast<size_t>(total);
            stream_position_ += total;
        }
        input_.erase(input_.begin(), input_.begin() + static_cast<ptrdiff_t>(consumed));
        return !failed_;
    }

    void Reset() {
        input_.clear();
        output_.clear();
        fragment_.reset();
        next_decode_time_.reset();
        failed_ = false;
    }

    const Bytes &output() const { return output_; }

private:
    bool Handle(uint32_t type, const Box &box) {
        switch (type) {
            case Tag("ftyp"):
                output_.insert(output_.end(), box.start, box.start + box.total);
                return true;
            case Tag("moov"):
                return HandleInit(box);
            case Tag("moof"):
                return HandleFragment(box);
            case Tag("mdat"):
                return HandleMedia(box);
            default:
                return true;  // indexes and events; an index would describe the old sizes
        }
    }

    bool HandleInit(const Box &moov) {
        Reader children = moov.body;
        std::optional<Box> audio;
        while (auto child = NextBox(children)) {
            if (child->type != Tag("trak")) continue;
            if (audio) return false;  // one track per audio SourceBuffer
            audio = child;
        }
        if (!children.ok || !audio) return false;

        Track track;
        auto tkhd = Find(audio->body, Tag("tkhd"));
        auto mdhd = FindPath(audio->body, {Tag("mdia"), Tag("mdhd")});
        auto stsd = FindPath(audio->body, {Tag("mdia"), Tag("minf"), Tag("stbl"), Tag("stsd")});
        if (!tkhd || !mdhd || !stsd) return false;
        uint64_t tkhd_version = tkhd->body.Read(1);
        tkhd->body.Skip(3 + (tkhd_version == 1 ? 16 : 8));
        track.id = tkhd->body.U32();
        uint64_t mdhd_version = mdhd->body.Read(1);
        mdhd->body.Skip(3 + (mdhd_version == 1 ? 16 : 8));
        track.timescale = mdhd->body.U32();
        stsd->body.Skip(8);
        auto entry = NextBox(stsd->body);
        if (!tkhd->body.ok || !mdhd->body.ok || track.timescale == 0 || !entry || entry->type != Tag("mp4a")) return false;

        if (auto mvex = Find(moov.body, Tag("mvex"))) {
            Reader defaults = mvex->body;
            while (auto trex = NextBox(defaults)) {
                if (trex->type != Tag("trex")) continue;
                trex->body.Skip(4);
                if (trex->body.U32() != track.id) continue;
                trex->body.Skip(4);
                track.default_duration = trex->body.U32();
                track.default_size = trex->body.U32();
            }
        }

        uint32_t channels = 0;
        uint32_t rate = 0;
        auto cookie = ReadCookie(entry->body, channels, rate);
        if (!cookie) return false;
        // Players resend the same setup often; keep the decoder (and its state) then.
        if (!decoder_ || cookie_ != *cookie) {
            auto decoder = std::make_unique<Decoder>();
            if (!decoder->Open(*cookie, channels, rate)) return false;
            decoder_ = std::move(decoder);
            cookie_ = std::move(*cookie);
            next_decode_time_.reset();
        }
        track_ = track;
        fragment_.reset();
        CopyWithFLACDescription(moov, *decoder_, output_);
        return true;
    }

    bool HandleFragment(const Box &moof) {
        if (!decoder_) return false;
        Fragment fragment;
        fragment.start = stream_position_;
        if (auto mfhd = Find(moof.body, Tag("mfhd"))) {
            mfhd->body.Skip(4);
            fragment.sequence = mfhd->body.U32();
        }
        bool found = false;
        Reader children = moof.body;
        while (auto traf = NextBox(children)) {
            if (traf->type != Tag("traf")) continue;
            auto tfhd = Find(traf->body, Tag("tfhd"));
            if (!tfhd) return false;
            uint32_t flags = tfhd->body.U32() & 0xFFFFFF;
            if (tfhd->body.U32() != track_.id) continue;
            if (found || (flags & 0x1)) return false;  // absolute offsets are not allowed in MSE
            found = true;
            if (flags & 0x2) tfhd->body.Skip(4);
            uint32_t duration = (flags & 0x8) ? tfhd->body.U32() : track_.default_duration;
            uint32_t size = (flags & 0x10) ? tfhd->body.U32() : track_.default_size;
            auto tfdt = Find(traf->body, Tag("tfdt"));
            if (!tfhd->body.ok || !tfdt) return false;
            uint64_t version = tfdt->body.Read(1);
            tfdt->body.Skip(3);
            fragment.decode_time = tfdt->body.Read(version == 1 ? 8 : 4);
            if (!tfdt->body.ok || !ReadRuns(traf->body, duration, size, fragment.samples)) return false;
        }
        if (!children.ok || !found) return false;
        fragment_ = std::move(fragment);
        return true;
    }

    static bool ReadRuns(Reader traf, uint32_t duration, uint32_t size, std::vector<Sample> &samples) {
        uint64_t offset = 0;
        bool have_offset = false;
        while (auto trun = NextBox(traf)) {
            if (trun->type != Tag("trun")) continue;
            Reader &run = trun->body;
            uint32_t flags = run.U32() & 0xFFFFFF;
            uint32_t count = run.U32();
            if (flags & 0x1) {
                offset = run.U32();
                have_offset = true;
            }
            if (!have_offset || !run.ok || count > kMaxSamplesPerFragment - samples.size()) return false;
            if (flags & 0x4) run.Skip(4);
            for (uint32_t i = 0; i < count; ++i) {
                Sample sample{offset, size, duration};
                if (flags & 0x100) sample.duration = run.U32();
                if (flags & 0x200) sample.size = run.U32();
                if (flags & 0x400) run.Skip(4);
                if (flags & 0x800) run.Skip(4);
                if (!run.ok) return false;
                offset += sample.size;
                samples.push_back(sample);
            }
        }
        return traf.ok;
    }

    bool HandleMedia(const Box &mdat) {
        if (!fragment_) return true;  // data without a description is not audio for us
        Fragment fragment = std::move(*fragment_);
        fragment_.reset();

        // After a seek, the decoder's memory of the previous packet is of somewhere else.
        uint64_t tolerance = track_.timescale / 100;
        bool continues = next_decode_time_ && fragment.decode_time + tolerance >= *next_decode_time_
            && fragment.decode_time <= *next_decode_time_ + tolerance;
        if (!continues) decoder_->Reset();

        uint64_t mdat_offset = stream_position_ - fragment.start;
        Bytes media;
        std::vector<uint32_t> sizes;
        std::vector<int16_t> pcm;
        uint64_t end = fragment.decode_time;
        for (const Sample &sample : fragment.samples) {
            if (sample.offset < mdat_offset || sample.offset - mdat_offset > mdat.total
                || sample.size > mdat.total - (sample.offset - mdat_offset)) {
                return false;
            }
            decoder_->Decode({mdat.start + (sample.offset - mdat_offset), sample.size}, pcm);
            size_t before = media.size();
            ks::AppendFLACFrame(pcm.data(), decoder_->channels(), decoder_->frames_per_packet(), frame_number_++, media);
            sizes.push_back(static_cast<uint32_t>(media.size() - before));
            end += sample.duration;
        }
        next_decode_time_ = end;
        WriteFragment(fragment, sizes, media);
        return true;
    }

    void WriteFragment(const Fragment &fragment, const std::vector<uint32_t> &sizes, const Bytes &media) {
        size_t start = output_.size();
        size_t offset_position = 0;
        {
            BoxWriter moof(output_, Tag("moof"));
            {
                BoxWriter mfhd(output_, Tag("mfhd"));
                Put(output_, 0, 4);
                Put(output_, fragment.sequence, 4);
            }
            BoxWriter traf(output_, Tag("traf"));
            {
                BoxWriter tfhd(output_, Tag("tfhd"));
                Put(output_, 0x020000, 4);  // offsets count from the moof box
                Put(output_, track_.id, 4);
            }
            {
                BoxWriter tfdt(output_, Tag("tfdt"));
                Put(output_, 1 << 24, 4);
                Put(output_, fragment.decode_time, 8);
            }
            BoxWriter trun(output_, Tag("trun"));
            Put(output_, 0x000301, 4);  // data offset; a duration and size per sample
            Put(output_, sizes.size(), 4);
            offset_position = output_.size();
            Put(output_, 0, 4);
            for (size_t i = 0; i < sizes.size(); ++i) {
                Put(output_, fragment.samples[i].duration, 4);
                Put(output_, sizes[i], 4);
            }
        }
        size_t data_offset = output_.size() - start + 8;
        for (int i = 0; i < 4; ++i) output_[offset_position + i] = static_cast<uint8_t>(data_offset >> (8 * (3 - i)));
        BoxWriter mdat(output_, Tag("mdat"));
        Put(output_, media);
    }

    Bytes input_;
    Bytes output_;
    Bytes cookie_;
    uint64_t stream_position_ = 0;
    Track track_;
    std::unique_ptr<Decoder> decoder_;
    std::optional<Fragment> fragment_;
    std::optional<uint64_t> next_decode_time_;
    uint32_t frame_number_ = 0;
    bool failed_ = false;
};

void KSAACTranscoderPrepareProcess(void) {
    // Decoding one silent packet loads everything the decoder needs.
    static constexpr uint8_t kConfig[] = {
        0x03, 0x19, 0x00, 0x01, 0x00,  // ES_Descriptor
        0x04, 0x11, 0x40, 0x15, 0x00, 0x00, 0x00, 0x00, 0x01, 0xF4, 0x00, 0x00, 0x01, 0xF4, 0x00,
        0x05, 0x02, 0x12, 0x10,  // AAC-LC, 44.1 kHz, stereo
        0x06, 0x01, 0x02,
    };
    static constexpr uint8_t kSilence[] = {0x21, 0x00, 0x49, 0x90, 0x02, 0x19, 0x00, 0x23, 0x80};
    Decoder decoder;
    if (!decoder.Open(Bytes(std::begin(kConfig), std::end(kConfig)), 2, 44100)) return;
    std::vector<int16_t> pcm;
    decoder.Decode({kSilence, sizeof(kSilence)}, pcm);
}

KSAACTranscoder *KSAACTranscoderCreate(void) { return new KSAACTranscoder(); }

void KSAACTranscoderDestroy(KSAACTranscoder *transcoder) { delete transcoder; }

bool KSAACTranscoderAppend(KSAACTranscoder *transcoder, const uint8_t *data, size_t size,
                           const uint8_t **output, size_t *output_size) {
    bool ok = transcoder->Append(data, size);
    *output = transcoder->output().data();
    *output_size = ok ? transcoder->output().size() : 0;
    return ok;
}

void KSAACTranscoderReset(KSAACTranscoder *transcoder) { transcoder->Reset(); }
