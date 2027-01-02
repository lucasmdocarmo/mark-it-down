import CoreGraphics
import Foundation

/// Which place of the PDF comes from which line, read from the file TeX writes with `-synctex=-1`.
///
/// The file is made of records for boxes and for points within them, in scaled points. It holds what the sources made
/// of it, so nothing here trusts it: numbers are clamped, nesting costs no stack and the records are counted.
public struct SyncTeX: Sendable {
    private struct Node: Sendable {
        var tag: Int32, line: Int32
        var x: Int32, y: Int32, width: Int32, height: Int32, depth: Int32
        var box: Int32              // the line it is set in: the outermost of the horizontal boxes around it, or -1
        var isBox: Bool             // opens a box, so it is no point of text
        var isHorizontal: Bool
        var hasPoints = false       // a horizontal box with points right in it
    }

    private var inputs: [Int32: String] = [:]
    private var pages: [Int: [Node]] = [:]        // from 0
    // From scaled points to points: (value * unit + offset) * scale.
    private var unit = 1.0, xOffset = 0.0, yOffset = 0.0, scale = 1.0 / 65_781.76

    public init?(_ data: Data) {
        guard data.starts(with: Data("SyncTeX Version:".utf8)) else { return nil }
        data.withUnsafeBytes { read($0.bindMemory(to: UInt8.self)) }
        guard !pages.isEmpty else { return nil }
    }

    public struct Place: Equatable, Sendable { public var page: Int; public var rect: CGRect }  // from 0; points from the page's top left

    /// The boxes of the output lines with text from this line of source, or from the nearest line that has some.
    public func places(path: String, line: Int) -> [Place] {
        let tags = tags(for: path)
        guard !tags.isEmpty else { return [] }
        let wanted = Int(Int32(clamping: line))
        // The line of a box is where TeX packed it, the end of a paragraph; points are where the text is.
        func nearest(boxes: Bool) -> Int32? {
            var best: (distance: Int, line: Int32)?
            for nodes in pages.values {
                for node in nodes where node.isBox == boxes && tags.contains(node.tag) {
                    let distance = abs(Int(node.line) - wanted)
                    if best == nil || distance < best!.distance || distance == best!.distance && node.line > best!.line {
                        best = (distance, node.line)
                    }
                }
            }
            return best?.line
        }
        var boxes = false
        var found = nearest(boxes: false)
        if found == nil { (boxes, found) = (true, nearest(boxes: true)) }
        guard let found else { return [] }

        var places: [Place] = [], loose: [Place] = []
        for page in pages.keys.sorted() {
            let nodes = pages[page]!
            var seen = Set<Int32>()
            for node in nodes where node.isBox == boxes && node.line == found && tags.contains(node.tag) {
                if node.box >= 0 {
                    if places.count < 64, seen.insert(node.box).inserted {
                        places.append(Place(page: page, rect: rect(nodes[Int(node.box)])))
                    }
                } else if loose.count < 64 {
                    loose.append(Place(page: page, rect: rect(node)))
                }
            }
        }
        return places.isEmpty ? loose : places
    }

    /// The line of the text at a point of a page, counted from 0, in points from its top left.
    public func source(page: Int, at point: CGPoint) -> (path: String, line: Int)? {
        guard let nodes = pages[page] else { return nil }
        // The smallest box of text around the point, or else the one nearest to it.
        var chosen: (index: Int, distance: Double, area: Double)?
        for (index, node) in nodes.enumerated() where node.isHorizontal && node.hasPoints {
            let rect = rect(node)
            let dx = max(rect.minX - point.x, 0, point.x - rect.maxX), dy = max(rect.minY - point.y, 0, point.y - rect.maxY)
            let distance = dx * dx + dy * dy, area = rect.width * rect.height
            if chosen == nil || distance < chosen!.distance || distance == chosen!.distance && area < chosen!.area {
                chosen = (index, distance, area)
            }
        }
        guard let chosen else { return nil }
        // TeX notes a point after the words it ends, so the first one right of the click has them.
        var after: (x: Double, node: Node)?, before: (x: Double, node: Node)?
        for node in nodes[(chosen.index + 1)...] where node.box == chosen.index && !node.isBox {
            guard inputs[node.tag] != nil else { continue }
            let x = horizontal(node.x)
            if x >= point.x {
                if after == nil || x < after!.x { after = (x, node) }
            } else if before == nil || x >= before!.x {
                before = (x, node)
            }
        }
        guard let node = (after ?? before)?.node, let path = inputs[node.tag] else { return nil }
        return (path, Int(node.line))
    }

    /// The line, counted from 0, of a UTF-16 offset in a text, as the page counts its cursor. Counting "\n" does for
    /// "\r\n" too.
    public static func line(at offset: Int, in text: String) -> Int {
        text.utf16.prefix(max(offset, 0)).reduce(0) { $0 + ($1 == 10 ? 1 : 0) }
    }

    // MARK: - Names and points

    /// The inputs of that name: the same one, or else those that end with it.
    private func tags(for path: String) -> Set<Int32> {
        let name = Self.plain(path)
        guard !name.isEmpty else { return [] }
        var tags = Set(inputs.filter { $0.value == name }.keys)
        if tags.isEmpty, !name.hasPrefix("/") {
            tags = Set(inputs.filter { $0.value.hasSuffix("/" + name) }.keys)
        }
        return tags
    }

    private static func plain(_ path: String) -> String {
        var path = path.replacingOccurrences(of: "/./", with: "/")
        while path.hasPrefix("./") { path.removeFirst(2) }
        return path
    }

    private func horizontal(_ x: Int32) -> Double { (Double(x) * unit + xOffset) * scale }

    private func rect(_ node: Node) -> CGRect {
        CGRect(x: horizontal(node.x), y: (Double(node.y) * unit - Double(node.height) * unit + yOffset) * scale,
               width: Double(node.width) * unit * scale, height: (Double(node.height) + Double(node.depth)) * unit * scale)
            .standardized
    }

    // MARK: - Reading

    private mutating func read(_ bytes: UnsafeBufferPointer<UInt8>) {
        var position = 0, count = 0
        var inContent = false, magnification = 1_000.0
        var page: Int?, nodes: [Node] = []
        var open: [(line: Int32, isHorizontal: Bool)] = []       // the boxes not yet closed
        var deeper = 0, forms = 0
        var lastY: Int32 = 0

        func closePage() {
            if let page, !nodes.isEmpty { pages[page, default: []] = nodes }
            page = nil
            nodes = []
            open = []
            deeper = 0
        }

        while position < bytes.count, count < 2_000_000 {
            var end = position
            while end < bytes.count, bytes[end] != 10 { end += 1 }
            var i = position
            position = end + 1
            guard i < end else { continue }

            func skip(_ words: StaticString) -> Bool {
                words.withUTF8Buffer { words in
                    guard end - i >= words.count, words.indices.allSatisfy({ bytes[i + $0] == words[$0] }) else { return false }
                    i += words.count
                    return true
                }
            }
            /// A whole number, held within 40 bits however long it is written.
            func number() -> Int? {
                let negative = i < end && bytes[i] == UInt8(ascii: "-")
                if negative { i += 1 }
                let start = i
                var value = 0
                while i < end, (48...57).contains(bytes[i]) {
                    value = min(value * 10 + Int(bytes[i] - 48), 1 << 40)
                    i += 1
                }
                return i == start ? nil : negative ? -value : value
            }
            func small() -> Int32? { number().map { Int32(clamping: $0) } }

            if skip("Input:") {
                guard let tag = small(), skip(":"), end - i <= 4_096, inputs.count < 20_000 else { continue }
                var name = String(decoding: bytes[i..<end], as: UTF8.self)
                if name.count > 1, name.hasPrefix("\""), name.hasSuffix("\"") { name = String(name.dropFirst().dropLast()) }
                inputs[tag] = Self.plain(name)
                continue
            }
            guard inContent else {
                if skip("Magnification:") {
                    magnification = Double(number() ?? 1_000)
                } else if skip("Unit:") {
                    unit = Double(number() ?? 1)
                } else if skip("X Offset:") {
                    xOffset = Double(number() ?? 0)
                } else if skip("Y Offset:") {
                    yOffset = Double(number() ?? 0)
                } else if skip("Content:") {
                    inContent = true
                    if unit <= 0 { unit = 1 }
                    scale = (magnification > 0 ? magnification : 1_000) / 1_000 / 65_781.76
                }
                continue
            }
            if skip("Postamble:") { break }

            let kind = bytes[i]
            i += 1
            switch kind {
            case UInt8(ascii: "{"):
                closePage()
                if let number = number(), number > 0 { page = number - 1 }
            case UInt8(ascii: "}"):
                closePage()
            case UInt8(ascii: "<"):
                forms = min(forms + 1, 1_000)        // a form is drawn elsewhere, if at all
            case UInt8(ascii: ">"):
                forms = max(forms - 1, 0)
            case UInt8(ascii: "]"), UInt8(ascii: ")"):
                guard forms == 0 else { continue }
                if deeper > 0 { deeper -= 1 } else if !open.isEmpty { open.removeLast() }
            case UInt8(ascii: "["), UInt8(ascii: "("), UInt8(ascii: "h"), UInt8(ascii: "v"), UInt8(ascii: "x"),
                 UInt8(ascii: "k"), UInt8(ascii: "g"), UInt8(ascii: "$"), UInt8(ascii: "r"):
                guard forms == 0, page != nil else { continue }
                let opens = kind == UInt8(ascii: "[") || kind == UInt8(ascii: "(")
                let around = open.last?.line ?? -1
                var node = Node(tag: 0, line: 0, x: 0, y: 0, width: 0, height: 0, depth: 0, box: around,
                                isBox: opens, isHorizontal: kind == UInt8(ascii: "("))
                // tag,line[,column]:x,y[:width[,height,depth]], where `=` stands for the last y.
                var isWhole = false
                if let tag = small(), skip(","), let line = small() {
                    (node.tag, node.line) = (tag, line)
                    if skip(",") { _ = number() }
                    if skip(":"), let x = small(), skip(",") {
                        node.x = x
                        if skip("=") { node.y = lastY; isWhole = true }
                        else if let y = small() { node.y = y; lastY = y; isWhole = true }
                        if skip(":"), let width = small() {
                            node.width = width
                            if skip(","), let height = small(), skip(","), let depth = small() {
                                (node.height, node.depth) = (height, depth)
                            }
                        }
                    }
                }
                let index = Int32(nodes.count)
                // A damaged box is still opened, so that its end closes it and not the one around it.
                if opens {
                    // A box within a line is part of it; one within a column, as in a minipage, has lines of its own.
                    let isPart = open.last?.isHorizontal == true && around >= 0
                    let own = isWhole && node.isHorizontal && !isPart
                    if open.count < 1_000 { open.append((own ? index : around, node.isHorizontal)) } else { deeper += 1 }
                }
                guard isWhole else { continue }
                if !opens, around >= 0 { nodes[Int(around)].hasPoints = true }
                nodes.append(node)
                count += 1
            default:
                break
            }
        }
        closePage()     // a file cut short keeps what it has
    }
}
