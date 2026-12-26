@testable import Media
import Testing

@Test @MainActor func liveSeekScriptsClampToTheSeekableRange() {
    #expect(PictureInPictureLiveSeek.seekSeconds == 10)
    let back = PictureInPictureLiveSeek.seekScript(by: -PictureInPictureLiveSeek.seekSeconds)
    #expect(back.contains("})(-10.0)"))
    #expect(back.contains("Math.min(Math.max(video.currentTime + delta, start), end)"))
    #expect(PictureInPictureLiveSeek.seekScript(by: 10).contains("})(10.0)"))
    #expect(PictureInPictureLiveSeek.liveScript.contains("video.duration !== Infinity"))
}
