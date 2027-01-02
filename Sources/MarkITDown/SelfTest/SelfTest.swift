import Foundation

@MainActor struct SelfTestSuite {
    let name: String
    /// In seconds. A suite that takes longer counts as hanging.
    var timeout: TimeInterval = 30
    let run: @MainActor (SelfTestContext) async throws -> Void

    static let all = [
        boot, contents, places, documents, safety, diagrams, preview, finding, media, playing, sidebar, tabs, folders, latex, window, hanging, readme,
    ]
}

@MainActor final class SelfTestContext {
    /// Where a suite keeps anything the app would save, so the owner's session is never touched.
    let supportDirectory: URL
    private let suite: String
    private var count = 0
    private var failures = 0

    init(suite: String, supportDirectory: URL) {
        self.suite = suite
        self.supportDirectory = supportDirectory
    }

    func check(_ name: String, _ ok: Bool, _ detail: String = "") {
        count += 1
        if !ok { failures += 1 }
        printResult(suite: suite, check: name, ok: ok, detail: detail)
    }

    /// A run that checked nothing has not passed.
    var passed: Bool { count > 0 && failures == 0 }
}

@MainActor enum Launch {
    case app
    case selfTest(SelfTestSuite, supportDirectory: URL?)
    case invalid(String)

    init(arguments: [String]) {
        guard let flag = arguments.firstIndex(of: "--self-test") else {
            self = .app
            return
        }
        func value(after index: Int) -> String? {
            index + 1 < arguments.count ? arguments[index + 1] : nil
        }
        guard let name = value(after: flag), let suite = (SelfTestSuite.all + SelfTestSuite.harness).first(where: { $0.name == name })
        else {
            let known = SelfTestSuite.all.map(\.name).joined(separator: ", ")
            self = .invalid("--self-test needs one of: \(known)")
            return
        }
        var supportDirectory: URL?
        if let option = arguments.firstIndex(of: "--support-dir") {
            guard let path = value(after: option) else {
                self = .invalid("--support-dir needs a folder")
                return
            }
            supportDirectory = URL(filePath: path, directoryHint: .isDirectory)
        }
        self = .selfTest(suite, supportDirectory: supportDirectory)
    }
}

/// Runs one suite and returns the process's exit status.
@MainActor func runSelfTest(
    _ suite: SelfTestSuite, supportDirectory: URL?
) async -> Int32 {
    let folder = supportDirectory ?? temporarySupportDirectory(), timeout = suite.timeout
    // A folder the caller named is theirs to remove.
    let cleanUp: @Sendable () -> Void = {
        if supportDirectory == nil { try? FileManager.default.removeItem(at: folder) }
    }

    // Off the main thread, so that a suite which blocks it still times out.
    let watchdog = DispatchWorkItem { @Sendable in
        printResult(suite: suite.name, check: "finished in time", ok: false, detail: "after \(timeout) s")
        cleanUp()
        _exit(1)
    }
    DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: watchdog)

    let context = SelfTestContext(suite: suite.name, supportDirectory: folder)
    do {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try await suite.run(context)
    } catch {
        context.check("ran without an error", false, "\(error)")
    }
    watchdog.cancel()
    cleanUp()
    return context.passed ? 0 : 1
}

/// From now on, anything that ends the process fails the run: AppKit's `terminate` and a stray `exit`
/// both report success otherwise.
func failIfEndedEarly() {
    atexit {
        printResult(suite: "self-test", check: "ran to the end", ok: false, detail: "ended before the suite did")
        try? FileManager.default.removeItem(at: temporarySupportDirectory())
        _exit(1)
    }
}

/// Named after the process, so that the exit handler, which can be handed nothing, still finds it.
private func temporarySupportDirectory() -> URL {
    URL.temporaryDirectory.appending(path: "MarkITDown-selftest-\(getpid())")
}

private func printResult(suite: String, check: String, ok: Bool, detail: String) {
    let line: [String: Any] = ["suite": suite, "check": check, "ok": ok, "detail": detail]
    let json = try! JSONSerialization.data(withJSONObject: line, options: [.sortedKeys, .withoutEscapingSlashes])
    // Unbuffered, so lines already printed survive a timeout or a crash.
    FileHandle.standardOutput.write(json + Data("\n".utf8))
}
