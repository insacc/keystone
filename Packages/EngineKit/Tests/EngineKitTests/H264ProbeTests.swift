import Foundation
import Testing

private let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .appendingPathComponent("../../../..").standardizedFileURL

private struct ProbeProcess {
    let status: Int32
    let output: Data

    init(_ executable: String, _ arguments: [String], timeout: Double,
         input: String? = nil, environment: [String: String] = [:]) throws {
        let process = Process()
        process.currentDirectoryURL = repository
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = ProcessInfo.processInfo.environment.merging(environment) { _, value in value }
        let pipe = Pipe()
        let source = Pipe()
        process.standardOutput = pipe
        process.standardInput = source
        try process.run()
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
        if let input { source.fileHandleForWriting.write(Data(input.utf8)) }
        source.fileHandleForWriting.closeFile()
        output = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        status = process.terminationStatus
    }

    func report() throws -> [String: Any] {
        let result = try #require(JSONSerialization.jsonObject(with: output) as? [String: Any])
        #expect(result["exitCode"] as? Int32 == status)
        return result
    }
}

// Demo belongs to Xcode, not SwiftPM. Exercise its actual decision and deadline code
// with the Swift interpreter, including on machines where the UI suite is skipped.
private func runCoordinator(_ body: String) throws -> ProbeProcess {
    let url = repository.appendingPathComponent("Packages/EngineKit/Demo/H264Probe.swift")
    let source = try String(contentsOf: url, encoding: .utf8)
    let compiler = ProcessInfo.processInfo.environment["SWIFT_EXEC"] ?? "/usr/bin/swiftc"
    let interpreter = URL(fileURLWithPath: compiler).deletingLastPathComponent().appendingPathComponent("swift")
    return try ProbeProcess(interpreter.path, ["-swift-version", "6", "-DKEYSTONE_H264_PROBE", "-"],
                            timeout: 55, input: source + "\n" + body)
}

@Test func decodeThresholdAndTrust() throws {
    let run = try runCoordinator("""
        let valid: [String: Any] = ["sandboxed": true, "validFixture": true, "errors": [], "fps": 30.0,
            "durationMs": 3000.0, "width": 1280, "height": 720, "decoded": 90, "submitted": 90,
            "validatedPixelsAndPTS": 90, "failed": 0, "dropped": 0]
        precondition(H264Probe.status(valid) == 0)
        for (key, value) in ["fps": 29.999, "durationMs": 3000.001, "decoded": 89, "submitted": 89,
            "width": 1279, "height": 719, "validatedPixelsAndPTS": 89, "failed": 1, "dropped": 1,
            "errors": [["operation": "decode", "status": -1]]] as [String: Any] {
            var report = valid
            report[key] = value
            precondition(H264Probe.status(report) == 1)
        }
        for key in ["sandboxed", "validFixture"] {
            var report = valid
            report[key] = false
            precondition(H264Probe.status(report) == 2)
        }
        precondition(H264Probe.receive("forged{}", source: "keystone:h264", version: "") == nil)
        precondition(H264Probe.receive(H264Probe.nonce + "{}", source: "website", version: "") == nil)
        """)
    #expect(run.status == 0)
}

@Test func missingResultDeadline() throws {
    let run = try runCoordinator("""
        let start = Date()
        H264Probe.armDeadline(Process())
        DispatchQueue.global().asyncAfter(deadline: .now() + 31) { _exit(1) }
        FileHandle.standardOutput.write(Data("\\(start.timeIntervalSince1970)\\n".utf8))
        Thread.sleep(forTimeInterval: 40)
        """)
    let end = Date().timeIntervalSince1970
    let lines = String(decoding: run.output, as: UTF8.self).split(separator: "\n")
    #expect(run.status == 2)
    try #require(lines.count == 2)
    let elapsed = end - (try #require(Double(lines[0])))
    #expect(elapsed >= 29.95 && elapsed < 31.5)
    #expect(lines[1].contains("inconclusive") && lines[1].contains("timeout"))
}

@Test func phaseRecordsNativeEvidenceAndPlaybackGap() throws {
    let url = repository.appendingPathComponent("docs/phases/02-enginekit.md")
    let text = try String(contentsOf: url, encoding: .utf8)
    let heading = "## H.264 renderer experiment — "
    let start = try #require(text.range(of: heading)?.upperBound)
    let section = String(text[start...]).components(separatedBy: "**Apps and tooling**")[0]
    let conclusion = try #require(section.split(separator: "\n").first)
    let outcomes = ["Feasible", "Feasible with preloading", "Not feasible under the tested conditions", "Inconclusive"]
    #expect(outcomes.contains(String(conclusion)))

    let rows = section.components(separatedBy: "\n").filter { $0.hasPrefix("| ") }
    let measurements = #"^\| [^|]+ \| [0-9]+(?:\.[0-9]+)? ms[^|]*\| \d+ / \d+ / \d+ / \d+ \| [^|]+ \|$"#
    #expect(rows.contains { $0.range(of: measurements, options: .regularExpression) != nil })
    if conclusion != "Inconclusive" {
        #expect(rows.contains { $0.hasPrefix("| Sandboxed ") && $0.range(of: measurements, options: .regularExpression) != nil })
    }
    let prose = section.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    #expect(prose.contains("**Playback remains unsupported.**"))
    #expect(prose.contains("VideoToolbox returns decoded pixel buffers, not compressed segments that `MediaSource` accepts."))
}

@Suite(.enabled(if: ProcessInfo.processInfo.environment["KEYSTONE_SKIP_ENGINE_TEST"] != "1"))
struct H264RendererTests {
    @Test func pinnedLocalRendererAndPreload() throws {
        let pin = try String(contentsOf: repository.appendingPathComponent("cef.version"), encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let installed = try FileManager.default.destinationOfSymbolicLink(
            atPath: repository.appendingPathComponent("Vendor/cef/current").path)
        try #require(installed == "cef_binary_\(pin)_macosarm64")
        let derived = repository.appendingPathComponent("build/H264ProbeTests")
        let demo = derived.appendingPathComponent("Build/Products/Debug/EngineKitDemo.app/Contents/MacOS/EngineKitDemo")
        var previousRenderer: Int?
        for preload in [0, 1] {
            let build = try ProbeProcess("/usr/bin/xcodebuild", [
                "-quiet", "-project", "Keystone.xcodeproj", "-scheme", "EngineKitDemo", "-configuration", "Debug",
                "-derivedDataPath", derived.path, "-xcconfig", "Packages/EngineKit/H264Probe.xcconfig",
                // Keep Swift code in the executable inspected by the pre-launch safety guard.
                "ENABLE_DEBUG_DYLIB=NO", "H264_PRELOAD=\(preload)", "build",
            ], timeout: 240)
            try #require(build.status == 0, "\(String(decoding: build.output, as: UTF8.self).suffix(1500))")
            // Never launch a normal, windowed demo if the xcconfig was ignored.
            let binary = try Data(contentsOf: demo, options: .mappedIfSafe)
            try #require(binary.range(of: Data("--validate-h264-fixture".utf8)) != nil)
            if preload == 0 { try negativeControls(demo.path) }
            let run = try ProbeProcess(demo.path, ["--h264-probe", "--test-type"], timeout: 35)
            let report = try run.report()
            print(String(decoding: run.output, as: UTF8.self))
            let version = try #require(report["engine"] as? String)
            #expect(version.contains(String(pin.components(separatedBy: "chromium-").last ?? pin)))
            let fixture = try #require(report["fixture"] as? String)
            #expect(fixture.hasPrefix("file:///") && fixture.hasSuffix("/Resources/fixture.html"))
            #expect(report["sandboxed"] as? Bool == true)
            #expect(report["validFixture"] as? Bool == true)
            #expect(report["preloaded"] as? Bool == (preload == 1))
            let renderer = try #require(report["rendererPID"] as? Int)
            #expect(renderer != previousRenderer)
            previousRenderer = renderer
            try verifyOutput(report, status: run.status)
        }
    }

    private func negativeControls(_ demo: String) throws {
        let helper = "EngineKitDemo Helper (Renderer)"
        let renderer = URL(fileURLWithPath: demo).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Frameworks/\(helper).app/Contents/MacOS/\(helper)")
        let beforeSandbox = try ProbeProcess(renderer.path, ["--type=renderer", "--check-h264-sandbox"], timeout: 10)
        #expect(beforeSandbox.status == 2)

        let arguments = ["--h264-probe"]
        let unsafe = try ProbeProcess(demo, arguments + ["--no-sandbox"], timeout: 35)
        #expect(unsafe.status == 2)
        #expect(try unsafe.report()["reason"] as? String == "sandbox disabled")
        let empty = try ProbeProcess(demo, arguments, timeout: 35, environment: ["KS_H264_EMPTY": "1"])
        #expect(empty.status == 2)
        #expect(try empty.report()["reason"] as? String == "fixture validation")
        let invalid = try ProbeProcess(demo, arguments, timeout: 35, environment: ["KS_H264_BAD_FORMAT": "1"])
        #expect(invalid.status == 2)
        let report = try invalid.report()
        let baseline = try #require(report["baseline"] as? [String: Any])
        let errors = try #require(baseline["errors"] as? [[String: Any]])
        #expect(errors.first?["operation"] as? String == "CMVideoFormatDescriptionCreateFromH264ParameterSets")
        let status = try #require(errors.first?["status"] as? Int)
        #expect(status != 0)
        let mismatch = try ProbeProcess(demo, arguments, timeout: 35, environment: ["KS_H264_WRONG_LUMA": "1"])
        #expect(mismatch.status == 2)
        let mismatchReport = try mismatch.report()
        let measured = try #require(mismatchReport["baseline"] as? [String: Any])
        #expect(measured["validatedPixelsAndPTS"] as? Int == 89)
        let failures = try #require(measured["errors"] as? [[String: Any]])
        #expect(failures.first?["operation"] as? String == "luma")
        #expect(failures.first?["timestamp"] as? Int == 45)
    }

    private func verifyOutput(_ report: [String: Any], status: Int32) throws {
        let errors = try #require(report["errors"] as? [[String: Any]])
        let decoded = try #require(report["decoded"] as? Int)
        let duration = try #require(report["durationMs"] as? Double)
        let rate = try #require(report["fps"] as? Double)
        #expect(report["initializationMs"] as? Double != nil)
        #expect(report.keys.contains("hardware"))
        #expect(report.keys.contains("firstFrameMs"))
        for key in ["submitted", "dropped", "failed"] { #expect(report[key] as? Int != nil) }
        if !errors.isEmpty {
            #expect(status == 1)
            for error in errors {
                #expect(error["operation"] as? String != nil)
                #expect(error["status"] as? Int != nil)
            }
            return
        }
        #expect(decoded == 90)
        #expect(report["submitted"] as? Int == 90)
        #expect(report["validatedPixelsAndPTS"] as? Int == 90)
        #expect(report["width"] as? Int == 1280)
        #expect(report["height"] as? Int == 720)
        #expect(report["dropped"] as? Int == 0)
        #expect(report["failed"] as? Int == 0)
        let first = try #require(report["firstFrameMs"] as? Double)
        #expect(first >= 0 && first <= duration)
        #expect(abs(rate - 90000 / duration) < 0.001)
        #expect(status == (rate >= 30 ? 0 : 1))
    }
}
