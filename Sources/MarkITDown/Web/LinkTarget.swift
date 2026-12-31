import Foundation
import MarkITDownCore
import UniformTypeIdentifiers

/// An address from a document, read without asking the disk. The document may be hostile: what isn't known here to be
/// harmless is refused.
enum LinkAddress: Equatable {
    /// For the browser or the mail program: `http`, `https` and `mailto`, and nothing else ever.
    case outside(URL)
    /// A place on the disk, as written.
    case path(String)
    case refused

    init(_ href: String) {
        let text = href.trimmingCharacters(in: CharacterSet(charactersIn: " "))
        self = .refused
        guard !text.isEmpty, !text.hasPrefix("#"), Self.isPlain(text) else { return }
        if text.hasPrefix("//") {
            self = Self.web("https:" + text)
        } else if let scheme = text.prefixMatch(of: /([A-Za-z][A-Za-z0-9+.\-]*):/)?.1 {
            switch scheme.lowercased() {
            case "http", "https": self = Self.web(text)
            case "mailto": self = Self.mail(text)
            default: break
            }
        } else if Self.isPlain(text.removingPercentEncoding ?? text) {
            self = .path(text)
        }
    }

    private static func web(_ text: String) -> LinkAddress {
        // A browser takes "\" for "/", `URLComponents` doesn't: they would not agree on the host.
        guard !text.contains("\\"), let parts = URLComponents(string: text), let host = parts.host, !host.isEmpty,
              // `https://bank.example@evil.example` is a way to look like another site.
              parts.user == nil, parts.password == nil, let url = parts.url
        else { return .refused }
        return .outside(url)
    }

    private static func mail(_ text: String) -> LinkAddress {
        // Some mail programs attach files when an address says so.
        guard let parts = URLComponents(string: text), !parts.path.isEmpty, isPlain(parts.path),
              (parts.queryItems ?? []).allSatisfy({ ["to", "cc", "subject", "body"].contains($0.name.lowercased()) }),
              let url = parts.url
        else { return .refused }
        return .outside(url)
    }

    /// Browsers skip some control characters, and those that turn the direction of text can make a name look like
    /// another.
    private static func isPlain(_ text: String) -> Bool {
        text.unicodeScalars.allSatisfy {
            switch $0.value {
            case 0..<0x20, 0x7F..<0xA0, 0x2028...0x202E, 0x2066...0x2069: false
            default: true
            }
        }
    }
}

/// What following a link comes to.
enum LinkTarget: Equatable {
    /// As in `LinkAddress`.
    case outside(URL)
    /// For a tab. `fragment` is the "part" of `other.md#part`.
    case text(URL, fragment: String?)
    /// A picture, video, sound or PDF, by its name: its usual program can show it, and it runs nothing.
    case viewable(URL)
    case folder(URL)
    /// Anything else, programs included. To be shown in Finder and never opened.
    case other(URL)
    /// Outside the document's folder and the open one. After a yes, `init(allowed:fragment:)` says what it is.
    case ask(URL, fragment: String?)
    case missing
    case refused

    /// Waits for the disk.
    init(_ href: String, document: URL, folder: URL?) {
        switch LinkAddress(href) {
        case .refused: self = .refused
        case .outside(let url): self = .outside(url)
        case .path(let path):
            guard let found = FileAccess.find(path, folder: folder, document: document) else {
                self = .missing
                return
            }
            self = found.isInside ? LinkTarget(allowed: found.place, fragment: found.fragment)
                : .ask(found.place, fragment: found.fragment)
        }
    }

    /// `place` is on the disk, with links resolved, and the owner needn't be asked about it. Waits for the disk.
    init(allowed place: URL, fragment: String?) {
        let values = try? place.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey, .isRegularFileKey, .isAliasFileKey])
        // One made by the Finder can lead to a program, whatever its name says.
        if values?.isAliasFile == true {
            self = .other(place)
        } else if TextKind.isText(place) {
            self = .text(place, fragment: fragment)
        } else if values?.isDirectory == true, values?.isPackage == false {
            self = .folder(place)
        } else if values?.isRegularFile == true, let type = UTType(filenameExtension: place.pathExtension),
                  [.image, .audiovisualContent, .pdf].contains(where: type.conforms) {
            self = .viewable(place)
        } else {
            self = values == nil ? .missing : .other(place)
        }
    }
}
