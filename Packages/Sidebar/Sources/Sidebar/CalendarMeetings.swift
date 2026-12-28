import BrowserCore
import Foundation

/// A meeting read from a Google Calendar page.
struct Meeting: Equatable, Sendable {
    /// The event's `data-eventid`.
    let id: String
    let title: String
    let start: Date
    let end: Date
    var joinURL: URL?
}

/// Reads meetings from a loaded Google Calendar page. Only English labels are understood;
/// anything else gives no meeting rather than a wrong time.
enum CalendarMeetings {
    static let host = "calendar.google.com"

    static func isGoogleCalendar(_ favorite: Favorite) -> Bool {
        FavoriteMatching.host(favorite.url) == host
    }

    // MARK: Page scripts (they only read: no clicks, focus, scrolling or DOM changes)

    /// Returns a JSON array of `{id, label, links}`, one per event on the page.
    static let readScript = #"""
    (() => {
      const seen = new Set();
      const events = [];
      for (const chip of document.querySelectorAll('[data-eventid]')) {
        const id = chip.getAttribute('data-eventid');
        if (!id || seen.has(id)) continue;
        seen.add(id);
        const label = (chip.getAttribute('aria-label') || '').trim()
          || (chip.textContent || '').replace(/\s+/g, ' ').trim();
        const links = Array.from(chip.querySelectorAll('a[href]'), (link) => String(link.href));
        events.push({ id, label, links });
      }
      return JSON.stringify(events);
    })()
    """#

    /// Returns the text of an event's own page, to look for a video link in; null on any error.
    static func joinScript(eventID: String) -> String {
        // As JSON, the id cannot end the string literal and run as code.
        let literal = (try? JSONEncoder().encode(eventID)).flatMap { String(data: $0, encoding: .utf8) } ?? "\"\""
        return """
        fetch('https://\(host)/calendar/event?eid=' + encodeURIComponent(\(literal)), { credentials: 'include' })
          .then((response) => response.ok ? response.text() : null)
          .catch(() => null)
        """
    }

    // MARK: Parsing

    private struct Entry: Decodable {
        let id: String
        let label: String
        let links: [String]
    }

    /// The meetings in `readScript`'s result, one per event id. Throws when it is not that JSON.
    static func meetings(fromJSON json: String, calendar: Calendar) throws -> [Meeting] {
        var seen: Set<String> = []
        return try JSONDecoder().decode([Entry].self, from: Data(json.utf8)).compactMap { entry in
            guard let meeting = parse(label: entry.label, id: entry.id, links: entry.links, calendar: calendar),
                  seen.insert(entry.id).inserted else { return nil }
            return meeting
        }
    }

    /// A meeting from a label such as `10am to 10:30am, Standup, Accepted, No location, December 27, 2026`.
    /// Nil for all-day and declined events and for any other wording. `calendar` must be Gregorian.
    static func parse(label: String, id: String, links: [String], calendar: Calendar) -> Meeting? {
        let range = #/^\s*(\d{1,2})(?::(\d{2}))?\s*([ap]m)?\s+to\s+(\d{1,2})(?::(\d{2}))?\s*([ap]m)?\s*,\s*([^,]*)/#
            .ignoresCase()
        guard !label.contains("Declined"), let match = label.firstMatch(of: range),
              // "10 to 11am" does not say which half of the day it starts in.
              (match.3 == nil) == (match.6 == nil),
              let startMinute = minuteOfDay(match.1, match.2, match.3),
              let endMinute = minuteOfDay(match.4, match.5, match.6),
              let day = lastDate(in: label),
              let start = date(day, minute: startMinute, calendar: calendar),
              var end = date(day, minute: endMinute, calendar: calendar) else { return nil }
        if end < start {
            guard let nextDay = calendar.date(byAdding: .day, value: 1, to: end) else { return nil }
            end = nextDay
        }
        let joinURL = links.lazy.compactMap { Self.joinURL(in: $0) }.first ?? Self.joinURL(in: label)
        return Meeting(id: id, title: match.7.trimmingCharacters(in: .whitespaces), start: start, end: end,
                       joinURL: joinURL)
    }

    /// The first Google Meet, Zoom or Teams meeting link in a text or an HTML page.
    static func joinURL(in text: String) -> URL? {
        // Links stop at quotes, tags and escapes, so one in HTML does not take the markup after it.
        let pattern = #/
            https://(?:
                meet\.google\.com/[a-z]{3}-[a-z]{4}-[a-z]{3}
                | (?:[\w-]+\.)?zoom\.us/j/\d+[^\s"'<>\\]*
                | teams\.microsoft\.com/l/meetup-join/[^\s"'<>\\]+
            )
        /#
        guard let match = text.firstMatch(of: pattern) else { return nil }
        var link = match.0.replacing("&amp;", with: "&")
        while link.hasSuffix(",") || link.hasSuffix(")") { link.removeLast() }
        return URL(string: String(link))
    }

    private static func minuteOfDay(_ hourText: Substring, _ minuteText: Substring?, _ half: Substring?) -> Int? {
        guard let hour = Int(hourText), let minute = Int(minuteText ?? "0"), minute < 60 else { return nil }
        guard let half else { return hour < 24 ? hour * 60 + minute : nil }
        guard (1...12).contains(hour) else { return nil }
        return (hour % 12 + (half.lowercased() == "pm" ? 12 : 0)) * 60 + minute
    }

    private static let months = [
        "January", "February", "March", "April", "May", "June",
        "July", "August", "September", "October", "November", "December",
    ]

    private static func lastDate(in label: String) -> DateComponents? {
        let pattern = #/([A-Z][a-z]+)\s+(\d{1,2}),\s+(\d{4})/#
        for match in label.matches(of: pattern).reversed() {
            guard let month = months.firstIndex(of: String(match.1)) else { continue }
            return DateComponents(year: Int(match.3), month: month + 1, day: Int(match.2))
        }
        return nil
    }

    private static func date(_ day: DateComponents, minute: Int, calendar: Calendar) -> Date? {
        var components = day
        components.hour = minute / 60
        components.minute = minute % 60
        return calendar.date(from: components)
    }

    // MARK: What is next

    /// The meeting in progress or starting first within 24 hours.
    static func next(in meetings: [Meeting], now: Date) -> Meeting? {
        let limit = now.addingTimeInterval(24 * 60 * 60)
        return meetings.filter { $0.end > now && $0.start < limit }.min { $0.start < $1.start }
    }

    /// Whole minutes until the meeting starts, rounded up; nil once it has started.
    static func minutesLeft(until meeting: Meeting, now: Date) -> Int? {
        guard meeting.start > now else { return nil }
        return Int((meeting.start.timeIntervalSince(now) / 60).rounded(.up))
    }

    /// The tile's caption: `Now`, or the minutes left when it starts within an hour.
    static func caption(for meeting: Meeting, now: Date) -> String? {
        guard let minutes = minutesLeft(until: meeting, now: now) else { return FavoriteGlanceText.now }
        return minutes <= 60 ? FavoriteGlanceText.minutes(minutes) : nil
    }

    /// The card's relative time: `Now`, `in 12 min` or `at 3:00 PM`.
    static func relativeTime(of meeting: Meeting, now: Date) -> String {
        guard let minutes = minutesLeft(until: meeting, now: now) else { return FavoriteGlanceText.now }
        if minutes < 60 { return FavoriteGlanceText.inMinutes(minutes) }
        return FavoriteGlanceText.at(meeting.start.formatted(.dateTime.hour().minute()))
    }
}
