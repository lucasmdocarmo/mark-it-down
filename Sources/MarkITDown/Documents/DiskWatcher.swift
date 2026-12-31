import AppKit
import CoreServices
import MarkITDownCore
import os

/// Reports what changes in a folder and everything below it, for as long as the watcher is kept.
///
/// `onChange` gets the places where something was created, changed, renamed or deleted, not what happened there: look
/// at the disk for that. A file that was replaced as a whole exists, so it has changed.
/// - Changes close together come in one report, about 100 ms after the last, or every half second while they go on.
/// - A renamed item is reported under both names.
/// - A folder stands for everything below it. That is so when it was moved, and when the system lost track of single
///   changes and asks to read a folder again.
/// - The places are in the disk's own spelling, as in `FileID`. Only a deleted item is spelled the way the deletion
///   did, which can differ in letter case.
/// - Nothing is left out, not even what this app writes.
///
/// `rootGone` is true once when the folder is no longer at its place: moved, renamed, deleted, or its disk ejected.
/// When it is back there, the folder itself is reported as changed.
@MainActor final class DiskWatcher {
    private let onChange: @MainActor (Set<URL>, _ rootGone: Bool) -> Void
    let events: FolderEvents
    /// False when the system refused to watch. Then only `rootGone` for ejected disks is reported, and the window has to
    /// look for changes itself when it becomes active.
    private(set) var isWatching = false

    /// `start` begins the watching. Tests pass one that fails.
    init(
        root: URL, start: (FSEventStreamRef) -> Bool = FSEventStreamStart,
        onChange: @escaping @MainActor (Set<URL>, _ rootGone: Bool) -> Void
    ) {
        self.onChange = onChange
        events = FolderEvents(root: FileID(root).path)
        // Weak, so that a report still on its way when the watcher is released ends here.
        isWatching = events.start(start) { [weak self] changed, rootGone in self?.onChange(changed, rootGone) }
    }

    deinit {
        events.stop()
    }

    /// After losing events, the system names the folder to read again. That can be one above the root, meaning all of
    /// the root.
    nonisolated static func place(_ path: String, in root: String) -> URL {
        let isInside = path == root || path.utf8.starts(with: (root == "/" ? root : root + "/").utf8)
        return URL(filePath: isInside ? path : root, directoryHint: .notDirectory)
    }
}

/// The system's side of a watcher. `start` comes first; after it, everything that changes is used on `queue` only.
final class FolderEvents: @unchecked Sendable {
    typealias Report = @MainActor @Sendable (Set<URL>, _ rootGone: Bool) -> Void

    private let root: String
    private let queue = DispatchQueue(label: "MarkITDown.DiskWatcher", qos: .utility)
    private var report: Report = { _, _ in }
    private var stream: FSEventStreamRef?
    private var observers: [any NSObjectProtocol] = []
    private var isGone = false
    /// What was not reported yet, by when it has to be, and the report that is planned.
    private var pending: Set<URL> = []
    private var latest: DispatchTime?
    private var planned: DispatchWorkItem?

    init(root: String) {
        self.root = root
    }

    /// False when the system refuses to watch the folder.
    func start(_ startStream: (FSEventStreamRef) -> Bool, _ report: @escaping Report) -> Bool {
        self.report = report
        // The stream keeps this object until it is released, so a late event never meets a freed one.
        var context = FSEventStreamContext(
            version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
            retain: { UnsafeRawPointer(Unmanaged<FolderEvents>.fromOpaque($0!).retain().toOpaque()) },
            release: { Unmanaged<FolderEvents>.fromOpaque($0!).release() }, copyDescription: nil)
        stream = FSEventStreamCreate(
            nil,
            { _, info, count, paths, _, _ in
                let paths = paths.assumingMemoryBound(to: UnsafePointer<CChar>.self)
                Unmanaged<FolderEvents>.fromOpaque(info!).takeUnretainedValue()
                    .receive((0..<count).map { String(cString: paths[$0]) })
            },
            &context, [root] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.02,
            FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagWatchRoot))
        if let stream {
            FSEventStreamSetDispatchQueue(stream, queue)
            if !startStream(stream) {
                FSEventStreamInvalidate(stream)
                FSEventStreamRelease(stream)
                self.stream = nil
            }
        }
        let isWatching = stream != nil
        if !isWatching {
            Logger(subsystem: "MarkITDown", category: "DiskWatcher").error("Can't watch \(self.root, privacy: .private)")
        }
        // The stream says nothing when the disk that holds the folder is ejected, renamed or comes back.
        for name in [NSWorkspace.didUnmountNotification, NSWorkspace.didMountNotification,
                     NSWorkspace.didRenameVolumeNotification] {
            observers.append(NSWorkspace.shared.notificationCenter.addObserver(
                forName: name, object: nil, queue: nil) { [weak self] _ in self?.checkRoot() })
        }
        // It may have been gone from the start.
        checkRoot()
        return isWatching
    }

    func stop() {
        queue.async { [self] in
            observers.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
            guard let stream else { return }
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            self.stream = nil
        }
    }

    private func checkRoot() {
        queue.async { [weak self] in self?.receive([]) }
    }

    private func receive(_ paths: [String]) {
        pending.formUnion(paths.map { DiskWatcher.place($0, in: root) })
        // Replacing a file makes two events. The system's own fixed windows can end between them, which would report
        // it twice, so a report waits for a quiet moment.
        let latest = latest ?? .now() + 0.5
        self.latest = latest
        planned?.cancel()
        let next = DispatchWorkItem { [weak self] in self?.deliver() }
        planned = next
        queue.asyncAfter(deadline: min(.now() + 0.06, latest), execute: next)
    }

    private func deliver() {
        var changed = pending
        pending = []
        latest = nil
        let wasGone = isGone
        isGone = !rootIsThere()
        if wasGone {
            if isGone { return }
            changed.insert(DiskWatcher.place(root, in: root))
        }
        if changed.isEmpty, !isGone { return }
        DispatchQueue.main.async { [report, changed, isGone] in
            MainActor.assumeIsolated { report(changed, isGone) }
        }
    }

    /// Whether it still has its name, too: after a change of letter case the stream goes silent.
    private func rootIsThere() -> Bool {
        var info = stat()
        return stat(root, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
            && FileID(URL(filePath: root)).path == root
    }
}
