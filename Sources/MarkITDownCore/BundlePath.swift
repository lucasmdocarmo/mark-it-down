import Foundation

public enum BundlePath {
    /// The file a `mid-app://app/…` address names inside `root`, or nil if it could name anything else.
    public static func resolve(_ url: URL, in root: URL) -> URL? {
        guard url.scheme == "mid-app", url.host() == "app" else { return nil }
        var file = root
        for encoded in url.path(percentEncoded: true).split(separator: "/") {
            // Decoded one part at a time, so an encoded slash or dot cannot turn into a step upwards.
            guard let part = encoded.removingPercentEncoding,
                  part != ".", part != "..", !part.contains("/"), !part.contains("\0")
            else { return nil }
            file.append(path: part)
        }
        return file == root ? nil : file
    }
}
