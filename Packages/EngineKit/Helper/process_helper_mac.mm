// Entry point of every CEF helper process (renderer, GPU, plugin, alerts,
// utility) for any app that embeds EngineKit. Same binary in five bundles;
// Chromium picks the bundle by role. The sandbox is entered before CEF loads.
#include "AACSupport.h"
#include "AACTranscoder.h"
#include "include/cef_app.h"
#include "include/cef_sandbox_mac.h"
#include "include/wrapper/cef_library_loader.h"

#include <cstring>
#include "H264Probe.h"

int main(int argc, char *argv[]) {
    // Keep in step with EngineConfig.sandboxed: when the browser process runs
    // without the sandbox it passes --no-sandbox to its helpers.
    bool sandboxed = true;
    for (int i = 1; i < argc; ++i) {
        if (std::strcmp(argv[i], "--no-sandbox") == 0) sandboxed = false;
        if (std::strcmp(argv[i], "--type=renderer") == 0) KSAACTranscoderPrepareProcess();
    }
#if KEYSTONE_H264_PROBE
    if (argc == 2 && !strcmp(argv[1], "--validate-h264-fixture")) return ValidateH264Fixture();
    // Negative control: check this renderer before sandbox entry, without loading CEF or decoding.
    if (argc == 3 && !strcmp(argv[1], "--type=renderer") && !strcmp(argv[2], "--check-h264-sandbox")) {
        return H264RendererSandboxed(true, !sandboxed) ? 0 : 2;
    }
    for (int index = 1; index < argc; ++index) {
        if (!strcmp(argv[index], "--type=renderer")) PrepareH264Probe(sandboxed);
    }
#endif
    CefScopedSandboxContext sandbox_context;
    if (sandboxed && !sandbox_context.Initialize(argc, argv)) {
        return 1;
    }

    // The framework is loaded at runtime, as the macOS sandbox requires.
    CefScopedLibraryLoader library_loader;
    if (!library_loader.LoadInHelper()) {
        return 1;
    }
    CefMainArgs main_args(argc, argv);
    return CefExecuteProcess(main_args, ks::CreateHelperApp(), nullptr);
}
