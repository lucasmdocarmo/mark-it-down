import Foundation
import Testing
@testable import MarkITDown

@Test func thePageItselfMayOpen() {
    #expect(EditorWebView.mayOpen(URL(string: "mid-app://app/index.html")))
}

@Test(arguments: [
    "mid-app://app/", "mid-app://app/index.html?x", "mid-app://app/index.html#x", "mid-app://other/index.html",
    "mid-file://1/a.md", "https://example.com/", "file:///etc/hosts", "mailto:a@example.com", "about:blank",
    "data:text/html,x", "javascript:x",
])
func nothingElseMayOpen(_ address: String) {
    #expect(!EditorWebView.mayOpen(URL(string: address)))
}

@Test func anActionWithoutAnAddressIsRefused() {
    #expect(!EditorWebView.mayOpen(nil))
}

@Test func onlyTheAppsOwnPageMayPost() {
    #expect(EditorBridge.accepts(isMainFrame: true, scheme: "mid-app", host: "app"))
    #expect(!EditorBridge.accepts(isMainFrame: false, scheme: "mid-app", host: "app"))
    #expect(!EditorBridge.accepts(isMainFrame: true, scheme: "mid-app", host: "other"))
    #expect(!EditorBridge.accepts(isMainFrame: true, scheme: "https", host: "app"))
    #expect(!EditorBridge.accepts(isMainFrame: true, scheme: "", host: ""))
}
