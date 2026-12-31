import Foundation

/// The arithmetic of the bar, apart from any view.
enum TabLayout {
    static let minimum: CGFloat = 96
    static let maximum: CGFloat = 200
    static let gap: CGFloat = 4
    /// Between a file's name and its folder's.
    static let textGap: CGFloat = 5

    /// Never under `minimum`, so the sum can be more than `available`: then the bar scrolls.
    /// The widest tabs give way first, so that no short name is cut to spare a long one.
    /// The active one keeps what its name `needs`, up to 160, for as long as the others can still shrink.
    static func widths(
        natural: [CGFloat], available: CGFloat, active: (index: Int, needs: CGFloat)? = nil
    ) -> [CGFloat] {
        let wanted = natural.map { max($0, minimum) }
        let widths = shrunk(wanted, to: available)
        guard let active else { return widths }
        let kept = min(active.needs, 160, wanted[active.index])
        guard widths[active.index] < kept else { return widths }
        var others = wanted
        others.remove(at: active.index)
        others = shrunk(others, to: available - kept)
        others.insert(kept, at: active.index)
        return others
    }

    private static func shrunk(_ wanted: [CGFloat], to available: CGFloat) -> [CGFloat] {
        guard wanted.reduce(0, +) > available else { return wanted }
        var room = available, left = CGFloat(wanted.count)
        for width in wanted.sorted() where width * left <= room {
            room -= width
            left -= 1
        }
        let level = max(room / left, minimum)
        return wanted.map { min($0, level) }
    }

    struct Texts: Equatable {
        var name: CGFloat, detail: CGFloat?
    }

    /// Shares `room` between a file's name and its folder's. The folder is shortened first, then left out, and only
    /// then is the name cut. With `keeping`, the folder tells two files of one name apart: it keeps that much, and
    /// the name is cut instead.
    static func texts(name: CGFloat, detail: CGFloat, room: CGFloat, keeping least: CGFloat? = nil) -> Texts {
        let left = room - name - textGap
        if let least {
            let detail = min(detail, max(left, least))
            return Texts(name: max(min(name, room - textGap - detail), 0), detail: detail)
        }
        // Less than this shows no more than a letter or two.
        return left >= min(detail, 24) ? Texts(name: name, detail: min(detail, left)) : Texts(name: min(name, room), detail: nil)
    }

    /// The scroll position nearest to `offset` that shows all of `tab` and no emptiness past the ends.
    static func scroll(
        from offset: CGFloat, showing tab: ClosedRange<CGFloat>?, visible: CGFloat, content: CGFloat
    ) -> CGFloat {
        var offset = offset
        if let tab { offset = min(max(offset, tab.upperBound - visible), tab.lowerBound) }
        return max(0, min(offset, content - visible))
    }
}

struct HoverTiming {
    static let open = 0.20, close = 0.28
}
