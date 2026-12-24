// DevTools docked inside a tab, the way Chrome does it: Chrome's own DevTools page
// (devtools://devtools/bundled/devtools_app.html) in a second Alloy browser that
// sits behind the page in the tab's KSBrowserView, talking to the page over a
// flattened DevTools protocol session. Internal to CEFBridge.
#pragma once

#import "KSInternal.h"

#include <string>

NS_ASSUME_NONNULL_BEGIN

namespace ks {

/// Finds the top-level "sessionId" of a DevTools protocol message (flattened sessions).
/// When it is the object's last member, *member_start is where that member begins (its
/// comma, if any), so the message without it is bytes[0, member_start) + "}"; otherwise
/// *member_start is std::string::npos.
bool PeekTopLevelSessionID(const char *bytes, size_t size, std::string *session_id, size_t *member_start);

}  // namespace ks

/// One DevTools page for one inspected KSBrowserView. Created by -showDevTools;
/// lives until -closeFrontend (or the page browser closing), which also tells the
/// view to drop it.
@interface KSDevToolsFrontend : NSObject <NSWindowDelegate>

/// Only sets up the host view; nothing is attached or created until -start.
- (instancetype)initWithInspectedView:(KSBrowserView *)view;
- (instancetype)init NS_UNAVAILABLE;

/// Attaches the session and creates the DevTools browser. Call it only once the view
/// holds this frontend: a failure can close it (and tell the view) before this returns.
- (void)start;

/// Docked and laid out: the page shows in part of the view, not all of it.
@property (nonatomic, readonly) BOOL showsDockedPane;

/// Whether a message with this top-level session id belongs to this frontend.
- (BOOL)ownsSession:(const std::string &)sessionID;
/// Delivers a DevTools protocol message for one of this frontend's sessions.
- (void)dispatchSessionMessage:(const char *)bytes size:(size_t)size sessionID:(const std::string &)sessionID
                   memberStart:(size_t)memberStart;

/// Focuses DevTools (and orders its window front when undocked).
- (void)bringToFront;
/// Lays the page and DevTools out in the inspected view's bounds.
- (void)layout;
/// Follows the tab: hides or shows DevTools with it.
- (void)setHidden:(BOOL)hidden;
/// Detaches the session, closes the DevTools browser and gives the page the whole view.
- (void)closeFrontend;
/// Same, without detaching: the inspected page's browser is gone.
- (void)inspectedBrowserClosed;

@end

NS_ASSUME_NONNULL_END
