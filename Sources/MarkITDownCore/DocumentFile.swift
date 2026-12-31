import CryptoKit
import Foundation

/// What a file was when it was last read or written, to notice later that something else changed it.
public struct FileStamp: Codable, Equatable, Sendable {
    public let size: Int
    public let modified: Date
    public let inode: UInt64
    public let sha256: Data

    init(_ info: stat, contents: Data) {
        // From the contents, not `info`: the file may have grown while it was being read.
        size = contents.count
        modified = Self.modified(info)
        inode = info.st_ino
        sha256 = Self.hash(contents)
    }

    /// Whether these bytes are what the file held.
    public func holds(_ contents: Data) -> Bool { size == contents.count && sha256 == Self.hash(contents) }

    /// Whether the file is still readable and, going by size, date and number, untouched. Reads no contents.
    public func isCurrent(at url: URL) -> Bool {
        var info = stat()
        return stat(url.path, &info) == 0 && matches(info) && access(url.path, R_OK) == 0
    }

    func matches(_ info: stat) -> Bool {
        size == info.st_size && modified == Self.modified(info) && inode == info.st_ino
    }

    static func hash(_ contents: Data) -> Data { Data(SHA256.hash(data: contents)) }

    private static func modified(_ info: stat) -> Date {
        let time = info.st_mtimespec
        return Date(timeIntervalSince1970: TimeInterval(time.tv_sec) + TimeInterval(time.tv_nsec) / 1e9)
    }
}

public enum DocumentError: Error, Equatable {
    /// The reason, for the owner to read.
    case unreadable(String)
    /// The size in bytes, at least: a file that is still growing is not read to its end.
    case tooLarge(Int)
    /// The file holds something the caller has not seen. For a new file: one with that name exists.
    case changedOnDisk
    case deleted
    case notWritable
    /// The text and the encoding don't go together. Nothing was written.
    case codec(CodecError)
    /// The reason, for the owner to read. The file is as it was, unless the reason says otherwise.
    case writeFailed(String)
}

public enum DocumentFile {
    public static let maximumSize = 100_000_000

    /// A nil `encoding` means detect it.
    public static func load(
        _ url: URL, as encoding: FileEncoding? = nil
    ) throws -> (TextBuffer, FileStamp, isWritable: Bool) {
        let (contents, info) = try read(url.path, limit: maximumSize)
        let buffer = try withCodecErrors { try TextBuffer(data: contents, encoding: encoding) }
        return (buffer, FileStamp(info, contents: contents), access(url.path, W_OK) == 0)
    }

    /// `stamp` is that of the file the buffer came from, nil for a new file. `force` overwrites whatever is there
    /// and recreates a deleted file, but does not write to a read-only one.
    ///
    /// Write a recovery copy first: a file that can't be replaced as a whole is written in place, and a crash
    /// during that leaves it damaged.
    public static func save(
        _ buffer: TextBuffer, to url: URL, replacing stamp: FileStamp?, force: Bool = false
    ) throws -> FileStamp {
        try save(buffer, to: url, replacing: stamp, force: force, write: writeAll)
    }

    /// `write` puts the new contents into an open file. Tests pass one that fails.
    static func save(
        _ buffer: TextBuffer, to url: URL, replacing stamp: FileStamp?, force: Bool,
        write: (Int32, Data) throws -> Void = writeAll,
        copyAttributes: (Int32, Int32, Int32) -> Int32 = copyAttributes,
        rename: (String, String) -> Int32 = moveFile
    ) throws -> FileStamp {
        let path = try resolveLinks(url.path)
        let existing = try check(path, against: stamp, force: force)
        let data = try withCodecErrors { try buffer.encoded() }

        // Replacing one of several hard links would split it from the others.
        if existing == nil || existing?.st_nlink == 1 {
            do {
                let original = existing == nil ? nil : open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
                if let original, original < 0 { throw writeError(errno) }
                defer { if let original { close(original) } }
                let info = try replace(
                    path, with: data, isPrivate: original != nil, write: write,
                    prepare: { if let original { try takeOwner(of: status(of: original), for: $0) } },
                    finish: { if let original { try copyMetadata(from: original, to: $0, using: copyAttributes) } },
                    confirm: { _ = try check(path, against: stamp, force: force) }, rename: rename)
                return FileStamp(info, contents: data)
            } catch DocumentError.notWritable where existing != nil {
                // The folder refuses, or the copy would not be the same file. The file itself is writable.
            }
        }
        return try overwrite(path, with: data, expecting: force ? nil : stamp, write: write)
    }

    // MARK: - Checks

    /// The file a chain of links leads to, which need not exist. Foundation's own function gives up on those.
    private static func resolveLinks(_ path: String) throws -> String {
        var path = path
        for _ in 0..<32 {
            guard let target = try? FileManager.default.destinationOfSymbolicLink(atPath: path) else { return path }
            path = target.hasPrefix("/") ? target : folder(of: path) + "/" + target
        }
        throw DocumentError.writeFailed(reason(ELOOP))
    }

    /// Throws unless `path` may be written without losing anything the caller has not seen.
    /// Returns nil when there is no file.
    private static func check(_ path: String, against stamp: FileStamp?, force: Bool) throws -> stat? {
        var info = stat()
        guard lstat(path, &info) == 0 else {
            let code = errno
            guard code == ENOENT else { throw DocumentError.unreadable(reason(code)) }
            if stamp != nil, !force { throw DocumentError.deleted }
            return nil
        }
        guard info.st_mode & S_IFMT == S_IFREG else { throw DocumentError.writeFailed(notAFile) }
        // Renaming over a read-only file would work, but its owner made it read-only on purpose.
        guard access(path, W_OK) == 0 else { throw DocumentError.notWritable }
        if force || stamp?.matches(info) == true { return info }
        // Syncing and backup tools touch files without changing them.
        guard let stamp, stamp.size == info.st_size, FileStamp.hash(try read(path).contents) == stamp.sha256
        else { throw DocumentError.changedOnDisk }
        return info
    }

    static func canStandIn(_ copy: stat, for original: stat) -> Bool {
        copy.st_uid == original.st_uid && copy.st_gid == original.st_gid && copy.st_mode == original.st_mode
    }

    // MARK: - Reading

    static func read(_ path: String, limit: Int = .max) throws -> (contents: Data, info: stat) {
        // Without O_NONBLOCK, opening a named pipe waits until something writes to it.
        let file = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard file >= 0 else {
            let code = errno
            throw code == ENOENT ? DocumentError.deleted : .unreadable(reason(code))
        }
        defer { close(file) }
        return try contents(of: file, limit: limit)
    }

    private static func contents(of file: Int32, limit: Int) throws -> (contents: Data, info: stat) {
        var info = stat()
        guard fstat(file, &info) == 0 else { throw DocumentError.unreadable(reason(errno)) }
        guard info.st_mode & S_IFMT == S_IFREG else { throw DocumentError.unreadable(notAFile) }
        guard info.st_size <= limit else { throw DocumentError.tooLarge(Int(info.st_size)) }
        // A file still in the cloud is fetched while reading, which has to wait.
        _ = fcntl(file, F_SETFL, 0)
        return (try readAll(file, limit: limit), info)
    }

    static func readAll(_ file: Int32, limit: Int) throws -> Data {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 1 << 20)
        while true {
            // One byte more than allowed tells a file at the limit from a larger one.
            let count = Darwin.read(file, &buffer, min(buffer.count - 1, limit - data.count) + 1)
            if count < 0, errno == EINTR { continue }
            guard count >= 0 else { throw DocumentError.unreadable(reason(errno)) }
            if count == 0 { return data }
            data.append(contentsOf: buffer[..<count])
            if data.count > limit { throw DocumentError.tooLarge(data.count) }
        }
    }

    // MARK: - Writing

    /// Writes a temporary file next to `path` and renames it, so that `path` always holds the old or the new contents.
    /// `prepare` runs before the contents are written, `finish` after, and `confirm` right before the rename.
    /// A private file is for the owner alone until `finish` says otherwise, whatever rules the folder hands down
    /// to new files. Any other gets what new files get.
    /// Throws `.notWritable` when the folder does not allow this.
    @discardableResult
    static func replace(
        _ path: String, with data: Data, isPrivate: Bool, write: (Int32, Data) throws -> Void = writeAll,
        prepare: (Int32) throws -> Void = { _ in }, finish: (Int32) throws -> Void = { _ in },
        confirm: () throws -> Void = {}, rename: (String, String) -> Int32 = moveFile
    ) throws -> stat {
        let temporary = folder(of: path) + "/.MarkITDown-\(UUID().uuidString).tmp"
        let file = try isPrivate ? createPrivate(temporary) : open(temporary, creating, 0o666)
        guard file >= 0 else { throw writeError(errno) }
        // Whether `file` is still only a copy. Once that is uncertain, it may be the document itself.
        var isTemporary = true, isCertain = true
        defer {
            if isTemporary { discard(temporary, file, mayEmpty: isCertain) }
            close(file)
        }
        // Already empty where the drive did as asked; this makes sure.
        if isPrivate { try setAccessList(Data(), on: file) }
        try prepare(file)
        try write(file, data)
        try finish(file)
        // The copied metadata has the old modified time, which would hide the change from other apps and backups.
        guard futimens(file, nil) == 0 else { throw writeError(errno) }
        try flush(file)
        let info = try status(of: file)
        try confirm()
        let code = rename(temporary, path)
        if code != 0 {
            // Only a refusal says for sure that nothing happened. A network drive can report a timeout for a rename
            // that it did, or still will do; writing in place could then collide with it.
            isCertain = [EACCES, EPERM].contains(code)
            throw isCertain ? DocumentError.notWritable
                : .writeFailed(reason(code) + ". The file may or may not have been saved.")
        }
        isTemporary = false

        // Makes the rename itself survive a power cut. The file is saved either way.
        let parent = open(folder(of: path), O_RDONLY | O_CLOEXEC)
        if parent >= 0 {
            try? flush(parent)
            close(parent)
        }
        return info
    }

    private static let creating = O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC

    /// Creates a file without the access rules its folder hands down. Taking them off afterwards would leave a moment
    /// in which someone else can open the file, and then read what is written later.
    ///
    /// `create` returns the open file, or an error code below zero. `accessLists` tells whether the drive has them.
    static func createPrivate(
        _ path: String,
        create: (String, filesec_t) -> Int32 = { let file = openx_np($0, creating, $1); return file < 0 ? -errno : file },
        accessLists: (String) -> Int = { pathconf($0, _PC_EXTENDED_SECURITY_NP) }
    ) throws -> Int32 {
        guard let security = filesec_init() else { throw writeError(errno) }
        defer { filesec_free(security) }
        guard let list = acl_init(1) else { throw writeError(errno) }
        defer { acl_free(UnsafeMutableRawPointer(list)) }
        var mode: mode_t = 0o600, rules = list, flags: acl_flagset_t?
        // Without the flag, an empty list still takes the folder's rules.
        guard acl_get_flagset_np(UnsafeMutableRawPointer(list), &flags) == 0,
              acl_add_flag_np(flags, ACL_FLAG_NO_INHERIT) == 0,
              filesec_set_property(security, FILESEC_MODE, &mode) == 0,
              filesec_set_property(security, FILESEC_ACL, &rules) == 0
        else { throw writeError(errno) }

        var file = create(path, security)
        if file < 0, lacksAccessLists(-file, accessLists(folder(of: path))) {
            // Such a drive has no rules to hand down.
            file = open(path, creating, 0o600)
            if file < 0 { file = -errno }
        }
        guard file >= 0 else { throw writeError(-file) }
        return file
    }

    /// Returns 0 or the error code.
    static func moveFile(from: String, to: String) -> Int32 { Darwin.rename(from, to) == 0 ? 0 : errno }

    /// Whether an error means that the drive has no access lists. FAT and exFAT say EINVAL, which on other drives is
    /// a real error, so `answer` has to be the drive's 0 for `_PC_EXTENDED_SECURITY_NP`.
    static func lacksAccessLists(_ code: Int32, _ answer: @autoclosure () -> Int) -> Bool {
        [ENOTSUP, EOPNOTSUPP].contains(code) || (code == EINVAL && answer() == 0)
    }

    /// Removes a temporary file, or at least the text in it if `mayEmpty`.
    private static func discard(_ temporary: String, _ file: Int32, mayEmpty: Bool) {
        if unlink(temporary) == 0 || !mayEmpty { return }
        // A second safeguard for the document: only what still has the temporary name is emptied.
        var named = stat()
        guard lstat(temporary, &named) == 0, let info = try? status(of: file),
              named.st_ino == info.st_ino, named.st_dev == info.st_dev
        else { return }
        ftruncate(file, 0)
        // The folder, or a rule copied from the original, forbids deleting.
        guard let rule = mayDelete() else { return }
        defer { acl_free(UnsafeMutableRawPointer(rule)) }
        acl_set_fd(file, rule)
        unlink(temporary)
    }

    /// An access list that lets one user, and nobody else, rename and remove its item: a rule on the item itself
    /// outranks the folder's. Nil, with `errno` set, when the user is not known. The caller frees the list.
    static func mayDelete(user: uid_t = geteuid()) -> acl_t? {
        guard let list = acl_from_text("!#acl 1\nuser:::\(user):allow:delete\n") else { return nil }
        // For a number without an account the system still makes a rule, for an identifier that is all zeros.
        var rule: acl_entry_t?
        if acl_get_entry(list, ACL_FIRST_ENTRY.rawValue, &rule) == 0, let identifier = acl_get_qualifier(rule) {
            defer { acl_free(identifier) }
            let bytes = UnsafeRawBufferPointer(start: identifier, count: MemoryLayout<uuid_t>.size)
            if bytes.contains(where: { $0 != 0 }) { return list }
        }
        acl_free(UnsafeMutableRawPointer(list))
        errno = EPERM
        return nil
    }

    /// Throws `.notWritable` when the file can't have the owner and group of the original. This comes before the
    /// contents, which would otherwise be readable by the wrong group once the mode is copied.
    static func takeOwner(of original: stat, for copy: Int32) throws {
        var info = try status(of: copy)
        if info.st_uid != original.st_uid || info.st_gid != original.st_gid {
            guard fchown(copy, original.st_uid, original.st_gid) == 0 else { throw metadataError(errno) }
            info = try status(of: copy)
        }
        guard info.st_uid == original.st_uid, info.st_gid == original.st_gid else { throw DocumentError.notWritable }
    }

    static func copyAttributes(from original: Int32, to copy: Int32, which: Int32) -> Int32 {
        fcopyfile(original, copy, nil, copyfile_flags_t(which)) == 0 ? 0 : errno
    }

    /// Throws `.notWritable` when the copy can't be made to match.
    private static func copyMetadata(
        from original: Int32, to copy: Int32, using copyAttributes: (Int32, Int32, Int32) -> Int32
    ) throws {
        func copyPart(_ which: Int32) throws {
            let code = copyAttributes(original, copy, which)
            guard code == 0 else { throw metadataError(code) }
        }
        var before = try status(of: original)
        try copyPart(COPYFILE_XATTR)
        // Not left to copyfile, which drops inherited rules. Before the mode, which may allow what a rule denies.
        try setAccessList(try accessList(of: original), on: copy)
        try copyPart(COPYFILE_STAT)
        // copyfile does not say when this fails. Where it worked, drives without modes are not asked again.
        if try status(of: copy).st_mode != before.st_mode {
            guard fchmod(copy, before.st_mode & 0o7777) == 0 else { throw metadataError(errno) }
        }
        guard canStandIn(try status(of: copy), for: before) else { throw DocumentError.notWritable }

        // copyfile leaves this one out, and Finder shows it.
        var list = attrlist()
        list.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        list.commonattr = attrgroup_t(ATTR_CMN_CRTIME)
        fsetattrlist(copy, &list, &before.st_birthtimespec, MemoryLayout<timespec>.size, 0)
    }

    /// The file's access control list as the system stores it, empty when it has none.
    private static func accessList(of file: Int32) throws -> Data {
        guard let list = acl_get_fd_np(file, ACL_TYPE_EXTENDED) else {
            let code = errno
            guard code == ENOENT || lacksAccessLists(code, fpathconf(file, _PC_EXTENDED_SECURITY_NP))
            else { throw metadataError(code) }
            return Data()
        }
        defer { acl_free(UnsafeMutableRawPointer(list)) }
        var first: acl_entry_t?
        guard acl_get_entry(list, ACL_FIRST_ENTRY.rawValue, &first) == 0 else { return Data() }
        var bytes = Data(count: acl_size(list))
        let length = bytes.withUnsafeMutableBytes { acl_copy_ext_native($0.baseAddress, list, $0.count) }
        guard length >= 0 else { throw metadataError(errno) }
        return bytes.prefix(length)
    }

    private static func setAccessList(_ wanted: Data, on file: Int32) throws {
        if try accessList(of: file) == wanted { return }
        guard let list = wanted.isEmpty ? acl_init(0) : wanted.withUnsafeBytes({ acl_copy_int_native($0.baseAddress) })
        else { throw metadataError(errno) }
        defer { acl_free(UnsafeMutableRawPointer(list)) }
        guard acl_set_fd(file, list) == 0 else { throw metadataError(errno) }
        guard try accessList(of: file) == wanted else { throw DocumentError.notWritable }
    }

    /// Writes into the existing file, putting the old contents back if that fails.
    private static func overwrite(
        _ path: String, with data: Data, expecting stamp: FileStamp?, write: (Int32, Data) throws -> Void
    ) throws -> FileStamp {
        let file = open(path, O_RDWR | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard file >= 0 else { throw writeError(errno) }
        defer { close(file) }
        let old = try contents(of: file, limit: .max).contents
        if let stamp, FileStamp.hash(old) != stamp.sha256 { throw DocumentError.changedOnDisk }

        func fill(_ contents: Data, _ write: (Int32, Data) throws -> Void) throws {
            guard lseek(file, 0, SEEK_SET) == 0 else { throw writeError(errno) }
            try write(file, contents)
            // Last, so that the file is never empty in between.
            guard ftruncate(file, off_t(contents.count)) == 0 else { throw writeError(errno) }
            try flush(file)
        }
        do {
            try fill(data, write)
        } catch {
            do { try fill(old, writeAll) } catch {
                throw DocumentError.writeFailed(
                    "Writing failed, and so did putting the old contents back. The file may be damaged.")
            }
            throw error
        }
        return FileStamp(try status(of: file), contents: data)
    }

    static func writeAll(_ file: Int32, _ data: Data) throws {
        try data.withUnsafeBytes { bytes in
            var done = 0
            while done < bytes.count {
                // One call takes no more than 2 GB.
                let count = Darwin.write(file, bytes.baseAddress! + done, min(bytes.count - done, 1 << 30))
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { throw writeError(errno) }
                done += count
            }
        }
    }

    /// fsync alone leaves the data in the drive's own cache. Network drives have only fsync.
    private static func flush(_ file: Int32) throws {
        guard fcntl(file, F_FULLFSYNC) == 0 || fsync(file) == 0 else { throw writeError(errno) }
    }

    // MARK: - Errors

    private static let notAFile = "It is not a regular file."

    private static func reason(_ code: Int32) -> String { String(cString: strerror(code)) }

    private static func writeError(_ code: Int32) -> DocumentError {
        [EACCES, EPERM, EROFS].contains(code) ? .notWritable : .writeFailed(reason(code))
    }

    /// `.notWritable`, which leads to writing in place, only when metadata is refused or unknown to the drive.
    private static func metadataError(_ code: Int32) -> DocumentError {
        [ENOTSUP, EOPNOTSUPP].contains(code) ? .notWritable : writeError(code)
    }

    private static func status(of file: Int32) throws -> stat {
        var info = stat()
        guard fstat(file, &info) == 0 else { throw writeError(errno) }
        return info
    }

    private static func folder(of path: String) -> String { (path as NSString).deletingLastPathComponent }

    private static func withCodecErrors<T>(_ body: () throws -> T) throws -> T {
        do { return try body() } catch let error as CodecError { throw DocumentError.codec(error) }
    }
}
