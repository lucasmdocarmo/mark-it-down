import AppKit
import MarkITDownCore
import Network
import Synchronization
import WebKit

extension SelfTestSuite {
    /// Pictures, video, sound and links of a document, in a real web view. Everything that could make a sound is muted.
    static let media = SelfTestSuite(name: "media", timeout: 60) { context in
        let desk = try MediaDesk(context.supportDirectory)
        defer { desk.editor.window.close() }
        if let folder = ProcessInfo.processInfo.environment["PICTURES"] {
            try await takePictures(context, desk, into: URL(filePath: folder, directoryHint: .isDirectory))
            return
        }
        try await checkFormats(context, desk)
        try await checkMotion(context, desk)
        try await checkPlaying(context, desk, sounds)
        try await checkSizes(context, desk)
        try await checkZoom(context, desk)
        try await checkDrawings(context, desk)
        try await checkAbsent(context, desk)
        try await checkLinks(context, desk)
        try await checkPlace(context, desk)
        try await checkRelease(context, desk)
        try await checkRoom(context, desk)
        try await checkListening(context, desk)
        try await checkChanged(context, desk)
        try await checkWebMedia(context)
    }

    /// Plays video. Not in check.sh: only to be run when the owner agrees.
    static let playing = SelfTestSuite(name: "playing", timeout: 60) { context in
        let desk = try MediaDesk(context.supportDirectory)
        defer { desk.editor.window.close() }
        try await checkPlaying(context, desk, clips)
        try await checkLongVideo(context, desk)
    }
}

private let preview = ViewState(mode: .preview)

/// An open folder with the samples in `media`, a folder `Out` beside it, and an editor that shows documents in the first.
@MainActor private final class MediaDesk {
    let folder: URL, out: URL
    let editor: TestEditor
    private var count = 0
    private(set) var file: FileID?

    init(_ directory: URL, loadsWebMedia: Bool = false) throws {
        folder = directory.appending(path: "Open")
        out = directory.appending(path: "Out")
        if !FileManager.default.fileExists(atPath: folder.path) {
            for place in [folder, out] { try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true) }
            // check.sh runs the suites from the project's folder.
            try FileManager.default.copyItem(at: URL(filePath: "Fixtures/samples/media"), to: folder.appending(path: "media"))
        }
        editor = TestEditor(folder: folder, loadsWebMedia: loadsWebMedia)
    }

    /// Shows `text` as a document in the open folder, in the place of the one before.
    func show(_ text: String, kind: String = "markdown", view: ViewState = preview) async throws {
        if let file { try await editor.bridge.close(file) }
        count += 1
        let next = FileID(folder.appending(path: "doc\(count).md"))
        try await editor.open(next, TextMirror(try TextBuffer(data: Data(text.utf8))), kind: kind, view: view)
        file = next
    }

    /// What a click has sent to the app.
    var said: [String] {
        editor.messages.compactMap {
            switch $0 {
            case .link(_, let href): "link \(href)"
            case .askAccess(_, let path): "ask \(path)"
            default: nil
            }
        }
    }

    /// Opens nothing, whatever a document wants.
    func actions(ask: @escaping @MainActor (URL) async -> Bool) -> DocumentRequests.Actions {
        DocumentRequests.Actions(openOutside: { _ in }, openTab: { _, _ in }, openInItsProgram: { _ in }, showInFinder: { _ in },
                                 ask: ask, reportMissing: { _ in })
    }

    /// Runs a script that waits by itself: `until(test)` gives true once `test` does, or false after some seconds.
    func page(_ script: String, _ arguments: [String: Any] = [:]) async throws -> String {
        try await editor.page("""
            const all = (selector) => [...document.querySelectorAll('.cm-content ' + selector)];
            const sleep = (time) => new Promise((resolve) => setTimeout(resolve, time));
            const until = async (test, seconds = 5) => {
              for (const end = performance.now() + seconds * 1000; performance.now() < end; await sleep(10)) if (test()) return true;
              return false;
            };
            const settled = () => until(() => !all('img, video, audio').some((each) => each.matches('.mid-loading')
              || (each.matches('img') ? !each.src : !each.readyState)));
            """ + script, arguments)
    }
}

// MARK: - Formats

private let pictures = ["png", "jpg", "webp", "heic", "avif", "bmp", "ico", "svg"].map { "still.\($0)" }
    + ["gif", "apng", "webp", "svg"].map { "moving.\($0)" }
private let clips = ["clip.mp4", "clip.mov", "clip.webm"], sounds = ["tone.mp3", "tone.m4a", "tone.wav", "tone.flac"]

@MainActor private func checkFormats(_ context: SelfTestContext, _ desk: MediaDesk) async throws {
    try await desk.show(pictures.map { "![\($0)](media/\($0))" }.joined(separator: " "))
    let shown = try await desk.page("""
        await settled();
        return all('img.mid-picture').map((each) => each.alt + ' ' + (each.naturalWidth > 0)).join();
        """)
    context.check("every kind of picture shows", shown == pictures.map { "\($0) true" }.joined(separator: ","), shown)
}

/// The color in the middle of an element, as it is on screen.
@MainActor private func color(of selector: String, _ editor: TestEditor) async throws -> String {
    let place = try await editor.page("""
        const { left, top, width, height } = document.querySelector(selector).getBoundingClientRect();
        return [left + width / 2 - 2, top + height / 2 - 2].join(' ');
        """, ["selector": selector]).split(separator: " ").compactMap { Double($0) }
    let settings = WKSnapshotConfiguration()
    settings.rect = CGRect(x: place[0], y: place[1], width: 4, height: 4)
    let image = try await editor.view.takeSnapshot(configuration: settings)
    let color = NSBitmapImageRep(data: image.tiffRepresentation!)!.colorAt(x: 1, y: 1)!.usingColorSpace(.sRGB)!
    return color.redComponent > 0.5 ? "red" : color.blueComponent > 0.5 ? "blue" : "\(color)"
}

@MainActor private func checkMotion(_ context: SelfTestContext, _ desk: MediaDesk) async throws {
    for kind in ["gif", "apng", "webp", "svg"] {
        try await desk.show("![](media/moving.\(kind))")
        _ = try await desk.page("return String(await settled())")
        var seen: Set<String> = []
        let deadline = ContinuousClock.now + .seconds(3)
        while seen.count < 2, ContinuousClock.now < deadline { seen.insert(try await color(of: ".cm-content img", desk.editor)) }
        context.check("moving.\(kind) moves", seen == ["red", "blue"], "\(seen)")
    }
}

@MainActor private func checkPlaying(_ context: SelfTestContext, _ desk: MediaDesk, _ names: [String]) async throws {
    for name in names {
        try await desk.show("![](media/\(name))")
        let result = try await desk.page("""
            await until(() => all('video, audio')[0]?.readyState);
            const player = all('video, audio')[0];
            if (!player) return document.querySelector('.cm-content').innerText;
            player.muted = true;
            const began = [player.localName, player.controls, player.paused, Math.round(player.duration)];
            player.play().catch(() => {});
            const plays = await until(() => player.currentTime > 0.1);
            player.pause();
            player.currentTime = 1.5;
            const seeks = await until(() => !player.seeking && Math.abs(player.currentTime - 1.5) < 0.1);
            return [...began, plays, seeks, plays && seeks ? '' : [player.readyState, player.networkState, player.currentTime, player.error?.message, player.seeking]].join();
            """)
        context.check("\(name) plays and seeks", result == (name.hasPrefix("clip") ? "video" : "audio") + ",true,true,2,true,true,", result)
    }
}

/// Longer than what the app sends in one answer.
@MainActor private func checkLongVideo(_ context: SelfTestContext, _ desk: MediaDesk) async throws {
    let clip = desk.folder.appending(path: "long clip.mp4")
    try makeLongVideo(from: desk.folder.appending(path: "media/clip.mp4"), at: clip)
    let size = try clip.resourceValues(forKeys: [.fileSizeKey]).fileSize!
    context.check("the video is longer than one answer", size > 5 * 1024 * 1024, "\(size)")
    try await desk.show("<video src=\"long%20clip.mp4\" muted></video>")
    let result = try await desk.page("""
        await until(() => all('video')[0]?.readyState);
        const video = all('video')[0];
        video.play().catch(() => {});
        const ends = await until(() => video.ended, 6);
        video.currentTime = 0.5;
        const back = await until(() => !video.seeking && video.readyState >= 2 && Math.abs(video.currentTime - 0.5) < 0.1);
        return [video.muted, ends, back, video.error?.message].join();
        """)
    context.check("a video longer than one answer plays to its end and seeks", result == "true,true,true,", result)
}

/// The small clip with 6 MB of empty data and its index moved behind that, so that the player has to ask for a later
/// part. Nothing is ever encoded here: making a video in a test has crashed a Mac in the driver of its video encoder.
private func makeLongVideo(from small: URL, at file: URL) throws {
    var clip = try Data(contentsOf: small)
    guard let name = clip.range(of: Data("moov".utf8)) else { throw CocoaError(.fileReadCorruptFile) }
    let start = name.lowerBound - 4
    let length = clip[start..<name.lowerBound].reduce(0) { $0 << 8 | Int($1) }
    let index = clip[start..<start + length]
    // The old place becomes empty data, so that everything the index names stays where it was.
    clip.replaceSubrange(name, with: Data("free".utf8))
    let size = UInt32(6 * 1024 * 1024)
    withUnsafeBytes(of: size.bigEndian) { clip.append(contentsOf: $0) }
    clip.append(Data("free".utf8))
    clip.append(Data(count: Int(size) - 8))
    clip.append(index)
    try clip.write(to: file)
}

// MARK: - Pictures

@MainActor private func checkSizes(_ context: SelfTestContext, _ desk: MediaDesk) async throws {
    try await desk.show("![](media/wide.png)\n\n<img src=\"media/wide.png\" width=\"5000\">\n\n<img src=\"media/still.png\" height=\"40\">")
    let result = try await desk.page("""
        await settled();
        const { scrollWidth, clientWidth } = document.querySelector('.cm-scroller');
        const boxes = all('img').map((each) => each.getBoundingClientRect());
        return [scrollWidth <= clientWidth, boxes.length, boxes.every(({ width }) => width > 0 && width <= clientWidth),
          boxes[2].width + ' x ' + boxes[2].height].join();
        """)
    context.check("a picture never widens the page, and keeps its shape", result == "true,3,true,60 x 40", result)
}

@MainActor private func checkZoom(_ context: SelfTestContext, _ desk: MediaDesk) async throws {
    let picture = ".cm-content img.mid-picture", state = """
        const dialog = document.querySelector('dialog.mid-zoom');
        if (!dialog) return 'closed ' + (document.activeElement === document.querySelector('.cm-content img.mid-picture'));
        await until(() => dialog.querySelector('button').ariaLabel);
        const { width } = dialog.querySelector('img').getBoundingClientRect(), label = dialog.querySelector('button').ariaLabel;
        return [Math.round(width) === 3000 ? 'full' : width <= innerWidth ? 'fits' : width, label].join();
        """
    try await desk.show("![words](media/wide.png)")
    _ = try await desk.page("return String(await until(() => all('img.mid-picture').length))")
    try await desk.editor.click(picture)
    let first = try await desk.page(state)
    context.check("a click enlarges a picture to fit", first == "fits,Show in full size", first)
    try await desk.editor.click("dialog.mid-zoom button")
    let second = try await desk.page(state)
    context.check("another shows it in full size", second == "full,Close", second)
    desk.editor.press("\u{1b}", code: 53)
    let closed = try await desk.page("await until(() => !document.querySelector('dialog.mid-zoom'));" + state)
    context.check("Escape closes it", closed.hasPrefix("closed"), closed)

    _ = try await desk.page("document.querySelector('.cm-content img.mid-picture').focus(); return ''")
    desk.editor.press("\r", code: 36)
    let byKey = try await desk.page("await until(() => document.querySelector('dialog.mid-zoom'));" + state)
    context.check("Return enlarges it, too", byKey == "fits,Show in full size", byKey)
    desk.editor.press("\u{1b}", code: 53)
    let back = try await desk.page("await until(() => !document.querySelector('dialog.mid-zoom'));" + state)
    context.check("and Escape gives the focus back", back == "closed true", back)

    try await desk.editor.click(picture)
    try await desk.show("next")
    let next = try await desk.page("return String(document.querySelector('dialog.mid-zoom') === null)")
    context.check("another file closes it", next == "true", next)

    try await desk.show("[![](media/still.png)](other.md)")
    _ = try await desk.page("await settled(); return ''")
    try await desk.editor.click(".cm-content img")
    let link = try await desk.page("return String(document.querySelector('dialog.mid-zoom') === null)")
    context.check("a click on a picture in a link follows the link", link == "true" && desk.said == ["link other.md"], "\(link) \(desk.said)")
}

@MainActor private func checkDrawings(_ context: SelfTestContext, _ desk: MediaDesk) async throws {
    try FileManager.default.createSymbolicLink(at: desk.folder.appending(path: "photo.png"),
                                               withDestinationURL: desk.folder.appending(path: "media/still.svg"))
    let levels = (1...7).map { n in "<g id=\"a\(n)\">" + String(repeating: "<use href=\"#a\(n - 1)\"/>", count: 10) + "</g>" }.joined()
    try Data("<svg xmlns=\"http://www.w3.org/2000/svg\"><rect id=\"a0\" width=\"9\" height=\"9\"/>\(levels)</svg>".utf8)
        .write(to: desk.folder.appending(path: "bomb.svg"))
    try await desk.show("![a](media/still.svg)\n\n![b](photo.png)\n\n![c](bomb.svg)")
    let result = try await desk.page("""
        await settled();
        await until(() => all('.mid-absent').length);
        return [...all('img').map((each) => each.alt + ' ' + each.src.split(':')[0] + ' ' + each.matches('.mid-drawing')),
          ...all('.mid-absent').map((each) => each.innerText.replace(/\\s+/g, ' '))].join();
        """)
    context.check("drawings are looked through first, whatever their name", result == "a blob true,b blob true,c bomb.svg Can’t be shown Open", result)
}

// MARK: - What doesn't show

private let absent = "return all('.mid-absent').map((each) => each.innerText.replace(/\\s+/g, ' ').trim()).join('|')"

@MainActor private func checkAbsent(_ context: SelfTestContext, _ desk: MediaDesk) async throws {
    try FileManager.default.copyItem(at: desk.folder.appending(path: "media/still.png"), to: desk.out.appending(path: "far.png"))
    try await desk.show("![words](../Out/far.png)\n\n![](gone.png)\n\n![](file:///etc/hosts)")
    let notes = try await desk.page("await until(() => all('.mid-absent').length === 3);" + absent)
    context.check("what can't be shown says why",
                  notes == "words ../Out/far.png Outside this folder Show|gone.png Not found|Can’t be shown", notes)
    context.check("and the document itself asks nothing", desk.said.isEmpty, "\(desk.said)")
    _ = try await desk.page("all('.mid-absent button')[0].click(); await sleep(100); return ''")
    context.check("nor can a script", desk.said.isEmpty, "\(desk.said)")
    try await desk.editor.click(".mid-absent button")
    context.check("a click on Show asks the app", desk.said == ["ask ../Out/far.png"], "\(desk.said)")

    var asked: [String] = []
    for answer in [false, true] {
        let requests = DocumentRequests(files: desk.editor.files, actions: desk.actions { asked.append($0.lastPathComponent); return answer })
        let mayRetry = await requests.askAccess("../Out/far.png", document: desk.file!.url, folder: desk.folder)
        try await desk.editor.bridge.command("retryMedia")
        let shows = try await desk.page("return String(await until(() => all('img').some((each) => each.naturalWidth === 240), 1))")
        context.check(answer ? "after a yes it shows" : "after a no it doesn't", mayRetry == answer && shows == "\(answer)", "\(mayRetry) \(shows)")
    }
    context.check("the owner was asked about that file", asked == ["far.png", "far.png"], "\(asked)")
}

// MARK: - Links

@MainActor private func checkLinks(_ context: SelfTestContext, _ desk: MediaDesk) async throws {
    let lines = String(repeating: "line\n\n", count: 80)
    try await desk.show("[one](other%20file.md#part) [two](https://example.com/x) [three](#the-end)\n\n<a href=\"up.md\">four</a>\n\n\(lines)# The end\n\n\(lines)")
    // The editor draws a line anew when something else marks it.
    let link = ["one": "a[data-address^=other]", "two": "a[data-address^=https]", "three": "a[data-address='#the-end']", "four": "a[href='up.md']"]
    _ = try await desk.page("all('a').forEach((each) => each.click()); await sleep(100); document.querySelector('.cm-scroller').scrollTop = 0; await sleep(100); return ''")
    context.check("a script can't follow a link", desk.said.isEmpty, "\(desk.said)")
    for (words, href) in [("one", "other%20file.md#part"), ("two", "https://example.com/x"), ("four", "up.md")] {
        desk.editor.forgetMessages()
        try await desk.editor.click(".cm-content " + link[words]!)
        context.check("a click on \(href) goes to the app as it is written", desk.said == ["link \(href)"], "\(desk.said)")
    }
    desk.editor.forgetMessages()
    let shown = try await desk.page("""
        const line = document.querySelector('.mid-address'), link = all('a').find((each) => each.innerText === 'one');
        link.focus();
        const shown = line.hidden ? '' : line.innerText;
        link.blur();
        return shown + ' ' + line.hidden;
        """)
    context.check("the focused link shows its address", shown == "other file.md#part true", shown)
    try await desk.editor.click(".cm-content " + link["three"]!)
    let place = try await desk.page("""
        await sleep(200);
        const heading = all('.cm-line, h1').find((each) => each.innerText === 'The end');
        return String(Math.round(heading?.getBoundingClientRect().top - document.querySelector('.cm-scroller').getBoundingClientRect().top));
        """)
    // Above the letters of a heading is some space.
    context.check("an anchor jumps and stays in the page", abs(Double(place) ?? 999) < 20 && desk.said.isEmpty,
                  "\(place) \(desk.said)")
}

// MARK: - Coming and going

@MainActor private func checkPlace(_ context: SelfTestContext, _ desk: MediaDesk) async throws {
    let text = (0..<60).map { "![](media/still.png?\($0))\n\nline \($0)\n" }.joined(separator: "\n")
    try await desk.show(text, view: ViewState(mode: .preview, topLine: 122))
    let first = try await desk.page("""
        await settled();
        await sleep(300);
        return all('.cm-line').find((each) => each.getBoundingClientRect().bottom > 5)?.innerText + ' ' + all('img').filter((each) => each.src).length;
        """)
    let place = try await desk.editor.bridge.view(desk.file!)
    context.check("pictures that load late keep the reading place", abs(place.topLine - 122) <= 1, "\(place) \(first)")
}

@MainActor private func checkRelease(_ context: SelfTestContext, _ desk: MediaDesk) async throws {
    try await desk.show("![](media/moving.gif)\n\n![](media/still.svg)\n\n<audio src=\"media/tone.mp3\" autoplay></audio>")
    let quiet = try await desk.page("""
        await until(() => all('audio')[0]?.readyState && all('img').every((each) => each.naturalWidth));
        window.kept = all('img, audio');
        const [sound] = all('audio');
        await sleep(100);
        const { paused, autoplay } = sound;
        sound.muted = true;
        sound.play().catch(() => {});
        await until(() => sound.currentTime > 0);
        return [kept.length, paused, autoplay].join();
        """)
    context.check("nothing makes a sound by itself", quiet == "3,true,false", quiet)
    try await desk.show("next")
    let left = try await desk.page("return kept.map((each) => each.hasAttribute('src') + ' ' + (each.paused ?? '')).join()")
    context.check("a file that isn't shown gives everything back and is silent", left == "false ,false ,false true", left)
}

/// With little room, so that nothing large has to be drawn.
@MainActor private func checkRoom(_ context: SelfTestContext, _ desk: MediaDesk) async throws {
    _ = try await desk.page("window.mostPixels = 100_000; return ''")
    let state = "return [all('img').filter((each) => each.naturalWidth).length, all('.mid-absent').map((each) => each.innerText.replace(/\\s+/g, ' ').trim())].join('|')"
    let picture = "![](media/still.png)\n\n", lines = String(repeating: "line\n\n", count: 24)
    try await desk.show(picture + picture + lines + picture + String(repeating: "line\n\n", count: 80))
    let first = try await desk.page("await until(() => all('.mid-absent').length);" + state)
    context.check("pictures beyond what there is room for say so", first == "2|media/still.png Too many large pictures here Open", first)
    let later = try await desk.page("""
        const note = document.querySelector('.mid-absent'), scroller = document.querySelector('.cm-scroller');
        window.noteSize = note.getBoundingClientRect().height;
        scroller.scrollTop += note.getBoundingClientRect().top;
        await until(() => !all('.mid-absent').length && all('img').some((each) => each.naturalWidth));
        await sleep(200);
        return [all('.mid-absent').length, all('img').filter((each) => each.naturalWidth).length > 0, noteSize].join();
        """)
    let now = try await desk.page("""
        const scroller = document.querySelector('.cm-scroller');
        return JSON.stringify([scroller.clientHeight, scroller.scrollTop, scroller.scrollHeight, all('.mid-block').map((each) => [Math.round(each.getBoundingClientRect().top), Math.round(each.getBoundingClientRect().height), each.innerText.slice(0, 40), each.querySelector('img')?.naturalWidth ?? -1])]);
        """)
    context.check("and show once there is room, without moving the text", later == "0,true,160", "\(later) \(now)")
    try await desk.show("<video src=\"media/tone.mp3\" poster=\"media/wide.png\" controls></video>\n\n<video src=\"media/tone.wav\" poster=\"media/still.png\" controls></video>")
    let posters = try await desk.page("await until(() => all('video')[1]?.poster); await sleep(200); return all('video').map((each) => Boolean(each.poster)).join()")
    context.check("a video's still picture is counted, too", posters == "false,true", posters)
    _ = try await desk.page("delete window.mostPixels; return ''")
}

@MainActor private func checkListening(_ context: SelfTestContext, _ desk: MediaDesk) async throws {
    let lines = String(repeating: "line\n\n", count: 300), sound = "cursor\n\n<audio src=\"media/tone.mp3\" controls></audio>\n\n"
    // The editor keeps the line with the cursor drawn, wherever the text is scrolled to. That is the first.
    func listen() async throws -> String {
        try await desk.show(sound + lines)
        return try await desk.page("""
            await until(() => all('audio')[0]?.readyState);
            const [sound] = all('audio');
            Object.assign(window, { sound });
            sound.volume = 0;
            sound.loop = true;
            await sound.play();
            await until(() => sound.currentTime > 0);
            const scroller = document.querySelector('.cm-scroller');
            scroller.scrollTop = 5000;
            await until(() => !sound.closest('.cm-content'));
            const before = sound.currentTime;
            await sleep(200);
            return [sound.closest('.cm-content') === null, sound.paused, sound.currentTime !== before].join();
            """)
    }
    let away = try await listen()
    context.check("a sound goes on while the text is scrolled", away == "true,false,true", away)
    let back = try await desk.page("""
        document.querySelector('.cm-scroller').scrollTop = 0;
        await until(() => all('audio').length);
        return [all('audio')[0] === sound, sound.paused].join();
        """)
    context.check("and is in its place again on the way back", back == "true,false", back)
    let paused = try await desk.page("""
        sound.pause();
        const time = sound.currentTime, scroller = document.querySelector('.cm-scroller');
        scroller.scrollTop = 5000;
        await until(() => !sound.closest('.cm-content'));
        scroller.scrollTop = 0;
        await until(() => all('audio')[0]?.readyState && all('audio')[0].currentTime);
        const [now] = all('audio');
        return [now !== sound, now.paused, Math.abs(now.currentTime - time) < 0.1].join();
        """)
    context.check("one that is paused remembers how far it was", paused == "true,true,true", paused)
    _ = try await listen()
    try await desk.show("next")
    let next = try await desk.page("return [sound.paused, sound.hasAttribute('src'), document.querySelectorAll('audio').length].join()")
    context.check("and nothing goes on in another file", next == "true,false,0", next)
}

@MainActor private func checkChanged(_ context: SelfTestContext, _ desk: MediaDesk) async throws {
    let media = desk.folder.appending(path: "media"), plot = desk.folder.appending(path: "plot.png")
    try FileManager.default.copyItem(at: media.appending(path: "still.png"), to: plot)
    try await desk.show("![](plot.png)\n\n![](media/still.jpg)\n\n![](later.png)")
    _ = try await desk.page("""
        await until(() => all('img').length === 2 && all('img').every((each) => each.naturalWidth) && all('.mid-absent').length);
        window.before = [all('img')[1].src, all('.mid-absent')[0]];
        return '';
        """)
    try await desk.editor.bridge.command("retryMedia")
    let same = try await desk.page("await sleep(300); return [all('img')[0].naturalWidth, all('img')[1].src === before[0], all('.mid-absent')[0] === before[1]].join()")
    context.check("what is the same on disk stays as it is", same == "240,true,true", same)
    try Data(contentsOf: media.appending(path: "wide.png")).write(to: plot, options: .atomic)
    try FileManager.default.copyItem(at: media.appending(path: "still.png"), to: desk.folder.appending(path: "later.png"))
    try await desk.editor.bridge.command("retryMedia")
    let changed = try await desk.page("""
        await until(() => all('img').length === 3 && all('img')[0].naturalWidth === 3000 && all('img')[2].naturalWidth);
        return [...all('img').map((each) => each.naturalWidth), all('img')[1].src === before[0]].join();
        """)
    context.check("what has changed shows as it is now", changed == "3000,240,240,true", changed)
}

// MARK: - The web

/// Counts who knocks, on this Mac only, and lets nobody in.
private final class Door: Sendable {
    private let listener: NWListener
    private let knocks = Mutex(0)
    var count: Int { knocks.withLock(\.self) }

    init() async throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] connection in
            self?.knocks.withLock { $0 += 1 }
            connection.cancel()
        }
        await withCheckedContinuation { (ready: CheckedContinuation<Void, Never>) in
            let isWaiting = Mutex(true)
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready, .failed, .cancelled:
                    if isWaiting.withLock({ defer { $0 = false }; return $0 }) { ready.resume() }
                default: break
                }
            }
            listener.start(queue: .global())
        }
    }

    var address: String { "https://127.0.0.1:\(listener.port?.rawValue ?? 0)" }
    func close() { listener.cancel() }
}

@MainActor private func checkWebMedia(_ context: SelfTestContext) async throws {
    for isOn in [false, true] {
        let door = try await Door(), desk = try MediaDesk(context.supportDirectory, loadsWebMedia: isOn)
        defer {
            door.close()
            desk.editor.window.close()
        }
        try await desk.show("![words](\(door.address)/a.png)\n\n![](\(door.address)/b.svg)")
        let notes = try await desk.page("await until(() => all('.mid-absent').length === 2); await sleep(200);" + absent)
        let reasons = isOn ? ["Can’t be loaded", "Can’t be loaded"] : ["Not loaded", "Not loaded"]
        context.check(isOn ? "on, pictures are asked for on the web" : "with Load Web Media off nothing is asked for",
                      isOn ? door.count > 0 : door.count == 0, "\(door.count)")
        context.check("and both say why they don't show (\(isOn ? "on" : "off"))",
                      notes == "words \(door.address)/a.png \(reasons[0]) Open in Browser|\(door.address)/b.svg \(reasons[1]) Open in Browser", notes)
        desk.editor.forgetMessages()
        try await desk.editor.click(".mid-absent button")
        context.check("the button only tells the app (\(isOn ? "on" : "off"))", desk.said == ["link \(door.address)/a.png"], "\(desk.said)")
    }
}

// MARK: - For looking at

/// PICTURES=folder on the command line.
@MainActor private func takePictures(_ context: SelfTestContext, _ desk: MediaDesk, into folder: URL) async throws {
    try Data().write(to: desk.out.appending(path: "harbor.png"))
    try await desk.show("""
        # Pictures and links

        A [link](other.md) and a picture: ![small](media/still.png) in a line.

        ![](media/wide.png)

        ![](media/still.svg)

        ![A photo of the harbor](../Out/harbor.png)

        ![](gone.png)

        ![](https://example.com/picture.png)

        <audio src="media/tone.mp3"></audio>
        """)
    for width in [1100, 420] {
        for look in [NSAppearance.Name.aqua, .darkAqua] {
            desk.editor.window.appearance = NSAppearance(named: look)
            desk.editor.window.setContentSize(NSSize(width: width, height: 900))
            _ = try await desk.page("await settled(); await sleep(300); document.querySelector('.cm-scroller').scrollTop = 0; return ''")
            func save(_ name: String) async throws {
                let image = try await desk.editor.view.takeSnapshot(configuration: nil)
                let file = "media-\(name)-\(width)-\(look == .aqua ? "light" : "dark").png"
                try NSBitmapImageRep(data: image.tiffRepresentation!)!.representation(using: .png, properties: [:])!
                    .write(to: folder.appending(path: file))
            }
            try await save("page")
            try await desk.editor.click(".cm-content img.mid-picture")
            try await save("zoom")
            desk.editor.press("\u{1b}", code: 53)
            _ = try await desk.page("return String(await until(() => !document.querySelector('dialog.mid-zoom')))")
        }
    }
    context.check("pictures saved", true)
}
