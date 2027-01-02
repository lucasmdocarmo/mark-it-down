import Foundation
import MarkITDownCore

/// What MakeIndex sorts besides an index, by the ending TeX gives it: glossary, acronyms, nomenclature.
enum TeXList: String, Sendable {
    case glo, acn, nlo
    /// The endings of what MakeIndex writes: the sorted list, and its log.
    var made: (list: String, log: String) {
        switch self {
        case .glo: ("gls", "glg")
        case .acn: ("acr", "alg")
        case .nlo: ("nls", "nlg")
        }
    }
    /// The style: the document's own `.ist`, or the one that comes with `nomencl`.
    func style(of name: String) -> String { self == .nlo ? "nomencl.ist" : name + ".ist" }
}

/// Which tools run after a pass of TeX and whether TeX runs again, as `latexmk` would decide it. It is often missing.
struct TeXPasses: Sendable {
    struct Input: Equatable, Sendable {
        var hash: String
        /// The project brought the finished bibliography and not what it is made from, as from arXiv.
        var isSupplied = false
    }

    /// What a pass of TeX left behind.
    struct Left: Equatable, Sendable {
        /// The files TeX reads back on its next pass, by path, with a hash of each.
        var helpers: [String: String] = [:]
        /// By the name of each `.aux` with `\bibdata`: what BibTeX would read.
        var bibtex: [String: Input] = [:]
        var biber: Input?
        /// By the name of each `.idx` TeX wrote: a hash of it.
        var index: [String: String] = [:]
        /// By file name, such as `main.glo`: a hash of each list of a glossary or nomenclature, with its style.
        var lists: [String: String] = [:]
    }

    static let limit = 5
    private let engine: TeXEngine
    private(set) var passes = 0
    /// What each tool last read, kept from one compile to the next, so that a small edit takes one pass.
    private(set) var seen: [String: String]

    init(engine: TeXEngine, seen: [String: String] = [:]) {
        self.engine = engine
        self.seen = seen
    }

    /// Called after each pass of TeX, with the helper files as they were before it. The steps to take next, TeX last;
    /// nil when the document has settled or has had its five passes.
    mutating func next(before: [String: String], after left: Left) -> [TeXStep]? {
        passes += 1
        guard passes < Self.limit else { return nil }
        var steps: [TeXStep] = []
        func run(_ step: TeXStep, _ hash: String) {
            let key = Self.key(step)
            if seen[key] != hash { steps.append(step) }
            seen[key] = hash
        }
        for (name, input) in left.bibtex.sorted(by: { $0.key < $1.key }) where !input.isSupplied {
            run(.bibtex(name), input.hash)
        }
        if let biber = left.biber, !biber.isSupplied { run(.biber, biber.hash) }
        for (name, hash) in left.index.sorted(by: { $0.key < $1.key }) { run(.makeindex(name), hash) }
        for (file, hash) in left.lists.sorted(by: { $0.key < $1.key }) {
            let parts = file as NSString
            guard let list = TeXList(rawValue: parts.pathExtension) else { continue }
            run(.glossary(parts.deletingPathExtension, list), hash)
        }
        guard !steps.isEmpty || left.helpers != before else { return nil }
        return steps + [.tex(engine)]
    }

    /// For a tool that did not get to its end.
    mutating func forget(_ step: TeXStep) {
        seen[Self.key(step)] = nil
    }

    private static func key(_ step: TeXStep) -> String {
        switch step {
        case .bibtex(let name): "bibtex:\(name)"
        case .biber: "biber"
        case .makeindex(let name): "makeindex:\(name)"
        case .glossary(let name, let list): "glossary:\(name).\(list.rawValue)"
        case .tex, .pdf, .metafont, .pixels: ""
        }
    }
}
