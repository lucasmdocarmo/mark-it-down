import Foundation
import Testing
@testable import MarkITDownCore

private let root = URL(filePath: "/Apps/M.app/Contents/Resources/web", directoryHint: .isDirectory)

private func resolve(_ url: String) -> String? {
    BundlePath.resolve(URL(string: url)!, in: root)?.path
}

@Test func resolvesFilesInsideTheBundle() {
    #expect(resolve("mid-app://app/index.html") == root.path + "/index.html")
    #expect(resolve("mid-app://app/chunks/a%20b.js?v=1#top") == root.path + "/chunks/a b.js")
}

@Test(arguments: [
    "mid-app://app/../Info.plist",
    "mid-app://app/chunks/../../Info.plist",
    "mid-app://app/%2e%2e/Info.plist",
    "mid-app://app/%2E%2E%2FInfo.plist",
    "mid-app://app/..%2F..%2FInfo.plist",
    "mid-app://app/./index.html",
    "mid-app://app/a%00.js",
    "mid-app://app/",
    "mid-app://other/index.html",
    "mid-file://app/index.html",
])
func refusesEverythingElse(url: String) {
    #expect(resolve(url) == nil)
}
