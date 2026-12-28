import AppKit
import AppShell
import BrowserCore
import EngineKit
import Observation

/// The words on a favorite's tile badge and preview card.
enum FavoriteGlanceText {
    static let notOpen = "Click to open"
    static let noPreview = "Preview not available"
    static let noMeetings = "No upcoming meetings"
    static let join = "Join"
    static let now = "Now"

    static func unread(_ count: Int) -> String { "\(count) unread" }
    static func tileLabel(_ title: String, unread count: Int) -> String { "\(title), \(unread(count))" }
    static func minutes(_ minutes: Int) -> String { "\(minutes)m" }
    static func inMinutes(_ minutes: Int) -> String { "in \(minutes) min" }
    static func at(_ time: String) -> String { "at \(time)" }
    static func meetingTime(_ range: String, _ relative: String) -> String { "\(range) · \(relative)" }
}

/// What the user turned off, per favorite. Everything is on by default.
struct FavoriteGlanceSettings: Codable, Equatable, Sendable {
    /// `FavoriteID.rawValue` of favorites with the unread badge turned off.
    var unreadHidden: Set<String> = []
    /// `FavoriteID.rawValue` of favorites with the time to the next meeting turned off.
    var meetingHidden: Set<String> = []
}

/// The saved settings, one object per store: every window's sidebar shows and changes the same
/// value, so none of them can write back an outdated copy.
@MainActor
@Observable
final class SharedFavoriteGlanceSettings {
    static let key = "sidebar.favoriteGlance"

    private struct WeakReference { weak var settings: SharedFavoriteGlanceSettings? }
    /// Each object keeps its store alive, so a live entry's identifier is never reused.
    private static var shared: [ObjectIdentifier: WeakReference] = [:]

    private(set) var value = FavoriteGlanceSettings()
    @ObservationIgnored private let store: BrowserStore
    @ObservationIgnored private var loading: Task<Void, Never>?
    @ObservationIgnored private var saving: Task<Void, Never>?

    static func of(_ store: BrowserStore) -> SharedFavoriteGlanceSettings {
        if let settings = shared[ObjectIdentifier(store)]?.settings { return settings }
        let settings = SharedFavoriteGlanceSettings(store: store)
        shared = shared.filter { $0.value.settings != nil }
        shared[ObjectIdentifier(store)] = WeakReference(settings: settings)
        return settings
    }

    private init(store: BrowserStore) {
        self.store = store
        loading = Task {
            // Missing or unreadable: everything stays on.
            guard let saved = try? await store.setting(Self.key, as: FavoriteGlanceSettings.self) else { return }
            value = saved
        }
    }

    /// Changes the value in memory first, so the tiles follow at once, then saves it.
    func update(_ change: (inout FavoriteGlanceSettings) -> Void) async {
        // A change made before the saved value arrives would be lost to it.
        await loading?.value
        change(&value)
        // One save after the other, each with the latest value, so an older one never lands last.
        let previous = saving
        let save = Task {
            await previous?.value
            do {
                try await store.setSetting(Self.key, to: value)
            } catch {
                NSLog("Sidebar: saving the favorite's settings failed: \(error)")
            }
        }
        saving = save
        await save.value
    }
}

/// What a favorite's loaded page says at a glance: unread count, next meeting and a picture.
/// Pictures and meetings stay in memory; only the on/off settings are saved.
/// One per window: it reads the page the favorite has in that window's space.
@MainActor
@Observable
final class FavoriteGlanceModel {
    /// Shared with the other windows; nil until started.
    private var sharedSettings: SharedFavoriteGlanceSettings?
    var settings: FavoriteGlanceSettings { sharedSettings?.value ?? FavoriteGlanceSettings() }
    /// A favorite in one profile. Each profile has its own page, often signed in to another
    /// account, so what one page says is never shown for another's.
    struct ProfilePage: Hashable {
        let favorite: FavoriteID
        /// The favorite's own page in the profile, loaded or not.
        let session: SidebarItemID
    }

    /// The meetings last read for each Google Calendar favorite; no entry before the first read.
    private(set) var meetings: [ProfilePage: [Meeting]] = [:]
    @ObservationIgnored private(set) var snapshots: [ProfilePage: NSImage] = [:]

    @ObservationIgnored var refreshInterval: Duration = .seconds(5 * 60)
    @ObservationIgnored var snapshotTimeout: Duration = .milliseconds(1500)
    /// Calendar draws its events a moment after the page reports loaded, so an empty read is repeated.
    @ObservationIgnored var emptyReadRetries: [Duration] = [.seconds(2), .seconds(5)]

    @ObservationIgnored private var actions: SidebarActions?
    @ObservationIgnored private var session: WindowSession?
    @ObservationIgnored private var favorites: FavoritesModel?
    @ObservationIgnored private var isRunning = false
    @ObservationIgnored private var tasks: [Task<Void, Never>] = []
    private struct PageLoad: Equatable {
        let page: SidebarItemID
        let isLoading: Bool
    }
    /// Each calendar favorite's loaded page at the last change.
    @ObservationIgnored private var lastLoads: [FavoriteID: PageLoad] = [:]

    /// `session` is the window's.
    func start(tabs: TabManager, session: WindowSession, favorites: FavoritesModel) {
        stop()
        actions = SidebarActions(tabs: tabs)
        self.session = session
        self.favorites = favorites
        sharedSettings = .of(tabs.store)
        isRunning = true
        let interval = refreshInterval
        tasks.append(Task { [weak self] in
            while (try? await Task.sleep(for: interval)) != nil {
                guard let self else { return }
                for favorite in self.calendarFavorites { await self.refreshMeetings(for: favorite) }
            }
        })
        observePages()
    }

    func stop() {
        isRunning = false
        for task in tasks { task.cancel() }
        tasks.removeAll()
    }

    // MARK: Settings

    func isUnreadShown(for favorite: Favorite) -> Bool { !settings.unreadHidden.contains(favorite.id.rawValue) }

    func isMeetingShown(for favorite: Favorite) -> Bool { !settings.meetingHidden.contains(favorite.id.rawValue) }

    func setUnreadShown(_ shown: Bool, for favorite: Favorite) async {
        await update(\.unreadHidden, shown: shown, favorite: favorite)
    }

    func setMeetingShown(_ shown: Bool, for favorite: Favorite) async {
        await update(\.meetingHidden, shown: shown, favorite: favorite)
    }

    private func update(_ hidden: WritableKeyPath<FavoriteGlanceSettings, Set<String>>, shown: Bool,
                        favorite: Favorite) async {
        await sharedSettings?.update { settings in
            if shown {
                settings[keyPath: hidden].remove(favorite.id.rawValue)
            } else {
                settings[keyPath: hidden].insert(favorite.id.rawValue)
            }
        }
    }

    // MARK: Reading the page

    /// Where the favorite's meetings and picture are kept, for the profile of the window's space.
    private func profilePage(for favorite: Favorite) -> ProfilePage? {
        guard let space = session?.activeSpaceID,
              let page = actions?.tabs.favoriteSessionID(for: favorite.id, in: space) else { return nil }
        return ProfilePage(favorite: favorite.id, session: page)
    }

    /// The favorite's loaded page in the window's space, unless it crashed. Reads `tabStates`,
    /// which is observed.
    private func loadedPage(for favorite: Favorite) -> (id: SidebarItemID, state: TabState)? {
        guard let actions, let session, let item = actions.loadedTab(for: favorite, in: session),
              let state = actions.tabs.tabStates[item.id], !state.isUnloaded, !state.isCrashed else { return nil }
        return (item.id, state)
    }

    func hasPage(_ favorite: Favorite) -> Bool { loadedPage(for: favorite) != nil }

    func unread(for favorite: Favorite) -> Int? {
        guard isUnreadShown(for: favorite), let page = loadedPage(for: favorite) else { return nil }
        return FavoriteUnread.count(inTitle: page.state.title)
    }

    // MARK: Meetings

    /// Nil before the favorite's calendar was read in this profile.
    func knownMeetings(for favorite: Favorite) -> [Meeting]? {
        profilePage(for: favorite).flatMap { meetings[$0] }
    }

    func nextMeeting(for favorite: Favorite, now: Date) -> Meeting? {
        guard isMeetingShown(for: favorite), let known = knownMeetings(for: favorite) else { return nil }
        return CalendarMeetings.next(in: known, now: now)
    }

    /// Whether the card has a meeting row: a next meeting, or a loaded calendar known to have none.
    func showsMeetingRow(for favorite: Favorite, now: Date) -> Bool {
        guard CalendarMeetings.isGoogleCalendar(favorite), isMeetingShown(for: favorite),
              knownMeetings(for: favorite) != nil else { return false }
        return hasPage(favorite) || nextMeeting(for: favorite, now: now) != nil
    }

    /// Reads the meetings on the favorite's loaded page. An error keeps the ones already known.
    func refreshMeetings(for favorite: Favorite) async {
        // A page still loading, or moved on to sign-in, has no events to show for it. Asks the tab
        // itself: `tabStates` follows a moment later.
        // The space can change while the page answers, so where the answer belongs is settled first.
        guard CalendarMeetings.isGoogleCalendar(favorite), let profilePage = profilePage(for: favorite),
              let page = loadedPage(for: favorite), let tab = actions?.tabs.liveTab(for: page.id), !tab.state.isLoading,
              FavoriteMatching.matches(favorite, url: tab.state.url) else { return }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        guard let json = try? await tab.executeJavaScript(CalendarMeetings.readScript) as? String,
              var found = try? CalendarMeetings.meetings(fromJSON: json, calendar: calendar) else { return }
        if let next = CalendarMeetings.next(in: found, now: .now), next.joinURL == nil,
           let index = found.firstIndex(where: { $0.id == next.id }),
           let text = try? await tab.executeJavaScript(CalendarMeetings.joinScript(eventID: next.id)) as? String {
            found[index].joinURL = CalendarMeetings.joinURL(in: text)
        }
        meetings[profilePage] = found
    }

    private var calendarFavorites: [Favorite] {
        favorites?.favorites.filter(CalendarMeetings.isGoogleCalendar) ?? []
    }

    /// Follows the favorites and their pages: reads meetings when a calendar finishes loading or
    /// another page takes its place (a space with another profile), and forgets favorites that were removed.
    private func observePages() {
        guard isRunning, let favorites else { return }
        let loads = withObservationTracking {
            _ = favorites.favorites
            return calendarFavorites.reduce(into: [FavoriteID: PageLoad]()) { loads, favorite in
                loads[favorite.id] = loadedPage(for: favorite).map { PageLoad(page: $0.id, isLoading: $0.state.isLoading) }
            }
        } onChange: { [weak self] in
            Task { @MainActor in self?.observePages() }
        }
        let finished = calendarFavorites.filter { favorite in
            guard let load = loads[favorite.id], !load.isLoading else { return false }
            return load != lastLoads[favorite.id]
        }
        lastLoads = loads
        for favorite in finished {
            Task { [weak self] in await self?.refreshAfterLoad(favorite) }
        }
        forgetRemoved(keeping: Set(favorites.favorites.map(\.id)))
    }

    private func refreshAfterLoad(_ favorite: Favorite) async {
        guard let profilePage = profilePage(for: favorite) else { return }
        await refreshMeetings(for: favorite)
        for delay in emptyReadRetries where meetings[profilePage]?.isEmpty ?? true {
            try? await Task.sleep(for: delay)
            // Another profile's page is read on its own.
            guard isRunning, self.profilePage(for: favorite) == profilePage else { return }
            await refreshMeetings(for: favorite)
        }
    }

    private func forgetRemoved(keeping current: Set<FavoriteID>) {
        // Assigning always counts as a change, so only when something goes.
        if meetings.keys.contains(where: { !current.contains($0.favorite) }) {
            meetings = meetings.filter { current.contains($0.key.favorite) }
        }
        snapshots = snapshots.filter { current.contains($0.key.favorite) }
    }

    // MARK: Picture

    /// A picture of the favorite's page as it is now, else the last one taken.
    func snapshot(for favorite: Favorite) async -> NSImage? {
        guard let profilePage = profilePage(for: favorite) else { return nil }
        guard let page = loadedPage(for: favorite), let tab = actions?.tabs.liveTab(for: page.id),
              let image = await Self.image(within: snapshotTimeout, from: { await tab.takeSnapshot() })
        else { return snapshots[profilePage] }
        snapshots[profilePage] = image
        return image
    }

    /// The captured image, or nil once `limit` passes: capturing a page that is off screen may never return.
    static func image(within limit: Duration, from capture: @escaping @MainActor () async -> NSImage?) async -> NSImage? {
        let (images, continuation) = AsyncStream.makeStream(of: NSImage?.self)
        Task { continuation.yield(await capture()) }
        let timeout = Task {
            try? await Task.sleep(for: limit)
            continuation.yield(nil)
        }
        defer { timeout.cancel() }
        for await image in images { return image }
        return nil
    }
}
