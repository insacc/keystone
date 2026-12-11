// Small Objective-C surface over the CEF C++ API, consumed from Swift through
// the bridging header. Nothing here exposes a CEF type.
#import <Cocoa/Cocoa.h>

NS_ASSUME_NONNULL_BEGIN

/// NSApplication subclass implementing CEF's CefAppProtocol. Must be the
/// principal class (Info.plist) and must be created before anything touches NSApp.
@interface SpikeApplication : NSApplication
@end

typedef NS_ENUM(NSInteger, CEFRuntimeStyle) {
    CEFRuntimeStyleAlloy = 0,
    CEFRuntimeStyleChrome = 1,
};

/// Process-wide CEF lifecycle.
@interface CEFBridge : NSObject
/// Loads the framework, initialises CEF. Returns NO if CEF failed to start.
+ (BOOL)startWithArgc:(int)argc argv:(char *_Nullable *_Nonnull)argv;
/// Blocks running CEF's message loop (which runs -[NSApp run]) until quit.
+ (void)runMessageLoop;
/// Closes every browser, then quits the message loop.
+ (void)requestQuit;
+ (void)shutdown;
+ (NSString *)versionString;
/// Root directory all request-context cache paths live under.
+ (NSString *)rootCachePath;
/// Number of live browsers.
+ (NSInteger)liveBrowserCount;
/// Opens a top-level CEF-owned window (no parent view) in the given style.
+ (void)openTopLevelWindowWithURL:(NSString *)url style:(CEFRuntimeStyle)style;
@end

/// A CefRequestContext with its own cache directory (cookies, storage, cache).
@interface CEFContext : NSObject
- (instancetype)initWithName:(NSString *)name;
@property (nonatomic, readonly) NSString *name;
@property (nonatomic, readonly) NSString *cachePath;
@end

@class CEFBrowserView;

@protocol CEFBrowserViewDelegate <NSObject>
@optional
- (void)browserView:(CEFBrowserView *)view didChangeTitle:(NSString *)title;
- (void)browserView:(CEFBrowserView *)view didChangeURL:(NSString *)url;
- (void)browserView:(CEFBrowserView *)view didFinishLoadingWithStatus:(NSInteger)httpStatus;
- (void)browserView:(CEFBrowserView *)view consoleMessage:(NSString *)message;
@end

/// An NSView hosting one CEF browser as a native child view.
@interface CEFBrowserView : NSView
- (instancetype)initWithFrame:(NSRect)frame
                          url:(NSString *)url
                      context:(nullable CEFContext *)context
                        style:(CEFRuntimeStyle)style NS_DESIGNATED_INITIALIZER;
- (instancetype)initWithFrame:(NSRect)frameRect NS_UNAVAILABLE;
- (nullable instancetype)initWithCoder:(NSCoder *)coder NS_UNAVAILABLE;

@property (nonatomic, weak, nullable) id<CEFBrowserViewDelegate> delegate;
@property (nonatomic, readonly) NSString *title;
@property (nonatomic, readonly) NSString *currentURL;
@property (nonatomic, readonly) BOOL browserCreated;
/// Style CEF actually used (may differ from the one requested).
@property (nonatomic, readonly) CEFRuntimeStyle actualStyle;
/// Frame of the NSView CEF inserted as our subview (zero until created).
@property (nonatomic, readonly) NSRect engineViewFrame;
/// Monotonic count of main-frame load starts; lets callers prove "no reload".
@property (nonatomic, readonly) NSInteger mainFrameLoadCount;

- (void)loadURL:(NSString *)url;
- (void)reload;
- (void)executeJavaScript:(NSString *)script;
- (void)showDevTools;
/// Synthesises a left click (counts as a user gesture) at a point in view coordinates, top-left origin.
- (void)clickAtX:(int)x y:(int)y;
/// Tells Chromium the view was hidden/shown (throttles timers, frees GPU work).
- (void)setBrowserHidden:(BOOL)hidden;
- (void)closeBrowser;
@end

NS_ASSUME_NONNULL_END
