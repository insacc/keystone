// Docked DevTools, mirroring Chrome's DevToolsWindow + DevToolsUIBindings.
//
// - The frontend is Chrome's bundled DevTools page in its own Alloy browser, a
//   child of `_frontendHost`. Docked, the host fills the inspected KSBrowserView
//   and the page's engine view sits above it at the rectangle the frontend asks
//   for (setInspectedPageBounds), so the DevTools page draws its own splitter,
//   dock-side menu and close button. Undocked, the host moves into a window.
// - The renderer helper (Helper/DevToolsHostBinding.mm) gives the page Chrome's
//   `DevToolsHost` bridge. Embedder messages arrive here as `ks.devtools.*`
//   process messages; calls into the page go back as `ks.devtools.call`, which
//   runs `DevToolsAPI[method](...)`.
// - Protocol traffic uses a flattened session the frontend owns
//   (Target.attachToTarget on the inspected page), so it never collides with
//   EngineKit's own DevTools calls, and detaching resets whatever DevTools enabled.
// - Preferences (dock side, split sizes, ...) live in DevToolsPreferences.json in
//   the profile directory, shared by every frontend of that profile. A profile
//   without a directory (incognito) keeps them in memory, per frontend.
#import "KSDevToolsFrontend.h"

#include <cctype>
#include <cmath>
#include <cstring>
#include <set>

#include "include/cef_client.h"
#include "include/cef_parser.h"
#include "include/wrapper/cef_helpers.h"

namespace {

NSString *const kFrontendURL = @"devtools://devtools/bundled/devtools_app.html?can_dock=true";
NSString *const kFrontendURLPrefix = @"devtools://devtools/";
NSString *const kPreferencesFileName = @"DevToolsPreferences.json";
NSString *const kUndockedFramePreference = @"ks.undockedFrame";
constexpr NSUInteger kMaxMessageChunkLength = 1024 * 1024;
constexpr NSUInteger kStreamChunkBytes = 3 * 256 * 1024;  // multiple of 3: chunks are base64'd one by one
constexpr NSTimeInterval kPreferencesWriteDelay = 0.5;
constexpr double kZoomStep = 0.5;
constexpr NSSize kUndockedDefaultSize = {800, 600};

id ParseJSON(NSData *data) {
    return data.length ? [NSJSONSerialization JSONObjectWithData:data options:NSJSONReadingFragmentsAllowed error:nil]
                       : nil;
}

id ParseJSONString(NSString *text) {
    return ParseJSON([text dataUsingEncoding:NSUTF8StringEncoding]);
}

NSString *WriteJSON(id object) {
    NSData *data = [NSJSONSerialization dataWithJSONObject:object options:NSJSONWritingFragmentsAllowed error:nil];
    return data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : nil;
}

template <typename T>
T *As(id object) {
    return [object isKindOfClass:[T class]] ? (T *)object : nil;
}

CefRefPtr<CefValue> ToCefValue(id object) {
    CefRefPtr<CefValue> value = CefValue::Create();
    if (NSString *string = As<NSString>(object)) {
        value->SetString(ks::Std(string));
    } else if (NSNumber *number = As<NSNumber>(object)) {
        if (CFGetTypeID((__bridge CFTypeRef)number) == CFBooleanGetTypeID()) {
            value->SetBool(number.boolValue);
        } else if (std::strcmp(number.objCType, @encode(double)) == 0 ||
                   std::strcmp(number.objCType, @encode(float)) == 0 || number.longLongValue > INT32_MAX ||
                   number.longLongValue < INT32_MIN) {
            value->SetDouble(number.doubleValue);
        } else {
            value->SetInt(number.intValue);
        }
    } else if (NSDictionary *dictionary = As<NSDictionary>(object)) {
        CefRefPtr<CefDictionaryValue> converted = CefDictionaryValue::Create();
        for (id key in dictionary) {
            if (NSString *name = As<NSString>(key)) converted->SetValue(ks::Std(name), ToCefValue(dictionary[key]));
        }
        value->SetDictionary(converted);
    } else if (NSArray *array = As<NSArray>(object)) {
        CefRefPtr<CefListValue> converted = CefListValue::Create();
        for (NSUInteger index = 0; index < array.count; ++index) {
            converted->SetValue(index, ToCefValue(array[index]));
        }
        value->SetList(converted);
    } else {
        value->SetNull();
    }
    return value;
}

/// CSS colour for a system colour in the app's current appearance.
NSString *CSSColor(NSColor *color) {
    __block NSString *css = @"transparent";
    void (^convert)(void) = ^{
        NSColor *rgb = [color colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
        if (!rgb) return;
        css = [NSString stringWithFormat:@"rgba(%d, %d, %d, %.3f)", (int)lround(rgb.redComponent * 255),
                                         (int)lround(rgb.greenComponent * 255),
                                         (int)lround(rgb.blueComponent * 255), rgb.alphaComponent];
    };
    NSAppearance *appearance = NSApp.effectiveAppearance;
    if (appearance) {
        [appearance performAsCurrentDrawingAppearance:convert];
    } else {
        convert();
    }
    return css;
}

/// File name DevTools suggests for a save: the URL's last path component.
NSString *SuggestedFileName(NSString *url) {
    NSString *name = [NSURL URLWithString:url].lastPathComponent;
    if (name.length == 0 || [name isEqualToString:@"/"]) name = url.lastPathComponent;
    return name.length ? name : @"download";
}

NSURLSession *ResourceSession() {
    static NSURLSession *session = [NSURLSession
        sessionWithConfiguration:NSURLSessionConfiguration.ephemeralSessionConfiguration];
    return session;
}

}  // namespace

namespace ks {

bool PeekTopLevelSessionID(const char *bytes, size_t size, std::string *session_id, size_t *member_start) {
    static constexpr char kKey[] = "\"sessionId\"";
    constexpr size_t kKeyLength = sizeof(kKey) - 1;
    if (!bytes || size == 0 || !memmem(bytes, size, kKey, kKeyLength)) return false;

    // Fast path: Chromium appends the session id as the last member, `...,"sessionId":"<id>"}`.
    // Ids contain no quotes or escapes, and an escaped quote inside a string value is always
    // preceded by a backslash, so this cannot match text nested inside another value.
    size_t end = size;
    while (end > 0 && std::isspace((unsigned char)bytes[end - 1])) --end;
    if (end >= 2 && bytes[end - 1] == '}' && bytes[end - 2] == '"') {
        size_t value_end = end - 2;
        size_t value_start = value_end;
        while (value_start > 0 && bytes[value_start - 1] != '"') --value_start;
        if (value_start > 0) {
            size_t cursor = value_start - 1;  // the value's opening quote
            while (cursor > 0 && std::isspace((unsigned char)bytes[cursor - 1])) --cursor;
            if (cursor > 0 && bytes[cursor - 1] == ':') {
                --cursor;
                while (cursor > 0 && std::isspace((unsigned char)bytes[cursor - 1])) --cursor;
                if (cursor >= kKeyLength && std::memcmp(bytes + cursor - kKeyLength, kKey, kKeyLength) == 0) {
                    size_t key_start = cursor - kKeyLength;
                    while (key_start > 0 && std::isspace((unsigned char)bytes[key_start - 1])) --key_start;
                    if (key_start > 0 && (bytes[key_start - 1] == ',' || bytes[key_start - 1] == '{')) {
                        session_id->assign(bytes + value_start, value_end - value_start);
                        *member_start = bytes[key_start - 1] == ',' ? key_start - 1 : key_start;
                        return true;
                    }
                }
            }
        }
    }

    // Anything else that mentions a session id: parse it.
    NSData *data = [NSData dataWithBytesNoCopy:(void *)bytes length:size freeWhenDone:NO];
    NSString *found = As<NSString>(As<NSDictionary>(ParseJSON(data))[@"sessionId"]);
    if (found.length == 0) return false;
    *session_id = ks::Std(found);
    *member_start = std::string::npos;
    return true;
}

}  // namespace ks

#pragma mark - Preferences

/// DevTools' preferences for one profile, shared by all of its frontends. Writes are
/// debounced and atomic; a missing or corrupt file starts empty.
@interface KSDevToolsPreferences : NSObject
/// Without a directory: a new store that is never written to disk.
+ (instancetype)storeForDirectory:(nullable NSString *)directory;
+ (void)flushAll;
@property (nonatomic, readonly) NSDictionary<NSString *, NSString *> *all;
- (nullable NSString *)valueForName:(NSString *)name;
- (void)setValue:(NSString *)value forName:(NSString *)name;
- (void)removeValueForName:(NSString *)name;
- (void)clear;
- (void)flush;
@end

@implementation KSDevToolsPreferences {
    NSString *_path;
    NSMutableDictionary<NSString *, NSString *> *_values;
    BOOL _dirty;
    BOOL _writeScheduled;
}

+ (NSMutableDictionary<NSString *, KSDevToolsPreferences *> *)stores {
    static NSMutableDictionary *stores = [NSMutableDictionary dictionary];
    return stores;
}

+ (instancetype)storeForDirectory:(NSString *)directory {
    if (!directory) return [[KSDevToolsPreferences alloc] initWithPath:nil];
    static dispatch_once_t observeTermination;
    dispatch_once(&observeTermination, ^{
        [NSNotificationCenter.defaultCenter addObserverForName:NSApplicationWillTerminateNotification object:nil
                                                         queue:nil
                                                    usingBlock:^(NSNotification *) { [KSDevToolsPreferences flushAll]; }];
    });
    KSDevToolsPreferences *store = self.stores[directory];
    if (!store) {
        store = [[KSDevToolsPreferences alloc] initWithPath:[directory stringByAppendingPathComponent:kPreferencesFileName]];
        self.stores[directory] = store;
    }
    return store;
}

+ (void)flushAll {
    for (KSDevToolsPreferences *store in self.stores.allValues) [store flush];
}

- (instancetype)initWithPath:(NSString *)path {
    if ((self = [super init])) {
        _path = [path copy];
        _values = [NSMutableDictionary dictionary];
        NSDictionary *stored = path ? As<NSDictionary>(ParseJSON([NSData dataWithContentsOfFile:path])) : nil;
        for (id key in stored) {
            NSString *value = As<NSString>(stored[key]);
            if (As<NSString>(key) && value) _values[key] = value;
        }
    }
    return self;
}

- (NSDictionary<NSString *, NSString *> *)all {
    return [_values copy];
}

- (NSString *)valueForName:(NSString *)name {
    return _values[name];
}

- (void)setValue:(NSString *)value forName:(NSString *)name {
    if ([_values[name] isEqualToString:value]) return;
    _values[name] = [value copy];
    [self ks_changed];
}

- (void)removeValueForName:(NSString *)name {
    if (!_values[name]) return;
    [_values removeObjectForKey:name];
    [self ks_changed];
}

- (void)clear {
    [_values removeAllObjects];
    [self ks_changed];
}

- (void)ks_changed {
    _dirty = YES;
    if (_writeScheduled) return;
    _writeScheduled = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kPreferencesWriteDelay * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
                       self->_writeScheduled = NO;
                       [self flush];
                   });
}

- (void)flush {
    if (!_path || !_dirty) return;
    _dirty = NO;
    NSData *data = [NSJSONSerialization dataWithJSONObject:_values options:NSJSONWritingSortedKeys error:nil];
    if (![data writeToFile:_path atomically:YES]) NSLog(@"EngineKit: could not write %@", _path);
}

@end

namespace ks {

void FlushDevToolsPreferences() { [KSDevToolsPreferences flushAll]; }

}  // namespace ks

#pragma mark - Frontend client

@interface KSDevToolsFrontend ()
- (void)ks_frontendCreated:(CefRefPtr<CefBrowser>)browser;
- (void)ks_frontendClosedByEngine;
- (void)ks_processMessage:(CefRefPtr<CefProcessMessage>)message;
- (void)ks_openInNewTab:(NSString *)url;
@end

namespace {

bool IsFrontendURL(NSString *url) {
    return [url hasPrefix:kFrontendURLPrefix];
}

bool IsWebURL(NSString *url) {
    return [url hasPrefix:@"http://"] || [url hasPrefix:@"https://"];
}

/// CefClient of one DevTools frontend browser.
class DevToolsFrontendClient : public CefClient,
                               public CefLifeSpanHandler,
                               public CefLoadHandler,
                               public CefRequestHandler,
                               public CefContextMenuHandler {
 public:
    /// `host` is the NSView the browser is created in. CEF keeps only a raw pointer to it
    /// while it creates and closes the browser, so the client keeps it alive until
    /// OnBeforeClose: the frontend object (and with it its own reference) may be released
    /// as soon as DevTools is toggled closed, long before CEF is done with the view.
    DevToolsFrontendClient(KSDevToolsFrontend *owner, NSView *host) : owner_(owner), host_(host) {}

    /// The browser was never created (CreateBrowser failed): nothing in CEF uses the host.
    void ReleaseHost() { host_ = nil; }

    CefRefPtr<CefLifeSpanHandler> GetLifeSpanHandler() override { return this; }
    CefRefPtr<CefLoadHandler> GetLoadHandler() override { return this; }
    CefRefPtr<CefRequestHandler> GetRequestHandler() override { return this; }
    CefRefPtr<CefContextMenuHandler> GetContextMenuHandler() override { return this; }

    void OnAfterCreated(CefRefPtr<CefBrowser> browser) override {
        CEF_REQUIRE_UI_THREAD();
        ks::RegisterBrowser(browser);
        KSDevToolsFrontend *owner = owner_;
        if (owner) {
            [owner ks_frontendCreated:browser];
        } else {
            browser->GetHost()->CloseBrowser(true);  // closed while it was being created
        }
    }

    // Hosted in our own view: detach CEF's view instead of letting CEF close a window.
    bool DoClose(CefRefPtr<CefBrowser> browser) override {
        NSView *engineView = CAST_CEF_WINDOW_HANDLE_TO_NSVIEW(browser->GetHost()->GetWindowHandle());
        [engineView removeFromSuperview];
        return true;
    }

    void OnBeforeClose(CefRefPtr<CefBrowser> browser) override {
        CEF_REQUIRE_UI_THREAD();
        KSDevToolsFrontend *owner = owner_;
        [owner ks_frontendClosedByEngine];
        ks::UnregisterBrowser(browser);
        // CEF may still touch the host while this close unwinds: release it on a later turn.
        NSView *host = host_;
        host_ = nil;
        if (host) {
            dispatch_async(dispatch_get_main_queue(), ^{
                [host removeFromSuperview];
            });
        }
    }

    bool OnBeforePopup(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame, int popup_id,
                       const CefString &target_url, const CefString &target_frame_name,
                       WindowOpenDisposition target_disposition, bool user_gesture,
                       const CefPopupFeatures &features, CefWindowInfo &windowInfo, CefRefPtr<CefClient> &client,
                       CefBrowserSettings &settings, CefRefPtr<CefDictionaryValue> &extra_info,
                       bool *no_javascript_access) override {
        NSString *url = ks::Str(target_url);
        KSDevToolsFrontend *owner = owner_;
        if (IsWebURL(url)) [owner ks_openInNewTab:url];
        return true;
    }

    void OnLoadEnd(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame, int status) override {
        if (frame->IsMain() && status != 200) {
            NSLog(@"EngineKit: DevTools frontend loaded with HTTP status %d", status);
        }
    }

    void OnLoadError(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame, ErrorCode code,
                     const CefString &text, const CefString &url) override {
        if (frame->IsMain()) {
            NSLog(@"EngineKit: DevTools frontend failed to load %@: %@ (%d)", ks::Str(url), ks::Str(text), (int)code);
        }
    }

    // The frontend may only show Chrome's DevTools page; links open as tabs.
    bool OnBeforeBrowse(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame, CefRefPtr<CefRequest> request,
                        bool user_gesture, bool is_redirect) override {
        if (!frame->IsMain()) return false;
        NSString *url = ks::Str(request->GetURL());
        if (IsFrontendURL(url)) return false;
        KSDevToolsFrontend *owner = owner_;
        if (IsWebURL(url)) [owner ks_openInNewTab:url];
        return true;
    }

    bool OnOpenURLFromTab(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame, const CefString &target_url,
                          WindowOpenDisposition target_disposition, bool user_gesture) override {
        NSString *url = ks::Str(target_url);
        KSDevToolsFrontend *owner = owner_;
        if (IsWebURL(url)) [owner ks_openInNewTab:url];
        return true;
    }

    void OnRenderProcessTerminated(CefRefPtr<CefBrowser> browser, TerminationStatus status, int error_code,
                                   const CefString &error_string) override {
        NSLog(@"EngineKit: DevTools frontend renderer ended (status %d); closing DevTools.", (int)status);
        KSDevToolsFrontend *owner = owner_;
        [owner closeFrontend];
    }

    // DevTools draws its own menus (DevToolsHost.showContextMenuAtPoint).
    void OnBeforeContextMenu(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame,
                             CefRefPtr<CefContextMenuParams> params, CefRefPtr<CefMenuModel> model) override {
        model->Clear();
    }

    bool OnProcessMessageReceived(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame,
                                  CefProcessId source_process, CefRefPtr<CefProcessMessage> message) override {
        std::string name = message->GetName();
        if (name.rfind("ks.devtools.", 0) != 0) return false;
        // Only the DevTools page's own main frame may talk to the embedder.
        if (!frame || !frame->IsMain() || !IsFrontendURL(ks::Str(frame->GetURL()))) return true;
        KSDevToolsFrontend *owner = owner_;
        [owner ks_processMessage:message];
        return true;
    }

 private:
    __weak KSDevToolsFrontend *owner_;
    NSView *host_;  // strong; see the constructor
    IMPLEMENT_REFCOUNTING(DevToolsFrontendClient);
};

}  // namespace

#pragma mark - KSDevToolsFrontend

@implementation KSDevToolsFrontend {
    __weak KSBrowserView *_inspected;
    KSProfile *_profile;
    KSDevToolsPreferences *_preferences;
    NSView *_frontendHost;
    NSWindow *_undockedWindow;
    CefRefPtr<DevToolsFrontendClient> _client;
    CefRefPtr<CefBrowser> _browser;

    NSString *_sessionID;              // the session on the inspected page
    std::set<std::string> _sessionIDs;  // it and every child session DevTools attached
    BOOL _sessionReady;
    NSInteger _attachGeneration;
    NSMutableArray<NSString *> *_pendingProtocolMessages;
    NSMutableString *_pendingFrontendMessage;

    BOOL _started;
    BOOL _creating;
    BOOL _closed;
    BOOL _hidden;
    BOOL _loaded;
    BOOL _docked;
    BOOL _hasInspectedBounds;
    NSRect _inspectedBounds;  // frontend CSS pixels, top-left origin
    double _zoomLevel;
    NSString *_inspectedURL;
    NSMutableDictionary<NSString *, NSString *> *_savedPaths;
}

- (instancetype)initWithInspectedView:(KSBrowserView *)view {
    if ((self = [super init])) {
        _inspected = view;
        _profile = view.profile;
        _preferences = [KSDevToolsPreferences storeForDirectory:view.profile.cachePath];
        _docked = YES;
        _pendingProtocolMessages = [NSMutableArray array];
        _savedPaths = [NSMutableDictionary dictionary];
        _inspectedURL = @"";

        // Behind the page: the page's view covers it until the frontend reports where the
        // page goes. It stays visible (just covered) so the DevTools page lays itself out.
        _frontendHost = [[NSView alloc] initWithFrame:view.bounds];
        _frontendHost.autoresizesSubviews = YES;
        _frontendHost.wantsLayer = YES;
        _frontendHost.layer.backgroundColor = NSColor.windowBackgroundColor.CGColor;
        [view addSubview:_frontendHost positioned:NSWindowBelow relativeTo:[view ks_pageEngineView]];
    }
    return self;
}

- (void)start {
    if (_started || _closed) return;
    _started = YES;
    // The attach (and a failure's -closeFrontend) can run before this returns: Target.*
    // commands often reply synchronously. That is why this is not in -init: the view must
    // already hold us, so -ks_devToolsFrontendClosed: can drop us if it fails.
    __weak KSDevToolsFrontend *weakSelf = self;
    [self ks_attachSession:^(BOOL attached) {
        KSDevToolsFrontend *frontend = weakSelf;
        if (!frontend) return;
        if (attached) {
            [frontend ks_createBrowser];
        } else {
            [frontend closeFrontend];
        }
    }];
}

#pragma mark Session

- (void)ks_attachSession:(void (^)(BOOL attached))done {
    KSBrowserView *view = _inspected;
    if (!view || _closed) {
        done(NO);
        return;
    }
    NSInteger generation = ++_attachGeneration;
    _sessionReady = NO;
    __weak KSDevToolsFrontend *weakSelf = self;
    __weak KSBrowserView *weakView = view;
    BOOL (^current)(void) = ^BOOL {
        KSDevToolsFrontend *frontend = weakSelf;
        return frontend && !frontend->_closed && frontend->_attachGeneration == generation;
    };
    [view executeDevToolsMethod:@"Target.getTargetInfo" paramsJSON:nil completion:^(BOOL success, NSData *result) {
        if (!current()) return;
        NSString *targetID = As<NSString>(As<NSDictionary>(As<NSDictionary>(ParseJSON(result))[@"targetInfo"])[@"targetId"]);
        KSBrowserView *inspected = weakView;
        if (!success || targetID.length == 0 || !inspected) {
            NSLog(@"EngineKit: DevTools could not read the page's target: %@",
                  [[NSString alloc] initWithData:result encoding:NSUTF8StringEncoding]);
            done(NO);
            return;
        }
        NSString *params = WriteJSON(@{@"targetId": targetID, @"flatten": @YES});
        [inspected executeDevToolsMethod:@"Target.attachToTarget" paramsJSON:params
                              completion:^(BOOL attached, NSData *reply) {
            if (!current()) {
                // Closed meanwhile: do not leave the session behind.
                NSString *orphan = As<NSString>(As<NSDictionary>(ParseJSON(reply))[@"sessionId"]);
                KSBrowserView *owner = weakView;
                if (orphan.length && owner) {
                    [owner executeDevToolsMethod:@"Target.detachFromTarget"
                                      paramsJSON:WriteJSON(@{@"sessionId": orphan})
                                      completion:^(BOOL, NSData *) {}];
                }
                return;
            }
            NSString *sessionID = As<NSString>(As<NSDictionary>(ParseJSON(reply))[@"sessionId"]);
            if (!attached || sessionID.length == 0) {
                NSLog(@"EngineKit: DevTools could not attach to the page: %@",
                      [[NSString alloc] initWithData:reply encoding:NSUTF8StringEncoding]);
                done(NO);
                return;
            }
            KSDevToolsFrontend *frontend = weakSelf;
            frontend->_sessionID = sessionID;
            frontend->_sessionIDs.insert(ks::Std(sessionID));
            frontend->_sessionReady = YES;
            NSArray<NSString *> *pending = [frontend->_pendingProtocolMessages copy];
            [frontend->_pendingProtocolMessages removeAllObjects];
            for (NSString *message in pending) [frontend ks_sendProtocolMessage:message];
            done(YES);
        }];
    }];
}

- (void)ks_detachSession {
    KSBrowserView *view = _inspected;
    if (_sessionID.length && view.hasBrowser) {
        [view executeDevToolsMethod:@"Target.detachFromTarget" paramsJSON:WriteJSON(@{@"sessionId": _sessionID})
                         completion:^(BOOL, NSData *) {}];
    }
    _sessionID = nil;
    _sessionIDs.clear();
    _sessionReady = NO;
}

- (BOOL)ownsSession:(const std::string &)sessionID {
    return _sessionIDs.count(sessionID) > 0;
}

- (void)ks_sendProtocolMessage:(NSString *)message {
    KSBrowserView *view = _inspected;
    if (!view || !_sessionID) return;
    std::string bytes = ks::Std(message);
    std::string sessionID;
    size_t memberStart = std::string::npos;
    if (!ks::PeekTopLevelSessionID(bytes.data(), bytes.size(), &sessionID, &memberStart)) {
        // The frontend's main connection: route it to our session.
        size_t brace = bytes.find('{');
        if (brace == std::string::npos) return;
        size_t next = bytes.find_first_not_of(" \t\r\n", brace + 1);
        bool empty = next != std::string::npos && bytes[next] == '}';
        bytes.insert(brace + 1, "\"sessionId\":" + ks::Std(WriteJSON(_sessionID)) + (empty ? "" : ","));
    }
    if (![view ks_sendDevToolsRaw:bytes]) NSLog(@"EngineKit: DevTools message not sent (no page browser).");
}

- (void)dispatchSessionMessage:(const char *)bytes size:(size_t)size sessionID:(const std::string &)sessionID
                   memberStart:(size_t)memberStart {
    if (![self ownsSession:sessionID]) return;

    // Child sessions DevTools attaches (iframes, workers) are announced on their parent.
    static constexpr char kAttached[] = "\"method\":\"Target.attachedToTarget\"";
    static constexpr char kDetached[] = "\"method\":\"Target.detachedFromTarget\"";
    bool attached = memmem(bytes, size, kAttached, sizeof(kAttached) - 1) != nullptr;
    bool detached = !attached && memmem(bytes, size, kDetached, sizeof(kDetached) - 1) != nullptr;
    if (attached || detached) {
        NSData *data = [NSData dataWithBytesNoCopy:(void *)bytes length:size freeWhenDone:NO];
        NSDictionary *event = As<NSDictionary>(ParseJSON(data));
        NSString *method = As<NSString>(event[@"method"]);
        NSString *child = As<NSString>(As<NSDictionary>(event[@"params"])[@"sessionId"]);
        if (child.length && [method isEqualToString:@"Target.attachedToTarget"]) _sessionIDs.insert(ks::Std(child));
        if (child.length && [method isEqualToString:@"Target.detachedFromTarget"]) _sessionIDs.erase(ks::Std(child));
    }

    NSString *message;
    if (_sessionID && sessionID == ks::Std(_sessionID)) {
        // The frontend knows this session as its main connection, which has no session id.
        if (memberStart != std::string::npos) {
            NSMutableData *stripped = [NSMutableData dataWithBytes:bytes length:memberStart];
            [stripped appendBytes:"}" length:1];
            message = [[NSString alloc] initWithData:stripped encoding:NSUTF8StringEncoding];
        } else {
            NSData *data = [NSData dataWithBytesNoCopy:(void *)bytes length:size freeWhenDone:NO];
            NSMutableDictionary *object = [As<NSDictionary>(ParseJSON(data)) mutableCopy];
            [object removeObjectForKey:@"sessionId"];
            message = object ? WriteJSON(object) : nil;
        }
    } else {
        message = [[NSString alloc] initWithBytes:bytes length:size encoding:NSUTF8StringEncoding];
    }
    if (message) [self ks_dispatchToFrontend:message];
}

/// DevToolsAPI.dispatchMessage, or dispatchMessageChunk for large messages, as Chrome does.
- (void)ks_dispatchToFrontend:(NSString *)message {
    NSUInteger length = message.length;
    if (length <= kMaxMessageChunkLength) {
        [self ks_callFrontend:@"dispatchMessage" arguments:@[message]];
        return;
    }
    NSUInteger position = 0;
    while (position < length) {
        NSUInteger end = MIN(position + kMaxMessageChunkLength, length);
        if (end < length) {
            // Never split a surrogate pair.
            NSRange composed = [message rangeOfComposedCharacterSequenceAtIndex:end];
            end = composed.location > position ? composed.location : NSMaxRange(composed);
        }
        NSString *chunk = [message substringWithRange:NSMakeRange(position, end - position)];
        NSArray *arguments = position == 0 ? @[chunk, @(length)] : @[chunk];
        [self ks_callFrontend:@"dispatchMessageChunk" arguments:arguments];
        position = end;
    }
}

#pragma mark Browser

- (void)ks_createBrowser {
    KSBrowserView *view = _inspected;
    if (!view || _closed) return;
    NSRect bounds = _frontendHost.bounds;
    CefWindowInfo info;
    info.SetAsChild(CAST_NSVIEW_TO_CEF_WINDOW_HANDLE(_frontendHost),
                    CefRect(0, 0, (int)NSWidth(bounds), (int)NSHeight(bounds)));
    info.runtime_style = CEF_RUNTIME_STYLE_ALLOY;
    CefBrowserSettings settings;
    CefRefPtr<CefDictionaryValue> extra = CefDictionaryValue::Create();
    extra->SetBool("ks.devtoolsFrontend", true);
    extra->SetString("ks.selectionBackground", ks::Std(CSSColor(NSColor.selectedTextBackgroundColor)));
    extra->SetString("ks.selectionForeground", ks::Std(CSSColor(NSColor.selectedTextColor)));
    extra->SetString("ks.inactiveSelectionBackground",
                     ks::Std(CSSColor(NSColor.unemphasizedSelectedTextBackgroundColor)));
    _client = new DevToolsFrontendClient(self, _frontendHost);
    _creating = CefBrowserHost::CreateBrowser(info, _client, ks::Std(kFrontendURL), settings, extra,
                                              [_profile cefContext]);
    if (!_creating) {
        NSLog(@"EngineKit: could not create the DevTools frontend browser.");
        _client->ReleaseHost();
        [self closeFrontend];
    }
}

- (void)ks_frontendCreated:(CefRefPtr<CefBrowser>)browser {
    _creating = NO;
    if (_closed) {  // toggled closed while it was being created
        browser->GetHost()->CloseBrowser(true);
        return;
    }
    _browser = browser;
    NSView *engineView = CAST_CEF_WINDOW_HANDLE_TO_NSVIEW(browser->GetHost()->GetWindowHandle());
    engineView.frame = _frontendHost.bounds;
    engineView.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    _zoomLevel = browser->GetHost()->GetZoomLevel();
    [self ks_sendZoomFactor];
    if (_hidden) browser->GetHost()->WasHidden(true);
    [self bringToFront];
}

- (void)ks_frontendClosedByEngine {
    _browser = nullptr;
    _creating = NO;
    if (!_closed) [self closeFrontend];
}

- (NSView *)ks_frontendEngineView {
    return _browser ? CAST_CEF_WINDOW_HANDLE_TO_NSVIEW(_browser->GetHost()->GetWindowHandle()) : nil;
}

- (double)ks_zoomFactor {
    return std::pow(1.2, _zoomLevel);
}

- (void)ks_sendZoomFactor {
    if (!_browser) return;
    CefRefPtr<CefProcessMessage> message = CefProcessMessage::Create("ks.devtools.zoom");
    message->GetArgumentList()->SetDouble(0, [self ks_zoomFactor]);
    _browser->GetMainFrame()->SendProcessMessage(PID_RENDERER, message);
}

- (void)ks_setZoomLevel:(double)level {
    _zoomLevel = level;
    if (_browser) _browser->GetHost()->SetZoomLevel(level);
    [self ks_sendZoomFactor];
    [self layout];
}

/// Runs window.DevToolsAPI[method](...arguments) in the frontend.
- (void)ks_callFrontend:(NSString *)method arguments:(NSArray *)arguments {
    if (!_browser) return;
    CefRefPtr<CefProcessMessage> message = CefProcessMessage::Create("ks.devtools.call");
    CefRefPtr<CefListValue> list = message->GetArgumentList();
    list->SetString(0, ks::Std(method));
    for (NSUInteger index = 0; index < arguments.count; ++index) {
        list->SetValue(index + 1, ToCefValue(arguments[index]));
    }
    _browser->GetMainFrame()->SendProcessMessage(PID_RENDERER, message);
}

- (void)ks_openInNewTab:(NSString *)url {
    KSBrowserView *view = _inspected;
    if (view && url.length) {
        [view.delegate browserView:view wantsNewTab:url disposition:KSDispositionForegroundTab userGesture:YES];
    }
}

#pragma mark Layout

- (BOOL)showsDockedPane {
    return !_closed && _docked && _hasInspectedBounds;
}

- (void)layout {
    KSBrowserView *view = _inspected;
    if (!view || _closed) return;
    NSView *page = [view ks_pageEngineView];
    NSRect bounds = view.bounds;
    if (!_docked) {
        page.frame = bounds;
        return;
    }
    _frontendHost.frame = bounds;
    if (!_hasInspectedBounds) {
        page.frame = bounds;
        return;
    }
    double zoom = [self ks_zoomFactor];
    CGFloat x = std::round(NSMinX(_inspectedBounds) * zoom);
    CGFloat top = std::round(NSMinY(_inspectedBounds) * zoom);
    CGFloat width = std::round(NSWidth(_inspectedBounds) * zoom);
    CGFloat height = std::round(NSHeight(_inspectedBounds) * zoom);
    NSRect rect = NSMakeRect(x, NSHeight(bounds) - top - height, width, height);
    rect = NSIntersectionRect(rect, bounds);
    page.frame = rect;
}

- (NSWindow *)ks_makeUndockedWindow {
    KSBrowserView *view = _inspected;
    NSRect frame = NSZeroRect;
    NSString *stored = [_preferences valueForName:kUndockedFramePreference];
    if (stored.length) frame = NSRectFromString(stored);
    BOOL useStored = NSWidth(frame) >= 200 && NSHeight(frame) >= 150;
    NSRect content = useStored ? NSMakeRect(0, 0, NSWidth(frame), NSHeight(frame))
                               : NSMakeRect(0, 0, kUndockedDefaultSize.width, kUndockedDefaultSize.height);
    NSWindow *window = [[NSWindow alloc]
        initWithContentRect:content
                  styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable |
                            NSWindowStyleMaskResizable
                    backing:NSBackingStoreBuffered
                      defer:NO];
    window.releasedWhenClosed = NO;
    window.title = _inspectedURL.length ? [@"DevTools - " stringByAppendingString:_inspectedURL] : @"DevTools";
    if (useStored) {
        [window setFrame:frame display:NO];
    } else if (NSWindow *inspectedWindow = view.window) {
        NSRect parent = inspectedWindow.frame;
        [window setFrameTopLeftPoint:NSMakePoint(NSMinX(parent), NSMaxY(parent))];
        [window cascadeTopLeftFromPoint:NSMakePoint(NSMinX(parent), NSMaxY(parent))];
    } else {
        [window center];
    }
    window.delegate = self;
    return window;
}

- (void)ks_setDocked:(BOOL)docked {
    KSBrowserView *view = _inspected;
    if (docked == _docked || !view) return;
    _docked = docked;
    [_frontendHost removeFromSuperview];
    if (!docked) {
        _undockedWindow = [self ks_makeUndockedWindow];
        NSView *content = _undockedWindow.contentView;
        _frontendHost.frame = content.bounds;
        _frontendHost.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
        [content addSubview:_frontendHost];
        if (!_hidden) [_undockedWindow makeKeyAndOrderFront:nil];
    } else {
        _frontendHost.autoresizingMask = NSViewNotSizable;
        [view addSubview:_frontendHost positioned:NSWindowBelow relativeTo:[view ks_pageEngineView]];
        [self ks_closeUndockedWindow];
    }
    [self layout];
}

- (void)ks_closeUndockedWindow {
    if (!_undockedWindow) return;
    [self ks_saveUndockedFrame];
    _undockedWindow.delegate = nil;
    [_undockedWindow close];
    _undockedWindow = nil;
}

- (void)ks_saveUndockedFrame {
    if (_undockedWindow) [_preferences setValue:NSStringFromRect(_undockedWindow.frame) forName:kUndockedFramePreference];
}

- (void)windowDidMove:(NSNotification *)notification {
    [self ks_saveUndockedFrame];
}

- (void)windowDidResize:(NSNotification *)notification {
    [self ks_saveUndockedFrame];
}

// The undocked window's close button closes DevTools, as in Chrome.
- (void)windowWillClose:(NSNotification *)notification {
    [self ks_saveUndockedFrame];
    _undockedWindow.delegate = nil;
    _undockedWindow = nil;
    [self closeFrontend];
}

#pragma mark Visibility and focus

- (void)setHidden:(BOOL)hidden {
    _hidden = hidden;
    if (_browser) _browser->GetHost()->WasHidden(hidden);
    if (!_undockedWindow) return;
    if (hidden) {
        [_undockedWindow orderOut:nil];
    } else {
        KSBrowserView *view = _inspected;
        NSWindow *inspectedWindow = view.window;
        if (inspectedWindow.visible) {
            [_undockedWindow orderWindow:NSWindowAbove relativeTo:inspectedWindow.windowNumber];
        } else {
            [_undockedWindow orderFront:nil];
        }
    }
}

- (void)bringToFront {
    if (_closed) return;
    if (_undockedWindow && !_hidden) [_undockedWindow makeKeyAndOrderFront:nil];
    NSView *engineView = [self ks_frontendEngineView];
    if (engineView.window) [engineView.window makeFirstResponder:engineView];
    if (_browser) _browser->GetHost()->SetFocus(true);
}

#pragma mark Closing

- (void)closeFrontend {
    [self ks_closeDetaching:YES];
}

- (void)inspectedBrowserClosed {
    [self ks_closeDetaching:NO];
}

- (void)ks_closeDetaching:(BOOL)detach {
    if (_closed) return;
    if (detach) {
        [self ks_detachSession];
    } else {
        _sessionID = nil;
        _sessionIDs.clear();
        _sessionReady = NO;
    }
    _closed = YES;  // after detaching: ks_detachSession needs the view, not this flag
    ++_attachGeneration;
    [_pendingProtocolMessages removeAllObjects];
    if (_browser) {
        CefRefPtr<CefBrowser> browser = _browser;
        _browser = nullptr;
        browser->GetHost()->CloseBrowser(true);
    }
    // Still being created: ks_frontendCreated closes it (or the client does, if we are gone).
    [self ks_closeUndockedWindow];
    [_frontendHost removeFromSuperview];
    _hasInspectedBounds = NO;
    KSBrowserView *view = _inspected;
    [view ks_devToolsFrontendClosed:self];  // last: the view releases us
}

#pragma mark Process messages

- (void)ks_processMessage:(CefRefPtr<CefProcessMessage>)message {
    if (_closed) return;
    std::string name = message->GetName();
    CefRefPtr<CefListValue> list = message->GetArgumentList();
    if (name == "ks.devtools.embedder") {
        if (list->GetSize() > 0 && list->GetType(0) == VTYPE_STRING) {
            [self ks_handleEmbedderMessage:ks::Str(list->GetString(0))];
        }
    } else if (name == "ks.devtools.copy") {
        NSString *text = list->GetSize() > 0 && list->GetType(0) == VTYPE_STRING ? ks::Str(list->GetString(0)) : @"";
        [NSPasteboard.generalPasteboard clearContents];
        [NSPasteboard.generalPasteboard setString:text forType:NSPasteboardTypeString];
    } else if (name == "ks.devtools.contextMenu") {
        if (list->GetSize() < 3) return;
        NSArray *items = As<NSArray>(ParseJSONString(ks::Str(list->GetString(2))));
        [self ks_showContextMenu:items ?: @[] x:list->GetDouble(0) y:list->GetDouble(1)];
    }
}

- (void)ks_ack:(NSNumber *)messageID result:(nullable id)result {
    if (messageID.integerValue == 0) return;
    [self ks_callFrontend:@"embedderMessageAck" arguments:@[messageID, result ?: NSNull.null]];
}

- (void)ks_handleEmbedderMessage:(NSString *)text {
    NSDictionary *message = As<NSDictionary>(ParseJSONString(text));
    NSNumber *messageID = As<NSNumber>(message[@"id"]) ?: @0;
    NSString *method = As<NSString>(message[@"method"]) ?: @"";
    NSArray *params = As<NSArray>(message[@"params"]) ?: @[];
    id first = params.count > 0 ? params[0] : nil;
    id second = params.count > 1 ? params[1] : nil;

    if ([method isEqualToString:@"dispatchProtocolMessage"]) {
        if (NSString *protocolMessage = As<NSString>(first)) {
            if (_sessionReady) {
                [self ks_sendProtocolMessage:protocolMessage];
            } else {
                [_pendingProtocolMessages addObject:protocolMessage];
            }
        }
    } else if ([method isEqualToString:@"loadCompleted"]) {
        _loaded = YES;
    } else if ([method isEqualToString:@"setInspectedPageBounds"]) {
        NSDictionary *rect = As<NSDictionary>(first);
        _inspectedBounds = NSMakeRect([As<NSNumber>(rect[@"x"]) doubleValue], [As<NSNumber>(rect[@"y"]) doubleValue],
                                      [As<NSNumber>(rect[@"width"]) doubleValue],
                                      [As<NSNumber>(rect[@"height"]) doubleValue]);
        _hasInspectedBounds = rect != nil;
        [self layout];
    } else if ([method isEqualToString:@"setIsDocked"]) {
        [self ks_setDocked:[As<NSNumber>(first) boolValue]];
    } else if ([method isEqualToString:@"bringToFront"]) {
        [self bringToFront];
    } else if ([method isEqualToString:@"closeWindow"]) {
        [self ks_ack:messageID result:nil];
        [self closeFrontend];
        return;
    } else if ([method isEqualToString:@"inspectedURLChanged"]) {
        _inspectedURL = As<NSString>(first) ?: @"";
        _undockedWindow.title = [@"DevTools - " stringByAppendingString:_inspectedURL];
    } else if ([method isEqualToString:@"openInNewTab"]) {
        NSString *url = As<NSString>(first);
        if (IsWebURL(url)) [self ks_openInNewTab:url];
    } else if ([method isEqualToString:@"showItemInFolder"]) {
        if (NSString *path = As<NSString>(first)) {
            [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:@[[NSURL fileURLWithPath:path]]];
        }
    } else if ([method isEqualToString:@"save"]) {
        [self ks_saveURL:As<NSString>(first) content:As<NSString>(second)
                  saveAs:params.count > 2 && [As<NSNumber>(params[2]) boolValue]
                isBase64:params.count > 3 && [As<NSNumber>(params[3]) boolValue]];
    } else if ([method isEqualToString:@"append"]) {
        [self ks_appendToURL:As<NSString>(first) content:As<NSString>(second)];
    } else if ([method isEqualToString:@"loadNetworkResource"]) {
        NSNumber *streamID = params.count > 2 ? As<NSNumber>(params[2]) : nil;
        [self ks_loadNetworkResource:As<NSString>(first) headers:As<NSString>(second) streamID:streamID ?: @0
                           messageID:messageID];
        return;  // acked when the load finishes
    } else if ([method isEqualToString:@"getPreferences"]) {
        [self ks_ack:messageID result:_preferences.all];
        return;
    } else if ([method isEqualToString:@"getPreference"]) {
        NSString *name = As<NSString>(first);
        [self ks_ack:messageID result:name ? [_preferences valueForName:name] : nil];
        return;
    } else if ([method isEqualToString:@"setPreference"]) {
        NSString *name = As<NSString>(first);
        NSString *value = As<NSString>(second);
        if (name && value) [_preferences setValue:value forName:name];
    } else if ([method isEqualToString:@"removePreference"]) {
        if (NSString *name = As<NSString>(first)) [_preferences removeValueForName:name];
    } else if ([method isEqualToString:@"clearPreferences"]) {
        [_preferences clear];
    } else if ([method isEqualToString:@"getSyncInformation"]) {
        [self ks_ack:messageID result:@{@"isSyncActive": @NO}];
        return;
    } else if ([method isEqualToString:@"getHostConfig"]) {
        [self ks_ack:messageID result:@{}];
        return;
    } else if ([method isEqualToString:@"zoomIn"]) {
        [self ks_setZoomLevel:_zoomLevel + kZoomStep];
    } else if ([method isEqualToString:@"zoomOut"]) {
        [self ks_setZoomLevel:_zoomLevel - kZoomStep];
    } else if ([method isEqualToString:@"resetZoom"]) {
        [self ks_setZoomLevel:0];
    } else if ([method isEqualToString:@"requestFileSystems"]) {
        [self ks_callFrontend:@"fileSystemsLoaded" arguments:@[@[]]];
    } else if ([method isEqualToString:@"reattach"]) {
        [self ks_detachSession];
        __weak KSDevToolsFrontend *weakSelf = self;
        [self ks_attachSession:^(BOOL attached) {
            KSDevToolsFrontend *frontend = weakSelf;
            [frontend ks_ack:messageID result:nil];
            if (!attached) [frontend closeFrontend];
        }];
        return;
    }
    // registerPreference and everything else this embedder does not support: just ack.
    [self ks_ack:messageID result:nil];
}

#pragma mark Context menu

- (NSMenu *)ks_menuWithItems:(NSArray *)items {
    NSMenu *menu = [[NSMenu alloc] initWithTitle:@""];
    menu.autoenablesItems = NO;
    for (id entry in items) {
        NSDictionary *item = As<NSDictionary>(entry);
        if (!item) continue;
        NSString *type = As<NSString>(item[@"type"]) ?: @"item";
        if ([type isEqualToString:@"separator"]) {
            [menu addItem:NSMenuItem.separatorItem];
            continue;
        }
        NSMenuItem *menuItem = [[NSMenuItem alloc] initWithTitle:As<NSString>(item[@"label"]) ?: @""
                                                          action:nil
                                                   keyEquivalent:@""];
        NSNumber *enabled = As<NSNumber>(item[@"enabled"]);
        menuItem.enabled = enabled ? enabled.boolValue : YES;
        if ([type isEqualToString:@"subMenu"]) {
            menuItem.submenu = [self ks_menuWithItems:As<NSArray>(item[@"subItems"]) ?: @[]];
        } else {
            menuItem.target = self;
            menuItem.action = @selector(ks_contextMenuItemSelected:);
            menuItem.tag = [As<NSNumber>(item[@"id"]) integerValue];
            if ([type isEqualToString:@"checkbox"] && [As<NSNumber>(item[@"checked"]) boolValue]) {
                menuItem.state = NSControlStateValueOn;
            }
        }
        [menu addItem:menuItem];
    }
    return menu;
}

- (void)ks_showContextMenu:(NSArray *)items x:(double)x y:(double)y {
    NSMenu *menu = [self ks_menuWithItems:items];
    double zoom = [self ks_zoomFactor];
    __weak KSDevToolsFrontend *weakSelf = self;
    // Pop up after CEF's message handler returns, so the tracking loop is not nested in CEF.
    dispatch_async(dispatch_get_main_queue(), ^{
        KSDevToolsFrontend *frontend = weakSelf;
        if (!frontend || frontend->_closed) return;
        NSView *host = frontend->_frontendHost;
        if (menu.numberOfItems > 0 && host.window) {
            NSPoint point = NSMakePoint(x * zoom, host.isFlipped ? y * zoom : NSHeight(host.bounds) - y * zoom);
            [menu popUpMenuPositioningItem:nil atLocation:point inView:host];
        }
        [frontend ks_callFrontend:@"contextMenuCleared" arguments:@[]];
    });
}

- (void)ks_contextMenuItemSelected:(NSMenuItem *)sender {
    [self ks_callFrontend:@"contextMenuItemSelected" arguments:@[@(sender.tag)]];
}

#pragma mark Saving files

- (void)ks_saveURL:(NSString *)url content:(NSString *)content saveAs:(BOOL)saveAs isBase64:(BOOL)isBase64 {
    if (!url) return;
    NSData *data = isBase64 ? [[NSData alloc] initWithBase64EncodedString:content ?: @""
                                                                  options:NSDataBase64DecodingIgnoreUnknownCharacters]
                            : [content ?: @"" dataUsingEncoding:NSUTF8StringEncoding];
    NSString *previous = _savedPaths[url];
    if (!saveAs && previous) {
        [self ks_writeData:data toPath:previous forURL:url];
        return;
    }
    NSSavePanel *panel = [NSSavePanel savePanel];
    panel.nameFieldStringValue = previous ? previous.lastPathComponent : SuggestedFileName(url);
    if (previous) panel.directoryURL = [NSURL fileURLWithPath:previous.stringByDeletingLastPathComponent];
    __weak KSDevToolsFrontend *weakSelf = self;
    void (^finish)(NSModalResponse) = ^(NSModalResponse response) {
        KSDevToolsFrontend *frontend = weakSelf;
        if (!frontend) return;
        if (response == NSModalResponseOK && panel.URL) {
            [frontend ks_writeData:data toPath:panel.URL.path forURL:url];
        } else {
            [frontend ks_callFrontend:@"canceledSaveURL" arguments:@[url]];
        }
    };
    KSBrowserView *view = _inspected;
    NSWindow *window = _undockedWindow ?: view.window;
    if (window) {
        [panel beginSheetModalForWindow:window completionHandler:finish];
    } else {
        [panel beginWithCompletionHandler:finish];
    }
}

- (void)ks_writeData:(NSData *)data toPath:(NSString *)path forURL:(NSString *)url {
    if (![data ?: [NSData data] writeToFile:path atomically:YES]) {
        [self ks_callFrontend:@"canceledSaveURL" arguments:@[url]];
        return;
    }
    _savedPaths[url] = path;
    [self ks_callFrontend:@"savedURL" arguments:@[url, path]];
}

- (void)ks_appendToURL:(NSString *)url content:(NSString *)content {
    NSString *path = url ? _savedPaths[url] : nil;
    if (!path) return;
    NSFileHandle *handle = [NSFileHandle fileHandleForWritingAtPath:path];
    if (!handle) return;
    [handle seekToEndReturningOffset:nil error:nil];
    [handle writeData:[content ?: @"" dataUsingEncoding:NSUTF8StringEncoding] error:nil];
    [handle closeAndReturnError:nil];
    [self ks_callFrontend:@"appendedToURL" arguments:@[url]];
}

#pragma mark Network resources (source maps)

- (void)ks_loadNetworkResource:(NSString *)urlString headers:(NSString *)headers streamID:(NSNumber *)streamID
                     messageID:(NSNumber *)messageID {
    NSURL *url = urlString ? [NSURL URLWithString:urlString] : nil;
    NSString *scheme = url.scheme.lowercaseString;
    BOOL isFile = [scheme isEqualToString:@"file"];
    if (!url || !(isFile || [scheme isEqualToString:@"http"] || [scheme isEqualToString:@"https"])) {
        [self ks_ack:messageID result:@{@"statusCode": @404}];
        return;
    }
    __weak KSDevToolsFrontend *weakSelf = self;
    void (^finish)(NSData *, NSInteger, NSDictionary *) = ^(NSData *body, NSInteger status, NSDictionary *responseHeaders) {
        dispatch_async(dispatch_get_main_queue(), ^{
            KSDevToolsFrontend *frontend = weakSelf;
            if (!frontend || frontend->_closed) return;
            if (!body) {
                [frontend ks_ack:messageID result:@{@"statusCode": @404}];
                return;
            }
            [frontend ks_streamBody:body streamID:streamID];
            [frontend ks_ack:messageID result:@{@"statusCode": @(status), @"headers": responseHeaders ?: @{}}];
        });
    };
    if (isFile) {
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSData *body = [NSData dataWithContentsOfURL:url];
            finish(body, 200, @{});
        });
        return;
    }
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
    for (NSString *line in [headers ?: @"" componentsSeparatedByString:@"\n"]) {
        NSRange colon = [line rangeOfString:@":"];
        if (colon.location == NSNotFound) continue;
        NSCharacterSet *space = NSCharacterSet.whitespaceAndNewlineCharacterSet;
        NSString *name = [[line substringToIndex:colon.location] stringByTrimmingCharactersInSet:space];
        NSString *value = [[line substringFromIndex:NSMaxRange(colon)] stringByTrimmingCharactersInSet:space];
        if (name.length) [request setValue:value forHTTPHeaderField:name];
    }
    [[ResourceSession() dataTaskWithRequest:request
                          completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        NSHTTPURLResponse *http = As<NSHTTPURLResponse>(response);
        if (error || !http) {
            finish(nil, 404, nil);
            return;
        }
        finish(data ?: [NSData data], http.statusCode, http.allHeaderFields);
    }] resume];
}

/// DevToolsAPI.streamWrite: text as is when it is UTF-8, else base64, as Chrome does.
- (void)ks_streamBody:(NSData *)body streamID:(NSNumber *)streamID {
    NSString *text = [[NSString alloc] initWithData:body encoding:NSUTF8StringEncoding];
    if (text) {
        NSUInteger position = 0;
        while (position < text.length) {
            NSUInteger end = MIN(position + kMaxMessageChunkLength, text.length);
            if (end < text.length) {
                NSRange composed = [text rangeOfComposedCharacterSequenceAtIndex:end];
                end = composed.location > position ? composed.location : NSMaxRange(composed);
            }
            NSString *chunk = [text substringWithRange:NSMakeRange(position, end - position)];
            [self ks_callFrontend:@"streamWrite" arguments:@[streamID, chunk, @NO]];
            position = end;
        }
        return;
    }
    for (NSUInteger offset = 0; offset < body.length; offset += kStreamChunkBytes) {
        NSData *chunk = [body subdataWithRange:NSMakeRange(offset, MIN(kStreamChunkBytes, body.length - offset))];
        [self ks_callFrontend:@"streamWrite" arguments:@[streamID, [chunk base64EncodedStringWithOptions:0], @YES]];
    }
}

@end
