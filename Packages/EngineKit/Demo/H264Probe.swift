#if KEYSTONE_H264_PROBE
import Foundation

@MainActor
enum H264Probe {
    static let enabled = CommandLine.arguments.contains("--h264-probe")
    static let nonce = UUID().uuidString
    static let fixture = Bundle.main.url(forResource: "fixture", withExtension: "html")
    static var result: [String: Any]?
    nonisolated private static let outputLock = NSLock()

    // Independent of the UI/CEF loop, including startup and shutdown stalls.
    nonisolated static func finish(_ status: Int32, _ report: [String: Any]) -> Never {
        outputLock.lock()
        var output = report
        output["exitCode"] = status
        output["outcome"] = ["feasible", "not feasible", "inconclusive"][Int(status)]
        let data = try? JSONSerialization.data(withJSONObject: output, options: .sortedKeys)
        FileHandle.standardOutput.write((data ?? Data("{}".utf8)) + Data([10]))
        _exit(status)
    }

    static func armDeadline(_ validation: Process) {
        let deadline = DispatchTime.now() + .seconds(30)
        DispatchQueue.global(qos: .userInitiated).async {
            _ = DispatchSemaphore(value: 0).wait(timeout: deadline)
            if validation.processIdentifier > 0, validation.isRunning { validation.terminate() }
            finish(2, ["reason": "timeout"])
        }
    }

    static func begin() {
        let validation = Process()
        armDeadline(validation)
        guard !CommandLine.arguments.contains(where: { $0.hasPrefix("--no-sandbox") }) else {
            finish(2, ["reason": "sandbox disabled"])
        }
        guard let fixture, fixture.isFileURL, let html = try? Data(contentsOf: fixture), !html.isEmpty,
              let frameworks = Bundle.main.privateFrameworksURL else {
            finish(2, ["reason": "missing fixture"])
        }
        // Separate process: a successful baseline must not warm up the renderer.
        let helper = "EngineKitDemo Helper (Renderer)"
        validation.executableURL = frameworks.appendingPathComponent("\(helper).app/Contents/MacOS/\(helper)")
        validation.arguments = ["--validate-h264-fixture"]
        let pipe = Pipe()
        validation.standardOutput = pipe
        do {
            try validation.run()
        } catch {
            finish(2, ["reason": error.localizedDescription])
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        validation.waitUntilExit()
        guard validation.terminationStatus == 0 else {
            finish(2, ["reason": "fixture validation", "baseline": (try? JSONSerialization.jsonObject(with: data)) ?? NSNull()])
        }
        setenv("KS_H264_NONCE", nonce, 1)
        setenv("KS_H264_URL", fixture.absoluteString, 1)
    }

    static func status(_ report: [String: Any]) -> Int32 {
        guard report["sandboxed"] as? Bool == true, report["validFixture"] as? Bool == true,
              let errors = report["errors"] as? [[String: Any]], let rate = report["fps"] as? Double,
              let duration = report["durationMs"] as? Double else { return 2 }
        guard errors.isEmpty, report["submitted"] as? Int == 90, report["decoded"] as? Int == 90,
              report["validatedPixelsAndPTS"] as? Int == 90, report["dropped"] as? Int == 0,
              report["failed"] as? Int == 0, report["width"] as? Int == 1280, report["height"] as? Int == 720,
              duration > 0, duration <= 3000, rate >= 30 else { return 1 }
        return 0
    }

    static func receive(_ message: String, source: String, version: String) -> Int32? {
        guard result == nil, source == "keystone:h264", message.hasPrefix(nonce) else { return nil }
        let data = Data(message.dropFirst(nonce.count).utf8)
        guard var report = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        report["engine"] = version
        report["fixture"] = fixture?.absoluteString
        report["system"] = ProcessInfo.processInfo.operatingSystemVersionString
        result = report
        return status(report)
    }
}
#endif
