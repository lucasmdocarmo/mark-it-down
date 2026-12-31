import Foundation
import MarkITDownCore

/// Why something about a document could not be done, in words for the owner.
enum DocumentFailure: LocalizedError, Equatable {
    case notOpen
    /// The file on disk is newer. The bar offers Keep Mine and Reload.
    case conflict
    case unreadable(String)
    /// Saving as UTF-8 would work.
    case needsUTF8(String)
    /// The caller has to choose between saving and throwing the text away.
    case unsaved
    case targetUnsaved(String)
    case notSaved(String)
    case readOnly(String)
    case wrongEncoding
    /// The text is still there, but no copy for recovery could be made of it.
    case noCopy(String)
    case page
    case pageKeepsEnding

    var errorDescription: String? {
        switch self {
        case .notOpen: "This file is not open."
        case .conflict: "Another program changed this file. Choose Keep Mine or Reload."
        case .unreadable(let reason): "This file can’t be read. \(reason)"
        case .needsUTF8(let reason): "\(reason) Save the file as UTF-8 instead?"
        case .unsaved: "This file has changes that are not saved."
        case .targetUnsaved(let name): "“\(name)” is open and has changes that are not saved. Save or close it first."
        case .notSaved(let reason): "The file could not be saved. \(reason)"
        case .readOnly(let reason): reason
        case .wrongEncoding: "The file can’t be read in this encoding."
        case .noCopy(let reason): "No recovery copy of the unsaved text could be made. \(reason)"
        case .page: "The editor did not answer. Your text is still here; try again."
        case .pageKeepsEnding: "The editor stopped twice in a row, so it was not started again. Your text is kept."
        }
    }

    static func reason(_ error: any Error) -> String {
        switch error as? DocumentError {
        case .unreadable(let reason), .writeFailed(let reason): reason.hasSuffix(".") ? reason : reason + "."
        case .tooLarge: "It is larger than \(DocumentFile.maximumSize / 1_000_000) MB, the most this app opens."
        case .deleted: "There is no file with this name any more."
        case .changedOnDisk: "Another program changed it."
        case .notWritable: "You don’t have permission to change it."
        case .codec: "Its text could not be decoded."
        case nil: error.localizedDescription
        }
    }
}

/// A read that can be given up. `NSFileCoordinator` allows that from any thread, and is used for nothing else here.
final class DiskRead: @unchecked Sendable {
    fileprivate let coordinator = NSFileCoordinator()

    func cancel() { coordinator.cancel() }
}

/// A file as it was found on the disk.
struct DiskVersion: Sendable {
    let buffer: TextBuffer
    let stamp: FileStamp
    let isWritable: Bool

    /// Waits for a file that is only in the cloud. `read.cancel()` ends the wait.
    static func load(_ url: URL, as encoding: FileEncoding?, _ read: DiskRead) async throws -> DiskVersion {
        try await offMain {
            guard url.isFileURL else { throw DocumentError.unreadable("It is not a file on this Mac.") }
            // Known without fetching the contents.
            let size = try? URL(filePath: url.path).resourceValues(forKeys: [.fileSizeKey]).fileSize
            if let size, size > DocumentFile.maximumSize { throw DocumentError.tooLarge(size) }
            var result: Result<DiskVersion, any Error>?
            var failure: NSError?
            // Other programs are not asked to save first: one that hangs would keep the file from opening.
            read.coordinator.coordinate(readingItemAt: url, options: .withoutChanges, error: &failure) { url in
                result = Result {
                    let (buffer, stamp, isWritable) = try DocumentFile.load(url, as: encoding)
                    return DiskVersion(buffer: buffer, stamp: stamp, isWritable: isWritable)
                }
            }
            guard let result else {
                throw DocumentError.unreadable(failure?.localizedDescription ?? "It could not be fetched.")
            }
            return try result.get()
        }
    }
}

/// Not a task: waiting for a disk or a download would take one of the few threads all tasks share.
func offMain<Value: Sendable>(_ work: @escaping @Sendable () throws -> Value) async throws -> Value {
    try await withCheckedThrowingContinuation { continuation in
        DispatchQueue.global(qos: .userInitiated).async { continuation.resume(with: Result(catching: work)) }
    }
}

/// The time, which tests make pass faster.
struct DocumentClock {
    /// Does not follow changes to the Mac's clock, which could put off the next copy for hours.
    var now: @MainActor () -> Date = { Date(timeIntervalSinceReferenceDate: ProcessInfo.processInfo.systemUptime) }
    var sleep: @MainActor (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }
}

/// All the controller knows of one open file.
@MainActor final class LiveDocument {
    enum Problem {
        /// What is on the disk instead of the version this text comes from.
        case conflict(DiskVersion)
        case deleted
        case unreadable(String)
    }

    var file: FileID
    /// In the order they were opened.
    let number: Int
    /// How many callers want to close it at the moment.
    var closings = 0
    /// Nil once its window is gone.
    weak var page: (any DocumentPage)?
    /// Whether the page has the file, or is just opening it.
    var isInPage = false
    let mirror = TextMirror(try! TextBuffer(data: Data()))
    /// False until the file was read for the first time.
    var hasContents = false
    var view: ViewState
    /// The owner's choice. The page may be locked for other reasons.
    var isReadOnly: Bool
    var isWritable = true
    /// Whether the page was told to lock the file.
    var isLocked = false

    /// The text the file had at `stamp`. Nil for recovered text whose file has not been read yet.
    var saved: TextBuffer?
    var stamp: FileStamp?
    /// Text that may or may not have reached the file, because saving it failed halfway.
    var attempt: TextBuffer?
    /// The file is gone, or was moved, and since then no save or comparison has shown that the text is on the disk.
    var isAdrift = false
    /// Nil means detect it.
    var encoding: FileEncoding?
    var problem: Problem?
    private(set) var isChanged = false
    var isWriting = false
    /// The status last told to `onChange`.
    var told = DocumentController.Status.clean

    var reading: DiskRead?
    /// Whether a copy for recovery exists or is being written.
    var hasCopy = false
    var firstUnsaved, lastTyped: Date?
    var copying, autosave: Task<Void, Never>?

    private var isBusy = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    init(_ file: FileID, page: any DocumentPage, view: ViewState, number: Int) {
        self.file = file
        self.number = number
        self.page = page
        self.view = view
        isReadOnly = view.readOnly
    }

    /// Saving, reloading, closing and so on take their turn, in the order they were asked for.
    func enter() async {
        guard isBusy else { return isBusy = true }
        await withCheckedContinuation { waiting.append($0) }
    }

    func leave() {
        if waiting.isEmpty { isBusy = false } else { waiting.removeFirst().resume() }
    }

    var status: DocumentController.Status {
        switch problem {
        case .conflict: .conflict
        case .deleted: .deleted
        case .unreadable(let reason): .unreadable(reason)
        // While a save runs, the file is about to hold something else than the text it is compared with.
        case nil: isChanged || isWriting ? .changed : .clean
        }
    }

    /// Whether closing it now could lose text that is nowhere else.
    var isUnsaved: Bool {
        guard hasContents else { return false }
        if case .conflict = problem { return true }
        return isChanged || isWriting
    }

    /// Finds out whether the text is the saved one.
    func compare() {
        // After a save that failed halfway nobody knows what the file holds.
        isChanged = hasContents && (attempt != nil || isAdrift || saved.map { !mirror.buffer.hasSameContent(as: $0) } ?? true)
        // The saved line ends too, and not those that typing and undoing made of them.
        if hasContents, !isChanged, let saved { mirror.replace(with: saved, version: mirror.version) }
    }

    /// Why the owner can't type here, if so.
    var lockReason: String? {
        if !mirror.buffer.isReversible {
            return "Some of this file’s bytes are not text in this encoding. It is read-only, because saving would "
                + "change them. Reopen With Encoding may help."
        }
        // Text that is changed already stays open to typing, wherever it can be saved in the end.
        return isWritable || isChanged ? nil : "You don’t have permission to change this file."
    }
}
