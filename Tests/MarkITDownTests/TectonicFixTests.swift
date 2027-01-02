import Darwin
import Foundation
import MarkITDownCore
import Synchronization
import Testing

@testable import MarkITDown

private func folder() throws -> URL {
    let place = URL(filePath: FileID(URL.testPlace).path).appending(path: "fix-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
    return place
}

private func put(_ text: String, _ url: URL) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: url)
}

private func isThere(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

private let hash = String(repeating: "a", count: 64)
private let bundle = Data((hash + "onetwo").utf8)
/// SHA256SUM, one, two.
private let packed = Data(base64Encoded:
    "H4sIAAAAAAACEwv2cDQyNQsO9VUwUDAz4crPSwVSCsZcJeX5CmbmQIaenn5+aQlQFsjMyExJSc0DsxP1k8A0AEwn9xpAAAAA")!

private func makeCache(_ folder: URL, seconds: Double = 600, fetch: @escaping TectonicCache.Fetch) -> TectonicCache {
    TectonicCache(folder: folder, names: ["one", "two"], seconds: seconds, fetch: fetch)
}

struct TectonicFixTests {
    /// C1 and M3: what the bundle is asked about.
    @Test func theBundleIsAskedForFontsAndNotForTheOwnersText() async throws {
        let place = try folder()
        let index = "SHA256SUM 0 64\nintroduction.tex 0 1\nphoto.sty 0 1\nlmroman8-regular.otf 0 1\ncmr8.tfm 0 1\n"
        try put(hash, place.appending(path: "bundles/hashes/" + TectonicCache.key))
        try put(index, place.appending(path: "bundles/data/\(hash).index"))
        let cache = TectonicCache(folder: place)
        #expect(await cache.has("lmroman8-regular"))
        #expect(await cache.has("cmr8"))
        #expect(await !cache.has("introduction"))
        #expect(await !cache.has("photo"))

        var problem = TeXProblem(kind: .error, path: "main.tex", line: 2, message: "m", missing: "introduction.tex")
        #expect(Tectonic.isOwners(problem) { $0 == "main.tex" })
        problem.path = "pgf.sty"
        #expect(!Tectonic.isOwners(problem) { _ in true })
        problem.missing = "siunitx.sty"
        problem.path = "main.tex"
        #expect(!Tectonic.isOwners(problem) { _ in true })
    }

    /// M2: an index that reads as empty is not a downloaded one.
    @Test func aDamagedIndexIsNotReady() async throws {
        let place = try folder()
        try put(hash, place.appending(path: "bundles/hashes/" + TectonicCache.key))
        try put("", place.appending(path: "bundles/data/\(hash).index"))
        let cache = makeCache(place) { _, _, _ in Data() }
        #expect(await !cache.isReady)
    }

    /// I1 and I4.
    @Test func aRunIsGoodOnlyWithoutTroubleAndFailuresAreNamed() {
        func good(_ output: String, _ problems: [TeXProblem] = [], status: Int32 = 0, before: String = "",
                  _ known: [TeXProblem] = []) -> Bool {
            Tectonic.isGood(status: status, problems: problems, unfetched: ["here.sty"], output: Data(output.utf8),
                            before: (known, Data(before.utf8)))
        }
        #expect(!good("", status: 138))
        let refused = "warning: open of input /x/y.tex failed\n"
        #expect(good(refused, before: refused))
        let general = TeXProblem(kind: .error, message: "m")
        #expect(good("", [general], [general]))
        let missing = TeXProblem(kind: .error, message: "m", missing: "here.sty")
        #expect(!good("", [missing], [missing]))
        #expect(good("note: Writing `main.pdf`\n"))
        #expect(!good("warning: open of input x.cfg failed\n"))
        #expect(!good("warning: failed to download \"x\"\n"))
        #expect(!good("", [TeXProblem(kind: .error, message: "m")]))
        #expect(good("", [TeXProblem(kind: .error, line: 7, message: "m")]))
        #expect(good("", [TeXProblem(kind: .error, line: 2, message: "m", missing: "typo.sty")]))
        #expect(!good("", [TeXProblem(kind: .error, line: 2, message: "m", missing: "here.sty")]))
        #expect(Tectonic.words(for: .noNetwork) == nil)
        let words = [TectonicCache.Failure.badAnswer, .tooLarge, .notWritable, .tooSlow].compactMap(Tectonic.words)
        #expect(Set(words).count == 4)
    }

    /// I2: what the run without network made waits out of TeX's reach.
    @Test func madeFilesAreSetAsideAndPutBack() throws {
        let place = try folder(), start = place.appending(path: "start"), aside = place.appending(path: "aside")
        try put("offline", start.appending(path: "a.pdf"))
        try FileManager.default.createDirectory(at: aside, withIntermediateDirectories: true)
        Tectonic.move(["a.pdf", "a.synctex.gz"], from: start, to: aside)
        #expect(!isThere(start.appending(path: "a.pdf")))
        try put("cut", start.appending(path: "a.pdf"))
        Tectonic.move(["a.pdf"], from: aside, to: start)
        #expect(try String(contentsOf: start.appending(path: "a.pdf"), encoding: .utf8) == "offline")
    }

    /// I3: the look for the network ends by itself, and on a stop.
    @Test func theOnlineCheckGivesUp() async throws {
        let cache = makeCache(try folder()) { _, _, _ in
            try await Task.sleep(for: .seconds(5))
            return Data()
        }
        let start = ContinuousClock.now
        #expect(await !cache.isOnline(seconds: 0.02))
        let check = Task { await cache.isOnline() }
        check.cancel()
        #expect(await !check.value)
        #expect(ContinuousClock.now - start < .seconds(1))
    }

    /// M4 and M6.
    @Test func oneDownloadServesAllWhoWaitAndHasALimit() async throws {
        let calls = Mutex(0)
        let fetch: TectonicCache.Fetch = { _, range, _ in
            calls.withLock { $0 += 1 }
            try await Task.sleep(for: .milliseconds(20))
            return range.map { bundle.subdata(in: $0) } ?? packed
        }
        let cache = makeCache(try folder(), fetch: fetch)
        let first = Task { try await cache.prepare { _, _ in } }
        let second = Task { try await cache.prepare { _, _ in } }
        try await Task.sleep(for: .milliseconds(5))
        first.cancel()
        await #expect(throws: TectonicCache.Failure.noNetwork) { try await first.value }
        try await second.value
        #expect(await cache.isReady)
        // The index, its sum and the two files, once.
        #expect(calls.withLock { $0 } == 4)

        let slow = makeCache(try folder(), seconds: 0.02) { _, _, _ in
            try await Task.sleep(for: .seconds(5))
            return Data()
        }
        await #expect(throws: TectonicCache.Failure.tooSlow) { try await slow.prepare { _, _ in } }
    }

    /// I6.
    @Test func aCloneThatIsTooLargeOrLongUnusedGoes() throws {
        let place = try folder()
        let big = place.appending(path: "big")
        try put(String(repeating: "x", count: 8192), big.appending(path: "file"))
        #expect(!Tectonic.dropClone(big, over: 1 << 20))
        #expect(Tectonic.dropClone(big, over: 100))
        #expect(!isThere(big))

        let work = place.appending(path: "Work"), outside = place.appending(path: "outside")
        func own(_ key: String) -> URL { work.appending(path: key + "/tectonic") }
        func clone(_ key: String) -> URL { own(key).appending(path: "cache/file") }
        let old = "0000000000000001", new = "0000000000000002", plain = "0000000000000003",
            busy = "0000000000000004", other = "thesis", linked = "0000000000000005"
        for key in [old, new, plain, busy, other] { try put("x", clone(key)) }
        func mark(_ own: URL, daysAgo: Double) {
            close(Tectonic.use(own))
            var times = [timeval](repeating: timeval(tv_sec: time(nil) - Int(daysAgo * 86_400), tv_usec: 0), count: 2)
            utimes(own.appending(path: Tectonic.marker).path, &times)
        }
        for key in [old, busy, other] { mark(own(key), daysAgo: 40) }
        mark(own(new), daysAgo: 1)
        // A link in the place of a project's folder leads to what looks just like one.
        try put("x", outside.appending(path: "cache/file"))
        mark(outside, daysAgo: 40)
        try FileManager.default.createDirectory(at: work.appending(path: linked), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: own(linked), withDestinationURL: outside)
        let held = Tectonic.use(own(busy))
        var times = [timeval](repeating: timeval(tv_sec: time(nil) - 40 * 86_400, tv_usec: 0), count: 2)
        utimes(own(busy).appending(path: Tectonic.marker).path, &times)
        defer { close(held) }

        Tectonic.removeOldClones(in: work, before: Date(timeIntervalSinceNow: -30 * 86_400))
        #expect(!isThere(clone(old).deletingLastPathComponent()))
        for key in [new, plain, busy, other] { #expect(isThere(clone(key))) }
        #expect(isThere(outside.appending(path: "cache/file")))
    }

    /// I5 and M8.
    @Test func whatIsNotMadeIsSaid() async throws {
        let place = try folder(), main = place.appending(path: "p/main.tex")
        try put("x", main)
        let project = TeXProject(main: FileID(main), settings: .init(), home: FileManager.default.homeDirectoryForCurrentUser)
        let work = try TeXWorkFolder(for: project, in: place.appending(path: "support"))
        let compiler = TeXCompiler(live: nil, work: work, project: project, support: place, userTree: nil)
        for name in ["a.idx", "a.glo", "a.ist"] { try put("x", place.appending(path: name)) }
        let file: @Sendable (String) -> String = { place.path + "/a." + $0 }
        #expect(await compiler.notMade(file, isTectonic: true).map(\.message).contains { $0.contains("index") })
        #expect(await compiler.notMade(file, isTectonic: false).isEmpty)
        #expect(await compiler.notMade(file, isTectonic: false, isXindy: true).count == 1)
    }

    /// A7: the limit the program keeps when the app is gone.
    @Test func aStartedProgramHasALimitOnItsProcessorTime() async throws {
        let place = try folder()
        let ending = await TeXProcess.run(URL(filePath: "/bin/sh"), ["-c", "ulimit -t > limit; echo \"$1\" >> limit",
                                                                     "sh", "a b;$(c)"],
                                          in: place, environment: [:], limits: .init(seconds: 5, bytes: 1 << 30),
                                          grows: [place])
        #expect(ending == .exited(0))
        #expect(try String(contentsOf: place.appending(path: "limit"), encoding: .utf8) == "150\na b;$(c)\n")
        #expect(await TeXProcess.run(URL(filePath: "/nonexistent/tex"), [], in: place, environment: [:],
                                     limits: .init(seconds: 5, bytes: 1 << 30), grows: [place]) == .notStarted(ENOENT))
    }
}
