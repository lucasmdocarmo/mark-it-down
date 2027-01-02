import Darwin
import Foundation
import Synchronization

/// One program in a process group of its own, which ends as a whole: with the program, on Stop, or when it takes
/// too long, writes too much or holds too much memory.
enum TeXProcess {
    struct Limits: Sendable {
        var seconds: Double
        /// What the regular files below the watched folders may take on the disk, together.
        var bytes: Int
        /// What the group's processes may hold in memory, together. A document's Lua has no limit of its own.
        var memory = 4 << 30
    }

    enum Ending: Equatable, Sendable {
        case exited(Int32)            // 128 + the signal, when one ended it
        case timeout, tooLarge, tooMuchMemory, stopped
        case notStarted(Int32)        // errno
    }

    /// Can be told from anywhere, before or while a program runs, and stays told.
    final class Stop: Sendable {
        private let state = Mutex<(isStopped: Bool, action: (@Sendable () -> Void)?)>((false, nil))

        var isStopped: Bool { state.withLock { $0.isStopped } }

        func stop() {
            let action = state.withLock { state in
                state.isStopped = true
                return state.action
            }
            action?()
        }

        /// True when the stop has already been told, and so nobody will call `action`.
        @discardableResult
        func then(_ action: (@Sendable () -> Void)?) -> Bool {
            state.withLock { state in
                state.action = action
                return state.isStopped
            }
        }
    }

    /// What the watching of one program knows. Only its queue touches it.
    private final class Watch: @unchecked Sendable {
        var reason: Ending?
        var isOver = false
        var sources: [any DispatchSourceProtocol] = []
    }

    static func run(_ program: URL, _ arguments: [String], in folder: URL, environment: [String: String],
                    limits: Limits, grows: [URL], stop: Stop = Stop(), output: Int32? = nil,
                    started: @Sendable (pid_t) -> Void = { _ in }) async -> Ending {
        if stop.isStopped { return .stopped }
        let pid: pid_t
        switch spawn(program, arguments, in: folder, environment: environment, output: output) {
        case .success(let spawned): pid = spawned
        case .failure(let error): return .notStarted(error.code)
        }
        started(pid)
        return await withCheckedContinuation { continuation in
            let queue = DispatchQueue(label: "tex-process", qos: .userInitiated)
            let watch = Watch()
            queue.async {
                // Until it is reaped, the number is still the group's, so nothing else can be hit.
                @Sendable func end(_ reason: Ending) {
                    guard !watch.isOver else { return }
                    if watch.reason == nil { watch.reason = reason }
                    killpg(pid, SIGKILL)
                }
                @Sendable func reap() {
                    guard !watch.isOver else { return }
                    var status: Int32 = 0
                    var result = waitpid(pid, &status, WNOHANG)
                    while result < 0, errno == EINTR { result = waitpid(pid, &status, WNOHANG) }
                    guard result != 0 else { return }
                    watch.isOver = true
                    for source in watch.sources { source.cancel() }
                    watch.sources = []
                    stop.then(nil)
                    let signal = status & 0x7f
                    continuation.resume(returning: watch.reason ?? .exited(signal == 0 ? status >> 8 & 0xff : 128 + signal))
                }
                // The leader's end: what it left running goes with it, then it is reaped.
                @Sendable func leaderEnded() {
                    guard !watch.isOver else { return }
                    killpg(pid, SIGKILL)
                    reap()
                }

                let exit = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: queue)
                exit.setEventHandler { leaderEnded() }
                let late = DispatchSource.makeTimerSource(queue: queue)
                late.schedule(deadline: .now() + max(limits.seconds, 0))
                late.setEventHandler { end(.timeout) }
                @Sendable func checkMemory() {
                    if !watch.isOver, Self.memory(ofGroup: pid) > limits.memory { end(.tooMuchMemory) }
                }
                // A queue of its own: a long walk must hold back neither the look at the memory nor a stop.
                let size = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "tex-size", qos: .userInitiated))
                size.schedule(deadline: .now() + 0.5, repeating: 0.5)
                size.setEventHandler {
                    let isTooLarge = Self.size(of: grows) > limits.bytes
                    queue.async {
                        if isTooLarge { end(.tooLarge) }
                        checkMemory()
                    }
                }
                // A program can end before it is watched; the timer below finds that one.
                let missed = DispatchSource.makeTimerSource(queue: queue)
                missed.schedule(deadline: .now() + 0.05, repeating: 0.25)
                missed.setEventHandler {
                    checkMemory()
                    var info = siginfo_t()
                    if waitid(P_PID, id_t(pid), &info, WEXITED | WNOHANG | WNOWAIT) == 0, info.si_pid == pid {
                        leaderEnded()
                    }
                }
                watch.sources = [exit, late, size, missed]
                exit.activate()
                late.activate()
                size.activate()
                missed.activate()
                // Waits for the kill, so that the app can end right after a stop.
                if stop.then({ queue.sync { end(.stopped) } }) { end(.stopped) }
            }
        }
    }

    /// What the processes of a group hold in memory, as Activity Monitor counts it.
    private static func memory(ofGroup group: pid_t) -> Int {
        var pids = [pid_t](repeating: 0, count: 256)
        let count = proc_listpgrppids(group, &pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        return pids.prefix(max(Int(count), 0)).reduce(0) { total, pid in
            var usage = rusage_info_v2()
            let failed = withUnsafeMutablePointer(to: &usage) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V2, $0) }
            }
            return failed == 0 ? total + Int(clamping: usage.ri_phys_footprint) : total
        }
    }

    /// What the regular files below `folders` take on the disk; links are not followed. A folder that can't be
    /// looked into counts as too much.
    static func size(of folders: [URL]) -> Int {
        var blocks = 0
        for folder in folders {
            var isHidden = false
            let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil) { _, error in
                // One that went away between being listed and being looked into is no matter.
                if (error as NSError).code != NSFileReadNoSuchFileError { isHidden = true }
                return true
            }
            while let file = files?.nextObject() as? URL {
                var info = stat()
                if lstat(file.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG { blocks += Int(info.st_blocks) }
            }
            if isHidden { return .max }
        }
        return blocks * 512
    }

    private struct SpawnError: Error { let code: Int32 }

    private static func spawn(_ program: URL, _ arguments: [String], in folder: URL,
                              environment: [String: String], output: Int32?) -> Result<pid_t, SpawnError> {
        var actions: posix_spawn_file_actions_t?
        var attributes: posix_spawnattr_t?
        posix_spawn_file_actions_init(&actions)
        posix_spawnattr_init(&attributes)
        defer {
            posix_spawn_file_actions_destroy(&actions)
            posix_spawnattr_destroy(&attributes)
        }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        for number: Int32 in [1, 2] {
            if let output { posix_spawn_file_actions_adddup2(&actions, output, number) }
            else { posix_spawn_file_actions_addopen(&actions, number, "/dev/null", O_WRONLY, 0) }
        }
        posix_spawn_file_actions_addchdir_np(&actions, folder.path)
        var all = sigset_t(), none = sigset_t()
        sigfillset(&all)
        sigemptyset(&none)
        posix_spawnattr_setsigdefault(&attributes, &all)
        posix_spawnattr_setsigmask(&attributes, &none)
        posix_spawnattr_setpgroup(&attributes, 0)
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT
            | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK))

        // A shell sets a limit on processor time and becomes the program, with the same number and group: when the
        // app is gone, an endless loop still ends. The arguments are passed as they are, never as text of the script.
        guard access(program.path, X_OK) == 0 else { return .failure(SpawnError(code: errno)) }
        let shell = "/bin/sh"
        let argv: [UnsafeMutablePointer<CChar>?] = ([shell, "-c", "ulimit -t 150 2>/dev/null; exec \"$@\"", "sh", program.path]
            + arguments).map { strdup($0) } + [nil]
        let envp: [UnsafeMutablePointer<CChar>?] = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { for pointer in argv + envp { free(pointer) } }
        var pid: pid_t = 0
        let error = posix_spawn(&pid, shell, &actions, &attributes, argv, envp)
        return error == 0 ? .success(pid) : .failure(SpawnError(code: error))
    }
}
