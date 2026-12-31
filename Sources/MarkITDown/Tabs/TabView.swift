import AppKit
import MarkITDownCore

/// Tells a click from a drag, for tabs and for rows of the list.
class PressableView: NSView {
    private var press: NSEvent?

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    func clicked(from start: NSPoint, to end: NSPoint, count: Int) {}
    func middleClicked() {}
    func dragged(from event: NSEvent) {}
    /// False for a place that only takes clicks.
    func canDrag(from point: NSPoint) -> Bool { true }

    func location(of event: NSEvent) -> NSPoint { convert(event.locationInWindow, from: nil) }

    override func mouseDown(with event: NSEvent) {
        press = event
    }

    override func mouseDragged(with event: NSEvent) {
        guard let press, canDrag(from: location(of: press)) else { return }
        let start = press.locationInWindow, now = event.locationInWindow
        guard hypot(now.x - start.x, now.y - start.y) > 4 else { return }
        self.press = nil
        dragged(from: press)
    }

    override func mouseUp(with event: NSEvent) {
        guard let press else { return }
        self.press = nil
        let end = location(of: event)
        if bounds.contains(end) { clicked(from: location(of: press), to: end, count: event.clickCount) }
    }

    // Without this the press goes up to the window, and the release never comes here.
    override func otherMouseDown(with event: NSEvent) {}

    override func otherMouseUp(with event: NSEvent) {
        if event.buttonNumber == 2, bounds.contains(location(of: event)) { middleClicked() }
    }
}

/// One tab. It is as tall as the bar; the tab itself starts at `top`, and a pile's edges show above it.
final class TabView: PressableView {
    static let top: CGFloat = 10
    private static let padding: CGFloat = 9, slot: CGFloat = 16, end: CGFloat = 5

    private(set) var item: TabItem
    private var title = (name: "", detail: String?.none)
    private var isActive = false
    private var isChanged = false
    private(set) var naturalWidth: CGFloat = 0
    /// What the folder's name keeps when it tells this file from another of the same name: about four letters.
    private var folderKeeps: CGFloat?
    /// Enough for the name, and for the folder only as far as it has to show.
    private(set) var nameWidth: CGFloat = 0
    var isDropTarget = false { didSet { needsDisplay = true } }
    var isHovered = false { didSet { if isHovered != oldValue { needsDisplay = true } } }
    private var hoverArea: NSTrackingArea?
    private unowned let bar: TabBarView

    init(_ item: TabItem, in bar: TabBarView) {
        self.item = item
        self.bar = bar
        super.init(frame: .zero)
        setAccessibilityElement(true)
    }

    required init?(coder: NSCoder) { fatalError("not from a nib") }

    func show(_ item: TabItem, in strip: TabStrip, changed: Set<FileID>) {
        self.item = item
        isActive = strip.active == item.id
        isChanged = item.files.contains(where: changed.contains)
        let label = strip.label(for: item.front)
        let detail = [label.folder, item.pileName].compactMap { $0?.onOneLine }
        title = (label.name.onOneLine, detail.isEmpty ? nil : detail.joined(separator: " · "))
        toolTip = item.front.path
        // Measured as if active, so that selecting a tab doesn't move the others.
        folderKeeps = label.folder.map { folder in
            let short = folder.count > 4 ? folder.prefix(4) + "…" : folder[...]
            return ceil(detailLine(String(short)).size().width)
        }
        let name = textStart + ceil(nameText(.medium).size().width) + trailingWidth
        nameWidth = name + (folderKeeps.map { $0 + TabLayout.textGap } ?? 0)
        naturalWidth = min(name + (detailText.map { ceil($0.size().width) + TabLayout.textGap } ?? 0), TabLayout.maximum)
        describe(position: strip.items.firstIndex { $0.id == item.id }! + 1, of: strip.items.count)
        needsDisplay = true
    }

    private func describe(position: Int, of count: Int) {
        var parts = [title.name]
        if let detail = title.detail { parts.append(detail) }
        if item.isPile { parts.append("pile of \(item.files.count) files") }
        parts.append("tab \(position) of \(count)")
        if isChanged { parts.append("changed") }
        if item.isPinned { parts.append("pinned") }
        setAccessibilityLabel(parts.joined(separator: ", "))
        setAccessibilityRole(item.isPile ? .popUpButton : .radioButton)
        setAccessibilitySubrole(item.isPile ? nil : .tabButtonSubrole)
        setAccessibilityValue(item.isPile ? title.name as Any : isActive)
        setAccessibilitySelected(isActive)
        setAccessibilityCustomActions([NSAccessibilityCustomAction(name: item.isPile ? "Close Pile" : "Close") { [weak self] in
            self?.middleClicked()
            return true
        }])
    }

    // MARK: Events

    /// The space above the tabs moves the window, also when tabs fill the whole bar.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let superview else { return nil }
        return body.contains(convert(point, from: superview)) ? self : nil
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        // Only our own: the tooltip has an area here, too.
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: body, options: [.mouseEnteredAndExited, .activeInActiveApp], owner: self)
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        bar.pointerEntered(item)
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        bar.pointerLeft(item)
    }

    override func clicked(from start: NSPoint, to end: NSPoint, count: Int) {
        bar.closeList()
        if !item.isPile, closeRect.contains(start) {
            if closeRect.contains(end) { bar.onAction(.close(item.front)) }
        } else if count == 2, item.isTemporary {
            bar.onAction(.makePermanent(item.front))
        } else {
            bar.onAction(.select(item.id))
        }
    }

    override func middleClicked() {
        bar.onAction(item.isPile ? .closePile(item.id) : .close(item.front))
    }

    override func canDrag(from point: NSPoint) -> Bool { item.isPile || !closeRect.contains(point) }

    override func dragged(from event: NSEvent) {
        isHovered = false
        bar.startDrag(.item(window: bar.windowID, item.id), from: self, event: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        bar.closeList()
        return bar.menu(for: item)
    }

    override func accessibilityPerformPress() -> Bool {
        if item.isPile { bar.openList(of: item, byKeyboard: true) } else { bar.onAction(.select(item.id)) }
        return true
    }

    override func accessibilityPerformShowMenu() -> Bool {
        bar.closeList()
        return bar.menu(for: item).popUp(positioning: nil, at: NSPoint(x: 0, y: bounds.maxY), in: self)
    }

    // MARK: Drawing

    var body: NSRect { NSRect(x: 0, y: Self.top, width: bounds.width, height: bounds.height - Self.top) }

    private var closeRect: NSRect {
        NSRect(x: bounds.maxX - Self.end - Self.slot, y: body.midY - Self.slot / 2, width: Self.slot, height: Self.slot)
    }

    private var textStart: CGFloat { Self.padding + (item.isPinned ? 15 : 0) }

    private var trailingWidth: CGFloat {
        4 + (isChanged ? 10 : 0) + (item.isPile ? badgeWidth : Self.slot) + Self.end
    }

    private var badgeWidth: CGFloat { ceil(badgeText.size().width) + 15 }

    /// Between the color of the bar and that of the page.
    private func fill(_ share: CGFloat) -> NSColor { .page.withAlphaComponent(share) }

    private func nameText(_ weight: NSFont.Weight) -> NSAttributedString {
        var font = NSFont.systemFont(ofSize: 13, weight: weight)
        if item.isTemporary { font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) }
        return .line(title.name, font: font, color: isActive ? .labelColor : .secondaryLabelColor)
    }

    private var detailText: NSAttributedString? {
        title.detail.map(detailLine)
    }

    private func detailLine(_ text: String) -> NSAttributedString {
        .line(text, font: .systemFont(ofSize: 11), color: .secondaryLabelColor, cut: folderKeeps == nil ? .byTruncatingMiddle : .byTruncatingTail)
    }

    private var badgeText: NSAttributedString {
        .line("\(item.files.count)", font: .monospacedDigitSystemFont(ofSize: 11, weight: .regular),
              color: isActive ? .labelColor : .secondaryLabelColor)
    }

    override func draw(_ dirtyRect: NSRect) {
        let hairline = self.hairline
        if item.isPile {
            for (inset, y) in [(CGFloat(10), CGFloat(4)), (5, 7)] {
                let edge = NSRect(x: inset, y: y, width: bounds.width - 2 * inset, height: 8)
                drawTab(edge, radius: 5, fill: fill(0.45), stroke: bar.edgeColor, line: hairline)
            }
        }
        // The bar's lower line shows through the others. The active tab covers it and so runs into the page.
        drawTab(body, radius: 8, fill: fill(isActive ? 1 : isHovered ? 0.75 : 0.45), stroke: bar.edgeColor, line: hairline)
        if isDropTarget {
            drawTab(body.insetBy(dx: 1, dy: 1), radius: 7, fill: .controlAccentColor.withAlphaComponent(0.18),
                    stroke: .controlAccentColor, line: 2, closed: true)
        }

        if item.isPinned { drawSymbol("pin.fill", in: NSRect(x: Self.padding, y: body.midY - 6, width: 11, height: 12), size: 9) }

        var right = bounds.maxX - Self.end
        if item.isPile {
            let size = badgeText.size()
            let badge = NSRect(x: right - badgeWidth, y: body.midY - 8, width: badgeWidth, height: 16)
            NSColor.quaternarySystemFill.setFill()
            NSBezierPath(roundedRect: badge, xRadius: 8, yRadius: 8).fill()
            drawSymbol("chevron.down", in: NSRect(x: badge.minX + 3, y: badge.minY, width: 8, height: 16), size: 7)
            badgeText.draw(at: NSPoint(x: badge.minX + 11, y: badge.midY - size.height / 2))
            right = badge.minX
        } else if isHovered || isActive {
            drawSymbol("xmark", in: closeRect, size: 9)
            right = closeRect.minX
        }
        if isChanged {
            drawDot(at: NSPoint(x: right - 6, y: body.midY))
            right -= 10
        }

        drawLine(nameText(isActive ? .medium : .regular), detail: detailText,
                 in: NSRect(x: textStart, y: body.minY, width: right - 4 - textStart, height: body.height)) {
            TabLayout.texts(name: $0, detail: $1, room: $2, keeping: folderKeeps)
        }
    }

    private func drawTab(_ rect: NSRect, radius: CGFloat, fill: NSColor, stroke: NSColor, line: CGFloat, closed: Bool = false) {
        // Strokes are centered on the path, so half a line further in they stay inside.
        let r = rect.insetBy(dx: line / 2, dy: line / 2)
        let path = NSBezierPath()
        let bottom = closed ? r.maxY : rect.maxY
        path.move(to: NSPoint(x: r.minX, y: bottom))
        path.appendArc(from: NSPoint(x: r.minX, y: r.minY), to: NSPoint(x: r.midX, y: r.minY), radius: radius)
        path.appendArc(from: NSPoint(x: r.maxX, y: r.minY), to: NSPoint(x: r.maxX, y: bottom), radius: radius)
        path.line(to: NSPoint(x: r.maxX, y: bottom))
        if closed { path.close() }
        path.lineWidth = line
        fill.setFill()
        path.fill()
        stroke.setStroke()
        path.stroke()
    }
}

// MARK: Shared look

class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

extension NSAttributedString {
    static func line(
        _ text: String, font: NSFont, color: NSColor, cut: NSLineBreakMode = .byTruncatingMiddle
    ) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = cut
        style.allowsDefaultTighteningForTruncation = true
        return NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: style])
    }
}

extension String {
    /// File names may hold line breaks and other control characters, which would push the name out of its line.
    var onOneLine: String {
        String(String.UnicodeScalarView(unicodeScalars.map { scalar in
            switch scalar.properties.generalCategory {
            case .control, .lineSeparator, .paragraphSeparator: "\u{FFFD}"
            default: scalar
            }
        }))
    }
}

extension NSView {
    /// The thinnest line this screen draws.
    var hairline: CGFloat { 1 / (window?.backingScaleFactor ?? 2) }

    /// What the view looks like now, for carrying along in a drag.
    var picture: NSImage {
        let image = NSImage(size: bounds.size)
        if let bitmap = bitmapImageRepForCachingDisplay(in: bounds) {
            cacheDisplay(in: bounds, to: bitmap)
            image.addRepresentation(bitmap)
        }
        return image
    }

    func drawSymbol(_ name: String, in rect: NSRect, size: CGFloat, color: NSColor = .secondaryLabelColor) {
        let look = NSImage.SymbolConfiguration(pointSize: size, weight: .medium).applying(.init(paletteColors: [color]))
        guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(look)
        else { return }
        let origin = NSPoint(x: rect.midX - image.size.width / 2, y: rect.midY - image.size.height / 2)
        image.draw(in: NSRect(origin: origin, size: image.size), from: .zero, operation: .sourceOver, fraction: 1,
                   respectFlipped: true, hints: nil)
    }

    func drawDot(at center: NSPoint) {
        NSColor.secondaryLabelColor.setFill()
        NSBezierPath(ovalIn: NSRect(x: center.x - 3, y: center.y - 3, width: 6, height: 6)).fill()
    }

    /// The name, then the detail, each as wide as `share` says.
    func drawLine(_ name: NSAttributedString, detail: NSAttributedString?, in rect: NSRect,
                  share: (_ name: CGFloat, _ detail: CGFloat, _ room: CGFloat) -> TabLayout.Texts) {
        let widths = detail.map { share(ceil(name.size().width), ceil($0.size().width), rect.width) }
            ?? TabLayout.Texts(name: min(ceil(name.size().width), rect.width), detail: nil)
        if let detail, let width = widths.detail {
            let height = detail.size().height
            detail.draw(in: NSRect(x: rect.minX + widths.name + TabLayout.textGap, y: rect.midY - height / 2 + 0.5,
                                   width: width, height: height))
        }
        let height = name.size().height
        name.draw(in: NSRect(x: rect.minX, y: rect.midY - height / 2, width: widths.name, height: height))
    }
}
