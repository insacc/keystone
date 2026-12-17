import EngineKit

/// What a tab (or a split's tabs together) is doing with sound, for the speaker indicators.
enum TabAudio: Equatable {
    case silent, playing, muted

    init(_ state: TabState?) { self.init([state].compactMap { $0 }) }

    /// Playing if any unmuted tab is audible; else muted if any tab is muted; else silent.
    init(_ states: [TabState]) {
        if states.contains(where: { $0.isAudible && !$0.isMuted }) {
            self = .playing
        } else if states.contains(where: \.isMuted) {
            self = .muted
        } else {
            self = .silent
        }
    }

    var symbol: String { self == .muted ? "speaker.slash.fill" : "speaker.wave.2.fill" }

    /// What clicking the speaker does.
    var actionLabel: String { self == .muted ? "Unmute tab" : "Mute tab" }
}
