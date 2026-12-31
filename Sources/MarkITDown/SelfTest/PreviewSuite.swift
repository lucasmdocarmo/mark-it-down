import AppKit
import MarkITDownCore
import WebKit

extension SelfTestSuite {
    /// Preview in a real web view: what it shows, what it leaves alone, and that nothing in a document gets out of it.
    static let preview = SelfTestSuite(name: "preview", timeout: 60) { context in
        let editor = TestEditor()
        defer { editor.window.close() }
        if let folder = ProcessInfo.processInfo.environment["PICTURES"] {
            try await takePictures(context, editor, into: URL(filePath: folder, directoryHint: .isDirectory))
            return
        }
        try await checkSigns(context, editor)
        try await checkLocked(context, editor)
        try await checkTasks(context, editor)
        try await checkEarlyClick(context, editor)
        try await checkNothingLost(context, editor)
        try await checkDetails(context, editor)
        try await checkDrawings(context, editor)
        try await checkLooks(context, editor)
        try await checkPlace(context, editor)
        try await checkHeights(context, editor)
        try await checkChanges(context, editor)
        try await checkAnchors(context, editor)
        try await checkCopying(context, editor)
        try await checkKinds(context, editor)
        try await checkWidth(context, editor)
        try await checkHostile(context, editor)
        try await checkLargeFiles(context, editor)
    }
}

private let preview = ViewState(mode: .preview)

/// The text on screen, as a reader sees it.
private let shownText = "return document.querySelector('.cm-content').innerText"

@MainActor private func checkSigns(_ context: SelfTestContext, _ editor: TestEditor) async throws {
    _ = try await editor.open("""
        ## A *heading* ##

        **Bold**, ~~gone~~ and `code`, [a link](https://example.com/address), :smile: and \\*stars\\*.

        - one
          1. [x] two

        > quoted

        Under
        =====

        | a | b |
        |---|---|
        | **c** | [d](https://example.com/address) |

        [ref]: https://example.com/address
        """, kind: "markdown", view: preview)
    let text = try await editor.page(shownText)
    let signs = ["**", "~~", "#", "`", "](", "example.com", ":smile:", "\\", "- ", "[x]", ">", "==", "|", "ref"].filter(text.contains)
    context.check("no sign of Markdown is visible", signs.isEmpty, "\(signs) in \(text)")
    let words = ["A heading", "Bold, gone and code, a link, 😄 and *stars*.", "one", "two", "quoted", "Under", "a\tb", "c\td"]
        .filter { !text.contains($0) }
    context.check("all words are", words.isEmpty, "\(words) not in \(text)")
}

@MainActor private func checkLocked(_ context: SelfTestContext, _ editor: TestEditor) async throws {
    let source = "# One\n\ntwo **three**\n\n| a |\n|---|\n"
    let (file, mirror) = try await editor.open(source, kind: "markdown", view: preview)
    editor.type("x")
    editor.press("\r", code: 36)
    editor.press("\t", code: 48)
    editor.press("\u{7F}", code: 51)
    try await editor.page(pasteScript, ["text": "pasted"])
    let version = try await editor.settled(file)
    context.check("typing is refused", version == 0 && mirror.buffer.text == source, mirror.buffer.text.debugDescription)
    let isReadOnly = try await editor.bridge.view(file).readOnly
    context.check("the file isn't read-only for that", !isReadOnly)

    // What was typed in Contents before can be undone here.
    try await editor.bridge.setMode(file, .contents)
    editor.type("# ")
    _ = try await editor.settled(file)
    try await editor.bridge.setMode(file, .preview)
    try await editor.bridge.command("undo")
    _ = try await editor.settled(file)
    context.check("undo is shared", mirror.buffer.text == source, mirror.buffer.text.debugDescription)
}

/// Clicks as WebKit does, on the nth checkbox.
private let clickBox = "document.querySelectorAll('.cm-content input[type=checkbox]')[n].click()"

@MainActor private func checkTasks(_ context: SelfTestContext, _ editor: TestEditor) async throws {
    let source = "\n- [ ] one\n- [x] two\n\n> 1. [ ] three\n\n- [ ] four\n\n  ```\n  x\n  ```\n- [X] five\n\n"
        + "<details>\n<summary>s</summary>\n\n- [ ] six\n\n</details>\n\n<input type=\"checkbox\">\n"
    let (file, mirror) = try await editor.open(source, kind: "markdown", view: preview)
    try await editor.page("document.querySelector('details').open = true")
    let expected = [("[ ] one", "[x] one"), ("[x] two", "[ ] two"), ("[ ] three", "[x] three"), ("[ ] four", "[x] four"),
                    ("[X] five", "[ ] five"), ("[ ] six", "[x] six")]
    for (n, (before, after)) in expected.enumerated() {
        editor.forgetMessages()
        try await editor.page(clickBox, ["n": n])
        _ = try await editor.settled(file)
        let edits = editor.messages.filter { if case .edit = $0 { true } else { false } }
        let wanted = source.replacingOccurrences(of: before, with: after)
        context.check("a click on box \(n + 1) changes one letter", mirror.buffer.text == wanted && edits.count == 1,
                      "\(mirror.buffer.text.debugDescription), \(edits.count) edits")
        let shown = try await editor.page("return String(document.querySelectorAll('.cm-content input')[n].checked)", ["n": n])
        context.check("box \(n + 1) shows it", shown == String(after.hasPrefix("[x]")), shown)
        try await editor.bridge.command("undo")
        _ = try await editor.settled(file)
        context.check("undo takes box \(n + 1) back", mirror.buffer.text == source, mirror.buffer.text.debugDescription)
    }
    let isOpen = try await editor.page("return String(document.querySelector('details').open)")
    context.check("what was open stays open", isOpen == "true", isOpen)

    try await editor.page(clickBox, ["n": expected.count])
    try await editor.bridge.setReadOnly(file, true)
    for n in expected.indices { try await editor.page(clickBox, ["n": n]) }
    _ = try await editor.settled(file)
    context.check("a box in a read-only file, or written as HTML, does nothing", mirror.buffer.text == source, mirror.buffer.text.debugDescription)
}

/// The boxes on screen belong to the text before a change until the new text has been read.
@MainActor private func checkEarlyClick(_ context: SelfTestContext, _ editor: TestEditor) async throws {
    let task = { (name: String) in "- [ ] \(name)\n\n  ```\n  x\n  ```\n\ntext\n\n" }
    let source = ["alpha", "beta", "gamma"].map(task).joined() + longDocument(12_000)
    let (file, mirror) = try await editor.open(source, kind: "markdown", view: preview)
    let drawn = "for (let i = 0; i < 1000 && document.querySelectorAll('.mid-block input').length < count; i++) await new Promise(done => setTimeout(done, 10));"
    try await editor.page(drawn, ["count": 3])
    let version = try await editor.settled(file)
    let new = task("first") + source
    let accepted = try await editor.bridge.reload(file, with: try TextBuffer(data: Data(new.utf8)), ifStill: version)
    // Not yet with the box of "first".
    let boxes = try await editor.page("""
        const boxes = document.querySelectorAll('.mid-block input');
        boxes[0].click();
        return String(boxes.length);
        """)
    _ = try await editor.settled(file)
    context.check("a click before a change is read ticks no other task", accepted && boxes == "3" && mirror.buffer.text == new,
                  "\(boxes) boxes, \(mirror.buffer.text.prefix(120).debugDescription)")
    try await editor.page(drawn, ["count": 4])
    try await editor.page(clickBox, ["n": 1])
    _ = try await editor.settled(file)
    context.check("and afterwards the right one", mirror.buffer.text == new.replacingOccurrences(of: "[ ] alpha", with: "[x] alpha"),
                  mirror.buffer.text.prefix(120).debugDescription)
    try await editor.bridge.close(file)
}

/// For every line that isn't empty, something is shown.
@MainActor private func checkNothingLost(_ context: SelfTestContext, _ editor: TestEditor) async throws {
    let cases: [(source: String, shown: [String])] = [
        ("one\n\n<!-- never closed\n\ntwo\n\n# three", ["one", "<!-- never closed", "two", "# three"]),
        ("one\n\n<style>\n\ntwo", ["one", "<style>", "two"]),
        ("<script>\nlet a\n</script>\n\ntwo", ["let a", "two"]),
        ("<textarea>\nmine\n</textarea>", ["mine"]),
        ("<button>Press</button> <select><option>x</option></select>", ["Press"]),
        ("<title>My title</title>", ["My title"]),
        ("<frameset>", ["<frameset>"]),
        ("Text[^2].\n\n[^1]: Nobody mentions it.\n[^2]: Used.", ["Text", "Nobody mentions it.", "Used."]),
        ("[^1]: Nobody mentions it.\n\n    Its second part.", ["Nobody mentions it.", "Its second part."]),
        ("<Chart year={2018} />\n\n<Callout>\nInside\n</Callout>", ["<Chart year={2018} />", "<Callout>", "Inside"]),
        ("A Vec<T> and a List<String> here", ["A Vec<T> and a List<String> here"]),
    ]
    for (source, words) in cases {
        _ = try await editor.open(source, kind: "markdown", view: preview)
        let text = try await editor.page(shownText)
        context.check("nothing is lost of \(source.prefix(30).debugDescription)", words.allSatisfy(text.contains), text.debugDescription)
    }
    _ = try await editor.open("one\n\n<!-- closed -->\n\n[a]: https://example.com\n*[HTML]: x\n\ntwo", kind: "markdown", view: preview)
    let hidden = try await editor.page("return document.querySelector('.cm-content').innerText.replace(/\\s+/g, ' ').trim()")
    context.check("comments and definitions stay hidden", hidden == "one two", hidden)

    // Their purpose is to be invisible.
    let invisible = ["<a name=\"top\"></a>", "<a id='top'></a>", "<a id=a></a> <a name=b></a>", "<div id=\"a\">\n</div>", "<span id=\"a\"></span>", "<br>",
                     "<br/><br />", "<p><br></p>", "<div align=center>\n<br/> <br>\n</div>", "<a name=\"a\"></a>\n<br>\n<!-- closed -->"]
    for source in invisible {
        _ = try await editor.open("one\n\n\(source)\n\ntwo", kind: "markdown", view: preview)
        let text = try await editor.page("return document.querySelector('.cm-content').innerText.replace(/\\s+/g, ' ').trim()")
        context.check("\(source.debugDescription) stays invisible", text == "one two", text)
    }
    for source in ["<a name=\"x\">\nits text", "<a name=\"x\">its text", "<a name=\"x\">\n\nits text"] {
        _ = try await editor.open(source, kind: "markdown", view: preview)
        let text = try await editor.page(shownText)
        context.check("\(source.debugDescription) shows its text", text.contains("its text"), text)
    }
    for (text, wanted) in [("<!--", "true"), ("<!--a-->", "false"), ("<!--a-->\n", "false")] {
        let start = ContinuousClock.now
        _ = try await editor.open("<div>\n" + String(repeating: text, count: 1_000_000 / text.count), kind: "markdown", view: preview)
        let asSource = try await editor.page("return String(document.querySelector('.mid-source')?.textContent.includes('<!--<!--') ?? false)")
        let took = ContinuousClock.now - start
        context.check("1 MB of \(text.debugDescription) ends soon", asSource == wanted && took < .seconds(3), "\(asSource) \(took)")
    }

    _ = try await editor.open("![](media/a%20chart.png?x=1)\n\n![words](b.png)", kind: "markdown", view: preview)
    let names = try await editor.page("return [...document.querySelectorAll('.cm-content img')].map((picture) => picture.alt).join()")
    context.check("a picture without words has its file's name", names == "a chart.png,words", names)
}

@MainActor private func checkDetails(_ context: SelfTestContext, _ editor: TestEditor) async throws {
    let far = (0..<200).map { "paragraph \($0)" }.joined(separator: "\n\n")
    let details = { (name: String) in "<details>\n<summary>\(name)</summary>\n\nsecret\n\n</details>\n\n" }
    _ = try await editor.open(details("A") + far + "\n\n" + details("B") + far, kind: "markdown", view: preview)
    let open = try await editor.page("""
        const wait = () => new Promise(resolve => setTimeout(resolve, 100));
        const scroller = document.querySelector('.cm-scroller'), seen = {};
        const look = () => document.querySelectorAll('details').forEach((each) => {
          (seen[each.querySelector('summary').textContent] ??= new Set()).add(each.open);
        });
        document.querySelector('details').open = true;
        await wait();
        for (let share = 0.4; share < 0.6; share += 0.01) {
          scroller.scrollTop = 0;
          await wait();
          look();
          scroller.scrollTop = scroller.scrollHeight * share;
          await wait();
          look();
        }
        return JSON.stringify(Object.entries(seen).map(([name, states]) => [name, ...states]));
        """)
    context.check("only what was opened is open", open == "[[\"A\",true],[\"B\",false]]", open)
}

@MainActor private func checkDrawings(_ context: SelfTestContext, _ editor: TestEditor) async throws {
    let result = try await editor.page("""
        const { pictureOf } = await import('mid-app://app/selftest.js');
        const svg = (inside, more = '') => `<svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" ${more}>${inside}</svg>`;
        const box = '<rect width="9" height="9"/>';
        const nested = (levels, name = 'xlink:href') => svg(`<g id="a0">${box}</g>` + Array.from({ length: levels }, (_, i) =>
          `<g id="a${i + 1}">${`<use ${name}="#a${i}"/>`.repeat(10)}</g>`).join(''));
        const marker = `<marker id="m">${box.repeat(100)}</marker>`;
        const line = `d="M0 0${'h1'.repeat(1000)}"`;
        const pattern = `<pattern id="p">${box.repeat(300)}</pattern>`;
        const image = (address) => `<image href="${address}"/>`, icon = (text) => image('data:image/svg+xml;base64,' + btoa(text));
        const good = {
          plain: svg(box),
          'three levels': nested(3),
          'a large map': svg('<path d="M0 0h1v1"/>'.repeat(40000)),
          'arrows at line ends': svg(`<style>.e { marker-end: url(#m) }</style>${marker}` + `<path class="e" ${line}/>`.repeat(100)),
          'a marker with a line in it': svg('<defs><marker id="m"><path d="M0 0h1"/></marker></defs><path marker-mid="url(#m)" d="M0 0h1h1"/>', 'marker-end="url(#m)"'),
          'a gradient for everything': svg('<linearGradient id="g"><stop/></linearGradient><linearGradient id="h" href="#g"/>' + box, 'fill="url(#h)"'),
          'links and colors': svg('<g id="fff"><a href="#fff"><rect fill="#fff"/></a></g>'),
          'an icon in it': svg(icon(svg(box)) + image('data:image/svg+xml,' + encodeURIComponent(svg('<path fill="#f00" d="M0 0h1"/>')))),
          'an icon in an icon': svg(icon(svg(icon(svg(box))))),
          'an icon many times': svg(icon(svg(box.repeat(20))).repeat(1000)),
          'a photo': svg(image('data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==')),
          'dashes': svg('<path stroke-dasharray="4 2" d="M0 0L30000 200"/><path style="stroke-dasharray: 1px" d="M0 0h9"/>', 'viewBox="0 0 30000 200"'),
          'no dashes': svg('<path stroke-dasharray="0" d="M0 0L30000 200"/><path stroke-dasharray="none" d="M0 0L30000 200"/>'),
          'shadows': svg('<filter id="f"/>' + '<rect filter="url(#f)"/>'.repeat(200) + '<rect filter="none"/>'.repeat(100)),
          'a word in a class': svg('<style>[class~="a"] { fill: red }</style>' + box.repeat(3000)),
          'neighbors': svg('<style>rect ~ path { fill: red }</style>' + box.repeat(1000)),
          'names as old programs write them': '<!DOCTYPE svg [<!ENTITY ns "http://www.w3.org/2000/svg">]><svg xmlns="&ns;"/>',
        };
        const bad = {
          'six levels': nested(6), 'by href': nested(6, 'href'),
          'a cycle': svg('<g id="a"><use href="#b"/></g><g id="b"><use href="#a"/></g>'),
          'itself': svg('<g id="a"><use href="#a"/></g>'),
          'a marker at each point': svg(`${marker}<path marker-mid="url(#m)" ${line}/>`),
          'as a style': svg(`${marker}<path style="marker: url('#m')" ${line}/>`),
          'as a rule': svg(`<style>/**/ @media all { .e { marker-mid: \\\\75rl(#m) } }</style>${marker}<path class="e" ${line}/>`),
          'as a variable': svg(`<style>path { --m: url(#m); marker: var(--m) }</style>${marker}<path ${line}/>`),
          'from its group': svg(`${marker}<g marker-mid="url(#m)"><path ${line}/></g>`),
          'through use': svg(`${marker}<defs><path id="l" ${line}/></defs><use href="#l" marker-mid="url(#m)"/>`),
          'a line of points': svg(`${marker}<polyline marker-mid="url(#m)" points="${'1 1 '.repeat(1000)}"/>`),
          'patterns': svg(pattern + '<rect fill="url(#p)"/>'.repeat(300)),
          'a moving use': svg(nested(6).replace(/^<svg[^>]*>|<\\/svg>$/g, '') + '<use href="#a0"><set attributeName="href" to="#a6"/></use>'),
          'an icon that is a bomb': svg(icon(nested(6))),
          'as a background': svg(`<style>rect { mask-image: url("data:image/svg+xml;base64,${btoa(nested(6))}") }</style>${box}`),
          'icons that add up': svg(`<g id="i">${icon(svg(box.repeat(1000)))}</g>` + '<use href="#i"/>'.repeat(60)),
          'icons three deep': svg(icon(svg(icon(svg(icon(svg(box))))))),
          'a page in it': svg(image('data:text/html,a')),
          'short dashes': svg('<path stroke-dasharray="0.001" d="M0 0L30000 200"/>'),
          'short dashes in a style': svg('<path style="stroke-dasharray: .001px, 0" d="M0 0h9"/>', 'viewBox="0 0 30000 200"'),
          'short dashes in a rule': svg('<style>@media all { path { stroke-dasharray: 1e-3 } }</style><path d="M0 0L30000 200"/>'),
          'short dashes that move': svg('<style>@keyframes a { to { stroke-dasharray: 0.001 } }</style><path d="M0 0L30000 200"/>'),
          'dashes by the length of the line': svg('<path pathLength="1e8" stroke-dasharray="1" d="M0 0h9"/>'),
          'many shadows': svg('<filter id="f"/>' + '<rect filter="url(#f)"/>'.repeat(201)),
          'many shadows by a rule': svg('<style>rect { filter: blur(3px) }</style>' + box.repeat(201)),
          'a shadow used often': svg('<g id="s"><rect style="filter: blur(1px)"/></g>' + '<use href="#s"/>'.repeat(201)),
          'many neighbors': svg('<style>@media all { rect ~ path { fill: red } }</style>' + box.repeat(2001)),
          'in capitals': svg(`${marker}<path marker-mid="URL(#m)" ${line}/>`),
          'behind a comment sign': svg(`${marker}<path style="font-family: '/*'; marker-mid: url(#m)" ${line}/>`),
          'behind a quote': svg(`${marker}<path style="font-family: '\\\\''; marker-mid: url(#m); --a: '\\\\''" ${line}/>`),
          'a style sheet in front': '<?xml-stylesheet href="data:text/css,*{}"?>' + svg(box),
          'too long': svg('<!--' + ' '.repeat(5_000_000) + '-->'),
          'entities in entities': '<!DOCTYPE svg [<!ENTITY e0 "<g/>">' + Array.from({ length: 9 }, (_, i) =>
            `<!ENTITY e${i + 1} "${`&e${i};`.repeat(10)}">`).join('') + ']>' + svg('&e9;'),
          'not closed': '<svg',
        };
        const wrong = [];
        let slowest = 0;
        for (const [set, wanted] of [[good, true], [bad, false]]) {
          for (const [name, text] of Object.entries(set)) {
            const start = performance.now();
            const picture = pictureOf(text);
            slowest = Math.max(slowest, performance.now() - start);
            if ((picture?.type === 'image/svg+xml') !== wanted) wrong.push(name);
          }
        }
        return JSON.stringify([wrong, slowest < 500 ? 'fast' : slowest]);
        """)
    context.check("drawings that would hold up the page are found", result == "[[],\"fast\"]", result)

    // 1 MB each of what a pattern reads again from each place.
    let slow = try await editor.page("""
        const { pictureOf } = await import('mid-app://app/selftest.js');
        const svg = (inside) => `<svg xmlns="http://www.w3.org/2000/svg">${inside}</svg>`;
        const fill = (text) => text.repeat(Math.ceil(1_000_000 / text.length));
        const styles = ['a', '/*', 'url(', 'url(#', "url('#", 'path(', 'a:(', 'a:"', '--a:url(#', 'data:', '\\\\', ' ', 'a ', '1'];
        const cases = styles.flatMap((text) => [`<path style="${fill(text).replaceAll('"', '&quot;')}"/>`, `<style>path { ${fill(text)} }</style><path/>`,
          `<path fill="url(${fill(text).replaceAll('"', '&quot;')}"/>`, `<path style="--a: ${fill(text).replaceAll('"', '&quot;')}"/>`]);
        cases.push(`<path stroke-dasharray="1" d="${fill('M1 1')}"/>`, `<path stroke-dasharray="${fill('1 ')}"/>`, `<image href="${fill('data:')}"/>`,
          `<image href="data:image/svg+xml;base64,${fill('A')}"/>`, `<image href="data:image/svg+xml,${fill('%')}"/>`, `<animate values="${fill('#a;')}"/>`);
        const slow = [];
        for (const inside of cases) {
          const start = performance.now();
          pictureOf(svg(inside));
          const time = performance.now() - start;
          if (time > 200) slow.push([inside.slice(0, 40), Math.round(time)]);
        }
        const start = performance.now();
        pictureOf(`<?xml-stylesheet ${fill('href="a" ')}&?>${svg('')}`);
        if (performance.now() - start > 200) slow.push('instruction');
        return JSON.stringify(slow);
        """)
    context.check("and looking for them is quick itself", slow == "[]", slow)

    let levels = (1...6).map { n in "<g id=\"a\(n)\">" + String(repeating: "<use href=\"#a\(n - 1)\"/>", count: 10) + "</g>" }.joined()
    let bomb = "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"300\" height=\"200\"><g id=\"a0\"><rect width=\"9\" height=\"9\"/></g>\(levels)</svg>"
    _ = try await editor.open(bomb, kind: "svg", view: preview)
    let refused = try await editor.page("return String(document.querySelector('.cm-content img') === null && document.querySelector('.mid-note') !== null)")
    context.check("they are not shown, with a note", refused == "true", refused)

    _ = try await editor.open("<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"40\" height=\"30\"><path d=\"M0 0h40v30\"/></svg>", kind: "svg", view: preview)
    let ground = try await editor.page("return getComputedStyle(document.querySelector('.cm-content img')).backgroundColor")
    context.check("a drawing has a white ground", ground == "rgb(255, 255, 255)", ground)
}

@MainActor private func checkLooks(_ context: SelfTestContext, _ editor: TestEditor) async throws {
    _ = try await editor.open("\n\n\nplain text\n\n- [ ] a\n- [x] b\n\n| `a_long_name of some length` | b |\n|---|---|\n| \("word ".repeated(60)) | c |\n",
                              kind: "markdown", view: preview)
    let first = try await editor.page("""
        const content = document.querySelector('.cm-content'), range = document.createRange();
        range.selectNodeContents([...content.querySelectorAll('.cm-line')].find((line) => line.textContent.includes('plain')));
        return String(Math.round(range.getBoundingClientRect().top - content.getBoundingClientRect().top));
        """)
    context.check("empty lines at the top take no room", (Int(first) ?? 99) < 40, first)
    let boxes = try await editor.page("""
        const [empty, ticked] = [...document.querySelectorAll('.cm-content input')].map((box) => getComputedStyle(box));
        return [empty.appearance, ticked.backgroundColor !== empty.backgroundColor].join();
        """)
    context.check("a ticked box is easy to tell in any window", boxes == "none,true", boxes)
    let code = try await editor.page("return String(document.querySelector('th code').getClientRects().length)")
    context.check("code in a table stays on one line", code == "1", code)

    _ = try await editor.open("a,b\n1,2\n", kind: "table:,", view: preview)
    let width = try await editor.page("""
        const [rows, scroller] = ['.mid-rows', '.mid-scroller'].map((name) => document.querySelector(name).clientWidth);
        return [rows, scroller].join();
        """)
    context.check("a narrow table fills its frame", Set(width.split(separator: ",")).count == 1, width)
}

private extension String {
    func repeated(_ count: Int) -> String { String(repeating: self, count: count) }
}

/// A long document of all kinds of blocks, `parts` times over.
private func longDocument(_ parts: Int) -> String {
    (1...parts).map { n in
        """
        ## Part \(n)

        A paragraph with **some** signs and a [link](https://example.com/\(n)) that is long enough to be broken into more than one \
        line, whatever the width of the window is, since it goes on and on.
        Its second line.


        - one
        - two
          - three

        ```js
        const part = \(n);
        const next = part + 1;
        ```

        | a | b |
        |---|---|
        | \(n) | c |

        > A quote.

        """
    }.joined(separator: "\n")
}

/// Where the first line that begins in view is, in pixels from the top.
private let topScript = """
    const top = document.querySelector('.cm-scroller').getBoundingClientRect().top;
    const lines = [...document.querySelectorAll('.cm-content > *')].filter((line) => line.getBoundingClientRect().height > 0);
    const first = lines.find((line) => line.getBoundingClientRect().bottom > top + 1);
    return JSON.stringify([first.innerText.slice(0, 40), first.getBoundingClientRect().top - top]);
    """

private func top(_ json: String) -> (text: String, at: Double) {
    let values = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [Any]
    return (values?.first as? String ?? json, values?.last as? Double ?? .infinity)
}

@MainActor private func checkPlace(_ context: SelfTestContext, _ editor: TestEditor) async throws {
    let source = longDocument(60)
    let cursor = 1234
    let (file, _) = try await editor.open(source, kind: "markdown", view: ViewState(mode: .preview, anchor: cursor, head: cursor))
    let height = Double(try await editor.page("return String(document.querySelector('.cm-scroller').scrollHeight)")) ?? 0
    for share in [0.0, 0.13, 0.31, 0.55, 0.78, 1.0] {
        try await editor.page("""
            const scroller = document.querySelector('.cm-scroller');
            scroller.scrollTop = \(share * height);
            await new Promise(resolve => setTimeout(resolve, 100));
            """)
        let before = top(try await editor.page(topScript)), place = try await editor.bridge.view(file)
        try await editor.bridge.setMode(file, .contents)
        let line = top(try await editor.page(topScript))
        let written = source.split(separator: "\n", omittingEmptySubsequences: false)[place.topLine]
        context.check("Contents begins with the same line at \(share)",
                      share == 1 || line.text.isEmpty || written.hasPrefix(line.text.prefix(20)), "\(line.text) for \(written)")
        try await editor.bridge.setMode(file, .preview)
        let after = top(try await editor.page(topScript)), now = try await editor.bridge.view(file)
        context.check("the top line is back within 2 px at \(share)", before.text == after.text && abs(before.at - after.at) <= 2,
                      "\(before) \(after)")
        context.check("the cursor is kept at \(share)", now.anchor == cursor && now.head == cursor && now.mode == .preview, "\(now)")
    }

    // From Contents and back, also from a line that Preview has no place for.
    try await editor.bridge.setMode(file, .contents)
    for line in [8, 9, 11, 14, 400, 1_100] {
        try await editor.page("""
            const scroller = document.querySelector('.cm-scroller');
            scroller.scrollTop = 16 + \(line) * 19.5;
            await new Promise(resolve => setTimeout(resolve, 100));
            """)
        let before = try await editor.bridge.view(file)
        try await editor.bridge.setMode(file, .preview)
        try await editor.bridge.setMode(file, .contents)
        let after = try await editor.bridge.view(file)
        context.check("Contents comes back to line \(before.topLine)",
                      before.topLine == after.topLine && abs(before.topOffset - after.topOffset) < 0.1, "\(before) \(after)")
    }
}

@MainActor private func checkHeights(_ context: SelfTestContext, _ editor: TestEditor) async throws {
    let details = "<details>\n<summary>s</summary>\n\n" + String(repeating: "hidden\n\n", count: 20) + "</details>\n\n"
    _ = try await editor.open(details + longDocument(30), kind: "markdown", view: preview)
    let moved = try await editor.page("""
        const scroller = document.querySelector('.cm-scroller');
        scroller.scrollTop = 200;
        await new Promise(resolve => setTimeout(resolve, 100));
        const line = [...document.querySelectorAll('.cm-line')].find((line) => line.getBoundingClientRect().top > scroller.getBoundingClientRect().top);
        const before = line.getBoundingClientRect().top, height = scroller.scrollHeight;
        document.querySelector('details').open = true;
        await new Promise(resolve => setTimeout(resolve, 200));
        return JSON.stringify([scroller.scrollHeight - height > 300 ? 'grown' : 'not grown', line.getBoundingClientRect().top - before]);
        """)
    context.check("a block that grows above moves nothing", top(moved).text == "grown" && abs(top(moved).at) <= 2, moved)

    // Down to the end and up again: what was measured is still known.
    let jumps = try await editor.page("""
        const scroller = document.querySelector('.cm-scroller'), frame = () => new Promise(resolve => setTimeout(resolve, 20));
        const pass = async (step) => {
          let worst = 0;
          for (;;) {
            const line = [...document.querySelectorAll('.cm-line')].find((line) => {
              const { top } = line.getBoundingClientRect();
              return top > 200 && top < 500;
            });
            const before = line?.getBoundingClientRect().top, from = scroller.scrollTop;
            scroller.scrollTop += step;
            const by = scroller.scrollTop - from;
            await frame();
            if (line?.isConnected) worst = Math.max(worst, Math.abs(before - by - line.getBoundingClientRect().top));
            if (Math.abs(by) < Math.abs(step)) return worst;
          }
        };
        return JSON.stringify([await pass(150), await pass(-150)]);
        """)
    let worst = (try? JSONSerialization.jsonObject(with: Data(jumps.utf8))) as? [Double] ?? [.infinity]
    context.check("scrolling doesn't jump", worst.allSatisfy { $0 <= 2 }, jumps)
}

@MainActor private func checkChanges(_ context: SelfTestContext, _ editor: TestEditor) async throws {
    let source = "# One\n\n[TOC]\n\n| a |\n|---|\n\n```\nb\n```\n\n[c][r] <b>d</b>\n\n<div>e</div>\n\n[r]: /one\n"
    let (file, mirror) = try await editor.open(source, kind: "markdown", view: preview)
    /// The kinds of the blocks that are drawn anew after a change.
    @MainActor func redrawn(_ text: String) async throws -> String {
        try await editor.page("for (const part of document.querySelectorAll('.mid-block > *')) part.mine = true")
        _ = try await editor.bridge.reload(file, with: TextBuffer(data: Data(text.utf8)), ifStill: mirror.version)
        return try await editor.page("""
            return [...document.querySelectorAll('.mid-block')].filter((block) => [...block.children].some((part) => !part.mine))
              .map((block) => block.dataset.kind).join()
            """)
    }
    let table = try await redrawn(source.replacingOccurrences(of: "| a |", with: "| z |"))
    context.check("a change draws only its own block again", table == "table", table)
    let heading = try await redrawn(source.replacingOccurrences(of: "One", with: "Two"))
    context.check("a new heading reaches the list of contents", heading == "contents,table", heading)
    let address = try await redrawn(source.replacingOccurrences(of: "One", with: "Two").replacingOccurrences(of: "/one", with: "/two"))
    context.check("a new address reaches the blocks with links", address == "paragraph", address)
}

@MainActor private func checkAnchors(_ context: SelfTestContext, _ editor: TestEditor) async throws {
    let source = "[TOC]\n\nA note[^n], [far](#part-40), [named](#here), [nowhere](#nowhere) and [a file](other.md).\n\n"
        + "| [in a table](other.md) |\n|---|\n\n" + longDocument(50) + "\n\n<p><a name=\"here\"></a>Named</p>\n\n"
        + String(repeating: "end\n\n", count: 60) + "[^n]: The note.\n\n" + String(repeating: "end\n\n", count: 60)
    let (file, _) = try await editor.open(source, kind: "markdown", view: preview)
    try await editor.page("""
        window.stopped = [];
        window.addEventListener('click', (event) => window.stopped.push(event.defaultPrevented));
        """)
    /// Clicks the link and says which line is then at the top. Above the letters of a heading is some space.
    @MainActor func follow(_ words: String, at place: Int? = nil) async throws -> (text: String, at: Double) {
        if let place {
            try await editor.page("""
                document.querySelector('.cm-scroller').scrollTop = \(place);
                await new Promise(resolve => setTimeout(resolve, 100));
                """)
        }
        try await editor.page("""
            [...document.querySelectorAll('.cm-content a')].find((link) => link.textContent.startsWith(words)).click();
            await new Promise(resolve => setTimeout(resolve, 200));
            """, ["words": words])
        return top(try await editor.page("""
            const top = document.querySelector('.cm-scroller').getBoundingClientRect().top;
            const first = [...document.querySelectorAll('.cm-content > *')].find((line) => line.getBoundingClientRect().top >= top - 20);
            return JSON.stringify([first.innerText.slice(0, 40), first.getBoundingClientRect().top - top]);
            """))
    }
    let contents = try await follow("Part 30", at: 0)
    context.check("[TOC] leads to its heading", contents.text == "Part 30" && contents.at < 30, "\(contents)")
    // The list of contents is longer than the window.
    let paragraph = 50 * 26 + 28
    let far = try await follow("far", at: paragraph)
    context.check("a link leads to a heading far away", far.text == "Part 40" && far.at < 30, "\(far)")
    let named = try await follow("named", at: paragraph)
    context.check("a link leads to a named place", named.text.hasPrefix("Named") && named.at < 30, "\(named)")
    let noteAt = try await follow("1", at: paragraph)
    context.check("a number leads to its note", noteAt.text.contains("The note.") && noteAt.at < 30, "\(noteAt)")
    let back = try await follow("↩")
    context.check("and the note back", back.text.hasPrefix("A note1") && back.at < 30, "\(back)")
    let before = try await editor.page("return String(document.querySelector('.cm-scroller').scrollTop)")
    for words in ["nowhere", "a file", "in a table"] { _ = try await follow(words) }
    let after = try await editor.page("return String(document.querySelector('.cm-scroller').scrollTop)")
    context.check("other links do nothing", before == after, "\(before) \(after)")
    let state = try await editor.page("return JSON.stringify([location.href, history.length, ...window.stopped])")
    context.check("no click takes the page away", state == "[\"mid-app://app/index.html\",1" + String(repeating: ",true", count: 8) + "]", state)
    let version = try await editor.settled(file)
    context.check("following links changes nothing", version == 0)
}

@MainActor private func checkCopying(_ context: SelfTestContext, _ editor: TestEditor) async throws {
    _ = try await editor.open("# A *b*\n\n- [x] c\n  - **d** &amp; :smile:\n\n| e | f |\n|---|---|\n| `g` | h |\n\nend", kind: "markdown", view: preview)
    try await editor.bridge.command("selectAll")
    let copied = try await editor.page("""
        const data = new DataTransfer();
        document.querySelector('.cm-content').dispatchEvent(new ClipboardEvent('copy', { clipboardData: data, bubbles: true, cancelable: true }));
        return data.getData('text/plain');
        """)
    context.check("copying gives what is read", copied == "A b\n\n☑ c\n  ◦ d & 😄\n\ne\tf\ng\th\n\nend", copied.debugDescription)
}

@MainActor private func checkKinds(_ context: SelfTestContext, _ editor: TestEditor) async throws {
    @MainActor func until(_ script: String) async throws -> String {
        let deadline = ContinuousClock.now + .seconds(5)
        var answer = ""
        repeat {
            answer = try await editor.page("return String(\(script))")
            if answer == "true" { break }
            try await Task.sleep(for: .milliseconds(20))
        } while ContinuousClock.now < deadline
        return answer
    }
    _ = try await editor.open("**not** Markdown\n   " + String(repeating: "long ", count: 200), kind: "plain", view: preview)
    let plain = try await editor.page("""
        const scroller = document.querySelector('.cm-scroller'), font = getComputedStyle(scroller).fontFamily;
        return [document.querySelector('.cm-line').innerText, scroller.scrollWidth <= scroller.clientWidth, /mono/.test(font),
          document.querySelector('.cm-gutters') === null].join()
        """)
    context.check("plain text is wrapped and as it is written", plain == "**not** Markdown,true,false,true", plain)

    _ = try await editor.open("{\"a\": [1, true]}", kind: "code:JSON", view: preview)
    let json = try await until("document.querySelector('.cm-line .tok-number') !== null")
    context.check("JSON is colored code", json == "true", json)

    _ = try await editor.open("<h1 onclick=\"window.ran = 1\">a</h1><script>window.ran = 1</script>", kind: "code:HTML", view: preview)
    let html = try await until("document.querySelector('.cm-line .tok-typeName') !== null && document.querySelector('.cm-content h1, .cm-content script') === null && !window.ran")
    context.check("HTML is colored code and doesn't run", html == "true", html)

    _ = try await editor.open("<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"40\" height=\"30\"><script>top.ran = 1</script><rect width=\"40\" height=\"30\" fill=\"red\"/></svg>", kind: "svg", view: preview)
    let svg = try await until("document.querySelector('.cm-content img')?.naturalWidth === 40 && !window.ran && document.querySelector('.cm-line') === null")
    context.check("SVG is a picture", svg == "true", svg)
    _ = try await editor.open("<svg", kind: "svg", view: preview)
    let broken = try await until("document.querySelector('.cm-content .mid-note') !== null")
    context.check("a broken SVG says so", broken == "true", broken)

    _ = try await editor.open("name,text\n\"a, \"\"b\"\"\",\"two\nlines\"\nc,<b>d</b>\n", kind: "table:,", view: preview)
    let csv = try await editor.page("return JSON.stringify([...document.querySelectorAll('tr')].map((row) => [...row.cells].map((cell) => cell.tagName + cell.textContent)))")
    context.check("CSV is a table", csv == "[[\"THname\",\"THtext\"],[\"TDa, \\\"b\\\"\",\"TDtwo\\nlines\"],[\"TDc\",\"TD<b>d</b>\"]]", csv)
    _ = try await editor.open((0..<6_000).map { "\($0)\tx" }.joined(separator: "\n"), kind: "table:\t", view: preview)
    let rows = try await until("document.querySelectorAll('tr').length === 5000 && document.querySelector('.mid-note').textContent.includes('5,000 of 6,000')")
    context.check("a long table shows its first 5,000 rows and says so", rows == "true", rows)
}

@MainActor private func checkWidth(_ context: SelfTestContext, _ editor: TestEditor) async throws {
    let word = String(repeating: "wide", count: 100)
    let row = "|" + String(repeating: " a cell |", count: 30)
    let wide = "# \(word)\n\n\(word)\n\n\(row)\n|" + String(repeating: "---|", count: 30) + "\n\n```\n\(word)\n```\n\n- \(word)\n\n> \(word)\n\n"
        + "<table width=3000><tr><td>\(word)</td></tr></table>\n\n<img width=3000 height=20 alt=x>\n\n<svg width=\"3000\" height=\"20\"></svg>\n\n`\(word)`\n"
    let size = editor.window.contentView!.frame.size
    defer { editor.window.setContentSize(size) }
    editor.window.setContentSize(NSSize(width: 420, height: 640))
    for (kind, text) in [("markdown", wide), ("plain", word), ("code:JSON", word), ("table:,", Array(repeating: word, count: 30).joined(separator: ","))] {
        _ = try await editor.open(text, kind: kind, view: preview)
        let widths = try await editor.page("""
            await new Promise(resolve => setTimeout(resolve, 100));
            const scroller = document.querySelector('.cm-scroller'), column = document.querySelector('.cm-content').getBoundingClientRect();
            return [innerWidth, document.documentElement.scrollWidth, scroller.scrollWidth, column.right <= innerWidth].join();
            """)
        context.check("\(kind) fits into 420 px", widths == "420,420,420,true", widths)
    }
}

/// The same documents as in the suite `safety`, this time all the way through Preview.
@MainActor private func checkHostile(_ context: SelfTestContext, _ editor: TestEditor) async throws {
    try await editor.page("""
        window.refused = [];
        document.addEventListener('securitypolicyviolation', (event) => window.refused.push(`${event.violatedDirective} ${event.blockedURI}`));
        window.outside = () => JSON.stringify([location.href, history.length, document.title, document.head.children.length,
          document.body.children.length, Object.keys(window.mid).join(), document.body.getAttributeNames().join()]);
        """)
    // The first formula brings KaTeX's own sheet along.
    let (formula, _) = try await editor.open("$x$", kind: "markdown", view: preview)
    _ = try await editor.page("""
        const deadline = performance.now() + 5000;
        while (!document.querySelector('.katex') && performance.now() < deadline) await new Promise(resolve => setTimeout(resolve, 10));
        return '';
        """)
    try await editor.bridge.close(formula)
    let before = try await editor.page("return window.outside()")
    var problems: [String] = []
    for (name, text) in hostileDocuments {
        let source = text.replacingOccurrences(of: "HOST", with: "mid-app://app")
        for (kind, content) in [("markdown", source), ("markdown", "- a\n- b \(source)\n\n> \(source)\n\n<div>\n\n\(source)\n\n</div>\n\n| a |\n|---|\n| \(source) |"), ("svg", source)] {
            let (file, _) = try await editor.open(content.replacingOccurrences(of: "\u{0}", with: " "), kind: kind, view: preview)
            let state = try await editor.page("""
                await new Promise(resolve => setTimeout(resolve, 5));
                const scroller = document.querySelector('.cm-scroller');
                const escaped = [...document.querySelectorAll('.cm-content *')].flatMap((element) => [...element.attributes])
                  .filter(({ name }) => /^on/.test(name)).length;
                return [window.ran ?? '', window.refused.splice(0).join(' '), window.outside() === before ? '' : window.outside(),
                  escaped || '', scroller.scrollWidth > scroller.clientWidth ? 'wide' : ''].join('')
                """, ["before": before])
            if !state.isEmpty { problems.append("\(name) (\(kind)): \(state)") }
            try await editor.bridge.close(file)
        }
    }
    context.check("nothing in \(hostileDocuments.count) hostile documents gets out", problems.isEmpty, problems.joined(separator: "; "))
}

@MainActor private func checkLargeFiles(_ context: SelfTestContext, _ editor: TestEditor) async throws {
    // The longest time in which the page did nothing else.
    try await editor.page("""
        window.longest = 0;
        let last = performance.now();
        const channel = new MessageChannel();
        channel.port1.onmessage = () => {
          const now = performance.now();
          window.longest = Math.max(window.longest, now - last);
          last = now;
          channel.port2.postMessage(0);
        };
        channel.port2.postMessage(0);
        """)
    let megabyte = longDocument(3_000)
    let (one, mirror) = try await editor.open(megabyte, kind: "markdown", view: ViewState(mode: .preview, topLine: 20_000))
    let begins = try await editor.page("""
        const lines = document.querySelectorAll('.cm-content > *');
        const deadline = performance.now() + 5000;
        while (!document.querySelector('.mid-block') && performance.now() < deadline) await new Promise(resolve => setTimeout(resolve, 10));
        return [document.querySelector('.mid-block') !== null, Math.round(window.longest)].join();
        """)
    let parts = begins.split(separator: ",")
    context.check("1 MB is formatted without holding up the page", parts.first == "true" && (Double(parts.last ?? "") ?? .infinity) < 200,
                  "\(megabyte.utf8.count) bytes: \(begins) ms")
    let place = try await editor.bridge.view(one)
    context.check("1 MB opens where it was", abs(place.topLine - 20_000) <= 1, "\(place)")
    context.check("1 MB is not changed", mirror.version == 0)
    try await editor.bridge.close(one)

    // Each block alone is allowed 70 ms for its colors.
    let slow = (0..<40).map { "```ts\n\($0)" + String(repeating: "a<(", count: 8_000) + "\n```\n" }.joined(separator: "\n")
    try await editor.page("window.longest = 0")
    let (codes, _) = try await editor.open("```ts\nlet a\n```\n\n" + slow, kind: "markdown", view: preview)
    let longest = try await editor.page("""
        const deadline = performance.now() + 5000;
        while (!document.querySelector('.tok-keyword') && performance.now() < deadline) await new Promise(resolve => setTimeout(resolve, 10));
        await new Promise(resolve => setTimeout(resolve, 1000));
        return [document.querySelector('.tok-keyword') !== null, Math.round(window.longest)].join();
        """)
    context.check("many slow blocks of code don't add up", longest.hasPrefix("true") && (Double(longest.dropFirst(5)) ?? .infinity) < 200, longest)
    try await editor.bridge.close(codes)

    // One long address in every block, many times over: 100 KB of HTML for each, 400 MB for all.
    let uses = String(repeating: "[a][r] ", count: 50)
    let swollen = (0..<2_000).map { $0 % 2 == 0 ? "\(uses)\n" : "| \(uses) |\n|---|\n" }.joined(separator: "\n")
    let (links, _) = try await editor.open("\(swollen)\n[r]: https://example.com/\(String(repeating: "a", count: 2_000))\n", kind: "markdown", view: preview)
    let html = try await editor.page("""
        const scroller = document.querySelector('.cm-scroller');
        let most = 0, drawn = 0;
        for (let step = 0; step <= 40; step++) {
          scroller.scrollTop = scroller.scrollHeight * step / 40;
          await new Promise(resolve => setTimeout(resolve, 20));
          most = Math.max(most, scroller.innerHTML.length);
          drawn += document.querySelectorAll('.mid-block table').length;
        }
        return [drawn > 40, scroller.scrollTop > 10000, most].join();
        """)
    context.check("only what is near the view is kept as HTML", html.hasPrefix("true,true,") && (Int(html.dropFirst(10)) ?? .max) < 20_000_000, html)
    try await editor.bridge.close(links)

    let (large, _) = try await editor.open(longDocument(15_500), kind: "markdown", view: preview)
    let state = "return [document.querySelector('.mid-large button')?.textContent, document.querySelector('.cm-line').innerText].join()"
    let plain = try await editor.page(state)
    context.check("a file of over 5 MB starts as plain text with a button", plain == "Format,## Part 1", plain)
    try await editor.page("document.querySelector('.mid-large button').click()")
    var formatted = ""
    try await editor.page("""
        const deadline = performance.now() + 10000;
        while (!document.querySelector('.mid-block') && performance.now() < deadline) await new Promise(resolve => setTimeout(resolve, 20));
        """)
    formatted = try await editor.page(state)
    context.check("the button formats it", formatted == ",Part 1", formatted)
    try await editor.bridge.setMode(large, .contents)
    try await editor.bridge.close(large)
}

/// PICTURES=folder DOCUMENT=file on the command line: the document in Preview, for looking at.
@MainActor private func takePictures(_ context: SelfTestContext, _ editor: TestEditor, into folder: URL) async throws {
    let path = ProcessInfo.processInfo.environment["DOCUMENT"] ?? ""
    let text = try String(contentsOfFile: path, encoding: .utf8)
    let kind = ProcessInfo.processInfo.environment["KIND"] ?? "markdown"
    let name = ProcessInfo.processInfo.environment["NAME"] ?? "everything"
    _ = try await editor.open(text, kind: kind, view: preview)
    for width in [1100, 640, 420] {
        for look in [NSAppearance.Name.aqua, .darkAqua] {
            editor.window.appearance = NSAppearance(named: look)
            editor.window.setContentSize(NSSize(width: width, height: 900))
            try await editor.page("""
                const wait = () => new Promise(resolve => setTimeout(resolve, 200));
                await wait();
                document.querySelector('.cm-scroller').scrollTop = 0;
                await wait();
                """)
            for page in 1...6 {
                let image = try await editor.view.takeSnapshot(configuration: nil)
                let bitmap = NSBitmapImageRep(data: image.tiffRepresentation!)!
                let file = "preview-\(name)-\(width)-\(look == .aqua ? "light" : "dark")-\(page).png"
                try bitmap.representation(using: .png, properties: [:])!.write(to: folder.appending(path: file))
                let more = try await editor.page("""
                    const scroller = document.querySelector('.cm-scroller'), before = scroller.scrollTop;
                    scroller.scrollTop += scroller.clientHeight - 60;
                    await new Promise(resolve => setTimeout(resolve, 200));
                    return String(scroller.scrollTop > before);
                    """)
                if more != "true" { break }
            }
        }
    }
    context.check("pictures are taken", true)
}
