import AppKit
import MarkITDownCore

extension SelfTestSuite {
    /// Draws the pictures of README.md from files made up here. Not in check.sh: only for when the look has changed.
    static let readme = SelfTestSuite(name: "readme", timeout: 60) { context in
        let desk = try TestDesk(in: context.supportDirectory, name: "readme", markdownOpensIn: .preview)
        let pictures = context.supportDirectory.appending(path: "pictures")
        for folder in [pictures, desk.file("Trail Notes/days").url] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        for (name, text) in trailNotes { try desk.write(text, to: "Trail Notes/\(name)") }
        try hills().write(to: desk.file("Trail Notes/hills.png").url)

        let notes = desk.file("Trail Notes")
        let window = desk.window(notes, frame: NSRect(x: 60, y: 60, width: 1200, height: 760))
        window.container.reducesMotion = { true }
        window.sidebar.tree.show(notes, options: desk.app.session.preferences.listing, expanded: ["days"])
        @MainActor func open(_ name: String, _ mode: ViewMode = .preview) async {
            await desk.open("Trail Notes/\(name)", in: window)
            window.setMode(mode)
        }
        @MainActor func save(_ name: String, _ theme: Theme, prepare: () -> Void = {}) async throws {
            theme.use()
            // For pictures, diagrams and formulas to be drawn.
            try await Task.sleep(for: .seconds(2))
            prepare()
            let picture = try await desk.picture(window).representation(using: .png, properties: [:])
            try picture?.write(to: pictures.appending(path: "\(name).png"))
            context.check("\(name) is drawn", picture != nil)
        }

        for name in ["packing.md", "days/day-1.md", "days/day-2.md", "days/day-3.md", "pace.py", "plan.md", "Trail.md"] { await open(name) }
        for name in ["day-2.md", "day-3.md"] {
            window.bar.onAction(.pile(item: desk.tab("Trail Notes/days/\(name)", in: window),
                                      onto: desk.tab("Trail Notes/days/day-1.md", in: window)))
        }
        window.bar.onAction(.namePile(desk.tab("Trail Notes/days/day-1.md", in: window), "Days"))
        await open("Trail.md")
        try await save("preview", .light)
        await open("Trail.md", .contents)
        try await save("contents", .light)
        await open("days/day-2.md")
        try await save("piles", .dark) { window.showPile(nil) }
        window.bar.closeList()
        await open("plan.md")
        try await save("darker", .darker)

        window.window?.setFrame(NSRect(x: 60, y: 60, width: 1500, height: 760), display: true)
        desk.app.split(window.id, into: 3)
        for (i, name) in [(1, "plan.md"), (2, "pace.py")] {
            let pane = window.panes.panes[i]
            desk.app.receive(.item(window: window.id, desk.tab("Trail Notes/\(name)", in: window)), at: .between(before: nil), in: pane.id)
            _ = await desk.until { pane.fileInPage == desk.file("Trail Notes/\(name)") }
        }
        await open("Trail.md")
        try await save("split", .light)
        Theme.system.use()
        await desk.close()
    }
}

private let trailNotes = [
    "Trail.md": """
        # Three days in the hills

        A short walk with **two huts**, one lake and a lot of stairs.

        ![](hills.png)

        | Day | From | To | Distance |
        |---|---|---|--:|
        | 1 | Station | Lower hut | 11 km |
        | 2 | Lower hut | Lake | 14 km |
        | 3 | Lake | Station | 9 km |

        > [!TIP]
        > Start early on day 2. The ridge has no shade.

        ## Before leaving

        - [x] Book the huts
        - [x] Download the map
        - [ ] Buy gas for the stove

        ## How long it takes

        One hour for every 5 km, and one more for every 600 m up:

        $$t = \\frac{d}{5} + \\frac{h}{600}$$

        """,
    "plan.md": """
        # Plan

        What decides where we sleep on day 2:

        ```mermaid
        graph TD
          A[Lower hut] --> B{Rain?}
          B -->|No| C[Over the ridge]
          B -->|Yes| D[Through the valley]
          C --> E[Lake]
          D --> E
        ```

        The valley is longer, but it has *trees*.

        """,
    "packing.md": "# Packing\n\n- Tent\n- Stove\n- Rain jacket\n",
    "days/day-1.md": "# Day 1\n\nEleven kilometres, mostly flat.\n",
    "days/day-2.md": """
        # Day 2

        The long one. Up to the ridge before ten, then down to the lake.

        1. Fill the bottles at the hut
        2. Take the path on the **left** after the bridge
        3. Lunch at the cairn

        > The view from the cairn is worth every step.

        """,
    "days/day-3.md": "# Day 3\n\nDownhill, and home.\n",
    "pace.py": """
        # How long a walk takes.

        def hours(km: float, up: float) -> float:
            \"\"\"An hour per 5 km, one per 600 m up.\"\"\"
            return km / 5 + up / 600


        days = {
            "one": (11, 250),
            "two": (14, 900),
            "three": (9, 100),
        }

        for day, (km, up) in days.items():
            print(f"{day}: {hours(km, up):.1f} h")

        """,
]

/// Three rows of hills at sunrise.
@MainActor private func hills() -> Data {
    let size = NSSize(width: 1400, height: 420)
    let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height), bitsPerSample: 8,
                                 samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0,
                                 bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: image)
    func color(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat) -> NSColor { NSColor(deviceRed: red, green: green, blue: blue, alpha: 1) }
    NSGradient(starting: color(0.99, 0.80, 0.58), ending: color(0.45, 0.62, 0.85))!.draw(in: NSRect(origin: .zero, size: size), angle: 90)
    color(1, 0.95, 0.80).setFill()
    NSBezierPath(ovalIn: NSRect(x: 980, y: 210, width: 90, height: 90)).fill()
    for (base, height, wave, fill) in [
        (190.0, 60.0, 190.0, color(0.55, 0.60, 0.76)), (120, 50, 140, color(0.34, 0.44, 0.60)), (50, 40, 230, color(0.16, 0.27, 0.36)),
    ] {
        let path = NSBezierPath()
        path.move(to: .zero)
        for x in stride(from: 0.0, through: size.width, by: 4) {
            path.line(to: NSPoint(x: x, y: base + height * sin(x / wave) + height / 3 * sin(x / wave * 2.7 + base)))
        }
        path.line(to: NSPoint(x: size.width, y: 0))
        fill.setFill()
        path.fill()
    }
    return image.representation(using: .png, properties: [:])!
}
