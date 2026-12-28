/// Reads the unread count that web apps put in their page title.
enum FavoriteUnread {
    /// The count in `(3) WhatsApp`, `[99+] Chat` or `Inbox (3) - me@x.com - Gmail`; nil without one
    /// or when it is 0. A number elsewhere, as in `Report (2019)`, is not a count.
    static func count(inTitle title: String) -> Int? {
        // Gmail groups thousands: `Inbox (1,234) - …`.
        let leading = #/^\s*[(\[]([0-9]{1,3}(?:[,.][0-9]{3})+|[0-9]{1,6})\+?[)\]]/#
        let labelled = #/^[^()\[\]]{1,40}\(([0-9]{1,3}(?:[,.][0-9]{3})+|[0-9]{1,6})\+?\)\s+[-–|]/#
        guard let digits = title.firstMatch(of: leading)?.1 ?? title.firstMatch(of: labelled)?.1,
              let count = Int(digits.filter(\.isNumber)), count > 0 else { return nil }
        return count
    }

    /// The count as the tile's badge shows it.
    static func label(_ count: Int) -> String {
        count > 99 ? "99+" : String(count)
    }
}
