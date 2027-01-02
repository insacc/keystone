// Objective-C surface of the CEF bridge. Internal to EngineKit: only the Swift
// target EngineKitCEF imports it. No CEF type appears here.
//
// Threading: everything is main-thread (CEF's UI thread on macOS) except the
// request filter block, which runs on CEF's IO thread.
#import <Cocoa/Cocoa.h>

NS_ASSUME_NONNULL_BEGIN

#pragma mark - Application

/// NSApplication subclass implementing CEF's CefAppProtocol. Create it (via
/// +[KSEngine bootstrapApplication]) before anything touches NSApp.
@interface KSApplication : NSApplication
@end

#pragma mark - Engine

/// Return YES to block. Called on CEF's IO thread; must be fast and thread-safe.
typedef BOOL (^KSRequestFilterBlock)(NSString *url, NSInteger resourceType, NSString *_Nullable initiator,
                                     NSInteger browserID) NS_SWIFT_SENDABLE;

@interface KSEngineSettings : NSObject
@property (nonatomic, copy) NSString *rootCachePath;
@property (nonatomic, copy, nullable) NSString *logFilePath;
@property (nonatomic, copy, nullable) NSString *userAgentProduct;
@property (nonatomic) NSInteger remoteDebuggingPort;
@property (nonatomic) BOOL useMockKeychain;
@property (nonatomic) BOOL passkeysEnabled;
@property (nonatomic) BOOL sandboxed;
/// Folders of unpacked extensions, loaded into every profile. No path may contain a comma.
@property (nonatomic, copy) NSArray<NSString *> *extensionPaths;
@end

NS_SWIFT_UI_ACTOR
@interface KSEngine : NSObject
+ (void)checkDomain:(NSString *)domain isAllowedForHost:(NSString *)host completion:(void (^)(BOOL))completion
    NS_SWIFT_NAME(checkDomain(_:isAllowedForHost:completion:));
/// Creates the KSApplication instance. Returns NO if NSApp already exists with another class.
+ (BOOL)bootstrapApplication;
/// Loads the framework and initialises CEF. Returns 0 on success, else CEF's exit code (or -1).
+ (int)startWithArgc:(int)argc argv:(char *_Nullable *_Nonnull)argv settings:(KSEngineSettings *)settings;
+ (BOOL)isRunning;
/// Runs CEF's message loop (which runs -[NSApp run]) until quit. Blocks.
+ (void)runMessageLoop;
/// Closes every browser, then ends the message loop. Called by -[KSApplication terminate:].
+ (void)requestQuit;
/// Called once the loop has returned.
+ (void)shutdown;
+ (NSString *)versionString;
+ (NSInteger)liveBrowserCount;
/// YES once after a click on the picture-in-picture window's "Back to tab" button
/// in the last two seconds.
+ (BOOL)consumePictureInPictureBackToTabClick;
+ (void)setRequestFilter:(nullable KSRequestFilterBlock)filter;
/// Called before quitting, so the app can save state. Optional.
@property (class, nonatomic, copy, nullable) void (^willQuitHandler)(void);
@end

#pragma mark - Profile

@interface KSCookie : NSObject
@property (nonatomic, copy) NSString *name;
@property (nonatomic, copy) NSString *value;
@property (nonatomic, copy) NSString *domain;
@property (nonatomic, copy) NSString *path;
@property (nonatomic) BOOL secure;
@property (nonatomic) BOOL httpOnly;
@property (nonatomic, copy, nullable) NSDate *expires;
@end

NS_SWIFT_UI_ACTOR
@interface KSProfile : NSObject
/// Without a path the profile lives only in memory.
- (instancetype)initWithCachePath:(nullable NSString *)cachePath;
@property (nonatomic, readonly, nullable) NSString *cachePath;
- (void)visitCookiesForURL:(nullable NSString *)url completion:(void (^)(NSArray<KSCookie *> *cookies))completion;
- (void)setCookie:(KSCookie *)cookie forURL:(NSString *)url completion:(void (^)(BOOL success))completion;
- (void)deleteCookiesForURL:(nullable NSString *)url name:(nullable NSString *)name
                 completion:(void (^)(NSInteger deleted))completion;
/// Writes pending cookie changes to disk now; Chromium alone waits about 30 seconds.
- (void)flushCookies;
- (void)clearHTTPCache:(void (^)(void))completion;
- (void)clearAuthCredentials:(void (^)(void))completion;
@end

#pragma mark - Browser view

typedef NS_ENUM(NSInteger, KSDisposition) {
    KSDispositionCurrentTab = 0,
    KSDispositionForegroundTab,
    KSDispositionBackgroundTab,
    KSDispositionPopup,
    KSDispositionNewWindow,
    KSDispositionOther,
};

typedef NS_ENUM(NSInteger, KSNavigationVerdict) {
    KSNavigationAllow = 0,
    KSNavigationCancel,
};

@interface KSContextMenuInfo : NSObject
@property (nonatomic) NSPoint location;  // view coordinates, top-left origin
@property (nonatomic, copy) NSString *pageURL;
@property (nonatomic, copy) NSString *frameURL;
@property (nonatomic, copy) NSString *linkURL;
@property (nonatomic, copy) NSString *linkText;
@property (nonatomic, copy) NSString *sourceURL;
@property (nonatomic) NSInteger mediaType;  // 0 none, 1 image, 2 video, 3 audio, 4 canvas, 5 file, 6 plugin
@property (nonatomic, copy) NSString *selectionText;
@property (nonatomic) BOOL editable;
@property (nonatomic) BOOL canCut;
@property (nonatomic) BOOL canCopy;
@property (nonatomic) BOOL canPaste;
@property (nonatomic, copy) NSString *misspelledWord;
@property (nonatomic, copy) NSArray<NSString *> *suggestions;
@end

@interface KSDownloadInfo : NSObject
@property (nonatomic) uint32_t identifier;
@property (nonatomic, copy) NSString *url;
@property (nonatomic, copy) NSString *suggestedFileName;
@property (nonatomic, copy) NSString *mimeType;
@property (nonatomic, copy) NSString *fullPath;
@property (nonatomic) int64_t receivedBytes;
@property (nonatomic) int64_t totalBytes;
@property (nonatomic) int64_t currentSpeed;
@property (nonatomic) BOOL inProgress;
@property (nonatomic) BOOL complete;
@property (nonatomic) BOOL canceled;
@property (nonatomic) BOOL interrupted;
@property (nonatomic) BOOL paused;
@end

@class KSBrowserView;

@interface KSPasskeyRequest : NSObject
@property (nonatomic) NSInteger identifier;
@property (nonatomic, copy) NSString *kind;
@property (nonatomic, copy) NSString *json;
@property (nonatomic, copy) NSString *origin;
@property (nonatomic, copy, nullable) NSString *topOrigin;
@property (nonatomic) BOOL crossOrigin;
@end

/// Engine events for one browser. All on the main thread.
NS_SWIFT_UI_ACTOR
@protocol KSBrowserViewDelegate <NSObject>
- (void)browserView:(KSBrowserView *)view passkeyRequest:(KSPasskeyRequest *)request
         completion:(void (^)(NSString *replyJSON))completion;
- (void)browserView:(KSBrowserView *)view cancelPasskeyRequest:(NSInteger)identifier;
- (void)browserViewDidCreateBrowser:(KSBrowserView *)view;
- (void)browserViewDidClose:(KSBrowserView *)view;
/// Main-frame commits, including same-document ones (pushState, fragments).
- (void)browserView:(KSBrowserView *)view addressChanged:(NSString *)url canGoBack:(BOOL)back
       canGoForward:(BOOL)forward;
- (void)browserView:(KSBrowserView *)view titleChanged:(NSString *)title;
- (void)browserView:(KSBrowserView *)view faviconURLsChanged:(NSArray<NSString *> *)urls;
- (void)browserView:(KSBrowserView *)view loadingChanged:(BOOL)isLoading canGoBack:(BOOL)back canGoForward:(BOOL)forward;
- (void)browserView:(KSBrowserView *)view progressChanged:(double)progress;
- (void)browserView:(KSBrowserView *)view loadStartedInMainFrame:(NSString *)url;
- (void)browserView:(KSBrowserView *)view loadEndedWithStatus:(NSInteger)status;
- (void)browserView:(KSBrowserView *)view loadFailedWithCode:(NSInteger)code text:(NSString *)text url:(NSString *)url;
- (void)browserView:(KSBrowserView *)view fullscreenChanged:(BOOL)fullscreen;
- (void)browserView:(KSBrowserView *)view consoleMessage:(NSString *)message level:(NSInteger)level
             source:(NSString *)source line:(NSInteger)line;
/// Link/window.open with a real URL that wants a new tab (not a popup). The bridge cancels it.
- (void)browserView:(KSBrowserView *)view wantsNewTab:(NSString *)url disposition:(KSDisposition)disposition
        userGesture:(BOOL)userGesture;
/// window.open with popup features, or a blank window.open ('' or about:blank) the opener
/// fills in. Return a fresh popup view (from -initPopupWithDelegate:) to allow it, or nil to block.
- (nullable KSBrowserView *)browserView:(KSBrowserView *)view popupViewForURL:(NSString *)url
                            userGesture:(BOOL)userGesture frame:(NSRect)frame;
- (KSNavigationVerdict)browserView:(KSBrowserView *)view shouldNavigateTo:(NSString *)url
                       userGesture:(BOOL)userGesture isRedirect:(BOOL)isRedirect;
/// A frame asked for a URL whose scheme Chromium does not handle (claude:, zoommtg:, mailto:…).
/// CEF never launches it itself; the delegate decides whether to open it in another app.
- (void)browserView:(KSBrowserView *)view wantsExternalURL:(NSString *)url;
/// Return YES if the delegate showed its own menu (or wants none); NO for CEF's default.
- (BOOL)browserView:(KSBrowserView *)view showContextMenu:(KSContextMenuInfo *)info;
/// mask uses the KSPermission* bits below.
- (void)browserView:(KSBrowserView *)view permissionRequestFromOrigin:(NSString *)origin mask:(uint64_t)mask
         completion:(void (^)(BOOL allow))completion;
/// Return a destination path, or nil to cancel.
- (nullable NSString *)browserView:(KSBrowserView *)view destinationForDownload:(KSDownloadInfo *)info;
- (void)browserView:(KSBrowserView *)view downloadUpdated:(KSDownloadInfo *)info;
- (void)browserView:(KSBrowserView *)view authChallengeForHost:(NSString *)host port:(NSInteger)port
              realm:(NSString *)realm scheme:(NSString *)scheme isProxy:(BOOL)isProxy
         completion:(void (^)(NSString *_Nullable user, NSString *_Nullable password))completion;
/// kind: 0 alert, 1 confirm, 2 prompt, 3 beforeunload. Return NO to let CEF show its own dialog.
- (BOOL)browserView:(KSBrowserView *)view javaScriptDialog:(NSInteger)kind origin:(NSString *)origin
            message:(NSString *)message defaultText:(NSString *)defaultText isReload:(BOOL)isReload
         completion:(void (^)(BOOL accepted, NSString *_Nullable text))completion;
/// mode: 0 open, 1 open multiple, 2 folder, 3 save. Return NO for CEF's default panel.
- (BOOL)browserView:(KSBrowserView *)view fileChooserMode:(NSInteger)mode title:(NSString *)title
        defaultPath:(NSString *)defaultPath acceptTypes:(NSArray<NSString *> *)acceptTypes
         completion:(void (^)(NSArray<NSString *> *_Nullable paths))completion;
/// status: 0 abnormal, 1 killed, 2 crashed, 3 OOM, 4 launch failed, 5 other.
- (void)browserView:(KSBrowserView *)view renderProcessGone:(NSInteger)status;
- (void)browserView:(KSBrowserView *)view findResultCount:(NSInteger)count activeMatch:(NSInteger)active
        finalUpdate:(BOOL)finalUpdate;
@end

typedef NS_OPTIONS(uint64_t, KSPermission) {
    KSPermissionCamera = 1 << 0,
    KSPermissionMicrophone = 1 << 1,
    KSPermissionScreenCapture = 1 << 2,
    KSPermissionGeolocation = 1 << 3,
    KSPermissionNotifications = 1 << 4,
    KSPermissionClipboard = 1 << 5,
    KSPermissionMIDI = 1 << 6,
    KSPermissionStorageAccess = 1 << 7,
    KSPermissionWindowManagement = 1 << 8,
    KSPermissionLocalFonts = 1 << 9,
    KSPermissionIdleDetection = 1 << 10,
    KSPermissionProtectedMedia = 1 << 11,
    KSPermissionOther = 1 << 12,
};

/// One browser, hosted as a child NSView. The KSBrowserView object lives for the
/// whole tab, including unload (browser closed, view kept) and restore.
NS_SWIFT_UI_ACTOR
@interface KSBrowserView : NSView
/// Creates the browser immediately (also when not yet in a window).
- (instancetype)initWithProfile:(KSProfile *)profile url:(nullable NSString *)url hidden:(BOOL)hidden
                       delegate:(id<KSBrowserViewDelegate>)delegate;
/// A view waiting for a popup browser that CEF creates itself (see popupViewForURL).
- (instancetype)initPopupWithProfile:(KSProfile *)profile frame:(NSRect)frame
                            delegate:(id<KSBrowserViewDelegate>)delegate;
- (instancetype)initWithFrame:(NSRect)frameRect NS_UNAVAILABLE;
- (nullable instancetype)initWithCoder:(NSCoder *)coder NS_UNAVAILABLE;

@property (nonatomic, weak, nullable) id<KSBrowserViewDelegate> delegate;
@property (nonatomic, readonly) KSProfile *profile;
/// CEF browser identifier, 0 while no browser exists.
@property (nonatomic, readonly) NSInteger browserID;
@property (nonatomic, readonly) BOOL hasBrowser;
/// Size of the area showing the page (the view's size minus any docked DevTools pane).
@property (nonatomic, readonly) NSSize pageSize;

- (void)loadURL:(NSString *)url;
- (void)goBack;
- (void)goForward;
/// URL of the history entry `offset` steps from the current one (-1 = previous), or nil.
- (nullable NSString *)historyURLAtOffset:(NSInteger)offset;
- (void)reloadIgnoringCache:(BOOL)ignoreCache;
- (void)stopLoad;
- (void)findText:(NSString *)text forward:(BOOL)forward matchCase:(BOOL)matchCase findNext:(BOOL)findNext;
- (void)stopFindingAndClearSelection:(BOOL)clear;
/// CEF zoom level (0 = 100%, each step ×1.2).
- (void)setZoomLevel:(double)level;
- (void)setAudioMuted:(BOOL)muted;
- (void)setBrowserHidden:(BOOL)hidden;
/// Opens Chrome's DevTools docked inside this view (or wherever its dock-side setting
/// puts it); focuses it if already open.
- (void)showDevTools;
/// Closes DevTools if open, else opens it as showDevTools does.
- (void)toggleDevTools;
- (void)printPage;
/// 0 undo, 1 redo, 2 cut, 3 copy, 4 paste, 5 paste-and-match-style, 6 delete, 7 select all.
- (void)performEditCommand:(NSInteger)command;
/// Sends a DevTools protocol command; completion gets the JSON result (or error JSON).
- (void)executeDevToolsMethod:(NSString *)method paramsJSON:(nullable NSString *)paramsJSON
                   completion:(void (^)(BOOL success, NSData *result))completion;
/// Closes the browser but keeps this view (tab unload). The delegate gets browserViewDidClose:.
- (void)unloadBrowser;
/// Creates a new browser at `url` after unloadBrowser.
- (void)restoreBrowserWithURL:(NSString *)url;
/// Downloads an image (favicon) through this browser's profile; PNG data or nil.
- (void)downloadImage:(NSString *)url completion:(void (^)(NSData *_Nullable png))completion;
- (void)cancelDownload:(uint32_t)identifier;
- (void)pauseDownload:(uint32_t)identifier;
- (void)resumeDownload:(uint32_t)identifier;
/// Closes for good.
- (void)closeBrowser;
@end

NS_ASSUME_NONNULL_END
