import Darwin
import Foundation
import Testing

@testable import MarkITDown

@Suite(.serialized) struct TeXProcessTests {
    private let folder: URL

    init() throws {
        folder = URL.testPlace.appending(path: "process-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func sh(_ script: String, seconds: Double = 10, bytes: Int = 1 << 30, stop: TeXProcess.Stop = .init(),
                    group: Started = .init()) async -> TeXProcess.Ending {
        await TeXProcess.run(URL(filePath: "/bin/sh"), ["-c", script], in: folder, environment: ["PATH": "/usr/bin:/bin"],
                             limits: .init(seconds: seconds, bytes: bytes), grows: [folder], stop: stop,
                             started: { group.set($0) })
    }

    @Test func itEnds() async {
        let group = Started()
        #expect(await sh("echo x > here; exit 3", group: group) == .exited(3))
        #expect(FileManager.default.fileExists(atPath: folder.appending(path: "here").path), "it ran in the folder")
        #expect(group.isGone)
    }

    @Test func aLimitOnTimeEndsItAndItsChildren() async {
        let group = Started()
        #expect(await sh("/bin/sleep 30 & /bin/sleep 30", seconds: 0.5, group: group) == .timeout)
        #expect(group.isGone)
    }

    @Test func childrenLeftBehindEndWithTheLeader() async {
        let group = Started()
        #expect(await sh("/bin/sleep 30 & exit 0", group: group) == .exited(0))
        #expect(group.isGone)
    }

    @Test func writingTooMuchEndsIt() async {
        let group = Started()
        let ending = await sh("/usr/bin/head -c 3000000 /dev/zero > big; /bin/sleep 30", bytes: 1_000_000, group: group)
        #expect(ending == .tooLarge)
        #expect(group.isGone)
    }

    @Test func stoppingEndsIt() async {
        let group = Started(), stop = TeXProcess.Stop()
        Task { try? await Task.sleep(for: .milliseconds(300)); stop.stop() }
        #expect(await sh("/bin/sleep 30 & /bin/sleep 30", stop: stop, group: group) == .stopped)
        #expect(group.isGone)
    }

    @Test func stoppingBeforeItStartsIsFine() async {
        let group = Started(), stop = TeXProcess.Stop()
        stop.stop()
        #expect(await sh("echo x > here", stop: stop, group: group) == .stopped)
        #expect(group.pid == nil)
        #expect(!FileManager.default.fileExists(atPath: folder.appending(path: "here").path))
    }

    @Test func noOtherFilesAreInherited() async throws {
        let secret = folder.appending(path: "secret")
        try Data("x".utf8).write(to: secret)
        // Without the flag that closes it on exec, so that only the spawn's own rule keeps it back.
        let opened = open(secret.path, O_RDONLY)
        try #require(opened >= 0)
        defer { close(opened) }
        let descriptor = dup2(opened, 57)
        try #require(descriptor == 57)
        defer { close(descriptor) }
        #expect(await sh("(: <&57) 2>/dev/null && exit 1; exit 0") == .exited(0))
        #expect(await sh("(: <&0) 2>/dev/null && exit 1; exit 0") == .exited(1), "the check sees an open one")
    }
}

/// The group a test's process was started in, to see that nothing of it is left.
final class Started: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [pid_t] = []
    func set(_ pid: pid_t) { lock.withLock { all.append(pid) } }
    var pid: pid_t? { lock.withLock { all.last } }
    var isGone: Bool {
        let all = lock.withLock { self.all }
        // Orphans are reaped by launchd, which takes a moment.
        for _ in 0..<100 where all.contains(where: { kill(-$0, 0) == 0 }) { usleep(10_000) }
        return !all.isEmpty && all.allSatisfy { kill(-$0, 0) != 0 && errno == ESRCH }
    }
}
