@testable import Sidebar
import Testing

@Test(arguments: [
    ("(3) Test", 3),
    ("  (3) WhatsApp", 3),
    ("[7] Chat", 7),
    ("(99+) Feed", 99),
    ("(120) Feed", 120),
    ("Inbox (12) - name@gmail.com - Gmail", 12),
    ("Inbox (1,234) - name@gmail.com - Gmail", 1234),
    ("Posteingang (4) – Mail", 4),
    ("Chat (2) | Work", 2),
])
func unreadCountsAreReadFromTitles(title: String, count: Int) {
    #expect(FavoriteUnread.count(inTitle: title) == count)
}

@Test(arguments: [
    "", "Gmail", "Report (2019)", "Top 10 (2)", "(0) Test", "Inbox (0) - name@gmail.com - Gmail",
    "Hello there - name@gmail.com - Gmail", "(new) Post", "Inbox (3)- x",
])
func titlesWithoutACountHaveNoUnread(title: String) {
    #expect(FavoriteUnread.count(inTitle: title) == nil)
}

@Test func unreadLabelsStopAt99() {
    #expect(FavoriteUnread.label(1) == "1")
    #expect(FavoriteUnread.label(99) == "99")
    #expect(FavoriteUnread.label(100) == "99+")
}
