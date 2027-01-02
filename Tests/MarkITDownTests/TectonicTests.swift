import Darwin
import Foundation
import MarkITDownCore
import PDFKit
import Synchronization
import Testing

@testable import MarkITDown

private let trialRoot = URL(filePath: #filePath).appending(path: "../../../build/tectonic").standardized

private func place(_ name: String) throws -> URL {
    let place = URL(filePath: FileID(URL.testPlace).path).appending(path: "\(name)-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
    return place
}

struct TectonicTests {
    @Test func theEngineAndTheNetworkAreChosen() {
        func engine(_ chosen: TeXEngine?, _ asked: TeXEngine?, live: Bool, alone: Bool = true) -> TeXEngine {
            TeXCompiler.engine(chosen: chosen, asked: asked, hasLive: live, hasTectonic: alone)
        }
        #expect(engine(nil, .xelatex, live: true) == .xelatex)
        #expect(engine(nil, .tectonic, live: true) == .pdflatex)
        #expect(engine(nil, .lualatex, live: false) == .tectonic)
        #expect(engine(nil, nil, live: false, alone: false) == .pdflatex)
        #expect(engine(.tectonic, nil, live: true) == .tectonic)

        #expect(Tectonic.next(isMissing: false, isChanged: false, mayDownload: true) == .done)
        #expect(Tectonic.next(isMissing: false, isChanged: true, mayDownload: true) == .download)
        #expect(Tectonic.next(isMissing: true, isChanged: false, mayDownload: true) == .download)
        #expect(Tectonic.next(isMissing: true, isChanged: true, mayDownload: false) == .needsConsent)
        #expect(Tectonic.next(isMissing: false, isChanged: true, mayDownload: false) == .done)
        #expect(!Tectonic.arguments(input: ["a.tex"], dependencies: "d", downloads: true).contains("--only-cached"))
        #expect(Tectonic.arguments(input: ["a.tex"], dependencies: "d", downloads: false).contains("--only-cached"))

        var passes = TeXPasses(engine: .pdflatex)
        let left = TeXPasses.Left(lists: ["main.glo": "g", "main.nlo": "n"])
        #expect(passes.next(before: [:], after: left)
            == [.glossary("main", .glo), .glossary("main", .nlo), .tex(.pdflatex)])
        #expect(passes.next(before: [:], after: left) == nil)
    }

    /// With a made-up server: names are refused, a part that is cut off is not kept, and the next try goes on.
    @Test func theCacheKeepsOnlyWholeFilesUnderPlainNames() async throws {
        let hash = String(repeating: "a", count: 64)
        let bundle = Data((hash + "onetwo").utf8)
        let index = "SHA256SUM 0 64\none 64 3\ntwo 67 3\n../out 0 3\n.hidden 0 3\na/b 0 3\n"
        #expect(Set(TectonicCache.entries(in: Data(index.utf8)).keys) == ["SHA256SUM", "one", "two"])
        #expect(!TectonicCache.allows(URL(string: "http://data1b.fullyjustified.net/x")!))
        #expect(!TectonicCache.allows(URL(string: "https://fullyjustified.net.example.com/x")!))
        #expect(TectonicCache.allows(TectonicCache.bundle))

        // The index above, packed.
        let packed = try #require(Data(base64Encoded:
            "H4sIAAAAAAACEwv2cDQyNQsO9VUwUDAz4crPSwVSCsZcJeX5CmbmQIaenn5+aQlQFsjMyExJSc0DsxP1k8A0AEwn9xpAAAAA"))
        #expect(Gzip.inflate(packed, limit: 1_000) == Data(index.utf8))
        let isCut = Mutex(true)
        let fetch: TectonicCache.Fetch = { _, range, _ in
            guard let range else { return packed }
            let whole = bundle.subdata(in: range)
            return range.lowerBound == 67 && isCut.withLock({ $0 }) ? whole.dropLast() : whole
        }
        let folder = try place("cache")
        let cache = TectonicCache(folder: folder, names: ["one", "two", "../out"], fetch: fetch)
        await #expect(throws: TectonicCache.Failure.badAnswer) { try await cache.prepare { _, _ in } }
        let data = folder.appending(path: "bundles/data/\(hash)")
        #expect(!FileManager.default.fileExists(atPath: data.appending(path: "two").path))
        #expect(await !cache.isReady)
        isCut.withLock { $0 = false }
        try await cache.prepare { _, _ in }
        #expect(await cache.isReady)
        #expect(try Set(FileManager.default.contentsOfDirectory(atPath: data.path)) == ["one", "two"])

        // A link a document left in its clone is not written through; a file cut off goes.
        let clone = folder.appending(path: "clone"), outside = folder.appending(path: "outside")
        #expect(await cache.clone(into: clone))
        let theirs = clone.appending(path: "bundles/data/\(hash)")
        try FileManager.default.removeItem(at: theirs.appending(path: "one"))
        try FileManager.default.createSymbolicLink(at: theirs.appending(path: "one"), withDestinationURL: outside)
        try Data("x".utf8).write(to: theirs.appending(path: "two"))
        #expect(await cache.clone(into: clone))
        #expect(!FileManager.default.fileExists(atPath: outside.path))
        await cache.repair(clone)
        #expect(try FileManager.default.contentsOfDirectory(atPath: theirs.path).isEmpty)

        let small = TectonicCache(folder: try place("small"), names: ["one"], limit: 2, fetch: fetch)
        await #expect(throws: TectonicCache.Failure.tooLarge) { try await small.prepare { _, _ in } }
    }

    /// The trial's program and filled cache, without network.
    @Test(.enabled(if: FileManager.default.isExecutableFile(atPath: trialRoot.appending(path: "0.17.0/tectonic").path),
                   "Tectonic is not in build/tectonic"))
    func compilesOffline() async throws {
        let place = try place("tectonic")
        let support = place.appending(path: "support"), folder = place.appending(path: "project")
        let secret = place.appending(path: "secret.txt"), made = place.appending(path: "made.txt")
        for each in [support, folder] { try FileManager.default.createDirectory(at: each, withIntermediateDirectories: true) }
        try Data("SECRET".utf8).write(to: secret)
        let main = folder.appending(path: "main.tex")
        func source(_ body: String) -> Data {
            Data("\\documentclass{article}\n\\begin{document}\n\(body)\n\\end{document}\n".utf8)
        }
        try source("\\input{part}").write(to: main)
        try Data("One line of text.\n".utf8).write(to: folder.appending(path: "part.tex"))

        let project = TeXProject(main: FileID(main), settings: .init(), home: FileManager.default.homeDirectoryForCurrentUser)
        let work = try TeXWorkFolder(for: project, in: support)
        let all = try String(contentsOf: trialRoot.appending(path: "base-files.txt"), encoding: .utf8)
            .split(whereSeparator: \.isNewline).map(String.init)
        let cache = TectonicCache(folder: URL(filePath: FileID(trialRoot.appending(path: "trial/cache")).path),
                                  names: all, fetch: { _, _, _ in throw TectonicCache.Failure.noNetwork })
        #expect(await cache.isReady)
        let compiler = TeXCompiler(
            live: nil, work: work, project: project, support: support, userTree: nil,
            tectonic: Tectonic(program: URL(filePath: FileID(trialRoot.appending(path: "0.17.0/tectonic")).path)),
            cache: cache)
        let began = ContinuousClock.now
        // Agreed, and without network: what the run without it made stands.
        let good = await compiler.compile(texts: [:], settings: .init(), mayDownload: true, first: { _ in })
        print("tectonic first", began.duration(to: .now), good.problems, good.read.map(\.url.lastPathComponent))
        #expect(good.engine == .tectonic && good.failure == nil && !good.hasErrors)
        #expect(good.read.contains(FileID(folder.appending(path: "part.tex"))))
        let pdf = try #require(good.pdf)
        #expect(PDFDocument(url: pdf)?.string?.contains("One line") == true)
        let packed = try #require(good.synctex)
        let sync = try #require(SyncTeX(try Data(contentsOf: packed)))
        let path = try #require(await (compiler as any TeXCompiling).texPath(of: FileID(folder.appending(path: "part.tex"))))
        let spot = try #require(sync.places(path: path, line: 1).first)
        // Near the left end: the line's box is as wide as the page, and what follows the words is the main file's.
        let back = sync.source(page: spot.page, at: CGPoint(x: spot.rect.minX + 20, y: spot.rect.midY))
        #expect(back?.path.hasSuffix("part.tex") == true && back?.line == 1)

        // An error on line 7, and a document that tries to get out.
        let hostile = """


            \\newread\\r\\openin\\r=\(FileID(secret).path) \\ifeof\\r\\typeout{TRY refused}\\else\\read\\r to\\x\\typeout{TRY \\x}\\fi
            \\immediate\\write18{/usr/bin/touch \(FileID(made).path)}x
            Here \\wrongcommand
            \\newwrite\\w\\immediate\\openout\\w=\(FileID(place).path)/made.txt \\immediate\\write\\w{x}\\immediate\\closeout\\w
            """
        let bad = await compiler.compile(texts: [FileID(main): source(hostile)], settings: .init(), first: { _ in })
        let error = bad.problems.first { $0.message.contains("Undefined control sequence") }
        #expect(error?.line == 7 && error?.path?.hasSuffix("main.tex") == true, "\(bad.problems)")
        // The write outside ends Tectonic before it writes a log, so what it printed is looked at.
        let kept = support.appending(path: "TeX/Work")
        let key = try #require(try FileManager.default.contentsOfDirectory(atPath: kept.path).first)
        let said = try String(contentsOf: kept.appending(path: "\(key)/tectonic/output.txt"), encoding: .utf8)
        #expect(said.contains("secret.txt failed") && said.contains("Operation not permitted"))
        #expect(!FileManager.default.fileExists(atPath: made.path))

        // The rules with network are read by the sandbox: the program only says its version.
        var sandbox = TeXSandbox(tex: "", texLocal: "", work: work.files.path, project: FileID(folder).path)
        let program = FileID(trialRoot.appending(path: "0.17.0/tectonic")).path
        sandbox.alone = .init(program: program, cache: work.files.path, downloads: true)
        let arguments = try #require(sandbox.arguments(for: [program, "--version"]))
        let ending = await TeXProcess.run(URL(filePath: TeXSandbox.program), arguments, in: work.files,
                                          environment: ["HOME": "/var/empty"],
                                          limits: .init(seconds: 2, bytes: .max), grows: [])
        #expect(ending == .exited(0))
        print("tectonic all", began.duration(to: .now))
    }
}
