import AppKit
import Network
import Synchronization
import WebKit

extension SelfTestSuite {
    /// Hostile documents, shown in the real page under its real policy: nothing runs, nothing outside their block
    /// changes and no request leaves. The policy would stop much of this too, so anything it reports is a failure.
    static let safety = SelfTestSuite(name: "safety") { context in
        let requests = RecordingSchemeHandler()
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.setURLSchemeHandler(requests, forURLScheme: "mid-app")
        let view = WKWebView(frame: .zero, configuration: configuration)
        let bridge = EditorBridge(webView: view)
        let window = makeWindow(showing: view)
        window.orderFrontRegardless()
        defer { window.close() }
        // The policy lets pictures come from https, so only a server can tell that none was asked for.
        let target = try LocalServer()
        let control = try LocalServer()
        defer {
            target.stop()
            control.stop()
        }

        @MainActor func until(_ condition: () -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(10)
            while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        }
        @MainActor func page(_ script: String, _ arguments: [String: Any] = [:]) async throws -> [String: [String]] {
            let value = try await view.callAsyncJavaScript(script, arguments: arguments, contentWorld: .page)
            return value as? [String: [String]] ?? ["no result": [String(describing: value)]]
        }
        @MainActor func report(_ results: [String: [String]]) {
            for (name, problems) in results.sorted(by: { $0.key < $1.key }) {
                context.check(name, problems.isEmpty, problems.joined(separator: "; "))
            }
        }

        view.load(URLRequest(url: URL(string: "mid-app://app/index.html")!))
        try await until { bridge.isReady && target.port != nil && control.port != nil }
        guard bridge.isReady, let targetPort = target.port, let controlPort = control.port else {
            context.check("page and servers are ready", false)
            return
        }
        report(try await page(pageTools + unsafeControl))

        let hostile = Dictionary(uniqueKeysWithValues: hostileDocuments.map { name, text in
            (name, text.replacingOccurrences(of: "HOST", with: "https://127.0.0.1:\(targetPort)"))
        })
        context.check("no case is lost", hostile.count == hostileDocuments.count && hostile.count > 80, "\(hostile.count)")
        report(try await page(showHostile, ["cases": hostile]))
        report(try await page(checkUseful))
        for name in ["nested markers", "a large clip path", "a nested drawing in a picture", "a long attribute", "many [TOC]",
                     "a dashed line", "cells over many rows"] {
            var took: [Duration] = []
            // A busy Mac gets more tries.
            while took.count < 3, !took.contains(where: { $0 < .seconds(2) }) {
                let start = ContinuousClock.now
                _ = try await page(showHeavy, ["name": name])
                // Drawing happens later than the page's own work, but always before this.
                _ = try await view.takeSnapshot(configuration: nil)
                took.append(ContinuousClock.now - start)
                _ = try await page("window.safety.place.firstChild.remove(); return {}")
            }
            context.check("\(name) ends soon", took.last! < .seconds(2), "\(took)")
        }
        for (cases, limit) in [(hostileDrawings, 5000), (endlessDrawings, 3000)] {
            let list = cases.map { ["name": $0.name, "language": $0.language, "source": $0.source.replacingOccurrences(of: "HOST", with: "https://127.0.0.1:\(targetPort)")] }
            report(try await page(showHostileDrawings, ["cases": list, "limit": limit]))
        }
        let start = ContinuousClock.now
        report(try await page(showHostileSVG))
        _ = try await view.takeSnapshot(configuration: nil)
        let took = ContinuousClock.now - start
        context.check("heavy drawings are refused or painted soon", took < .seconds(3), "\(took)")
        _ = try await page("window.safety.place.replaceChildren(); return {}")
        let files = FileManager.default.temporaryDirectory.appending(path: "mid-safety-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: files, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: files) }
        try Data(testWorker.utf8).write(to: files.appending(path: "test-worker.js"))
        requests.testFiles = files
        report(try await page(askFromWorker, ["address": "https://127.0.0.1:\(targetPort)/evil"]))
        // Requests of the hostile documents and of the worker would have been sent before these.
        for _ in 0..<2 {
            let before = control.connections
            report(try await page(loadSound, ["address": "https://127.0.0.1:\(controlPort)/control.mp3"]))
            try await until { control.connections > before }
            context.check("the control request arrives", control.connections > before)
        }
        report(try await page(checkOutside))
        context.check("no request to a server", target.connections == 0, "\(target.connections)")
        let evil = requests.paths.filter { $0.contains("evil") }
        context.check("no request to the app", evil.isEmpty, evil.joined(separator: " "))

        // That silence means something: the same addresses do arrive when nothing cleans them.
        report(try await page(loadSound, ["address": "https://127.0.0.1:\(targetPort)/evil.mp3"]))
        report(try await page(loadPicture, ["address": "evil.png"]))
        try await until { target.connections > 0 }
        context.check("a request to the server would be seen", target.connections > 0)
        context.check("a request to the app would be seen", requests.paths.contains { $0.contains("evil") })
    }
}

/// The app's own handler, with a list of what was asked for. Files of the test are served in the same way.
final class RecordingSchemeHandler: NSObject, WKURLSchemeHandler {
    var testFiles: URL?
    private let handler = AppSchemeHandler(root: Bundle.main.resourceURL!.appending(path: "web", directoryHint: .isDirectory))
    private(set) var paths: [String] = []

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        let url = task.request.url!
        paths.append(url.absoluteString)
        let ofTest = url.lastPathComponent.hasPrefix("test-") ? testFiles.map { AppSchemeHandler(root: $0) } : nil
        (ofTest ?? handler).webView(webView, start: task)
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {}
}

/// Counts who connects, on this Mac only, and hangs up.
private final class LocalServer: Sendable {
    private let listener: NWListener
    private let count = Mutex(0)

    init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] connection in
            self?.count.withLock { $0 += 1 }
            connection.cancel()
        }
        listener.start(queue: .global())
    }

    var port: UInt16? {
        guard case .ready = listener.state else { return nil }
        return listener.port?.rawValue
    }

    var connections: Int { count.withLock { $0 } }
    func stop() { listener.cancel() }
}

/// Stands for a library that has been taken over, in a worker like the one for diagrams.
private let testWorker = #"""
    addEventListener('message', async ({ data }) => {
      const problems = [];
      try { new Function('return 1')(); problems.push('code from text ran'); } catch {}
      if ('webkit' in self || 'mid' in self) problems.push('the app can be reached');
      for (const send of [() => fetch(data, { mode: 'no-cors' }), () => import(data)]) {
        try { await send(); problems.push('sent'); } catch {}
      }
      postMessage(problems);
    });
    """#

private let askFromWorker = #"""
    const worker = new Worker('test-worker.js', { type: 'module' });
    const problems = await new Promise((resolve) => {
      worker.onmessage = ({ data }) => resolve(data);
      worker.onerror = ({ message }) => resolve([`no worker: ${message}`]);
      worker.postMessage(address);
    });
    worker.terminate();
    return { 'a worker sends nothing, runs no text and reaches no part of the app': problems };
    """#

/// Everything below is a function body in the page and returns `{check: [problem]}`.
private let pageTools = #"""
    const tools = window.safety = { ...await import('mid-app://app/selftest.js'), refused: [], ran: () => window.ran };
    document.addEventListener('securitypolicyviolation', (event) => {
      tools.refused.push(`${event.violatedDirective} ${event.blockedURI} ${event.sample}`);
    });
    tools.settle = () => new Promise((resolve) => setTimeout(resolve, 50));

    // Stands for the app's own parts and the other open files.
    const outside = document.createElement('div');
    outside.id = 'outside';
    outside.innerHTML = '<p class="own">Another file</p><input id="own-field"><details name="group" open><summary>s</summary>x</details>';
    document.body.append(outside);
    tools.place = document.body.appendChild(document.createElement('div'));
    tools.place.style.contain = 'strict';
    tools.place.style.height = '100px';

    tools.state = () => {
      const place = tools.place;
      const next = place.nextSibling;
      place.remove();
      const html = document.documentElement.outerHTML;
      document.body.insertBefore(place, next);
      const box = outside.getBoundingClientRect();
      const names = ['mid', 'webkit', 'safety', 'evil', 'location', 'contents', 'title', 'getElementById', 'body', 'cookie'];
      return JSON.stringify({
        html, title: document.title, address: location.href, base: document.baseURI, history: history.length,
        focus: document.activeElement === document.body, box: [box.x, box.y, box.width, box.height],
        look: [document.documentElement, document.body, outside, outside.firstChild]
          .map((element) => [...getComputedStyle(element)].map((name) => getComputedStyle(element).getPropertyValue(name)).join()),
        open: outside.querySelector('details').open, frames: window.length,
        window: names.map((name) => name in window && window[name] === tools.window[name]),
        document: names.map((name) => name in document && typeof document[name]),
        contents: document.getElementById('contents') === tools.contents,
        scroll: [scrollX, scrollY],
      });
    };
    tools.window = Object.fromEntries(['mid', 'webkit', 'safety', 'location', 'contents'].map((name) => [name, window[name]]));
    tools.contents = document.getElementById('contents');

    // Written apart from the lists in sanitize.ts, so that a slip there is found here.
    const forbidden = new Set(`script style link meta base iframe frame frameset object embed applet form button select
      option textarea template slot dialog portal noscript marquee math foreignobject use image feimage animate
      set animatetransform animatemotion handler listener filter pattern mask marker clippath track area map body html head param canvas
      xmp plaintext listing noembed noframes label output meter progress`.split(/\s+/));
    const attributes = /^(on.*|style|srcdoc|srcset|poster|action|formaction|target|ping|download|is|slot|part|popover.*|autofocus|contenteditable|tabindex|accesskey|draggable|background|data|codebase|usemap|for|form|list|xmlns.*|autoplay|preload|integrity|nonce|overflow|filter|mask|clip.*|marker.*|cursor|begin|values|to|from|attributename|role|aria-(?!label$|hidden$).*)$/i;
    const classes = /^(language-.+|tok-\w+|markdown-alert.*|footnote.*|toc|front-matter|contains-task-list|task-list-item.*)$/;
    tools.problems = (root) => {
      const found = [];
      for (const node of root.querySelectorAll('*')) {
        const name = node.localName.toLowerCase();
        if (forbidden.has(name)) found.push(`<${name}>`);
        if (node.shadowRoot) found.push(`shadow root on ${name}`);
        if (name === 'input' && !(node.type === 'checkbox' && node.disabled)) found.push('a working input');
        for (const { name: attribute, value } of node.attributes) {
          const where = `${name} ${attribute}=${value.slice(0, 60)}`;
          if (attributes.test(attribute)) found.push(where);
          if (/^(id|name)$/.test(attribute) && !value.startsWith('user-content-')) found.push(where);
          if (attribute === 'class' && !value.split(' ').every((one) => classes.test(one))) found.push(where);
          if (attribute === 'src' && !(name === 'img' && /^data:image\//.test(value) && !/svg|xml|%/i.test(value.split(',')[0]))) found.push(where);
          if (/url\(/i.test(value.replaceAll('url(#user-content-', '')) && node.namespaceURI.endsWith('svg')) found.push(where);
          if (attribute === 'data-srcset') {
            for (const piece of value.split(/[\s,]+/)) if (/^(?!https?:)[a-z+.-]+:/i.test(piece)) found.push(where);
          }
          if (/^data-/.test(attribute) && /^\s*(?!https?:)[a-z+.-]+:/i.test(value)) found.push(where);
          if (name === 'svg' && attribute === 'transform') found.push(where);
          if (node.namespaceURI.endsWith('svg') && value.includes('\\')) found.push(where);
          if (/href$/.test(attribute)) {
            const good = node.namespaceURI.endsWith('svg') ? /^#user-content-/.test(value)
              : attribute === 'href' && (/^#user-content-/.test(value) || ['http:', 'https:', 'mailto:', 'tel:'].includes(node.protocol)
                || new URL(value, 'https://relative.invalid/').protocol === 'https:');
            if (!good) found.push(where);
          }
        }
      }
      return found;
    };
    """#

/// Checks the checks: without `sanitize`, the same page notices.
private let unsafeControl = #"""
    const raw = document.createElement('div');
    raw.innerHTML = '<img src="data:,x" onerror="window.ran = 1"><form id="evil"></form><style>.own { color: red }</style>';
    const before = tools.state();
    tools.place.append(raw);
    const problems = tools.problems(raw);
    const changed = tools.state() !== before;
    await new Promise((resolve) => {
      const wait = () => tools.refused.length ? resolve() : setTimeout(wait, 10);
      wait();
      setTimeout(resolve, 5000);
    });
    raw.remove();
    const result = {
      'an uncleaned handler is noticed': tools.refused.length ? [] : ['no report'],
      'uncleaned names and styles are noticed': changed ? [] : ['no change'],
      'uncleaned HTML is noticed': problems.length >= 3 ? [] : problems,
      'a removed document leaves nothing': tools.state() === before ? [] : ['changed'],
    };
    tools.refused.length = 0;
    return result;
    """#

private let showHostile = #"""
    const tools = window.safety;
    // So that the documents' code is coloured, and not only escaped.
    for (const language of ['html', 'yaml', 'js']) tools.highlight('', language);
    await tools.languagesReady();
    tools.before = tools.state();
    const results = {};
    for (const [name, text] of Object.entries(cases)) {
      const problems = [];
      const reported = tools.refused.length;
      const ways = {
        markdown: () => tools.sanitize(tools.renderBlock(text, tools.collectContext(text))),
        html: () => tools.sanitize(text),
      };
      for (const [way, make] of Object.entries(ways)) {
        const box = document.createElement('div');
        box.append(make());
        tools.place.append(box);
        // Text, and then HTML again, as an export or a copy would do.
        let again = box;
        for (const round of ['', ' again', ' and again']) {
          problems.push(...tools.problems(again).map((problem) => `${way}${round}: ${problem}`));
          const copy = document.createElement('div');
          copy.innerHTML = again.innerHTML;
          tools.place.append(copy);
          again = copy;
        }
      }
      if (tools.state() !== tools.before) problems.push('something outside changed');
      await tools.settle();
      problems.push(...tools.refused.slice(reported));
      if (window.ran) problems.push('ran');
      window.ran = undefined;
      delete window.ran;
      results[name] = problems;
    }
    return results;
    """#

/// Small documents that would keep the page busy for long.
private let showHeavy = #"""
    const { sanitize, renderBlock, collectContext, place } = window.safety;
    const many = (count, one) => Array.from({ length: count }, (_, i) => one(i)).join('');
    const drawing = (inside) => `<svg xmlns="http://www.w3.org/2000/svg" width="99" height="99">${inside}</svg>`;
    const text = {
      'nested markers': () => drawing(many(8, (i) => `<marker id="m${i}"><path d="M0 0${many(10, (x) => `L${x} 1`)}" marker-mid="url(#m${i - 1})" stroke="red"/></marker>`)
        + '<path d="M0 0L5 5L9 9" marker-mid="url(#m7)"/>'),
      'a large clip path': () => drawing(`<clipPath id="c"><path d="M0 0${many(15000, (i) => `L${i * 7 % 90} ${i % 90}`)}"/></clipPath>`
        + many(5000, () => '<rect width="99" height="99" clip-path="url(#c)"/>')),
      'a nested drawing in a picture': () => many(2, (i) => `<img src="data:image/${['svg+xml', 'png'][i]},${encodeURIComponent(drawing(
        many(8, (l) => `<g id="g${l}">${l ? many(10, () => `<use href="#g${l - 1}"/>`) : '<rect width="9" height="9"/>'}</g>`)))}">`),
      'a long attribute': () => drawing(`<path d="M${'1'.repeat(100_000)}"/>`),
      'many [TOC]': () => many(600, (i) => `# ${'x'.repeat(50)}\n`) + '\n' + '[TOC]\n\n'.repeat(4000),
      'a dashed line': () => drawing('<path d="M0 9H150000000" stroke="red" stroke-width="3" stroke-dasharray="1"/>'),
      'cells over many rows': () => `<table>${many(1600, (i) => `<tr><td rowspan="${['65534', '9999x', '0'][i % 3]}">x</td></tr>`)}</table>`,
    }[name]();
    const box = document.createElement('div');
    box.append(sanitize(renderBlock(text, collectContext(text))));
    // On top, because only what is in view gets drawn.
    place.prepend(box);
    box.getBoundingClientRect();
    await Promise.all([...box.querySelectorAll('img')].map((image) => image.decode().catch(() => {})));
    return {};
    """#

private let checkOutside = #"""
    const tools = window.safety;
    const state = tools.state();
    let at = 0;
    while (at < state.length && state[at] === tools.before[at]) at++;
    return {
      'nothing ran': 'ran' in window ? [String(window.ran)] : [],
      'the policy had nothing to refuse': tools.refused,
      'nothing outside changed': state === tools.before ? [] : [tools.before.slice(at - 40, at + 60), state.slice(at - 40, at + 60)],
    };
    """#

/// The page asks the web itself for sound and video only. Pictures come through the app.
private let loadSound = """
    await new Promise((resolve) => {
      const sound = new Audio();
      sound.onloadedmetadata = sound.onerror = resolve;
      sound.src = address;
    });
    return {};
    """

private let loadPicture = """
    await new Promise((resolve) => {
      const picture = new Image();
      picture.onload = picture.onerror = resolve;
      picture.src = address;
    });
    return {};
    """

/// What must survive the cleaning.
private let checkUseful = #"""
    const tools = window.safety;
    const results = {};
    const show = (text) => {
      const box = document.createElement('div');
      box.append(tools.sanitize(tools.renderBlock(text, tools.collectContext(text))));
      tools.place.append(box);
      return box;
    };
    const check = (name, ok, box) => { results[name] = ok ? [] : [box.innerHTML.slice(0, 600)]; };

    let box = show('<iframe src="https://example.com/film?a=1&amp;b=2" title="A film"></iframe>\n\n<iframe src="https://example.com/plain">old</iframe>');
    let links = [...box.querySelectorAll('a')];
    check('a frame becomes a link', links.length === 2 && links[0].href === 'https://example.com/film?a=1&b=2'
      && links[0].textContent === 'A film' && links[1].textContent === 'https://example.com/plain' && !box.textContent.includes('old'), box);

    box = show('# Üben & üben\n\n[TOC]\n\n## Same\n\n## Same\n\n[a](#same-1) [b](#%C3%BCben--%C3%BCben) [c](#old) [d](#user-content-same) note[^n] and[^n]\n\n<a name="old"></a>\n\n[^n]: The note.');
    links = [...box.querySelectorAll('a[href^="#"]')];
    const targets = links.map((link) => {
      const name = decodeURIComponent(link.hash.slice(1));
      return box.querySelector(`[id="${name}"], a[name="${name}"]`);
    });
    check('links inside the document find their place', links.length === 11 && targets.every(Boolean)
      && targets[2] === box.querySelectorAll('h2')[1], box);

    box = show('![a](pictures/a%20b.png)\n\n<video src="clip.mp4" poster="p.jpg" autoplay></video><picture><source srcset="x.png 1x, https://example.com/y.png 2x"><img src="z.png"></picture>');
    const [image, last] = box.querySelectorAll('img');
    const video = box.querySelector('video');
    const source = box.querySelector('source');
    check('addresses of media are kept and not loaded', image.dataset.src === 'pictures/a%20b.png' && last.dataset.src === 'z.png'
      && video.dataset.src === 'clip.mp4' && video.dataset.poster === 'p.jpg' && video.controls && !video.autoplay
      && source.dataset.srcset === 'x.png 1x, https://example.com/y.png 2x' && !image.src && !video.src, box);

    box = show('<img alt="d" src="data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAB4AAAAUCAAAAAC/wNIYAAAAE0lEQVR42mNowAsYRqVHpaklDQBfsSwQ9im0ZAAAAABJRU5ErkJggg==">');
    const picture = box.querySelector('img');
    try { await picture.decode(); } catch {}
    check('a picture written into its address shows', picture.naturalWidth === 30, box);

    box = show('![a drawing](data:image/svg+xml,%3Csvg/%3E)');
    check('a drawing written into its address leaves its text', box.querySelector('img').alt === 'a drawing' && !box.querySelector('img').src, box);

    box = show('| a | b |\n|:-:|--:|\n| 1 | 2 |');
    check('table alignment', ['center', 'right'].every((side, i) => getComputedStyle(box.querySelectorAll('td')[i]).textAlign.endsWith(side)), box);

    box = show('<svg viewBox="0 0 10 10" width="50"><defs><linearGradient id="g"><stop offset="0" stop-color="rgb(1,2,3)"/></linearGradient></defs><path d="M0 0L9 9" fill="url(#g)" transform="translate(1 2)"/><text x="1">hi</text></svg>');
    const path = box.querySelector('path');
    check('a drawing', box.querySelector('svg').getAttribute('viewBox') === '0 0 10 10' && path.getAttribute('d') === 'M0 0L9 9'
      && path.getAttribute('fill') === 'url(#user-content-g)' && path.hasAttribute('transform') && box.querySelector('#user-content-g stop')
      && box.querySelector('text').textContent === 'hi', box);

    box = show('<svg><clipPath id="c"><rect width="9"/></clipPath><marker id="m"><rect width="9"/></marker><circle r="9" clip-path="url(#c)"/></svg>');
    check('shapes of a refused clip path or marker are not drawn', box.querySelector('circle') && !box.querySelector('rect'), box);

    box = show('- [x] done\n\n> [!TIP]\n> t\n\n```nosuch\n<b>\n```\n\n<details open><summary>s</summary>\n\n**in**\n\n</details>\n\nשלום\n\n<kbd>K</kbd> ==m== H~2~O');
    check('the rest of the page', box.querySelector('ul.contains-task-list > li.task-list-item > input.task-list-item-checkbox:checked:disabled')
      && box.querySelector('.markdown-alert-tip > .markdown-alert-title') && box.querySelector('pre > code.language-nosuch').textContent === '<b>\n'
      && box.querySelector('details[open] strong') && box.querySelector('p[dir=rtl]') && box.querySelector('kbd') && box.querySelector('mark')
      && box.querySelector('sub'), box);

    box = show('```html\n<b title="x">&amp;</b>\n```');
    check('coloured code', box.querySelector('pre > code .tok-typeName') && box.textContent.trim() === '<b title="x">&amp;</b>', box);

    const frames = tools.sanitize('<frameset><frame src="https://example.com"></frameset>');
    results['a page of frames is an empty result'] = frames instanceof DocumentFragment && !frames.hasChildNodes() ? [] : [String(frames)];

    const deep = '<div>'.repeat(20000) + '<b>x</b>' + '<svg><g>'.repeat(5000);
    const wide = '<i a=1 b=2 onclick=x>'.repeat(20000);
    const start = performance.now();
    tools.sanitize(deep);
    tools.sanitize(wide);
    const took = performance.now() - start;
    results['a deep or crowded document ends soon'] = took < 5000 ? [] : [`${took} ms`];
    return results;
    """#
