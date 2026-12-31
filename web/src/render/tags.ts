const known = new Set(`
  a abbr acronym address applet area article aside audio b base basefont bdi bdo bgsound big blink blockquote body br
  button canvas caption center cite code col colgroup data datalist dd del details dfn dialog dir div dl dt em embed
  fencedframe fieldset figcaption figure font footer form frame frameset h1 h2 h3 h4 h5 h6 head header hgroup hr html i
  iframe img input ins isindex kbd keygen label legend li link listing main map mark marquee menu menuitem meta meter
  multicol nav nextid nobr noembed noframes noscript object ol optgroup option output p param picture plaintext portal
  pre progress q rb rp rt rtc ruby s samp script search section select selectedcontent slot small source spacer span
  strike strong style sub summary sup table tbody td template textarea tfoot th thead time title tr track tt u ul var
  video wbr xmp

  altglyph altglyphdef altglyphitem animate animatecolor animatemotion animatetransform circle clippath color-profile
  cursor defs desc ellipse feblend fecolormatrix fecomponenttransfer fecomposite feconvolvematrix fediffuselighting
  fedisplacementmap fedistantlight fedropshadow feflood fefunca fefuncb fefuncg fefuncr fegaussianblur feimage femerge
  femergenode femorphology feoffset fepointlight fespecularlighting fespotlight fetile feturbulence filter font-face
  font-face-format font-face-name font-face-src font-face-uri foreignobject g glyph glyphref hkern image line
  lineargradient marker mask metadata missing-glyph mpath path pattern polygon polyline radialgradient rect set stop svg
  switch symbol text textpath tref tspan use view vkern

  annotation annotation-xml maction math menclose merror mfenced mfrac mglyph mi mmultiscripts mn mo mover mpadded
  mphantom mprescripts mroot mrow ms mspace msqrt mstyle msub msubsup msup mtable mtd mtext mtr munder munderover none
  semantics`.trim().split(/\s+/));

/**
 * Whether HTML, SVG or MathML has a tag of this name, however it is written. Names with a colon belong to other kinds
 * of XML, which programs leave in their drawings. What is left is text that only looks like a tag, as in `Vec<T>`, or
 * a component of MDX.
 */
export function isTag(name: string): boolean {
  return name.includes(":") || name === comment || known.has(name.toLowerCase());
}

export interface Tag {
  name: string;
  closes: boolean;
  /** Where it is in the HTML. */
  from: number;
  to: number;
}

/** The name that `tagsOf` gives to a comment. */
export const comment = "!--";

/**
 * The tags and comments in a piece of HTML, except those in comments and in the values of attributes. A comment that is
 * never closed ends the search, and is not among them. It reads by hand,
 * because a pattern would take quadratic time on many tags in front of a quote that is never closed.
 */
export function* tagsOf(html: string): Generator<Tag> {
  const start = /<!--|<(\/?)([a-z][^\s/"'<>]*)/gi, plain = /[^"'<>]*/y;
  /** Quotes from which on no tag ends. */
  const dead = new Set<number>();
  const commentEnd = /--!?>/g;
  for (let found = start.exec(html); found; found = start.exec(html)) {
    const [, slash, name] = found;
    if (!name) {
      // `<!-->` is a whole one.
      commentEnd.lastIndex = found.index + 2;
      if (!commentEnd.test(html)) return;
      const to = start.lastIndex = commentEnd.lastIndex;
      yield { name: comment, closes: false, from: found.index, to };
      continue;
    }
    const quotes: number[] = [];
    let at = start.lastIndex;
    for (;;) {
      plain.lastIndex = at;
      plain.exec(html);
      at = plain.lastIndex;
      const sign = html[at];
      if ((sign !== '"' && sign !== "'") || dead.has(at)) break;
      quotes.push(at);
      const end = html.indexOf(sign, at + 1);
      if (end < 0) break;
      at = end + 1;
    }
    if (html[at] === ">") {
      yield { name, closes: slash === "/", from: found.index, to: at + 1 };
      start.lastIndex = at + 1;
    } else {
      for (const quote of quotes) dead.add(quote);
    }
  }
}
