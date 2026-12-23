/// The choices for Settings › General › "Unload inactive tabs after".
/// Raw value: minutes, as stored under `SettingKeys.idleUnloadMinutes`; 0 = never.
enum IdleUnloadInterval: Int, CaseIterable, Identifiable {
    case fiveMinutes = 5
    case fifteenMinutes = 15
    case thirtyMinutes = 30
    case oneHour = 60
    case twoHours = 120
    case fourHours = 240
    case never = 0

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .fiveMinutes: "5 minutes"
        case .fifteenMinutes: "15 minutes"
        case .thirtyMinutes: "30 minutes"
        case .oneHour: "1 hour"
        case .twoHours: "2 hours"
        case .fourHours: "4 hours"
        case .never: "Never"
        }
    }

    /// Label for a stored value that is not one of the cases (saved by the old stepper).
    static func customTitle(minutes: Int) -> String { "\(minutes) minutes" }
}
