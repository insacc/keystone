// Objective-C++ layer between Swift and CEF. Spike quality: enough to learn
// how CEF behaves inside a native AppKit app, not production structure.
#import "CEFBridge.h"

#include <cstdio>
#include <memory>
#include <set>
#include <string>

#include "include/cef_app.h"
#include "include/cef_application_mac.h"
#include "include/cef_browser.h"
#include "include/cef_client.h"
#include "include/cef_command_line.h"
#include "include/cef_request_context.h"
#include "include/cef_version_info.h"
#include "include/wrapper/cef_helpers.h"
#include "include/wrapper/cef_library_loader.h"

#pragma mark - Logging

static void SpikeLog(NSString *line) {
    // stdout so `CEFSpike --selftest > log` captures results; NSLog for Console.app.
    fprintf(stdout, "%s\n", line.UTF8String);
    fflush(stdout);
}

#pragma mark - Global browser bookkeeping

namespace {

std::unique_ptr<CefScopedLibraryLoader> g_library_loader;
std::set<int> g_live_browsers;            // browser identifiers
std::set<CefRefPtr<CefBrowser>> g_browser_refs;
bool g_quitting = false;

void MaybeQuitMessageLoop() {
    if (g_quitting && g_live_browsers.empty()) {
        CefQuitMessageLoop();
    }
}

/// Every browser goes through here once created. A browser whose creation was
/// still in flight when quitting began must be closed now, or quit never finishes.
void RegisterBrowser(CefRefPtr<CefBrowser> browser) {
    g_live_browsers.insert(browser->GetIdentifier());
    g_browser_refs.insert(browser);
    if (g_quitting) {
        browser->GetHost()->CloseBrowser(true);
    }
}

}  // namespace

#pragma mark - NSApplication subclass (CefAppProtocol)

@interface SpikeApplication () <CefAppProtocol> {
    BOOL _handlingSendEvent;
}
@end

@implementation SpikeApplication

- (BOOL)isHandlingSendEvent {
    return _handlingSendEvent;
}

- (void)setHandlingSendEvent:(BOOL)handlingSendEvent {
    _handlingSendEvent = handlingSendEvent;
}

- (void)sendEvent:(NSEvent *)event {
    CefScopedSendingEvent sendingEventScoper;
    [super sendEvent:event];
}

// CEF must close every browser before the message loop exits; never let
// AppKit exit the process directly.
- (void)terminate:(id)sender {
    [CEFBridge requestQuit];
}

@end

#pragma mark - CefApp

class SpikeApp : public CefApp, public CefBrowserProcessHandler {
 public:
    CefRefPtr<CefBrowserProcessHandler> GetBrowserProcessHandler() override { return this; }

    void OnBeforeCommandLineProcessing(const CefString &process_type,
                                       CefRefPtr<CefCommandLine> command_line) override {
        if (!process_type.empty()) return;
        // Without this Chromium asks for the login keychain ("Chromium Safe
        // Storage") on first cookie write. The real app must use the keychain.
        if (!command_line->HasSwitch("use-real-keychain")) {
            command_line->AppendSwitch("use-mock-keychain");
        }
    }

    void OnContextInitialized() override {
        SpikeLog(@"SPIKE:cef context initialized");
    }

 private:
    IMPLEMENT_REFCOUNTING(SpikeApp);
};

#pragma mark - CefClient (one per CEFBrowserView)

@interface CEFBrowserView ()
- (void)cef_didCreateBrowser:(CefRefPtr<CefBrowser>)browser;
- (void)cef_didClose;
- (void)cef_title:(NSString *)title;
- (void)cef_url:(NSString *)url;
- (void)cef_loadStart;
- (void)cef_loadEnd:(NSInteger)status;
- (void)cef_console:(NSString *)message;
@property (nonatomic, readonly) NSString *logName;
@end

class SpikeClient : public CefClient,
                    public CefLifeSpanHandler,
                    public CefDisplayHandler,
                    public CefLoadHandler,
                    public CefDownloadHandler,
                    public CefPermissionHandler {
 public:
    explicit SpikeClient(CEFBrowserView *owner, NSString *name) : owner_(owner), name_(name) {}

    CefRefPtr<CefLifeSpanHandler> GetLifeSpanHandler() override { return this; }
    CefRefPtr<CefDisplayHandler> GetDisplayHandler() override { return this; }
    CefRefPtr<CefLoadHandler> GetLoadHandler() override { return this; }
    CefRefPtr<CefDownloadHandler> GetDownloadHandler() override { return this; }
    CefRefPtr<CefPermissionHandler> GetPermissionHandler() override { return this; }

    // Life span ------------------------------------------------------------
    bool OnBeforePopup(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame, int popup_id,
                       const CefString &target_url, const CefString &target_frame_name,
                       WindowOpenDisposition target_disposition, bool user_gesture,
                       const CefPopupFeatures &popupFeatures, CefWindowInfo &windowInfo,
                       CefRefPtr<CefClient> &client, CefBrowserSettings &settings,
                       CefRefPtr<CefDictionaryValue> &extra_info,
                       bool *no_javascript_access) override {
        SpikeLog([NSString stringWithFormat:@"SPIKE:popup requested by %@ url=%s gesture=%d disposition=%d",
                  name_, target_url.ToString().c_str(), user_gesture, (int)target_disposition]);
        return false;  // allow: CEF opens a default top-level popup window, opener kept.
    }

    void OnAfterCreated(CefRefPtr<CefBrowser> browser) override {
        CEF_REQUIRE_UI_THREAD();
        if (!main_browser_) {
            main_browser_ = browser;
            [owner_ cef_didCreateBrowser:browser];
        } else {
            SpikeLog([NSString stringWithFormat:@"SPIKE:popup created for %@ (browser %d, popup=%d)",
                      name_, browser->GetIdentifier(), browser->IsPopup()]);
        }
        RegisterBrowser(browser);
    }

    // Default DoClose (false) makes CEF send performClose: to the *window* that
    // hosts the view, and OnBeforeClose waits for that window to go away. For a
    // tab that is wrong: detach CEF's NSView ourselves and return true.
    bool DoClose(CefRefPtr<CefBrowser> browser) override {
        CEF_REQUIRE_UI_THREAD();
        NSView *engineView = CAST_CEF_WINDOW_HANDLE_TO_NSVIEW(browser->GetHost()->GetWindowHandle());
        [engineView removeFromSuperview];
        return true;
    }

    void OnBeforeClose(CefRefPtr<CefBrowser> browser) override {
        CEF_REQUIRE_UI_THREAD();
        g_live_browsers.erase(browser->GetIdentifier());
        g_browser_refs.erase(browser);
        if (main_browser_ && main_browser_->IsSame(browser)) {
            main_browser_ = nullptr;
            [owner_ cef_didClose];
        }
        MaybeQuitMessageLoop();
    }

    // Display --------------------------------------------------------------
    void OnTitleChange(CefRefPtr<CefBrowser> browser, const CefString &title) override {
        if (IsMain(browser)) [owner_ cef_title:Str(title)];
    }

    void OnAddressChange(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame,
                         const CefString &url) override {
        if (IsMain(browser) && frame->IsMain()) [owner_ cef_url:Str(url)];
    }

    bool OnConsoleMessage(CefRefPtr<CefBrowser> browser, cef_log_severity_t level,
                          const CefString &message, const CefString &source, int line) override {
        NSString *text = Str(message);
        if ([text hasPrefix:@"SPIKE:"]) {
            SpikeLog([NSString stringWithFormat:@"%@ [%@]", text, name_]);
        }
        if (IsMain(browser)) [owner_ cef_console:text];
        return false;
    }

    // Load -----------------------------------------------------------------
    void OnLoadStart(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame,
                     TransitionType transition_type) override {
        if (IsMain(browser) && frame->IsMain()) {
            SpikeLog([NSString stringWithFormat:@"SPIKE:load start %@ %s transition=0x%x", name_,
                      frame->GetURL().ToString().c_str(), (unsigned)transition_type]);
            [owner_ cef_loadStart];
        }
    }

    void OnLoadEnd(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame,
                   int httpStatusCode) override {
        if (IsMain(browser) && frame->IsMain()) [owner_ cef_loadEnd:httpStatusCode];
    }

    void OnLoadError(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame, ErrorCode errorCode,
                     const CefString &errorText, const CefString &failedUrl) override {
        if (frame->IsMain()) {
            SpikeLog([NSString stringWithFormat:@"SPIKE:load error %@ %d %s %s", name_, (int)errorCode,
                      errorText.ToString().c_str(), failedUrl.ToString().c_str()]);
        }
    }

    // Downloads (Alloy style cancels downloads unless the client accepts them)
    bool OnBeforeDownload(CefRefPtr<CefBrowser> browser, CefRefPtr<CefDownloadItem> download_item,
                          const CefString &suggested_name,
                          CefRefPtr<CefBeforeDownloadCallback> callback) override {
        NSString *dir = [NSHomeDirectory() stringByAppendingPathComponent:@"Downloads/CEFSpike"];
        [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES
                                                   attributes:nil error:nil];
        NSString *path = [dir stringByAppendingPathComponent:Str(suggested_name)];
        SpikeLog([NSString stringWithFormat:@"SPIKE:download start %@ -> %@", name_, path]);
        callback->Continue(path.UTF8String, false);
        return true;
    }

    void OnDownloadUpdated(CefRefPtr<CefBrowser> browser, CefRefPtr<CefDownloadItem> download_item,
                           CefRefPtr<CefDownloadItemCallback> callback) override {
        if (download_item->IsComplete()) {
            SpikeLog([NSString stringWithFormat:@"SPIKE:download complete %@ bytes=%lld path=%s", name_,
                      download_item->GetReceivedBytes(),
                      download_item->GetFullPath().ToString().c_str()]);
        }
    }

    // Permissions (spike: grant everything and log it) ----------------------
    bool OnRequestMediaAccessPermission(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame,
                                        const CefString &requesting_origin,
                                        uint32_t requested_permissions,
                                        CefRefPtr<CefMediaAccessCallback> callback) override {
        SpikeLog([NSString stringWithFormat:@"SPIKE:media access %@ origin=%s mask=0x%x", name_,
                  requesting_origin.ToString().c_str(), requested_permissions]);
        callback->Continue(requested_permissions);
        return true;
    }

    bool OnShowPermissionPrompt(CefRefPtr<CefBrowser> browser, uint64_t prompt_id,
                                const CefString &requesting_origin, uint32_t requested_permissions,
                                CefRefPtr<CefPermissionPromptCallback> callback) override {
        SpikeLog([NSString stringWithFormat:@"SPIKE:permission prompt %@ origin=%s mask=0x%x", name_,
                  requesting_origin.ToString().c_str(), requested_permissions]);
        callback->Continue(CEF_PERMISSION_RESULT_ACCEPT);
        return true;
    }

 private:
    bool IsMain(CefRefPtr<CefBrowser> browser) const {
        return main_browser_ && main_browser_->IsSame(browser);
    }
    static NSString *Str(const CefString &s) {
        return [NSString stringWithUTF8String:s.ToString().c_str()] ?: @"";
    }

    __weak CEFBrowserView *owner_;
    NSString *name_;
    CefRefPtr<CefBrowser> main_browser_;

    IMPLEMENT_REFCOUNTING(SpikeClient);
};

/// Client for browsers that have no CEFBrowserView (top-level windows, DevTools).
class TopLevelClient : public CefClient, public CefLifeSpanHandler, public CefDisplayHandler {
 public:
    explicit TopLevelClient(NSString *name) : name_(name) {}
    CefRefPtr<CefLifeSpanHandler> GetLifeSpanHandler() override { return this; }
    CefRefPtr<CefDisplayHandler> GetDisplayHandler() override { return this; }

    void OnAfterCreated(CefRefPtr<CefBrowser> browser) override {
        RegisterBrowser(browser);
        SpikeLog([NSString stringWithFormat:@"SPIKE:top-level browser created %@ id=%d", name_,
                  browser->GetIdentifier()]);
    }
    void OnBeforeClose(CefRefPtr<CefBrowser> browser) override {
        g_live_browsers.erase(browser->GetIdentifier());
        g_browser_refs.erase(browser);
        MaybeQuitMessageLoop();
    }
    bool OnConsoleMessage(CefRefPtr<CefBrowser> browser, cef_log_severity_t level,
                          const CefString &message, const CefString &source, int line) override {
        std::string text = message.ToString();
        if (text.rfind("SPIKE:", 0) == 0) {
            SpikeLog([NSString stringWithFormat:@"%s [%@]", text.c_str(), name_]);
        }
        return false;
    }

 private:
    NSString *name_;
    IMPLEMENT_REFCOUNTING(TopLevelClient);
};

#pragma mark - CEFBridge

@implementation CEFBridge

static NSString *RootCachePath(void) {
    NSString *base = NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES)
                         .firstObject;
    return [base stringByAppendingPathComponent:@"CEFSpike"];
}

+ (BOOL)startWithArgc:(int)argc argv:(char **)argv {
    g_library_loader = std::make_unique<CefScopedLibraryLoader>();
    if (!g_library_loader->LoadInMain()) {
        SpikeLog(@"SPIKE:failed to load the CEF framework");
        return NO;
    }

    [SpikeApplication sharedApplication];
    if (![NSApp isKindOfClass:[SpikeApplication class]]) {
        SpikeLog(@"SPIKE:NSApp is not SpikeApplication; something touched NSApp before CEF init");
        return NO;
    }

    CefMainArgs main_args(argc, argv);
    CefSettings settings;
    settings.no_sandbox = true;  // spike: no cef_sandbox.a / seatbelt in the helpers
    CefString(&settings.root_cache_path) = RootCachePath().UTF8String;
    CefString(&settings.cache_path) = [RootCachePath() stringByAppendingPathComponent:@"Default"].UTF8String;
    settings.log_severity = LOGSEVERITY_WARNING;
    CefString(&settings.log_file) = [RootCachePath() stringByAppendingPathComponent:@"cef.log"].UTF8String;

    CefRefPtr<SpikeApp> app(new SpikeApp);
    if (!CefInitialize(main_args, settings, app.get(), nullptr)) {
        SpikeLog([NSString stringWithFormat:@"SPIKE:CefInitialize failed, exit code %d", CefGetExitCode()]);
        return NO;
    }
    return YES;
}

+ (void)runMessageLoop {
    CefRunMessageLoop();
}

+ (void)requestQuit {
    if (g_quitting) return;
    g_quitting = true;
    if (g_live_browsers.empty()) {
        CefQuitMessageLoop();
        return;
    }
    SpikeLog([NSString stringWithFormat:@"SPIKE:quit requested, closing %zu browsers", g_live_browsers.size()]);
    // Copy: CloseBrowser may synchronously call OnBeforeClose and mutate the set.
    auto browsers = g_browser_refs;
    for (auto &browser : browsers) {
        browser->GetHost()->CloseBrowser(true);
    }
    // Watchdog: report (and stop waiting for) browsers that never close.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 15 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        if (!g_live_browsers.empty()) {
            SpikeLog([NSString stringWithFormat:@"SPIKE:quit watchdog: %zu browsers did not close in 15s",
                      g_live_browsers.size()]);
            CefQuitMessageLoop();
        }
    });
}

+ (void)shutdown {
    CefShutdown();
    g_library_loader.reset();
}

+ (NSString *)versionString {
    return [NSString stringWithFormat:@"CEF %d.%d.%d / Chromium %d.%d.%d.%d", cef_version_info(0),
                                      cef_version_info(1), cef_version_info(2), cef_version_info(4),
                                      cef_version_info(5), cef_version_info(6), cef_version_info(7)];
}

+ (NSString *)rootCachePath {
    return RootCachePath();
}

+ (NSInteger)liveBrowserCount {
    return (NSInteger)g_live_browsers.size();
}

+ (void)openTopLevelWindowWithURL:(NSString *)url style:(CEFRuntimeStyle)style {
    CefWindowInfo info;
    info.runtime_style = style == CEFRuntimeStyleChrome ? CEF_RUNTIME_STYLE_CHROME : CEF_RUNTIME_STYLE_ALLOY;
    info.bounds = CefRect(80, 80, 1100, 760);
    NSString *name = style == CEFRuntimeStyleChrome ? @"top-level-chrome" : @"top-level-alloy";
    CefBrowserSettings browser_settings;
    CefBrowserHost::CreateBrowser(info, new TopLevelClient(name), url.UTF8String, browser_settings, nullptr,
                                  nullptr);
}

@end

#pragma mark - CEFContext

@interface CEFContext ()
- (CefRefPtr<CefRequestContext>)cef_context;
@end

@implementation CEFContext {
    CefRefPtr<CefRequestContext> _context;
}

- (instancetype)initWithName:(NSString *)name {
    if ((self = [super init])) {
        _name = [name copy];
        _cachePath = [[CEFBridge rootCachePath] stringByAppendingPathComponent:name];
        CefRequestContextSettings settings;
        CefString(&settings.cache_path) = _cachePath.UTF8String;
        settings.persist_session_cookies = true;
        _context = CefRequestContext::CreateContext(settings, nullptr);
    }
    return self;
}

- (CefRefPtr<CefRequestContext>)cef_context {
    return _context;
}

@end

#pragma mark - CEFBrowserView

@implementation CEFBrowserView {
    CefRefPtr<CefBrowser> _browser;
    CefRefPtr<SpikeClient> _client;
    NSString *_initialURL;
    CEFContext *_context;
    CEFRuntimeStyle _style;
    BOOL _creationRequested;
    NSString *_pendingScript;
}

- (instancetype)initWithFrame:(NSRect)frame url:(NSString *)url context:(CEFContext *)context
                        style:(CEFRuntimeStyle)style {
    if ((self = [super initWithFrame:frame])) {
        _initialURL = [url copy];
        _context = context;
        _style = style;
        _title = @"";
        _currentURL = url;
        _logName = context ? context.name : @"default";
        self.autoresizesSubviews = YES;
    }
    return self;
}

// Create the browser once the view is in a window, so it gets a real parent and size.
- (void)viewDidMoveToWindow {
    [super viewDidMoveToWindow];
    if (self.window == nil || _creationRequested) return;
    _creationRequested = YES;

    CefWindowInfo info;
    NSRect bounds = self.bounds;
    info.SetAsChild(CAST_NSVIEW_TO_CEF_WINDOW_HANDLE(self),
                    CefRect(0, 0, (int)NSWidth(bounds), (int)NSHeight(bounds)));
    // Note: with a parent view CEF forces Alloy style on macOS regardless of this.
    info.runtime_style = _style == CEFRuntimeStyleChrome ? CEF_RUNTIME_STYLE_CHROME : CEF_RUNTIME_STYLE_ALLOY;

    _client = new SpikeClient(self, _logName);
    CefBrowserSettings settings;
    CefRefPtr<CefRequestContext> requestContext = _context ? [_context cef_context] : nullptr;
    CefBrowserHost::CreateBrowser(info, _client, _initialURL.UTF8String, settings, nullptr, requestContext);
}

- (void)cef_didCreateBrowser:(CefRefPtr<CefBrowser>)browser {
    _browser = browser;
    _browserCreated = YES;
    _actualStyle = browser->GetHost()->GetRuntimeStyle() == CEF_RUNTIME_STYLE_CHROME ? CEFRuntimeStyleChrome
                                                                                     : CEFRuntimeStyleAlloy;
    NSView *browserView = CAST_CEF_WINDOW_HANDLE_TO_NSVIEW(browser->GetHost()->GetWindowHandle());
    browserView.frame = self.bounds;
    browserView.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    if (_pendingScript) {
        [self executeJavaScript:_pendingScript];
        _pendingScript = nil;
    }
}

- (void)cef_didClose {
    _browser = nullptr;
    _client = nullptr;
}

- (void)cef_title:(NSString *)title {
    _title = title;
    if ([self.delegate respondsToSelector:@selector(browserView:didChangeTitle:)]) {
        [self.delegate browserView:self didChangeTitle:title];
    }
}

- (void)cef_url:(NSString *)url {
    _currentURL = url;
    if ([self.delegate respondsToSelector:@selector(browserView:didChangeURL:)]) {
        [self.delegate browserView:self didChangeURL:url];
    }
}

- (void)cef_loadStart {
    _mainFrameLoadCount += 1;
}

- (void)cef_loadEnd:(NSInteger)status {
    if ([self.delegate respondsToSelector:@selector(browserView:didFinishLoadingWithStatus:)]) {
        [self.delegate browserView:self didFinishLoadingWithStatus:status];
    }
}

- (void)cef_console:(NSString *)message {
    if ([self.delegate respondsToSelector:@selector(browserView:consoleMessage:)]) {
        [self.delegate browserView:self consoleMessage:message];
    }
}

- (NSRect)engineViewFrame {
    if (!_browser) return NSZeroRect;
    return CAST_CEF_WINDOW_HANDLE_TO_NSVIEW(_browser->GetHost()->GetWindowHandle()).frame;
}

- (void)loadURL:(NSString *)url {
    if (_browser) _browser->GetMainFrame()->LoadURL(url.UTF8String);
}

- (void)reload {
    if (_browser) _browser->Reload();
}

- (void)executeJavaScript:(NSString *)script {
    if (!_browser) {
        _pendingScript = [script copy];
        return;
    }
    _browser->GetMainFrame()->ExecuteJavaScript(script.UTF8String, "spike://probe", 0);
}

- (void)showDevTools {
    if (!_browser) return;
    CefWindowInfo info;
    info.bounds = CefRect(120, 120, 1000, 700);
    CefBrowserSettings settings;
    _browser->GetHost()->ShowDevTools(info, new TopLevelClient(@"devtools"), settings, CefPoint());
}

- (void)clickAtX:(int)x y:(int)y {
    if (!_browser) return;
    CefMouseEvent event;
    event.x = x;
    event.y = y;
    auto host = _browser->GetHost();
    host->SetFocus(true);
    host->SendMouseMoveEvent(event, false);
    host->SendMouseClickEvent(event, MBT_LEFT, false, 1);
    host->SendMouseClickEvent(event, MBT_LEFT, true, 1);
}

- (void)setBrowserHidden:(BOOL)hidden {
    self.hidden = hidden;
    if (_browser) _browser->GetHost()->WasHidden(hidden);
}

- (void)closeBrowser {
    if (_browser) _browser->GetHost()->CloseBrowser(true);
}

@end
