import BrowserCore
import Foundation
@testable import Sidebar
import Testing
import WebKit

private let calendar: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "America/New_York")!
    return calendar
}()

private func date(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
    calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
}

private func parse(_ label: String, links: [String] = []) -> Meeting? {
    CalendarMeetings.parse(label: label, id: "id", links: links, calendar: calendar)
}

private func meeting(_ id: String, _ start: Date, minutes: Double = 30) -> Meeting {
    Meeting(id: id, title: id, start: start, end: start.addingTimeInterval(minutes * 60))
}

@Test func englishLabelsBecomeMeetings() throws {
    let standup = try #require(parse("10am to 10:30am, Standup, Ada, Accepted, No location, December 27, 2026"))
    #expect(standup == Meeting(id: "id", title: "Standup", start: date(27, 10), end: date(27, 10, 30)))

    let noon = try #require(parse("12pm to 1:15 PM, Lunch, December 27, 2026"))
    #expect(noon.start == date(27, 12) && noon.end == date(27, 13, 15))

    let twentyFour = try #require(parse("09:05 to 14:00, Workshop, December 27, 2026"))
    #expect(twentyFour.start == date(27, 9, 5) && twentyFour.end == date(27, 14))

    let overnight = try #require(parse("11pm to 12:30am, Release, December 27, 2026"))
    #expect(overnight.start == date(27, 23) && overnight.end == date(28, 0, 30))

    // Text content runs the visible title into the label.
    let chip = try #require(parse("10am to 11am, 1:1 Bob, December 27, 20261:1 Bob10 – 11am"))
    #expect(chip.title == "1:1 Bob" && chip.start == date(27, 10))

    let moved = try #require(parse("10am to 11am, Plan, was December 20, 2026, December 27, 2026"))
    #expect(moved.start == date(27, 10), "the last date counts")
}

@Test(arguments: [
    "All day, Holiday, December 27, 2026",
    "10am to 11am, Standup, Declined, December 27, 2026",
    "10 bis 11 Uhr, Standup, 27. Dezember 2026",
    "10am to 11am, Standup, Dezember 27, 2026",
    "10am to 11am, Standup",
    "10 to 11am, Standup, December 27, 2026",
    "13pm to 14pm, Standup, December 27, 2026",
    "25:00 to 26:00, Standup, December 27, 2026",
    "Standup, December 27, 2026",
    "",
])
func otherLabelsAreNotMeetings(label: String) {
    #expect(parse(label) == nil)
}

@Test func joinLinksComeFromLinksThenText() {
    let label = "10am to 11am, Call, https://us02web.zoom.us/j/123?pwd=a), December 27, 2026"
    #expect(parse(label)?.joinURL?.absoluteString == "https://us02web.zoom.us/j/123?pwd=a")
    #expect(parse(label, links: ["https://a.test/", "https://meet.google.com/abc-defg-hij"])?.joinURL?.absoluteString
        == "https://meet.google.com/abc-defg-hij")
    let html = #"<a href="https://teams.microsoft.com/l/meetup-join/19%3ax/0?a=1&amp;b=2">Join</a>"#
    #expect(CalendarMeetings.joinURL(in: html)?.absoluteString
        == "https://teams.microsoft.com/l/meetup-join/19%3ax/0?a=1&b=2")
    for other in ["https://evil.test/zoom.us/j/1", "https://notzoom.us/j/1", "http://zoom.us/j/1", "https://meet.google.com/"] {
        #expect(CalendarMeetings.joinURL(in: other) == nil, "\(other)")
    }
}

@Test func nextIsTheEarliestUnfinishedMeetingWithin24Hours() {
    let now = date(27, 10)
    let ended = meeting("ended", date(27, 9, 30))
    let running = meeting("running", date(27, 9, 45))
    let soon = meeting("soon", date(27, 11))
    let tomorrow = meeting("tomorrow", date(28, 10))
    #expect(CalendarMeetings.next(in: [tomorrow, soon, running, ended], now: now) == running)
    #expect(CalendarMeetings.next(in: [tomorrow, soon, ended], now: now) == soon)
    #expect(CalendarMeetings.next(in: [tomorrow, ended], now: now) == nil, "exactly 24 hours away is too far")
    #expect(CalendarMeetings.next(in: [tomorrow], now: now.addingTimeInterval(1)) == tomorrow)
}

@Test func captionsCountDownThenReadNow() {
    let start = date(27, 10)
    let event = meeting("a", start)
    func caption(_ secondsBefore: Double) -> String? {
        CalendarMeetings.caption(for: event, now: start.addingTimeInterval(-secondsBefore))
    }
    #expect(caption(3601) == nil)
    #expect(caption(3600) == "60m")
    #expect(caption(12 * 60) == "12m")
    #expect(caption(11 * 60) == "11m")
    #expect(caption(1) == "1m")
    #expect(caption(0) == "Now")
    #expect(caption(-60) == "Now")
    #expect(CalendarMeetings.next(in: [event], now: event.end) == nil, "over at its end")

    #expect(CalendarMeetings.relativeTime(of: event, now: start.addingTimeInterval(-59 * 60)) == "in 59 min")
    #expect(CalendarMeetings.relativeTime(of: event, now: start.addingTimeInterval(-3600)).hasPrefix("at "))
    #expect(CalendarMeetings.relativeTime(of: event, now: start) == "Now")
}

@Test func onlyGoogleCalendarIsACalendar() {
    func isCalendar(_ url: String) -> Bool {
        CalendarMeetings.isGoogleCalendar(Favorite(url: url, title: "", sortKey: "a"))
    }
    #expect(isCalendar("https://calendar.google.com/calendar/u/0/r"))
    #expect(!isCalendar("https://mail.google.com/"))
    #expect(!isCalendar("https://calendar.google.com.evil.test/"))
}

@Test func eventIDsCannotRunAsCode() {
    let script = CalendarMeetings.joinScript(eventID: #"x"); alert(1); (""#)
    #expect(script.contains(#"encodeURIComponent("x\"); alert(1); (\"")"#))
}

/// The script in a real page: it reads each event once and leaves the page as it was.
@MainActor
@Test func readingAPageDoesNotChangeIt() async throws {
    let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 400, height: 300))
    web.loadHTMLString("""
    <body><div data-eventid="a" aria-label=" 10am to 11am, One, December 27, 2026 ">x</div>
    <div data-eventid="b"><span>12pm to 1pm,  Two,
      December 27, 2026</span><a href="https://meet.google.com/abc-defg-hij">m</a></div>
    <div data-eventid="a">again</div><div data-eventid="">none</div>
    <script>window.changes = 0;
    new MutationObserver((list) => { changes += list.length; })
      .observe(document, { subtree: true, childList: true, attributes: true, characterData: true });
    for (const type of ['click', 'focus', 'scroll', 'mousedown']) addEventListener(type, () => { changes += 1; }, true);
    window.ready = true;</script></body>
    """, baseURL: nil)
    for _ in 0..<500 {
        if try await web.evaluateJavaScript("window.ready === true") as? Bool == true { break }
        try await Task.sleep(for: .milliseconds(10))
    }
    let before = try await web.evaluateJavaScript("document.documentElement.outerHTML") as? String
    let json = try #require(try await web.evaluateJavaScript(CalendarMeetings.readScript) as? String)
    let found = try CalendarMeetings.meetings(fromJSON: json, calendar: calendar)
    #expect(found.map(\.id) == ["a", "b"])
    #expect(found.map(\.title) == ["One", "Two"])
    #expect(found.map { $0.joinURL?.absoluteString } == [nil, "https://meet.google.com/abc-defg-hij"])
    #expect(try await web.evaluateJavaScript("document.documentElement.outerHTML") as? String == before)
    #expect(try await web.evaluateJavaScript("window.changes") as? Int == 0)
}
