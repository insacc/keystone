// Engine lifecycle, NSApplication integration, profiles and cookies.
#import "KSInternal.h"

#import <objc/runtime.h>

#include <unistd.h>

#include <atomic>
#include <memory>
#include <mutex>
#include <set>
#include <string>
#include <utility>

#include "include/cef_app.h"
#include "include/cef_application_mac.h"
#include "include/cef_client.h"
#include "include/cef_command_line.h"
#include "include/cef_cookie.h"
#include "include/cef_id_mappers.h"
#include "include/cef_life_span_handler.h"
#include "include/cef_request_context_handler.h"
#include "include/cef_resource_bundle.h"
#include "include/cef_version_info.h"
#include "include/wrapper/cef_helpers.h"
#include "include/wrapper/cef_library_loader.h"

#pragma mark - Browser registry and quit

namespace {

std::unique_ptr<CefScopedLibraryLoader> g_library_loader;
std::set<CefRefPtr<CefBrowser>> g_browsers;
bool g_running = false;
bool g_quitting = false;

std::mutex g_filter_mutex;
KSRequestFilterBlock g_filter = nil;

/// After the last browser closed, how long CEF gets to end its loop and shut down.
constexpr int64_t kLoopExitTimeoutSeconds = 5;
/// From the quit request: 10 s for browsers to close + kLoopExitTimeoutSeconds + margin.
constexpr int64_t kQuitDeadlineSeconds = 20;

std::atomic<bool> g_shutdown_finished{false};
bool g_loop_quit_requested = false;

/// Last resort: if quitting stalls (CEF's loop never returns, or CefShutdown hangs), end the
/// process so Sparkle's installer and the person are not left waiting. Runs on a background
/// queue so it fires even if the main thread is stuck.
void ExitIfShutdownNotFinishedAfter(int64_t seconds, NSString *reason) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, seconds * (int64_t)NSEC_PER_SEC),
                   dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        if (g_shutdown_finished.load()) return;
        NSLog(@"EngineKit: quit did not finish %@; exiting now.", reason);
        _exit(0);
    });
}

/// Ends CEF's message loop once, and arms the short deadline for it to actually end.
void EndMessageLoop() {
    if (g_loop_quit_requested) return;
    g_loop_quit_requested = true;
    NSLog(@"EngineKit: all browsers closed; ending the message loop.");
    CefQuitMessageLoop();
    ExitIfShutdownNotFinishedAfter(kLoopExitTimeoutSeconds, @"within 5 s of the last browser closing");
}

void QuitIfDone() {
    if (g_quitting && g_browsers.empty()) {
        EndMessageLoop();
    }
}

}  // namespace

namespace ks {

void RegisterBrowser(CefRefPtr<CefBrowser> browser) {
    g_browsers.insert(browser);
    if (g_quitting) {
        // Created while quitting (creation was already in flight): close it now.
        browser->GetHost()->CloseBrowser(true);
    }
}

void UnregisterBrowser(CefRefPtr<CefBrowser> browser) {
    for (auto it = g_browsers.begin(); it != g_browsers.end(); ++it) {
        if ((*it)->IsSame(browser)) {
            g_browsers.erase(it);
            break;
        }
    }
    QuitIfDone();
}

bool IsQuitting() { return g_quitting; }

KSRequestFilterBlock CurrentRequestFilter() {
    std::lock_guard<std::mutex> lock(g_filter_mutex);
    return g_filter;
}

}  // namespace ks

#pragma mark - Picture-in-picture window buttons

/// Set while a press on the picture-in-picture X or Minimize button is handled with Keystone
/// in the background.
static bool g_keep_in_background = false;

/// When "Back to tab" was last clicked (NSEvent timestamp); 0 once consumed.
static NSTimeInterval g_back_to_tab_click = 0;

/// CEF has no callback for the picture-in-picture window's buttons, so recognise a
/// button by Chromium's own (localized) label for it. `label_name` is its string's pack name.
static BOOL IsOverPictureInPictureButton(NSEvent *event, const char *label_name) {
    NSWindow *window = event.window;
    if (![NSStringFromClass(window.class) hasPrefix:@"NativeWidgetMac"]) return NO;
    int stringID = cef_id_for_pack_string_name(label_name);
    if (stringID < 0) return NO;
    NSString *expected = ks::Str(CefResourceBundle::GetGlobal()->GetLocalizedString(stringID));
    if (expected.length == 0) return NO;
    NSPoint point = [window convertPointToScreen:event.locationInWindow];
    id element = [window.contentView accessibilityHitTest:point];
    NSString *label = [element respondsToSelector:@selector(accessibilityLabel)]
        ? [element accessibilityLabel] : nil;
    NSString *title = [element respondsToSelector:@selector(accessibilityTitle)]
        ? [element accessibilityTitle] : nil;
    return [label isEqualToString:expected] || [title isEqualToString:expected];
}

/// A press on a picture-in-picture button that dismisses the window without returning to
/// its tab: X ("Close") or "Minimize".
static BOOL IsPictureInPictureDismissPress(NSEvent *event) {
    return g_running && event.type == NSEventTypeLeftMouseDown
        && (IsOverPictureInPictureButton(event, "IDS_PICTURE_IN_PICTURE_CLOSE_CONTROL_TEXT")
            || IsOverPictureInPictureButton(event, "IDS_PICTURE_IN_PICTURE_MINIMIZE_CONTROL_TEXT"));
}

static BOOL IsBackToTabClick(NSEvent *event) {
    return g_running && event.type == NSEventTypeLeftMouseUp
        && IsOverPictureInPictureButton(event, "IDS_PICTURE_IN_PICTURE_BACK_TO_TAB_CONTROL_TEXT");
}

static BOOL ShouldDelayWindowOrdering(NSView *view, SEL selector, NSEvent *event) {
    if (NSApp.active || !IsPictureInPictureDismissPress(event)) return NO;
    g_keep_in_background = true;
    return YES;
}

/// Closing or minimizing picture-in-picture must not bring Keystone in front of the app in use.
/// Adds an AppKit hook that Chromium's view does not implement; never replaces one.
static void InstallPictureInPictureDismissHook() {
    Class viewClass = NSClassFromString(@"BridgedContentView");
    SEL selector = @selector(shouldDelayWindowOrderingForEvent:);
    Method original = class_getInstanceMethod(NSView.class, selector);
    if (!viewClass || !class_addMethod(viewClass, selector, (IMP)ShouldDelayWindowOrdering,
                                       method_getTypeEncoding(original))) {
        NSLog(@"EngineKit: closing or minimizing picture-in-picture will bring Keystone to the front.");
    }
}

#pragma mark - KSApplication

@interface KSApplication () <CefAppProtocol> {
    BOOL _handlingSendEvent;
}
@end

@implementation KSApplication

- (BOOL)isHandlingSendEvent {
    return _handlingSendEvent;
}

- (void)setHandlingSendEvent:(BOOL)handlingSendEvent {
    _handlingSendEvent = handlingSendEvent;
}

- (void)sendEvent:(NSEvent *)event {
    CefScopedSendingEvent sendingEventScoper;
    // Here and not in a local event monitor: Chromium captures the mouse while a button is
    // pressed, and the mouse-up then does not always reach other monitors.
    if (IsBackToTabClick(event)) g_back_to_tab_click = event.timestamp;
    [super sendEvent:event];
    if (g_keep_in_background) {
        // Delaying alone would still activate Keystone on mouse-up.
        g_keep_in_background = false;
        [self preventWindowOrdering];
    }
}

// Browsers must close before the message loop ends; never exit directly.
- (void)terminate:(id)sender {
    if (![KSEngine isRunning]) {
        [super terminate:sender];
        return;
    }
    [KSEngine requestQuit];
}

@end

#pragma mark - CefApp

namespace {

/// Appends `value` to the comma-separated `switch_name` list, keeping any values already listed.
void AppendToListSwitch(CefRefPtr<CefCommandLine> command_line, const char *switch_name,
                        const std::string &value) {
    std::string list = value;
    if (command_line->HasSwitch(switch_name)) {
        std::string existing = command_line->GetSwitchValue(switch_name).ToString();
        if (!existing.empty()) list = existing + "," + value;
    }
    command_line->AppendSwitchWithValue(switch_name, list);
}

/// Appends `feature` to Chromium's `--disable-features` list, keeping any features already listed.
void DisableChromiumFeature(CefRefPtr<CefCommandLine> command_line, const std::string &feature) {
    AppendToListSwitch(command_line, "disable-features", feature);
}

/// Appends `feature` to Blink's `--disable-blink-features` list (web-exposed runtime features).
void DisableBlinkFeature(CefRefPtr<CefCommandLine> command_line, const std::string &feature) {
    AppendToListSwitch(command_line, "disable-blink-features", feature);
}

/// Without a default client, extension windows block shutdown until closed by hand.
/// Leave DoClose to Chromium: unlike Keystone's tabs, it owns these windows.
class ChromiumWindowClient : public CefClient, public CefLifeSpanHandler {
 public:
    CefRefPtr<CefLifeSpanHandler> GetLifeSpanHandler() override { return this; }
    void OnAfterCreated(CefRefPtr<CefBrowser> browser) override { ks::RegisterBrowser(browser); }
    void OnBeforeClose(CefRefPtr<CefBrowser> browser) override { ks::UnregisterBrowser(browser); }

 private:
    IMPLEMENT_REFCOUNTING(ChromiumWindowClient);
};

class KSApp : public CefApp, public CefBrowserProcessHandler {
 public:
    /// `extension_paths`: comma-separated folders, empty for none.
    KSApp(bool passkeys, bool mock_keychain, std::string extension_paths)
        : passkeys_(passkeys), mock_keychain_(mock_keychain), extension_paths_(std::move(extension_paths)) {}

    void OnBeforeChildProcessLaunch(CefRefPtr<CefCommandLine> command) override {
        if (command->GetSwitchValue("type") != "renderer") return;
        if (passkeys_) command->AppendSwitch("ks-passkeys");
    }

    CefRefPtr<CefBrowserProcessHandler> GetBrowserProcessHandler() override { return this; }

    CefRefPtr<CefClient> GetDefaultClient() override { return default_client_; }

    void OnBeforeCommandLineProcessing(const CefString &process_type,
                                       CefRefPtr<CefCommandLine> command_line) override {
        if (!process_type.empty()) return;
        // Show Chromium's PiP title only together with the controls, which Keystone covers
        // (see Media's PictureInPictureTitleMask). Without this it also shows when the window
        // opens and stays up on sites with little media history.
        static const char kPipTitleFeature[] = "VideoPipForceTrustedForMediaPlaybackForTesting";
        std::string features = command_line->GetSwitchValue("enable-features").ToString();
        features = features.empty() ? kPipTitleFeature : features + "," + kPipTitleFeature;
        command_line->AppendSwitchWithValue("enable-features", features);
        // FedCM's account chooser needs a Chrome browser window. Keystone's browsers are
        // Alloy style, so it dereferences null and crashes the browser process
        // (content/browser/webid). Sites fall back to popup/redirect sign-in.
        DisableChromiumFeature(command_line, "FedCm");
        // Alloy cannot present Chrome's WebAuthn UI. The helper installs either
        // the system passkey bridge or the fast rejection fallback, never Blink.
        DisableBlinkFeature(command_line, "WebAuth");
        if (mock_keychain_) command_line->AppendSwitch("use-mock-keychain");
        if (!extension_paths_.empty()) {
            command_line->AppendSwitchWithValue("load-extension", extension_paths_);
        }
    }

 private:
    bool passkeys_;
    bool mock_keychain_;
    std::string extension_paths_;
    CefRefPtr<CefClient> default_client_ = new ChromiumWindowClient();
    IMPLEMENT_REFCOUNTING(KSApp);
};

}  // namespace

#pragma mark - KSEngineSettings

@implementation KSEngineSettings
- (instancetype)init {
    if ((self = [super init])) {
        _rootCachePath = @"";
        _sandboxed = YES;
        _extensionPaths = @[];
    }
    return self;
}
@end

#pragma mark - KSEngine

static void (^g_will_quit_handler)(void) = nil;

static CefRefPtr<CefRequestContext> domainContext;
static void CheckDomain(NSString *domain, NSString *host, void (^completion)(BOOL));

@implementation KSEngine

+ (void)checkDomain:(NSString *)domain isAllowedForHost:(NSString *)host completion:(void (^)(BOOL))completion {
    CheckDomain(domain, host, completion);
}

+ (BOOL)bootstrapApplication {
    [KSApplication sharedApplication];
    return [NSApp isKindOfClass:[KSApplication class]];
}

+ (int)startWithArgc:(int)argc argv:(char **)argv settings:(KSEngineSettings *)settings {
    if (g_running) return -1;
    if (![self bootstrapApplication]) {
        NSLog(@"EngineKit: NSApp was created before KSApplication; CEF cannot run.");
        return -1;
    }
    g_library_loader = std::make_unique<CefScopedLibraryLoader>();
    if (!g_library_loader->LoadInMain()) {
        NSLog(@"EngineKit: failed to load Chromium Embedded Framework.");
        return -1;
    }

    CefMainArgs main_args(argc, argv);
    CefSettings cef;
    cef.no_sandbox = !settings.sandboxed;
    CefString(&cef.root_cache_path) = ks::Std(settings.rootCachePath);
    CefString(&cef.cache_path) = ks::Std([settings.rootCachePath stringByAppendingPathComponent:@"Default"]);
    if (settings.logFilePath) CefString(&cef.log_file) = ks::Std(settings.logFilePath);
    if (settings.userAgentProduct) CefString(&cef.user_agent_product) = ks::Std(settings.userAgentProduct);
    cef.remote_debugging_port = (int)settings.remoteDebuggingPort;
    cef.log_severity = LOGSEVERITY_WARNING;
    cef.persist_session_cookies = true;

    CefRefPtr<KSApp> app(new KSApp(settings.passkeysEnabled, settings.useMockKeychain,
                                   ks::Std([settings.extensionPaths componentsJoinedByString:@","])));
    if (!CefInitialize(main_args, cef, app.get(), nullptr)) {
        int code = CefGetExitCode();
        return code == 0 ? -1 : code;
    }
    g_running = true;
    InstallPictureInPictureDismissHook();
    return 0;
}

+ (BOOL)isRunning {
    return g_running;
}

+ (void)runMessageLoop {
    CefRunMessageLoop();
    NSLog(@"EngineKit: message loop ended.");
}

+ (void)requestQuit {
    if (!g_running || g_quitting) return;
    if (g_will_quit_handler) g_will_quit_handler();
    ks::FlushDevToolsPreferences();
    g_quitting = true;
    NSLog(@"EngineKit: quitting with %zu browsers open.", g_browsers.size());
    ExitIfShutdownNotFinishedAfter(kQuitDeadlineSeconds, @"within 20 s of the quit request");
    // Closing the pages leaves a gray window; hide it before any browser closes.
    for (NSWindow *window in [NSApp.windows copy]) [window orderOut:nil];
    if (g_browsers.empty()) {
        EndMessageLoop();
        return;
    }
    auto browsers = g_browsers;  // CloseBrowser may re-enter UnregisterBrowser.
    for (auto &browser : browsers) {
        auto context = browser->GetHost()->GetRequestContext();
        if (context) {
            auto manager = context->GetCookieManager(nullptr);
            if (manager) manager->FlushStore(nullptr);
        }
    }
    for (auto &browser : browsers) {
        browser->GetHost()->CloseBrowser(true);
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        if (!g_browsers.empty()) {
            NSLog(@"EngineKit: %zu browsers did not close within 10s; quitting anyway.", g_browsers.size());
            EndMessageLoop();
        }
    });
}

+ (void)shutdown {
    if (!g_running) {
        g_shutdown_finished.store(true);
        return;
    }
    domainContext = nullptr;
    CefShutdown();
    g_shutdown_finished.store(true);
    g_running = false;
    g_library_loader.reset();
}

+ (NSString *)versionString {
    return [NSString stringWithFormat:@"Chromium %d.%d.%d.%d (CEF %d.%d.%d)", cef_version_info(4),
                                      cef_version_info(5), cef_version_info(6), cef_version_info(7),
                                      cef_version_info(0), cef_version_info(1), cef_version_info(2)];
}

+ (NSInteger)liveBrowserCount {
    return (NSInteger)g_browsers.size();
}

+ (BOOL)consumePictureInPictureBackToTabClick {
    BOOL recent = g_back_to_tab_click > 0
        && NSProcessInfo.processInfo.systemUptime - g_back_to_tab_click < 2;
    g_back_to_tab_click = 0;
    return recent;
}

+ (void)setRequestFilter:(KSRequestFilterBlock)filter {
    std::lock_guard<std::mutex> lock(g_filter_mutex);
    g_filter = [filter copy];
}

+ (void (^)(void))willQuitHandler {
    return g_will_quit_handler;
}

+ (void)setWillQuitHandler:(void (^)(void))handler {
    g_will_quit_handler = [handler copy];
}

@end

#pragma mark - Cookies

@implementation KSCookie
- (instancetype)init {
    if ((self = [super init])) {
        _name = @"";
        _value = @"";
        _domain = @"";
        _path = @"/";
    }
    return self;
}
@end

namespace {

NSDate *DateFromBaseTime(const cef_basetime_t &value) {
    cef_time_t time = {};
    if (!cef_time_from_basetime(value, &time)) return nil;
    double seconds = 0;
    if (!cef_time_to_doublet(&time, &seconds)) return nil;
    return [NSDate dateWithTimeIntervalSince1970:seconds];
}

cef_basetime_t BaseTimeFromDate(NSDate *date) {
    cef_time_t time = {};
    cef_time_from_doublet(date.timeIntervalSince1970, &time);
    cef_basetime_t base = {};
    cef_time_to_basetime(&time, &base);
    return base;
}

/// Collects cookies; reports them when CEF releases the visitor (after the last one).
class CollectingVisitor : public CefCookieVisitor {
 public:
    explicit CollectingVisitor(void (^completion)(NSArray<KSCookie *> *))
        : completion_([completion copy]), cookies_([NSMutableArray array]) {}

    ~CollectingVisitor() override {
        NSArray *result = [cookies_ copy];
        void (^completion)(NSArray<KSCookie *> *) = completion_;
        dispatch_async(dispatch_get_main_queue(), ^{ completion(result); });
    }

    bool Visit(const CefCookie &cookie, int count, int total, bool &deleteCookie) override {
        KSCookie *item = [KSCookie new];
        item.name = ks::Str(CefString(&cookie.name));
        item.value = ks::Str(CefString(&cookie.value));
        item.domain = ks::Str(CefString(&cookie.domain));
        item.path = ks::Str(CefString(&cookie.path));
        item.secure = cookie.secure;
        item.httpOnly = cookie.httponly;
        item.expires = cookie.has_expires ? DateFromBaseTime(cookie.expires) : nil;
        [cookies_ addObject:item];
        return true;
    }

 private:
    void (^completion_)(NSArray<KSCookie *> *);
    NSMutableArray<KSCookie *> *cookies_;
    IMPLEMENT_REFCOUNTING(CollectingVisitor);
};

class SetCookieDone : public CefSetCookieCallback {
 public:
    explicit SetCookieDone(void (^completion)(BOOL)) : completion_([completion copy]) {}
    void OnComplete(bool success) override {
        void (^completion)(BOOL) = completion_;
        dispatch_async(dispatch_get_main_queue(), ^{ completion(success); });
    }

 private:
    void (^completion_)(BOOL);
    IMPLEMENT_REFCOUNTING(SetCookieDone);
};

class DeleteCookiesDone : public CefDeleteCookiesCallback {
 public:
    explicit DeleteCookiesDone(void (^completion)(NSInteger)) : completion_([completion copy]) {}
    void OnComplete(int num_deleted) override {
        void (^completion)(NSInteger) = completion_;
        dispatch_async(dispatch_get_main_queue(), ^{ completion(num_deleted); });
    }

 private:
    void (^completion_)(NSInteger);
    IMPLEMENT_REFCOUNTING(DeleteCookiesDone);
};

class CompletionDone : public CefCompletionCallback {
 public:
    explicit CompletionDone(void (^completion)(void)) : completion_([completion copy]) {}
    void OnComplete() override {
        void (^completion)(void) = completion_;
        dispatch_async(dispatch_get_main_queue(), ^{ completion(); });
    }

 private:
    void (^completion_)(void);
    IMPLEMENT_REFCOUNTING(CompletionDone);
};

/// Clears per-site "automatic downloads" rules when a profile opens. Older builds
/// could store a Block there from an unlabelled prompt, which made every later
/// download from that site fail silently.
class ProfileContextHandler : public CefRequestContextHandler {
 public:
    void OnRequestContextInitialized(CefRefPtr<CefRequestContext> context) override {
        static const char kAutomaticDownloads[] = "profile.content_settings.exceptions.automatic_downloads";
        if (!context->CanSetPreference(kAutomaticDownloads)) return;
        CefString error;
        if (!context->SetPreference(kAutomaticDownloads, nullptr, error)) {
            NSLog(@"EngineKit: cannot reset automatic downloads: %@", ks::Str(error));
        }
    }

 private:
    IMPLEMENT_REFCOUNTING(ProfileContextHandler);
};

}  // namespace

// Let Chromium enforce the public suffix list in a separate, memory-only jar.
static void CheckDomain(NSString *domain, NSString *host, void (^completion)(BOOL)) {
    if (!domainContext) {
        CefRequestContextSettings settings;
        domainContext = CefRequestContext::CreateContext(settings, nullptr);
    }
    if (!domainContext || !domainContext->GetCookieManager(new CompletionDone(^{
        auto manager = domainContext ? domainContext->GetCookieManager(nullptr) : nullptr;
        CefCookie cookie;
        CefString(&cookie.name) = "ks_domain_check";
        CefString(&cookie.value) = "1";
        CefString(&cookie.path) = "/";
        CefString(&cookie.domain) = ks::Std(domain);
        auto url = ks::Std([NSString stringWithFormat:@"https://%@/", host]);
        if (!manager || !manager->SetCookie(url, cookie, new SetCookieDone(completion))) completion(NO);
    }))) completion(NO);
}

#pragma mark - KSProfile

@implementation KSProfile {
    CefRefPtr<CefRequestContext> _context;
}

- (instancetype)initWithCachePath:(NSString *)cachePath {
    if ((self = [super init])) {
        _cachePath = [cachePath copy];
        // An empty cache_path is CEF's "incognito mode": storage and cache in memory only.
        CefRequestContextSettings settings;
        if (cachePath) {
            [[NSFileManager defaultManager] createDirectoryAtPath:cachePath withIntermediateDirectories:YES
                                                       attributes:nil error:nil];
            CefString(&settings.cache_path) = ks::Std(cachePath);
            settings.persist_session_cookies = true;
        }
        _context = CefRequestContext::CreateContext(settings, new ProfileContextHandler());
    }
    return self;
}

- (CefRefPtr<CefRequestContext>)cefContext {
    return _context;
}

- (CefRefPtr<CefCookieManager>)cookieManager {
    return _context->GetCookieManager(nullptr);
}

- (void)visitCookiesForURL:(NSString *)url completion:(void (^)(NSArray<KSCookie *> *))completion {
    auto manager = [self cookieManager];
    CefRefPtr<CollectingVisitor> visitor(new CollectingVisitor(completion));
    bool started = url ? manager->VisitUrlCookies(ks::Std(url), true, visitor)
                       : manager->VisitAllCookies(visitor);
    if (!started) {
        // The visitor is released when `visitor` goes out of scope and reports [].
    }
}

- (void)setCookie:(KSCookie *)cookie forURL:(NSString *)url completion:(void (^)(BOOL))completion {
    CefCookie value;
    CefString(&value.name) = ks::Std(cookie.name);
    CefString(&value.value) = ks::Std(cookie.value);
    CefString(&value.domain) = ks::Std(cookie.domain);
    CefString(&value.path) = ks::Std(cookie.path);
    value.secure = cookie.secure;
    value.httponly = cookie.httpOnly;
    if (cookie.expires) {
        value.has_expires = true;
        value.expires = BaseTimeFromDate(cookie.expires);
    }
    if (![self cookieManager]->SetCookie(ks::Std(url), value, new SetCookieDone(completion))) {
        completion(NO);
    }
}

- (void)deleteCookiesForURL:(NSString *)url name:(NSString *)name completion:(void (^)(NSInteger))completion {
    if (![self cookieManager]->DeleteCookies(ks::Std(url), ks::Std(name), new DeleteCookiesDone(completion))) {
        completion(0);
    }
}

- (void)flushCookies {
    auto manager = [self cookieManager];
    if (manager) manager->FlushStore(nullptr);
}

- (void)clearHTTPCache:(void (^)(void))completion {
    _context->ClearHttpCache(new CompletionDone(completion));
}

- (void)clearAuthCredentials:(void (^)(void))completion {
    _context->ClearHttpAuthCredentials(new CompletionDone(completion));
}

@end
