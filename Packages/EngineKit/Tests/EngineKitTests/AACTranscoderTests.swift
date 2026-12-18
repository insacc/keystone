import AACTranscoder
import Foundation
import Testing

// Uses the integration test's fixture: 3 seconds of a stereo 440 Hz tone, AAC-LC
// at 44.1 kHz in fragmented MP4 with one-second fragments.

private func fixture() throws -> Data {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    return try Data(contentsOf: root.appendingPathComponent("Demo/Resources/aac-tone.mp4"))
}

private final class Transcoder {
    private let transcoder = KSAACTranscoderCreate()
    deinit { KSAACTranscoderDestroy(transcoder) }

    /// The converted bytes, or nil when the stream is refused.
    func append(_ data: Data) -> Data? {
        var output: UnsafePointer<UInt8>?
        var size = 0
        let accepted = data.withUnsafeBytes {
            KSAACTranscoderAppend(transcoder, $0.bindMemory(to: UInt8.self).baseAddress, data.count, &output, &size)
        }
        guard accepted else { return nil }
        return output.map { Data(bytes: $0, count: size) } ?? Data()
    }

    func reset() { KSAACTranscoderReset(transcoder) }
}

/// The top-level boxes of an MP4 stream.
private func boxes(_ data: Data) -> [(type: String, bytes: Data)] {
    var result: [(String, Data)] = []
    var rest = data
    while rest.count >= 8 {
        let size = rest.prefix(4).reduce(0) { $0 << 8 | Int($1) }
        guard size >= 8, size <= rest.count else { break }
        result.append((String(bytes: rest.dropFirst(4).prefix(4), encoding: .isoLatin1) ?? "", Data(rest.prefix(size))))
        rest = rest.dropFirst(size)
    }
    return result
}

/// What the FLAC sounds like is checked in Chromium, by Demo/IntegrationTest.swift.
@Test func aacBecomesFLACInTheSameFragments() throws {
    let input = try fixture()
    let output = try #require(Transcoder().append(input))
    #expect(output.range(of: Data("fLaC".utf8)) != nil)
    #expect(output.range(of: Data("mp4a".utf8)) == nil)

    let before = boxes(input).filter { ["ftyp", "moov", "moof", "mdat"].contains($0.type) }
    let after = boxes(output)
    #expect(after.map(\.type) == before.map(\.type))
    #expect(after.reduce(0) { $0 + $1.bytes.count } == output.count)
}

@Test func bytesCanArriveInAnyPieces() throws {
    let input = try fixture()
    let whole = try #require(Transcoder().append(input))
    let transcoder = Transcoder()
    var pieces = Data()
    var start = 0
    while start < input.count {
        let end = min(start + 333, input.count)
        pieces += try #require(transcoder.append(input.subdata(in: start..<end)))
        start = end
    }
    #expect(pieces == whole)
}

@Test func resetDropsAHalfReceivedFragment() throws {
    let parts = boxes(try fixture())
    let setup = parts.prefix { $0.type != "moof" }.reduce(Data()) { $0 + $1.bytes }
    let moof = try #require(parts.first { $0.type == "moof" }).bytes
    let mdat = try #require(parts.first { $0.type == "mdat" }).bytes
    let transcoder = Transcoder()
    #expect(try #require(transcoder.append(setup)).isEmpty == false)
    #expect(transcoder.append(moof + mdat.prefix(100)) == Data())
    transcoder.reset()
    let output = try #require(transcoder.append(moof + mdat))
    #expect(boxes(output).map(\.type) == ["moof", "mdat"])
}

@Test func otherStreamsAreRefused() throws {
    #expect(Transcoder().append(Data("this is not an MP4 file".utf8)) == nil)
    var input = try fixture()
    let codec = try #require(input.range(of: Data("mp4a".utf8)))
    input.replaceSubrange(codec, with: Data("enca".utf8))
    #expect(Transcoder().append(input) == nil)
}

/// The input comes from web pages: damage may be refused or play as silence, never crash.
@Test func damagedInputIsSafe() throws {
    let input = try fixture()
    var random = SystemRandomNumberGenerator()
    for _ in 0..<300 {
        var damaged = input
        for _ in 0..<Int.random(in: 1...12, using: &random) {
            // Mostly the headers, where the sizes and offsets are.
            let limit = Bool.random(using: &random) ? min(1_600, damaged.count) : damaged.count
            damaged[Int.random(in: 0..<limit, using: &random)] = UInt8.random(in: 0...255, using: &random)
        }
        _ = Transcoder().append(damaged.prefix(Int.random(in: 1...damaged.count, using: &random)))
    }
}
