import Foundation
import Testing
@testable import MarkITDown

@MainActor @Test func aRunWithoutChecksFails() {
    #expect(!SelfTestContext(suite: "x", supportDirectory: URL.temporaryDirectory).passed)
}

@MainActor @Test func oneFailedCheckFailsTheRun() {
    let context = SelfTestContext(suite: "x", supportDirectory: URL.temporaryDirectory)
    context.check("a", true)
    #expect(context.passed)
    context.check("b", false)
    context.check("c", true)
    #expect(!context.passed)
}

@MainActor @Test func readsTheLaunchArguments() {
    guard case .app = Launch(arguments: []) else { Issue.record("no flag opens the app"); return }
    guard case .selfTest(let suite, let dir) = Launch(arguments: ["--self-test", "boot", "--support-dir", "/tmp/s"])
    else { Issue.record("boot is a suite"); return }
    #expect(suite.name == "boot")
    #expect(dir?.path == "/tmp/s")
}

@MainActor @Test(arguments: [["--self-test"], ["--self-test", "nope"], ["--self-test", "boot", "--support-dir"]])
func refusesBadSelfTestArguments(arguments: [String]) {
    guard case .invalid = Launch(arguments: arguments) else { Issue.record("accepted \(arguments)"); return }
}
