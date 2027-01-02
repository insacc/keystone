#if KEYSTONE_H264_PROBE
#import <Foundation/Foundation.h>
#import <VideoToolbox/VideoToolbox.h>
#include "H264Fixture.h"
#include "H264Probe.h"
#include "include/cef_task.h"
#include "include/cef_frame.h"
#include <algorithm>
#include "include/cef_command_line.h"
#include <atomic>
#include <chrono>
#include <dlfcn.h>
#include <memory>
#include <mutex>
#include <unistd.h>

namespace {
using Clock = std::chrono::steady_clock;
double elapsed(Clock::time_point start) {
    return std::chrono::duration<double, std::milli>(Clock::now() - start).count();
}

struct Decoder {
    fixture::Clip clip = fixture::expand();
    CMVideoFormatDescriptionRef format = nullptr;
    VTDecompressionSessionRef session = nullptr;
    std::mutex lock;
    NSMutableArray *errors = [[NSMutableArray alloc] init];
    std::array<bool, fixture::count> seen{};
    Clock::time_point start;
    double initialization = 0, first = -1, duration = 0;
    int submitted = 0, decoded = 0, dropped = 0, failed = 0;
    NSNumber *hardware = nil;
    OSStatus hardwareStatus = 0;
    bool ready = false;

    ~Decoder() {
        if (session) {
            VTDecompressionSessionInvalidate(session);
            CFRelease(session);
        }
        if (format) CFRelease(format);
    }

    bool check(NSString *operation, OSStatus status, bool frame = false) {
        if (!status) return true;
        std::lock_guard guard(lock);
        [errors addObject:@{@"operation": operation, @"status": @(status)}];
        if (frame) ++failed;
        return false;
    }

    static void receive(void *owner, void *source, OSStatus status, VTDecodeInfoFlags flags,
                        CVImageBufferRef image, CMTime timestamp, CMTime) {
        auto &decoder = *static_cast<Decoder *>(owner);
        if (!decoder.check(@"VTDecompressionOutputCallback", status, true)) return;
        std::lock_guard guard(decoder.lock);
        if (!image || (flags & kVTDecodeInfo_FrameDropped)) {
            ++decoder.dropped;
            return;
        }
        if (decoder.first < 0) decoder.first = elapsed(decoder.start);
        auto &frame = *static_cast<const fixture::Frame *>(source);
        if (decoder.seen[frame.timestamp] || !CMTIME_IS_NUMERIC(timestamp) ||
            CMTimeCompare(timestamp, CMTimeMake(frame.timestamp, fixture::rate)) != 0 ||
            CVPixelBufferGetWidth(image) != fixture::width || CVPixelBufferGetHeight(image) != fixture::height ||
            CVPixelBufferGetPixelFormatType(image) != kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange ||
            CVPixelBufferGetPlaneCount(image) != 2) {
            [decoder.errors addObject:@{@"operation": @"dimensions, format or timestamp"}];
            ++decoder.failed;
            return;
        }
        auto result = CVPixelBufferLockBaseAddress(image, kCVPixelBufferLock_ReadOnly);
        if (result) {
            [decoder.errors addObject:@{@"operation": @"CVPixelBufferLockBaseAddress", @"status": @(result)}];
            ++decoder.failed;
            return;
        }
        auto pixels = static_cast<const uint8_t *>(CVPixelBufferGetBaseAddressOfPlane(image, 0));
        auto stride = CVPixelBufferGetBytesPerRowOfPlane(image, 0);
        bool matches = pixels && stride >= fixture::width && pixels[8 * stride + 8] == frame.luma &&
                       pixels[360 * stride + 640] == 128;
        result = CVPixelBufferUnlockBaseAddress(image, kCVPixelBufferLock_ReadOnly);
        if (!matches || result) {
            if (result) [decoder.errors addObject:@{@"operation": @"CVPixelBufferUnlockBaseAddress", @"status": @(result)}];
            else [decoder.errors addObject:@{@"operation": @"luma", @"timestamp": @(frame.timestamp)}];
            ++decoder.failed;
            return;
        }
        decoder.seen[frame.timestamp] = true;
        ++decoder.decoded;
    }

    void prepare(bool invalidParameterSet = false) {
        auto begin = Clock::now();
        auto sequence = fixture::sequence();
        if (invalidParameterSet) sequence.front() = 0; // Negative control, standalone validator only.
        const uint8_t *sets[] = {sequence.data(), fixture::picture.data()};
        const size_t sizes[] = {sequence.size(), fixture::picture.size()};
        VTDecompressionOutputCallbackRecord callback{receive, this};
        NSDictionary *attributes = @{
            (__bridge NSString *)kCVPixelBufferPixelFormatTypeKey: @(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
        };
        ready = check(@"CMVideoFormatDescriptionCreateFromH264ParameterSets",
                      CMVideoFormatDescriptionCreateFromH264ParameterSets(nullptr, 2, sets, sizes, 4, &format)) &&
                check(@"VTDecompressionSessionCreate", VTDecompressionSessionCreate(nullptr, format, nullptr,
                      (__bridge CFDictionaryRef)attributes, &callback, &session));
        initialization = elapsed(begin);
    }

    bool submit(fixture::Frame &frame) {
        CMBlockBufferRef block = nullptr;
        CMSampleBufferRef sample = nullptr;
        size_t length = frame.sample.size();
        // Clip owns the AVCC bytes through drain and session invalidation.
        if (!check(@"CMBlockBufferCreateWithMemoryBlock", CMBlockBufferCreateWithMemoryBlock(nullptr,
            frame.sample.data(), length, kCFAllocatorNull, nullptr, 0, length, 0, &block), true)) return false;
        CMSampleTimingInfo timing{CMTimeMake(1, fixture::rate), CMTimeMake(frame.timestamp, fixture::rate), kCMTimeInvalid};
        auto status = CMSampleBufferCreateReady(nullptr, block, format, 1, 1, &timing, 1, &length, &sample);
        CFRelease(block);
        if (!check(@"CMSampleBufferCreateReady", status, true)) return false;
        status = VTDecompressionSessionDecodeFrame(session, sample, kVTDecodeFrame_EnableAsynchronousDecompression,
                                                    &frame, nullptr);
        CFRelease(sample);
        return check(@"VTDecompressionSessionDecodeFrame", status, true);
    }

    void run(const std::atomic_bool &cancelled) {
        if (!ready) return;
        start = Clock::now();
        for (auto &frame : clip) {
            if (cancelled || !submit(frame)) break;
            ++submitted;
        }
        check(@"VTDecompressionSessionFinishDelayedFrames", VTDecompressionSessionFinishDelayedFrames(session));
        check(@"VTDecompressionSessionWaitForAsynchronousFrames", VTDecompressionSessionWaitForAsynchronousFrames(session));
        duration = elapsed(start);
        CFTypeRef value = nullptr;
        hardwareStatus = VTSessionCopyProperty(session, kVTDecompressionPropertyKey_UsingHardwareAcceleratedVideoDecoder,
                                               nullptr, &value);
        if (value) {
            hardware = @(CFEqual(value, kCFBooleanTrue) != 0);
            CFRelease(value);
        }
        VTDecompressionSessionInvalidate(session);
        CFRelease(session);
        session = nullptr;
    }

    NSDictionary *report() {
        std::lock_guard guard(lock);
        return @{@"initializationMs": @(initialization), @"firstFrameMs": first < 0 ? (id)NSNull.null : @(first),
                 @"durationMs": @(duration), @"fps": @(duration > 0 ? decoded * 1000 / duration : 0),
                 @"hardware": hardware ?: (id)NSNull.null, @"VTSessionCopyProperty": @(hardwareStatus),
                 @"submitted": @(submitted), @"decoded": @(decoded), @"failed": @(failed),
                 @"dropped": @(std::max(dropped, submitted - decoded - failed)), @"errors": errors,
                 @"width": @(fixture::width), @"height": @(fixture::height), @"validatedPixelsAndPTS": @(decoded)};
    }
};

std::string json(NSDictionary *object) {
    NSData *data = [NSJSONSerialization dataWithJSONObject:object options:0 error:nil];
    return std::string(static_cast<const char *>(data.bytes), data.length);
}

std::unique_ptr<Decoder> prepared;
std::string fixtureURL, token;
CefRefPtr<CefV8Context> active;
std::shared_ptr<std::atomic_bool> cancellation;

class Deliver final : public CefTask {
public:
    Deliver(std::shared_ptr<std::atomic_bool> cancelled, std::string message)
        : cancelled_(cancelled), message_(std::move(message)) {}
    void Execute() override {
        if (*cancelled_ || !active || !active->IsValid()) return;
        auto frame = active->GetFrame();
        if (frame && frame->IsValid() && frame->GetURL().ToString() == fixtureURL) {
            // Evaluate in this exact context, not a later document in the same frame.
            CefRefPtr<CefV8Value> value;
            CefRefPtr<CefV8Exception> exception;
            active->Eval("console.log('" + token + "' + JSON.stringify(" + message_ + "))",
                         "keystone:h264", 1, value, exception);
        }
    }
private:
    std::shared_ptr<std::atomic_bool> cancelled_;
    std::string message_;
    IMPLEMENT_REFCOUNTING(Deliver);
};
} // namespace

int ValidateH264Fixture() {
    @autoreleasepool {
        Decoder decoder;
        if (getenv("KS_H264_EMPTY")) decoder.clip[0].sample.clear();
        if (getenv("KS_H264_WRONG_LUMA")) decoder.clip[45].luma = 128;
        if (!fixture::valid(decoder.clip)) return 2;
        decoder.prepare(getenv("KS_H264_BAD_FORMAT") != nullptr);
        decoder.run(std::atomic_bool{false});
        puts(json(decoder.report()).c_str());
        return decoder.decoded == fixture::count && !decoder.errors.count ? 0 : 2;
    }
}

void PrepareH264Probe(bool sandboxRequested) {
    @autoreleasepool {
        auto environment = NSProcessInfo.processInfo.environment;
        NSString *nonce = environment[@"KS_H264_NONCE"];
        NSString *url = environment[@"KS_H264_URL"];
        if (!sandboxRequested || ![[NSUUID alloc] initWithUUIDString:nonce ?: @""] ||
            ![url hasPrefix:@"file:///"] || ![url hasSuffix:@"/EngineKitDemo.app/Contents/Resources/fixture.html"]) return;
        token = nonce.UTF8String;
        fixtureURL = url.UTF8String;
#if KEYSTONE_H264_PRELOAD
        prepared = std::make_unique<Decoder>();
        prepared->prepare();
#endif
    }
}

bool H264RendererSandboxed(bool renderer, bool disabled) {
    // Darwin's null operation queries whether the current process has a sandbox profile.
    auto query = reinterpret_cast<int (*)(pid_t, const char *, int, ...)>(dlsym(RTLD_DEFAULT, "sandbox_check"));
    return renderer && !disabled && query && query(getpid(), nullptr, 0) == 1;
}

void StartH264Probe(CefRefPtr<CefFrame> frame, CefRefPtr<CefV8Context> context) {
    if (token.empty() || cancellation || !frame->IsMain() || frame->GetURL().ToString() != fixtureURL) return;
    auto command = CefCommandLine::GetGlobalCommandLine();
    bool sandboxed = H264RendererSandboxed(command->GetSwitchValue("type") == "renderer",
                                          command->HasSwitch("no-sandbox"));
    active = context;
    cancellation = std::make_shared<std::atomic_bool>(false);
    auto cancelled = cancellation;
    dispatch_async(dispatch_queue_create("keystone.video.probe", DISPATCH_QUEUE_SERIAL), ^{
        @autoreleasepool {
            auto decoder = std::move(prepared);
            if (!decoder) decoder = std::make_unique<Decoder>();
            bool valid = fixture::valid(decoder->clip);
            if (valid && sandboxed && !*cancelled) {
#if !KEYSTONE_H264_PRELOAD
                decoder->prepare();
#endif
                decoder->run(*cancelled);
            }
            NSMutableDictionary *report = [decoder->report() mutableCopy];
            report[@"sandboxed"] = @(sandboxed);
            report[@"validFixture"] = @(valid);
            report[@"preloaded"] = @(KEYSTONE_H264_PRELOAD != 0);
            report[@"rendererPID"] = @(getpid());
            if (!*cancelled) CefPostTask(TID_RENDERER, new Deliver(cancelled, json(report)));
        }
    });
}

void CancelH264Probe(CefRefPtr<CefV8Context> context) {
    if (active && active->IsSame(context)) {
        *cancellation = true;
        active = nullptr;
    }
}
#endif
