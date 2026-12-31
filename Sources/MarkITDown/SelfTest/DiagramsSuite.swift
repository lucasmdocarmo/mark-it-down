import AppKit
import WebKit

extension SelfTestSuite {
    /// Formulas, diagrams and the buttons on code, in the real page. With MID_PICTURES set to a folder it also saves
    /// a picture of each kind there.
    static let diagrams = SelfTestSuite(name: "diagrams") { context in
        let requests = RecordingSchemeHandler()
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.setURLSchemeHandler(requests, forURLScheme: "mid-app")
        let view = WKWebView(frame: .zero, configuration: configuration)
        let bridge = EditorBridge(webView: view)
        let window = makeWindow(showing: view)
        window.orderFrontRegardless()
        defer { window.close() }
        view.load(URLRequest(url: URL(string: "mid-app://app/index.html")!))
        let deadline = ContinuousClock.now + .seconds(10)
        while !bridge.isReady, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        guard bridge.isReady else {
            context.check("page is ready", false)
            return
        }
        @MainActor func run(_ script: String, _ arguments: [String: Any] = [:]) async throws {
            let value = try await view.callAsyncJavaScript(script, arguments: arguments, contentWorld: .page)
            for (name, problem) in (value as? [String: String] ?? ["no result": "\(String(describing: value))"]).sorted(by: { $0.key < $1.key }) {
                context.check(name, problem.isEmpty, problem)
            }
        }
        @MainActor func resize(_ width: CGFloat) async throws {
            window.setContentSize(NSSize(width: width, height: 640))
            _ = try await view.callAsyncJavaScript("""
                const end = performance.now() + 5000;
                while (innerWidth !== width && performance.now() < end) await new Promise((resolve) => setTimeout(resolve, 10));
                """, arguments: ["width": width], contentWorld: .page)
        }

        window.appearance = NSAppearance(named: .aqua)
        try await run(diagramTools)
        /// The files of the libraries asked for so far.
        @MainActor func libraries() -> [String] {
            requests.paths.filter { $0.contains(/mermaid|graphviz|flowchart|sequence|vega|katex/) }
        }
        try await run(checkPlainText)
        context.check("a text without diagrams loads no library", libraries().isEmpty && requests.paths.count > 5,
                      "\(requests.paths)")
        try await run(checkFirstGraph)
        context.check("the first diagram loads its own library only",
                      libraries().count == 1 && libraries()[0].contains("graphviz"), "\(libraries())")
        try await run(checkCancelled)
        try await run(checkEachKind, ["kinds": kinds.map { ["name": $0.name, "language": $0.language, "source": $0.source] }])
        try await run(checkMistakes)
        try await run(checkQueue)
        for (name, language, source) in stuck {
            _ = try await view.callAsyncJavaScript(showStuck, arguments: ["language": language, "source": source], contentWorld: .page)
            var slowest = Duration.zero, isDone = false
            let limit = ContinuousClock.now + .seconds(9)
            while !isDone, ContinuousClock.now < limit {
                let start = ContinuousClock.now
                isDone = try await view.callAsyncJavaScript(
                    "return window.tools.next.changes > 0", arguments: [:], contentWorld: .page) as? Bool ?? false
                slowest = max(slowest, ContinuousClock.now - start)
                try await Task.sleep(for: .milliseconds(20))
            }
            context.check("\(name): the page answers meanwhile", slowest < .milliseconds(200), "\(slowest)")
            try await run(checkStuck, ["name": name, "source": source])
        }
        try await run(checkEnded, ["slow": "digraph { \(slowEdges) }"])
        try await run(checkCode)
        try await run(checkMath)
        context.check("the fonts come from the app", requests.paths.contains { $0.contains(/KaTeX_Math-Italic.*woff2$/) }, "\(requests.paths.suffix(8))")
        try await resize(420)
        try await run(checkNarrow)

        try await run(beforeDark)
        window.appearance = NSAppearance(named: .darkAqua)
        try await run(afterDark)

        guard let folder = ProcessInfo.processInfo.environment["MID_PICTURES"] else { return }
        for width in [1100, 640, 420] {
            try await resize(CGFloat(width))
            for look in ["light", "dark"] {
                window.appearance = NSAppearance(named: look == "dark" ? .darkAqua : .aqua)
                for page in pictures where width != 640 || page.name == "wide-and-wrong" {
                    _ = try await view.callAsyncJavaScript(
                        showPicture, arguments: ["parts": page.parts, "dark": look == "dark"], contentWorld: .page)
                    let picture = try await view.takeSnapshot(configuration: nil)
                    let png = NSBitmapImageRep(data: picture.tiffRepresentation!)!.representation(using: .png, properties: [:])!
                    try png.write(to: URL(filePath: folder).appending(path: "diagrams-\(page.name)-\(width)-\(look).png"))
                }
            }
        }
    }
}

private let kinds: [(name: String, language: String, source: String)] = [
    ("mermaid flowchart", "mermaid", """
        flowchart LR
          A[Open a folder] --> B{Any Markdown?}
          B -->|yes| C(Show the list)
          B -->|no| D[(Empty place)]
          subgraph later
            C --> E[[Read]]
          end
          style C fill:#ffd9a0
        """),
    ("mermaid sequence", "mermaid", """
        sequenceDiagram
          participant Reader
          actor App
          Reader->>App: Open notes.md
          Note right of App: Keeps the bytes
          loop every block
            App-->>Reader: Show it
          end
        """),
    ("mermaid Gantt", "mermaid", """
        gantt
          title A small plan
          dateFormat YYYY-MM-DD
          section Reader
            Preview  :done, a, 2026-01-05, 5d
            Diagrams :active, b, after a, 4d
          section Editor
            Tools    :c, after b, 6d
        """),
    ("mermaid class", "mermaid", """
        classDiagram
          class Buffer {
            +Data bytes
            +text() String
          }
          class Mirror
          Buffer <|-- Mirror
          Buffer "1" --> "*" Edit : has
        """),
    ("dot", "dot", """
        digraph {
          rankdir=LR
          a [label="Lexer"]; b [label="Parser" shape=box]; c [label="Tree" shape=diamond]
          a -> b [label="tokens"]; b -> c; c -> a [style=dashed]
        }
        """),
    ("graphviz", "graphviz", """
        graph {
          subgraph cluster_a { label="First"; style=filled; color=lightgrey; node [style=filled color=white]; x -- y }
          y -- z; z [shape=circle style=filled fillcolor="orange:yellow"]
        }
        """),
    ("flowchart", "flowchart", """
        st=>start: Start
        op=>operation: Read the file
        cond=>condition: Is it text?
        out=>inputoutput: Show it
        e=>end: Done
        st->op->cond
        cond(yes)->out->e
        cond(no)->e
        """),
    ("sequence", "sequence", "Title: A greeting\nAndrew->China: Says Hello\nNote right of China: China thinks\\nabout it\nChina-->Andrew: How are you?\nAndrew->>China: I am good thanks!"),
    ("vega-lite", "vega-lite", #"{"$schema":"https://vega.github.io/schema/vega-lite/v6.json","title":"Pages read","width":320,"height":180,"data":{"values":[{"d":"Mon","n":28,"k":"a"},{"d":"Tue","n":55,"k":"a"},{"d":"Wed","n":43,"k":"b"},{"d":"Thu","n":91,"k":"b"}]},"transform":[{"calculate":"datum.n * 2","as":"m"}],"mark":"bar","encoding":{"x":{"field":"d","type":"nominal","sort":null},"y":{"field":"m","type":"quantitative","title":"pages"},"color":{"field":"k"}}}"#),
]

private let wideFlow = "flowchart LR\n" + (0..<14).map { "n\($0)[Step number \($0)] --> n\($0 + 1)" }.joined(separator: "\n")
private let wideFormula = #"\sum_{i=0}^{n} \left( \frac{a_i x^i + b_i y^i + c_i z^i}{\sqrt{1 + \alpha_i^2 + \beta_i^2}} \right) = \int_0^\infty f(t)\, e^{-st}\, dt + \prod_{k=1}^{m} \left(1 - \frac{q^k}{k!}\right) + \lim_{h \to 0} \frac{g(x+h) - g(x)}{h}"#

private let pictures: [(name: String, parts: [[String: String]])] = {
    func parts(_ range: Range<Int>) -> [[String: String]] { kinds[range].map { ["language": $0.language, "source": $0.source] } }
    return [
        ("mermaid-1", parts(0..<2)),
        ("mermaid-2", parts(2..<4)),
        ("graphviz", parts(4..<6)),
        ("flowchart", parts(6..<7)),
        ("sequence", parts(7..<8)),
        ("vega-lite", parts(8..<9)),
        ("wide-and-wrong", [["language": "mermaid", "source": wideFlow], ["language": "dot", "source": "digraph { a -> }"], ["language": "vega-lite", "source": #"{"mark": "bar", "data": {"url": "x.csv"}}"#]]),
        ("math", [["markdown": "Inline $e^{i\\pi} + 1 = 0$ and \\(\\sqrt{x^2+y^2}\\) in a line, a fraction $\\frac{a}{b}$, and $5 and $10.\n\n$$\n\(wideFormula)\n$$\n\n\\[\\begin{pmatrix} a & b \\\\ c & d \\end{pmatrix} \\mathbb{R}^n\\]\n\nA mistake $\\frac{a$ and one command $\\foo$ that nobody knows.\n\n```math\n\\frac{1}{\n```"]]),
        ("code", [["markdown": "```swift\nlet long = \"\(String(repeating: "a long line of code ", count: 12))\"\nprint(long)\n```\n\n```\nplain\n```"]]),
    ]
}()

/// Everything below is a function body in the page and returns `{check: problem}`, "" for none.
private let diagramTools = #"""
    const tools = window.tools = { ...await import('mid-app://app/selftest.js') };
    // Over the app's own page, a place that scrolls, as Preview is.
    const stage = tools.stage = document.body.appendChild(document.createElement('div'));
    stage.style.cssText = 'position: fixed; inset: 0; overflow: auto; background: Canvas; color: CanvasText; padding: 16px; font: 15px system-ui';
    tools.until = async (condition, limit = 8000) => {
      const end = performance.now() + limit;
      while (!condition() && performance.now() < end) await new Promise((resolve) => setTimeout(resolve, 10));
      return condition();
    };
    tools.show = (language, source, place = stage) => {
      const box = place.appendChild(document.createElement('div'));
      box.changes = 0;
      tools.showDiagram(box, language, source, () => box.changes++);
      return box;
    };
    tools.clear = () => {
      for (const box of stage.querySelectorAll('.mid-diagram')) tools.cancelDiagram(box);
      stage.replaceChildren();
      stage.scrollTop = 0;
    };
    tools.block = async (markdown) => {
      const box = stage.appendChild(document.createElement('div'));
      box.append(tools.sanitize(tools.renderBlock(markdown, tools.collectContext(markdown))));
      await tools.drawMath(box);
      return box;
    };
    return { 'the page has the parts': tools.showDiagram && tools.mathFragment ? '' : Object.keys(tools).join() };
    """#

private let checkPlainText = #"""
    const { tools } = window;
    await tools.block('# Text\n\n```js\nlet a = 1\n```\n\n$5 and $10');
    await new Promise((resolve) => setTimeout(resolve, 100));
    const right = ['mermaid', 'dot', 'graphviz', 'flowchart', 'sequence', 'vega-lite', 'Mermaid'].every(tools.isDiagram)
      && !['js', 'constructor', '', 'vega'].some(tools.isDiagram) && await tools.diagramFor('js') === null;
    tools.clear();
    return { 'the languages': right ? '' : 'wrong' };
    """#

private let checkFirstGraph = #"""
    const { tools } = window;
    const box = tools.show('dot', 'digraph { a -> b }');
    const drawn = await tools.until(() => box.querySelector('svg'));
    tools.clear();
    return { 'the first diagram is drawn': drawn ? '' : box.innerHTML };
    """#

/// The library of the first one isn't there yet, so it is on its way for longer than a frame.
private let checkCancelled = #"""
    const { tools } = window;
    const leaving = tools.show('vega-lite', '{"data":{"values":[{"a":1}]},"mark":"point","encoding":{"x":{"field":"a"}}}');
    const staying = tools.show('dot', 'digraph { staying -> b }');
    await new Promise((resolve) => requestAnimationFrame(() => setTimeout(resolve)));
    const early = !leaving.changes && !staying.changes;
    tools.cancelDiagram(leaving);
    await tools.until(() => staying.changes);
    const empty = !leaving.changes && !leaving.childNodes.length && staying.textContent.includes('staying');
    tools.clear();
    return { 'a diagram cancelled on its way stays empty': early && empty ? '' : `${early} ${leaving.innerHTML.slice(0, 200)}` };
    """#

private let checkEachKind = #"""
    const { tools } = window;
    const results = {};
    for (const { name, language, source } of kinds) {
      const box = tools.show(language, source);
      await tools.until(() => box.changes);
      const svg = box.querySelector(':scope > svg');
      const shapes = [...box.querySelectorAll('path, rect, polygon, circle, ellipse, line, text')]
        .filter((shape) => shape.getBoundingClientRect().width + shape.getBoundingClientRect().height > 1);
      const size = svg?.getBoundingClientRect();
      const words = [...box.querySelectorAll('text')].map((text) => text.textContent).join(' ');
      const renderer = await tools.diagramFor(language);
      results[`${name} is drawn`] = size?.width > 60 && size.height > 40 && shapes.length > 5 && /\w{3}/.test(words)
        && renderer.languages.includes(language) ? '' : `${size?.width} x ${size?.height}, ${shapes.length} shapes: ${box.textContent.slice(0, 200)}`;
      tools.clear();
    }
    return results;
    """#

private let checkMistakes = #"""
    const { tools } = window;
    const results = {};
    // The slow engines draw less than `dot` does.
    const renderer = await tools.diagramFor('dot');
    const ring = (engine) => `digraph { layout="${engine}"; ${Array.from({ length: 180 }, (_, i) => `n${i} -> n${(i + 1) % 180}`).join(';')} }`;
    const said = [];
    for (const engine of ['dot', 'circo', 'fdp:core', 'neato']) {
      said.push(await renderer.render(ring(engine), false, new AbortController().signal).then(() => 'drawn', (error) => error.message));
    }
    results['the slow engines get smaller limits'] = said[0] === 'drawn' && said.slice(1).every((text) => /too large/.test(text)) ? '' : said.join();
    const wrong = {
      mermaid: 'flowchart LR\n  A[x --> B', dot: 'digraph { a -> }', graphviz: '???', flowchart: 'a=>nothing: x\na->b',
      sequence: 'this is not one', 'vega-lite': '{"mark": ',
    };
    for (const [language, source] of Object.entries(wrong)) {
      const box = tools.show(language, source);
      await tools.until(() => box.changes);
      const line = box.querySelector('.mid-problem');
      const readable = line && line.textContent.length > 10 && !/undefined|not a function|\n/.test(line.textContent)
        && line.getBoundingClientRect().height < 20;
      results[`a mistake in ${language} shows a line and the source`] =
        readable && box.querySelector('pre > code')?.textContent === source && !box.querySelector('svg') ? '' : box.innerHTML.slice(0, 400);
      tools.clear();
    }
    return results;
    """#

private let checkQueue = #"""
    const { tools } = window;
    const graph = (name) => `digraph { ${name} -> b }`;
    const names = (box) => box.querySelector('text')?.textContent;
    const near = tools.show('dot', graph('near'));
    const gap = tools.stage.appendChild(document.createElement('div'));
    gap.style.height = '5000px';
    const far = tools.show('dot', graph('far'));
    const cancelled = tools.show('dot', graph('cancelled'), near.parentElement);
    await tools.until(() => near.changes);
    await new Promise((resolve) => setTimeout(resolve, 200));
    const waited = !far.changes && !far.childNodes.length;
    tools.cancelDiagram(cancelled);
    tools.stage.scrollTop = 1e6;
    await tools.until(() => far.changes);
    await new Promise((resolve) => setTimeout(resolve, 100));
    const drawn = names(far) === 'far' && !cancelled.childNodes.length;
    tools.clear();

    const failing = tools.stage.appendChild(document.createElement('div'));
    tools.showDiagram(failing, 'dot', graph('failing'), () => { throw new Error('a mistake in the editor, on purpose'); });
    const after = tools.show('dot', graph('after'));
    await tools.until(() => after.changes, 2000);
    const late = tools.show('dot', graph('late'));
    await tools.until(() => late.changes, 2000);
    const goesOn = after.changes === 1 && late.changes === 1;
    tools.clear();

    // The same drawing twice has ids of its own each time.
    const gradient = 'digraph { a [style=filled fillcolor="red:blue"] }';
    const twins = [tools.show('dot', gradient), tools.show('dot', gradient)];
    await tools.until(() => twins.every((box) => box.changes));
    const ids = [...tools.stage.querySelectorAll('[id]')].map(({ id }) => id);
    const apart = ids.length > 1 && new Set(ids).size === ids.length;
    tools.clear();
    return {
      'a diagram far away waits until it comes near, and a cancelled one is not drawn': waited && drawn ? '' : `${waited} ${drawn}`,
      'a mistake in the editor stops no other diagram': goesOn ? '' : 'stopped',
      'two drawings share no ids': apart ? '' : ids.join(),
    };
    """#

/// Sources that keep a library busy, or break it.
private let stuck: [(name: String, language: String, source: String)] = [
    ("a pattern that never ends", "vega-lite", #"{"data":{"values":[{"a":1}]},"transform":[{"calculate":"test(regexp('^(a+)+$'), 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa!')","as":"b"}],"mark":"point","encoding":{"x":{"field":"b"}}}"#),
    ("rows times rows", "vega-lite", #"{"data":{"values":[{"a":1}]},"transform":[{"calculate":"sequence(1000)","as":"b"},{"calculate":"sequence(1000)","as":"c"},{"flatten":["b"]},{"flatten":["c"]}],"mark":"point","encoding":{"x":{"field":"b","type":"quantitative"},"y":{"field":"c","type":"quantitative"}}}"#),
    ("a shape with very many sides", "dot", "digraph { a [shape=polygon sides=10000000] }"),
    ("a very long drawing", "dot", "digraph { a [peripheries=1000000] }"),
    ("a layout that breaks Graphviz", "dot", "digraph { splines=ortho; \((0..<480).map { "n\($0 * 7 % 200) -> n\($0 * 13 % 200)" }.joined(separator: ";")) }"),
    ("a layout that takes minutes", "dot", "digraph { \(slowEdges) }"),
]

private let slowEdges = (0..<490).map { "n\($0 % 290) -> n\(($0 * 7 + 1 + $0 / 290) % 290)" }.joined(separator: ";")

private let showStuck = #"""
    const { tools } = window;
    tools.documentOpened();
    tools.stuck = tools.show(language, source);
    tools.next = tools.show('dot', 'digraph { next -> b }');
    // Drawn second, but above: a large drawing would push it out of sight.
    tools.stage.prepend(tools.next);
    """#

private let checkStuck = #"""
    const { tools } = window;
    const { stuck, next } = tools;
    const line = stuck.querySelector('.mid-problem')?.textContent ?? '';
    const results = {
      // WebKit gives up the pattern by itself.
      [`${name}: the source is shown`]: name === 'a pattern that never ends' && stuck.querySelector('svg')
        || /^This (diagram|chart) .{10,}/.test(line) && stuck.querySelector('pre > code')?.textContent === source ? '' : stuck.innerHTML.slice(0, 300),
      [`${name}: the next diagram is drawn`]: next.querySelector('text')?.textContent === 'next' ? '' : `not drawn: ${next.innerHTML.slice(0, 300)}`,
    };
    tools.clear();
    return results;
    """#

/// Comes after a layout that was ended because it took too long, so one more is allowed.
private let checkEnded = #"""
    const { tools } = window;
    const start = performance.now();
    const leaving = tools.show('dot', slow);
    await new Promise((resolve) => setTimeout(resolve, 300));
    const refused = tools.show('dot', 'digraph { refused -> b }');
    const chart = tools.show('vega-lite', '{"data":{"values":[{"a":1}]},"mark":"point","encoding":{"x":{"field":"a"}}}');
    const other = tools.show('mermaid', 'flowchart LR\n a --> b');
    tools.cancelDiagram(leaving);
    await tools.until(() => other.changes);
    const took = performance.now() - start;
    const isRefused = [refused, chart].every((box) => /Open the file again/.test(box.querySelector('.mid-problem')?.textContent) && box.querySelector('pre > code'));
    const isDrawn = other.querySelector('svg') && !leaving.childNodes.length;
    tools.clear();

    tools.documentOpened();
    const again = tools.show('dot', 'digraph { again -> b }');
    await tools.until(() => again.changes);
    const isBack = again.querySelector('svg') !== null;
    tools.clear();
    return {
      'a cancelled drawing ends early': took < 3500 ? '' : `${took} ms`,
      'after two that took too long, no other one starts a worker': isRefused && isDrawn ? '' : `${isRefused} ${isDrawn}`,
      'a document opened again gets its diagrams': isBack ? '' : 'none',
    };
    """#

private let checkCode = #"""
    const { tools } = window;
    const source = 'let a = "<b>&amp;";\n\n\tif (a) { ' + 'long '.repeat(200) + '}  \n';
    const box = await tools.block('```js\n' + source + '```');
    const pre = box.querySelector('pre');
    const place = tools.addCodeButtons(pre);
    const [copy, wrap] = place.querySelectorAll('button');
    // The owner's clipboard is left alone: this stands in for the system's part, and answers as it would.
    let copied = null;
    document.execCommand = (command) => {
      const event = new ClipboardEvent('copy', { clipboardData: new DataTransfer(), bubbles: true, cancelable: true });
      document.body.dispatchEvent(event);
      if (command === 'copy' && event.defaultPrevented) copied = event.clipboardData.getData('text/plain');
      return true;
    };
    copy.click();
    const said = copy.textContent;
    delete document.execCommand;
    const wide = pre.scrollWidth > pre.clientWidth;
    const low = pre.offsetHeight;
    wrap.click();
    const wrapped = pre.scrollWidth <= pre.clientWidth && pre.offsetHeight > low && wrap.getAttribute('aria-pressed') === 'true';
    wrap.click();
    const back = pre.offsetHeight === low && wrap.getAttribute('aria-pressed') === 'false';
    tools.clear();
    return {
      'Copy gives the source as it is': copied === source && said === 'Copied' ? '' : JSON.stringify([copied, said]),
      'Wrap switches wrapping for the block': wide && wrapped && back ? '' : `${wide} ${wrapped} ${back}`,
    };
    """#

private let checkMath = #"""
    const { tools } = window;
    const box = await tools.block('a $x^2$ b \\(y\\) c $$z$$ d\n\n$$\n\\frac{a}{b}\n$$\n\n```math\n\\sqrt{2}\n```\n\n`$c$` and $5 and $10');
    const fonts = await tools.until(() => [...document.fonts].some(({ family, status }) => /KaTeX_Math/.test(family) && status === 'loaded'));
    const inline = box.querySelectorAll('.mid-math .katex-html').length;
    const display = box.querySelectorAll('.mid-math-display .katex-display').length;
    const [first] = box.querySelectorAll('p');
    const formula = first.querySelector('.mid-math');
    const range = document.createRange();
    range.selectNodeContents(first.firstChild);
    const text = range.getBoundingClientRect();
    const letters = formula.querySelector('.mathnormal').getBoundingClientRect();
    // The page's timers run between the formulas of a full block.
    let beats = 0;
    const heart = setInterval(() => beats++, 1);
    const many = await tools.block('$\\sqrt{\\frac{x}{y}}$ '.repeat(3000));
    clearInterval(heart);
    const drawn = many.querySelectorAll('.mid-math').length;
    const left = many.querySelectorAll('code').length;
    const said = many.querySelectorAll('.mid-problem').length;
    many.remove();
    const mistakes = await tools.block('$\\frac{a$ and $\\foo$ and $\\href{https://example.com}{x}$');
    const lines = [...mistakes.querySelectorAll('.mid-problem')].map((line) => line.textContent);
    const sources = [...mistakes.querySelectorAll('code')].map((code) => code.textContent);
    const results = {
      'formulas of every kind are drawn': inline === 2 && display === 3 && box.querySelector('code').textContent === '$c$'
        && box.textContent.includes('$5 and $10') ? '' : `${inline} ${display} ${box.innerHTML.slice(0, 300)}`,
      'a block with very many formulas shows some, says so and lets the page work': drawn > 500 && drawn + left === 3000 && said === 1 && beats > 3
        ? '' : `${drawn} ${left} ${said} ${beats}`,
      'the fonts of formulas are there': fonts ? '' : 'none',
      'a formula sits on the line of its text': Math.abs(letters.bottom - text.bottom) < 6 ? '' : `${letters.bottom} ${text.bottom}`,
      'a mistake in a formula shows a line and the source': sources.join('|') === '\\frac{a|\\foo|\\href{https://example.com}{x}'
        && lines.length === 3 && lines.every((line) => line.length > 10 && !line.includes('KaTeX parse')) ? '' : JSON.stringify([lines, sources]),
    };
    tools.clear();
    return results;
    """#

private var checkNarrow: String {
    let quoted = { (text: String) in String(decoding: try! JSONEncoder().encode(text), as: UTF8.self) }
    return """
    const wideFlow = \(quoted(wideFlow)), wideFormula = \(quoted(wideFormula));
    """ + #"""

    const { tools } = window;
    const fitting = tools.show('mermaid', 'flowchart LR\n a[Open a folder] --> b[Show the list] --> c[Read]');
    const box = tools.show('mermaid', wideFlow);
    await tools.until(() => box.changes);
    const sizes = [fitting, box].map((box) => {
      const svg = box.querySelector('svg');
      const { width, height } = svg.getBoundingClientRect();
      const whole = svg.viewBox.baseVal;
      const letters = Math.min(...[...svg.querySelectorAll('text')].map((text) => parseFloat(getComputedStyle(text).fontSize) * width / whole.width));
      return { width, whole: whole.width, letters, place: box.clientWidth, scrolls: box.scrollWidth - box.clientWidth,
        isWhole: Math.abs(width / height - whole.width / whole.height) < 0.5 };
    });
    const [small, large] = sizes;
    const shrunk = small.whole > small.place && small.width <= small.place && small.scrolls <= 0 && small.letters >= 9 && small.isWhole;
    const readable = Math.abs(large.letters - 9) < 0.1 && large.scrolls > 500 && large.isWhole;

    const block = await tools.block(`$$${wideFormula}$$`);
    const place = block.querySelector('.mid-math-display');
    const formula = place.querySelector('.katex-html');
    const start = place.getBoundingClientRect().left;
    const begins = formula.getBoundingClientRect().left >= start - 1;
    const scrolls = place.scrollWidth > place.clientWidth + 50 && place.getBoundingClientRect().right <= innerWidth;
    place.scrollLeft = 1e6;
    const ends = place.scrollLeft > 50;
    const still = tools.stage.scrollWidth <= tools.stage.clientWidth;
    tools.clear();
    return {
      'a wide diagram shrinks to fit': innerWidth === 420 && shrunk ? '' : `${innerWidth}: ${JSON.stringify(small)}`,
      'a very wide one stays readable and scrolls in its own box': readable && still ? '' : `${still} ${JSON.stringify(large)}`,
      'a wide formula scrolls in its own box': begins && scrolls && ends && still ? '' : `${begins} ${scrolls} ${ends} ${still}`,
    };
    """#
}

private let beforeDark = #"""
    const { tools } = window;
    tools.live = Object.entries({
      mermaid: 'flowchart LR\n a --> b', dot: 'digraph { a -> b }', flowchart: 'a=>start: x\nb=>end: y\na->b',
      'vega-lite': '{"data":{"values":[{"a":1}]},"mark":"point","encoding":{"x":{"field":"a"}}}',
    }).map(([language, source]) => [language, tools.show(language, source)]);
    const isDrawn = await tools.until(() => tools.live.every(([, box]) => box.querySelector('svg')));
    tools.light = tools.live.map(([, box]) => box.innerHTML.replace(/mid-diagram-\d+/g, ''));
    return { 'drawn in light': isDrawn ? '' : 'missing' };
    """#

private let afterDark = #"""
    const { tools } = window;
    await tools.until(() => tools.live.every(([, box]) => box.changes === 2));
    const results = { 'the page is dark': matchMedia('(prefers-color-scheme: dark)').matches ? '' : 'light' };
    tools.live.forEach(([language, box], i) => {
      const changed = box.changes === 2 && box.querySelector('svg') && box.innerHTML.replace(/mid-diagram-\d+/g, '') !== tools.light[i];
      results[`${language} is drawn again for a dark page`] = changed ? '' : `${box.changes}`;
    });
    tools.clear();
    return results;
    """#

private let showPicture = #"""
    const { tools } = window;
    await tools.until(() => matchMedia('(prefers-color-scheme: dark)').matches === dark);
    tools.clear();
    const boxes = [];
    for (const { language, source, markdown } of parts) {
      if (language) boxes.push(tools.show(language, source));
      else for (const pre of (await tools.block(markdown)).querySelectorAll('pre:not(.mid-code pre)')) {
        const place = tools.addCodeButtons(pre);
        // As when the pointer is over it.
        place.lastChild.style.opacity = 1;
      }
    }
    await tools.until(() => boxes.every((box) => box.changes));
    await document.fonts.ready;
    await new Promise((resolve) => requestAnimationFrame(() => requestAnimationFrame(resolve)));
    return '';
    """#
