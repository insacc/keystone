import BrowserCore
import Foundation
import SwiftUI

/// A space switch in progress, for features that follow it (themes cross-fade
/// with a swipe). The Spaces feature posts these while a swipe is tracked.
public struct SpaceTransition: Equatable, Sendable {
    /// userInfo: "from" and "to" (SpaceID raw values) and "fraction" (0...1, how
    /// far the swipe has gone). A fraction of 0 after a cancelled swipe ends it.
    public static let progress = Notification.Name("com.keystone.space-transition-progress")

    public var source: SpaceID
    public var destination: SpaceID
    /// 0...1: how far the swipe has gone.
    public var fraction: Double

    public init(source: SpaceID, destination: SpaceID, fraction: Double) {
        self.source = source
        self.destination = destination
        self.fraction = min(max(fraction, 0), 1)
    }

    public func post() {
        NotificationCenter.default.post(name: Self.progress, object: nil, userInfo: [
            "from": source.rawValue,
            "to": destination.rawValue,
            "fraction": fraction,
        ])
    }

    /// Reads a progress notification.
    public init?(_ note: Notification) {
        guard let source = note.userInfo?["from"] as? String, let destination = note.userInfo?["to"] as? String,
              let fraction = note.userInfo?["fraction"] as? Double else { return nil }
        self.init(source: SpaceID(source), destination: SpaceID(destination), fraction: fraction)
    }
}

/// The theme editor shown in the space sheet (installed by Theming). It edits
/// the space's `theme` JSON; `seedHex` is the space's colour, for a new theme.
public typealias SpaceThemeEditor = @MainActor (_ theme: Binding<JSONText?>, _ seedHex: String) -> AnyView
