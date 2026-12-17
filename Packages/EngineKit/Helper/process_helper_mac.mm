// Entry point of every CEF helper process (renderer, GPU, plugin, alerts,
// utility) for any app that embeds EngineKit. Same binary in five bundles;
// Chromium picks the bundle by role. The sandbox is entered before CEF loads.
#include "AACSupport.h"
#include "AACTranscoder.h"
#include "include/cef_app.h"
#include "include/cef_sandbox_mac.h"
#include "include/wrapper/cef_library_loader.h"

#include <cstring>

int main(int argc, char *argv[]) {
    // Keep in step with EngineConfig.sandboxed: when the browser process runs
    // without the sandbox it passes --no-sandbox to its helpers.
    bool sandboxed = true;
    for (int i = 1; i < argc; ++i) {
        if (std::strcmp(argv[i], "--no-sandbox") == 0) sandboxed = false;
        if (std::strcmp(argv[i], "--type=renderer") == 0) KSAACTranscoderPrepareProcess();
    }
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
