import AppKit

/// Suites that test the self-test runner itself. Several are meant to fail, so they are kept out of
/// `SelfTestSuite.all`; scripts/check-harness.sh runs them and knows what each must report.
extension SelfTestSuite {
    static let harness = [
        SelfTestSuite(name: "harness-close") { context in
            try await checkAroundClosingAWindow(context, firstResult: true)
        },
        SelfTestSuite(name: "harness-fail") { context in
            try await checkAroundClosingAWindow(context, firstResult: false)
        },
        SelfTestSuite(name: "harness-throw") { context in
            context.check("before the end", true)
            throw CancellationError()
        },
        SelfTestSuite(name: "harness-terminate") { context in
            context.check("before the end", true)
            NSApp.terminate(nil)
        },
        SelfTestSuite(name: "harness-exit") { context in
            context.check("before the end", true)
            exit(0)
        },
    ]
}

@MainActor private func checkAroundClosingAWindow(_ context: SelfTestContext, firstResult: Bool) async throws {
    let window = makeWindow(showing: NSView())
    window.orderFrontRegardless()
    context.check("before close", firstResult)
    window.close()
    // Long enough for AppKit to act on the last window having gone.
    try await Task.sleep(for: .milliseconds(500))
    context.check("after close", true)
}
