@testable import DesignSystem
import Testing

@Test func sidebarIsTwoHundredFortyPointsWide() {
    #expect(Metrics.sidebarWidth == 240)
}

@Test func defaultWindowFitsMinimum() {
    #expect(Metrics.defaultWindowSize.width >= Metrics.minimumWindowSize.width)
    #expect(Metrics.defaultWindowSize.height >= Metrics.minimumWindowSize.height)
}
