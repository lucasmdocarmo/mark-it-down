import Foundation


/// Which letters of a file's name or path a search for it has found, for marking them. Agrees with `NameSearch`
/// on what matches.
public enum NameMatch {
    /// Offsets of characters. Those of the folder are empty if the name alone has all of the query.
    public static func marks(_ query: String, name: String, folder: String) -> (name: Set<Int>, folder: Set<Int>) {
        let query = NameSearch.Folded(query.trimmingCharacters(in: .whitespacesAndNewlines)).scalars
        guard !query.isEmpty else { return ([], []) }
        if let marks = align(query, with: name) { return (marks, []) }
        guard !folder.isEmpty, let marks = align(query, with: folder + "/" + name) else { return ([], []) }
        let start = folder.count + 1
        return (Set(marks.filter { $0 >= start }.map { $0 - start }), marks.filter { $0 < start - 1 })
    }

    /// The letters of `query` in this order somewhere in `text`: rather next to each other and at the starts of
    /// words than anywhere. Nil if they aren't there.
    private static func align(_ query: [Unicode.Scalar], with text: String) -> Set<Int>? {
        let folded = NameSearch.Folded(text), letters = folded.scalars
        // A letter can become several when its case goes, as "ß" does.
        let owners = text.enumerated().flatMap { index, character in
            repeatElement(index, count: NameSearch.Folded(String(character)).scalars.count)
        }
        guard owners.count == letters.count, query.count <= letters.count else { return nil }

        /// The best score with the present letter of the query at each place, and where the one before it is then.
        var scores: [Int?] = [], before: [[Int]] = []
        for (number, wanted) in query.enumerated() {
            var next = [Int?](repeating: nil, count: letters.count), from = [Int](repeating: -1, count: letters.count)
            var best: (score: Int, place: Int)? = number == 0 ? (0, -1) : nil
            for place in letters.indices {
                if number > 0, place > 1, let score = scores[place - 2], score > best?.score ?? -1 {
                    best = (score, place - 2)
                }
                guard letters[place] == wanted else { continue }
                if let best { (next[place], from[place]) = (best.score + (folded.wordStarts[place] ? 2 : 0), best.place) }
                if number > 0, place > 0, let score = scores[place - 1], score + 3 > next[place] ?? -1 {
                    (next[place], from[place]) = (score + 3, place - 1)
                }
            }
            scores = next
            before.append(from)
        }
        guard let score = scores.compactMap({ $0 }).max(), var place = scores.firstIndex(of: score) else { return nil }
        var marks: Set<Int> = []
        for from in before.reversed() {
            marks.insert(owners[place])
            place = from[place]
        }
        return marks
    }
}
