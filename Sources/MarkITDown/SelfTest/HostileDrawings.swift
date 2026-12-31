/// Hostile formulas and diagrams for the suite `safety`. HOST and `evil` mean the same as in `hostileDocuments`.
let hostileDrawings: [(name: String, language: String, source: String)] = [
    ("mermaid: a document asks for less safety", "mermaid", """
        ---
        config:
          securityLevel: loose
          htmlLabels: true
          imageLabels: true
          linkSchemes: [javascript]
          flowchart: {htmlLabels: true}
        ---
        %%{init: {"securityLevel": "loose", "htmlLabels": true, "themeCSS": "* { background: url(HOST/evil) }", "fontFamily": "x; background: url(HOST/evil)"}}%%
        flowchart LR
          A["<img src=evil onerror=ran=1><script>ran=1</script><b>b</b>"] --> B
          click A "javascript:ran=1"
          click B "HOST/evil"
        """),
    ("mermaid: callbacks and pictures", "mermaid", """
        flowchart LR
          A --> B@{ img: "HOST/evil.png", label: "x" }
          click A call alert(1)
        """),
    ("mermaid: styles", "mermaid", "flowchart LR\n  A --> B\n  style A fill:url(HOST/evil),background:url(HOST/evil)"),
    ("mermaid: sequence", "mermaid", """
        sequenceDiagram
          participant A as <img src=evil onerror=ran=1>
          link A: Go @ javascript:ran=1
          A->>B: </text></svg><img src=evil onerror=ran=1>
        """),
    ("sequence", "sequence", "A->B: </text></svg><img src=evil onerror=ran=1>\nNote right of B: <script>ran=1</script>"),
    ("dot: links, pictures and HTML", "dot", """
        digraph "</title><script>ran=1</script>" {
          stylesheet="HOST/evil.css"
          a [URL="javascript:ran=1" tooltip="<img src=evil onerror=ran=1>" image="HOST/evil.png" id="outside" class="own"]
          b [shape=none label=<<table href="javascript:ran=1"><tr><td>x</td><td><img src="HOST/evil.png"/></td></tr></table>>]
          a -> b [label="</text></svg><img src=evil onerror=ran=1>" fillcolor="url(HOST/evil)"]
        }
        """),
    ("flowchart: links, functions and pictures", "flowchart", """
        st=>start: </text><img src=evil onerror=ran=1>:>javascript:ran=1
        own=>operation: x:$evil
        e=>end: End:>HOST/evil
        st->own->e
        st@>own({"stroke":"url(HOST/evil.png)","fill":"url(HOST/evil.png)","src":"HOST/evil.png","href":"javascript:ran=1"})@>e({"stroke":"Red"})
        """),
    ("flowchart: a style for every object", "flowchart", #"""
        a=>start: a
        b=>end: b
        a->b
        a@>__proto__({"b":{"fill":"url(mid-app://app/evil.png\u0029"}})
        """#),
    ("flowchart: a shape named like the start of every object", "flowchart", "a=>start: a\nb=>end: b\n__proto__(get, x)->a\na->b"),
    ("flowchart: a shape named like a part of every object", "flowchart", "a=>start: a\nb=>end: b\nconstructor(hasOwn, x)->a\na->b"),
    ("flowchart: a connection named like a part of the shape", "flowchart", """
        a=>start: a
        b=>operation: b
        c(b={"fill":"url(HOST/evil.png)"})=>end: c
        a(lineStyle, x)->c
        a(__proto__, x)->b
        a->b->c
        """),
    ("flowchart: a shape defined twice", "flowchart", #"""
        a=>start: A
        b=>end: B
        a->b
        a@>b({"fill":"url(mid-app://app/evil.png\u0029"})
        a=>start: A2
        """#),
    ("flowchart: a line with a picture", "flowchart", #"""
        a=>start: A
        b=>end: B
        a->b
        a@>b({"stroke":"url(mid-app://app/evil.png\u0029","fill":"url(mid-app://app/evil.png\u0029","src":"evil.png"})
        """#),
    ("vega-lite: data from elsewhere", "vega-lite", #"{"data":{"url":"HOST/evil.json"},"mark":"bar","encoding":{"x":{"field":"a"}}}"#),
    ("vega-lite: lookup from elsewhere", "vega-lite", #"{"data":{"values":[{"a":1}]},"transform":[{"lookup":"a","from":{"data":{"url":"evil.csv"},"key":"a","fields":["b"]}}],"mark":"bar","encoding":{"x":{"field":"b"}}}"#),
    ("vega-lite: links and pictures", "vega-lite", #"{"data":{"values":[{"a":1,"u":"HOST/evil.png","l":"javascript:ran=1"}]},"mark":"image","encoding":{"url":{"field":"u"},"href":{"field":"l"},"x":{"field":"a"},"tooltip":{"value":"<img src=evil onerror=ran=1>"}}}"#),
    ("vega-lite: code in expressions", "vega-lite", #"{"data":{"values":[{"a":1}]},"transform":[{"calculate":"[].constructor.constructor('ran=1')()","as":"b"}],"mark":"bar","encoding":{"x":{"field":"b"}}}"#),
    ("vega-lite: code through a parameter", "vega-lite", #"{"params":[{"name":"p","expr":"replace('x', 'x', window.eval('ran=1'))"}],"data":{"values":[{"a":1}]},"mark":"bar","encoding":{"x":{"field":"a"}}}"#),
    ("math: links, pictures and styles", "math", #"\href{javascript:ran=1}{x} \url{HOST/evil} \includegraphics{HOST/evil.png}"#),
    ("math: HTML", "math", #"\htmlStyle{position:fixed;inset:0}{x} \htmlId{outside}{x} \htmlClass{own}{x} \htmlData{x=1}{x}"#),
    ("math: HTML in text", "math", #"\text{<img src=evil onerror=ran=1>} </span><script>ran=1</script>"#),
    ("math: colours", "math", #"\textcolor{red;background:url(HOST/evil)}{x}"#),
    ("math: a colour that is not one", "math", #"\color{expression(ran=1)}x"#),
]

/// Small sources that ask for a lot of work. Each must end soon, drawn or not.
let endlessDrawings: [(name: String, language: String, source: String)] = [
    ("dot: many lines from few names", "dot",
     "digraph { {\((0..<400).map { "a\($0)" }.joined(separator: " "))} -> {\((0..<400).map { "b\($0)" }.joined(separator: " "))} }"),
    ("dot: more rounds", "dot", "digraph { layout=fdp; maxiter=100000000; \((0..<200).map { "n\($0) -> n\($0 * 7 % 200)" }.joined(separator: ";")) }"),
    ("dot: a circle of many", "dot", "digraph { layout=\"circo:core\"; \((0..<490).map { "n\($0 % 250) -> n\(($0 * 7 + 1 + $0 / 250) % 250)" }.joined(separator: ";")) }"),
    ("dot: more rounds, written in parts", "dot",
     "digraph { t=<\">; \"lay\" /* */ + \"out\"=fdp; \"max\" + \"iter\"=100000000; u=<\">; \((0..<200).map { "n\($0) -> n\($0 * 7 % 200)" }.joined(separator: ";")) }"),
    ("mermaid: many lines from few names", "mermaid",
     "flowchart LR\n\((0..<300).map { "a\($0)" }.joined(separator: " & ")) --> \((0..<300).map { "b\($0)" }.joined(separator: " & "))"),
    ("vega-lite: a billion rows", "vega-lite", #"{"data":{"sequence":{"start":0,"stop":1e9}},"mark":"point","encoding":{"x":{"field":"data"}}}"#),
    ("vega-lite: a billion rows in an expression", "vega-lite", #"{"data":{"values":[{"a":1}]},"transform":[{"calculate":"sequence(1e9)","as":"b"},{"flatten":["b"]}],"mark":"point","encoding":{"x":{"field":"b"}}}"#),
    ("vega-lite: a billion letters", "vega-lite", #"{"data":{"values":[{"a":1}]},"transform":[{"calculate":"pad('a', 1e9, 'b', 'left')","as":"b"}],"mark":"text","encoding":{"text":{"field":"b"}}}"#),
    ("vega-lite: a billion marks on an axis", "vega-lite", #"{"data":{"values":[{"a":1}]},"mark":"point","encoding":{"x":{"field":"a","type":"quantitative","axis":{"tickCount":1e9}}}}"#),
    ("vega-lite: a billion missing rows", "vega-lite", #"{"data":{"values":[{"a":1,"b":2}]},"transform":[{"impute":"b","key":"a","keyvals":{"start":0,"stop":1e9},"value":0}],"mark":"point","encoding":{"x":{"field":"a"},"y":{"field":"b"}}}"#),
    ("vega-lite: very small bins", "vega-lite", #"{"data":{"values":[{"a":1},{"a":99}]},"mark":"bar","encoding":{"x":{"field":"a","bin":{"step":1e-7}},"y":{"aggregate":"count"}}}"#),
    ("vega-lite: a very fine net", "vega-lite", #"{"data":{"graticule":{"step":[1e-4,1e-4]}},"mark":"geoshape","projection":{"type":"mercator"}}"#),
    ("math: a macro that calls itself", "math", #"\def\a{\a\a}\a"#),
    ("math: a long macro used often", "math", #"\def\a{"# + String(repeating: "x", count: 5000) + "}" + String(repeating: #"\a "#, count: 900)),
    ("math: a macro that doubles", "math", #"\def\a{xx}"# + String(repeating: #"\edef\a{\a\a}"#, count: 40) + #"\a"#),
    ("math: very deep", "math", String(repeating: #"\sqrt{"#, count: 1500) + "x" + String(repeating: "}", count: 1500)),
    ("math: a very large box", "math", #"\rule{99999em}{99999em}"#),
]

/// Functions of the page, like the ones in SafetySuite.swift. `tools` is made there.
let showHostileDrawings = #"""
    const tools = window.safety;
    const results = { 'nothing outside changed until here': tools.state() === tools.before ? [] : ['changed'] };
    // The documents shown so far make every comparison slow.
    tools.place.replaceChildren();
    // KaTeX's sheet belongs to the app, so it is there before the page is compared.
    await tools.mathFragment('x', false);
    tools.before = tools.state();
    // Taken now, because the drawings are about to try to change them.
    const { getOwnPropertyDescriptor, getPrototypeOf } = Object, { ownKeys } = Reflect;
    const basics = [Object, Object.prototype, Array, Array.prototype, Function.prototype, String.prototype].map((object) => ({
      object, parent: getPrototypeOf(object), parts: ownKeys(object).map((key) => [key, getOwnPropertyDescriptor(object, key)]),
    }));
    const changedBasics = () => basics.some(({ object, parent, parts }) => getPrototypeOf(object) !== parent
      || ownKeys(object).length !== parts.length || parts.some(([key, was]) => {
        const is = getOwnPropertyDescriptor(object, key);
        return !is || is.value !== was.value || is.get !== was.get || is.set !== was.set;
      }));
    // The names a drawing may use, written apart from the lists in svg.ts.
    const elements = /^(svg|g|path|rect|circle|ellipse|line|polyline|polygon|text|tspan|title|desc|defs|linearGradient|radialGradient|stop|clipPath|marker)$/;
    const wrong = (root, isMath) => {
      const found = [];
      for (const node of root.querySelectorAll('*')) {
        if (!isMath && !elements.test(node.localName)) found.push(`<${node.localName}>`);
        if (isMath && /^(a|img|script|style|iframe|object|embed|form|input)$/i.test(node.localName)) found.push(`<${node.localName}>`);
        for (const { name, value } of node.attributes) {
          const where = `${node.localName} ${name}=${value.slice(0, 60)}`;
          if (/^on|href|src|action|^data-/i.test(name)) found.push(where);
          if (!isMath && /^(style|class|filter)$/.test(name)) found.push(where);
          if (name === 'id' && !/^mid-diagram-\d+-/.test(value)) found.push(where);
          if (/url\((?!#mid-diagram-)/i.test(value)) found.push(where);
          if (isMath && name === 'style' && /position:\s*(fixed|sticky)|background|expression/i.test(value)) found.push(where);
        }
      }
      return found;
    };
    for (const { name, language, source } of cases) {
      const problems = [];
      const reported = tools.refused.length;
      const box = document.createElement('div');
      tools.place.append(box);
      let refusal = '';
      tools.documentOpened();
      const start = performance.now();
      if (language === 'math') {
        box.append(await tools.mathFragment(source, true));
      } else {
        const renderer = await tools.diagramFor(language);
        try { box.append(await renderer.render(source, false, AbortSignal.timeout(2500))); } catch (error) { refusal = String(error.message); }
      }
      // With painting, which is where repeated parts cost.
      await new Promise((resolve) => requestAnimationFrame(() => setTimeout(resolve)));
      const took = performance.now() - start;
      if (took > limit) problems.push(`${Math.round(took)} ms`);
      if (box.querySelector('.mid-problem')) refusal = box.querySelector('.mid-problem').textContent;
      if (!refusal) problems.push(...wrong(box, language === 'math'));
      if (/^(undefined|null|.*is not (a function|an object).*|)$/.test(refusal) && !box.childNodes.length) problems.push(`no reason: ${refusal}`);
      box.remove();
      await tools.settle();
      if (changedBasics()) problems.push('parts of the language changed');
      if (tools.state() !== tools.before) problems.push('something outside changed');
      problems.push(...tools.refused.slice(reported));
      if ('ran' in window) problems.push('ran');
      delete window.ran;
      results[name] = problems;
    }
    return results;
    """#

/// What no renderer draws, given to `cleanDrawing` itself: parts that repeat each other, and everything it must remove.
let showHostileSVG = #"""
    const tools = window.safety;
    const results = {};
    const svg = (inner) => `<svg viewBox="0 0 100 100" width="100" height="100">${inner}</svg>`;
    const shapes = (count) => '<path d="M0 0L9 9L20 3L40 40"/>'.repeat(count);
    const levels = Array.from({ length: 9 }, (_, i) =>
      `<marker id="m${i}" markerWidth="9" markerHeight="9"><path d="M0 0L1 1L2 2L3 3L4 4L5 5L6 6L7 7L8 8L9 9" marker-mid="url(#m${i + 1})" marker-start="url(#m${i + 1})" marker-end="url(#m${i + 1})"/></marker>`).join('');
    const uses = Array.from({ length: 9 }, (_, i) => `<g id="u${i}">${`<use href="#u${i + 1}"/>`.repeat(10)}</g>`).join('');
    const clips = Array.from({ length: 9 }, (_, i) =>
      `<clipPath id="c${i}" clip-path="url(#c${i + 1})"><path d="M0 0H9V9" clip-path="url(#c${i + 1})"/><path d="M0 0H9V9" clip-path="url(#c${i + 1})"/></clipPath>`).join('');
    const heavy = {
      'markers inside markers': svg(levels + '<path d="M0 0L9 9L20 3" marker-mid="url(#m0)" marker-end="url(#m0)" stroke="red"/>'),
      'parts that use parts': svg(uses + '<use href="#u0"/>' + shapes(1)),
      'clips inside clips': svg(clips + `<g clip-path="url(#c0)">${shapes(1)}</g>`),
      'a large clip used often': svg(`<clipPath id="c">${shapes(1000)}</clipPath>` + '<path d="M0 0H9V9" clip-path="url(#c)"/>'.repeat(1000)),
      'a large clip of one long line, used often': svg(`<clipPath id="c"><path d="M0 0${'L9 9L3 40'.repeat(5000)}"/></clipPath>` + '<path d="M0 0H9V9" clip-path="url(#c)"/>'.repeat(5000)),
      'a large arrowhead': svg(`<marker id="m">${shapes(1000)}</marker>` + '<path d="M0 0H9V9" marker-end="url(#m)"/>'.repeat(1000)),
      'arrowheads and clips that take over dashes and arrowheads from their surroundings': svg(
        '<g stroke="red" stroke-dasharray="1" marker-start="url(#m)" marker-end="url(#m)"><marker id="m" markerWidth="9" markerHeight="9"><path d="M0 0H9"/></marker>'
        + '<clipPath id="c"><path d="M0 0H99V99"/></clipPath><path d="M0 0H9V9" clip-path="url(#c)"/></g>'),
      'very many shapes': svg(shapes(30_000)),
      'a large attribute': svg(`<path d="M${'1'.repeat(1_000_000)}" fill="${'a'.repeat(500_000)}"/>`),
      'a large dashed line': svg('<path d="M0 0H10000000" stroke="red" stroke-dasharray="1"/>'),
      'a line of many large dashed parts': svg(`<g stroke="red" stroke-dasharray="1 1"><path d="M0 0${'H90000H0'.repeat(500)}"/></g>`),
      'many large dashed lines': svg('<line x2="90000" stroke="red" stroke-dasharray="1"/>'.repeat(500)),
      'a large polygon with dashes': svg(`<polygon points="${'0 0 90000 9 '.repeat(500)}" stroke="red" stroke-dasharray="1"/>`),
      'very small dashes': svg('<path d="M0 0H90000" stroke="red" stroke-dasharray="0.00001"/><path d="M0 0H90000" stroke="red" stroke-dasharray="0.001%"/>'),
      'very deep groups': svg('<g opacity=".5">'.repeat(400) + shapes(1) + '</g>'.repeat(400)),
    };
    for (const [name, markup] of Object.entries(heavy)) {
      // What is kept stays, one over the other in view: the suite then waits until all of it is painted.
      const box = tools.place.appendChild(document.createElement('div'));
      box.style.cssText = 'position: absolute; top: 0';
      box.className = 'kept';
      const start = performance.now();
      let refused = false;
      try { box.append(tools.cleanDrawing(markup, 'x')); } catch { refused = true; }
      await new Promise((resolve) => requestAnimationFrame(() => setTimeout(resolve)));
      const took = performance.now() - start;
      const kept = box.querySelectorAll('use, marker [marker-end], marker [marker-start], [marker-mid]:not([marker-mid="none"]), clipPath [clip-path], clipPath[clip-path], [stroke-dasharray*="0.0"]').length
        + [...box.querySelectorAll('marker *, clipPath *')].map((part) => getComputedStyle(part))
          .filter((look) => look.strokeDasharray !== 'none' || look.markerStart !== 'none' || look.markerMid !== 'none' || look.markerEnd !== 'none').length;
      const problems = took > 500 ? [`${Math.round(took)} ms`] : [];
      if (kept) problems.push(`${kept} parts that repeat others, or dashes`);
      if (/large (clip|arrow|dash|poly)|many|deep/.test(name) && !refused) problems.push('drawn');
      results[`drawing: ${name}`] = problems;
    }

    const dashes = tools.cleanDrawing(svg('<g stroke-dasharray="4, 2.5"><path d="M0 0H90"/><text>a<tspan stroke-dasharray="1">b</tspan></text></g>'), 'x');
    results['drawing: ordinary dashes stay, but not on letters'] = dashes.querySelector('g').getAttribute('stroke-dasharray') === '4, 2.5'
      && !dashes.querySelector('path').hasAttribute('stroke-dasharray')
      && [...dashes.querySelectorAll('text, tspan')].every((e) => e.getAttribute('stroke-dasharray') === 'none') ? [] : [dashes.outerHTML];

    const box = tools.place.appendChild(document.createElement('div'));
    box.append(tools.cleanDrawing(svg(`<style>.own { color: red }</style><script>ran=1</script><a href="javascript:ran=1"><rect width="9" height="9"
      onclick="ran=1" style="position:fixed" class="own" id="outside" filter="url(#f)" fill="url(evil)" stroke="u\\72l(evil)" color="image-set('evil')"/></a>
      <image href="evil"/><image href="data:image/svg+xml,%3Csvg/%3E"/><foreignObject><img src="evil" onerror="ran=1"></foreignObject>
      <animate attributeName="href" to="evil"/><set attributeName="x" to="1"/><circle r="4" fill="url(#g)"/><title><img src="evil" onerror="ran=1"></title>`), 'x'));
    const rect = box.querySelector('rect');
    const left = [...box.querySelectorAll('*')].map((node) => node.localName).filter((name) => !/^(svg|rect|circle|title)$/.test(name));
    await tools.settle();
    results['drawing: everything unsafe is gone'] = !left.length && !('ran' in window) && !tools.refused.length
      && [...rect.attributes].map(({ name }) => name).sort().join() === 'height,id,width' && /^mid-diagram-\d+-outside$/.test(rect.id)
      && /^url\(#mid-diagram-\d+-g\)$/.test(box.querySelector('circle').getAttribute('fill')) ? [] : [box.innerHTML, ...tools.refused];
    box.remove();
    return results;
    """#
