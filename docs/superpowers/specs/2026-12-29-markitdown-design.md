# MarkITDown: design

Date: 2026-12-29. Status: approved on 2026-12-30, with section 4.5 added at the owner's request.

Items marked **(my call)** were chosen by the designer, not requested by the owner. They can be changed.

## 1. Intent

A Mac app for reading and editing Markdown and other text files. You open a folder, browse it and its
subfolders, and open any text file in tabs. Every file has two views, Contents (the plain text) and
Preview (the finished page), and you can type in both.

What sets it apart from the apps studied:

- tabs that can be piled on top of each other and picked from on hover;
- flipping between folders without losing the tabs of the one you leave;
- a Preview that shows what the other readers show, and can be typed in without reformatting the file.

### Goals

1. Open a folder and all its subfolders; open any text file in a tab.
2. Tabs in a top bar, with piles.
3. Contents | Preview always visible, for every file.
4. Preview shows images, animations, video, diagrams, math and everything else in section 6.
5. Type in Contents and in Preview.
6. Switch folders in one or two clicks, or use several windows with different folders and files.
7. No AI features of any kind.

### Non-goals

- AI chat, "open in LLM", accounts, link sharing, analytics, crash reporting, auto-update.
- Git history, compare and blame (seen in the owner's screenshot, not requested).
- A code editor: no terminal, debugger, language servers or extensions.
- LaTeX project compiling. PlantUML (it normally needs a server). EPUB export. **(my call)**
- Windows, Linux, Intel Macs, the App Store, notarized distribution. **(my call)**

### Anti-goals: it fails if

- saving a file changes text the user did not touch;
- unsaved typing is lost by flipping folders, switching tabs, a web view crash or an outside change;
- opening a document runs its scripts, or sends anything anywhere except to load its web images.

## 2. What was studied

Read from code, docs and the shipped app's resources. The apps were not run.

| App | Licence | Taken | Reuse of code |
|---|---|---|---|
| Markdown Preview 0.0.79 (`pluk-inc/markdown-preview`) | MIT | navigator, favorites, find by name, outline, themes, live-preview editing, Quick Look, `mdp` command | allowed with notice |
| MarkText | MIT | floating toolbars, `/` menu, block handles, table tools, drag reorder, folder search, syntax breadth | allowed with notice |
| md-reader 2.x (unmaintained) | MIT | Graphviz, alerts, abbreviations, definition lists, image viewer, copy-code button | allowed with notice |
| RSCode | Apache-2.0 | media viewers, tab dragging between windows, recent folders | allowed with notice |
| Zed | GPL-3.0 for the crates read | tabs kept per folder, modifier-click for a new window, hold-⌃Tab switcher, pinned tabs, sticky folder rows, same-name tabs show their folder, asking before opening links outside the folder | **ideas only** |
| Overleaf | AGPL-3.0 | outline beside the file tree, word count, command palette | **ideas only** |

None of the six has tab piles. Markdown Preview uses macOS window tabs, where each tab is a separate
window, so piles need a tab bar of our own. Zed's preview leaves math out on purpose; ours includes it.

**Still to study (asked by the owner on 2026-12-30, for after stage 1):** massCode (`massCodeIO/massCode`) and
Notepads (`0x7c13/Notepads`). Check their licences first, then list the features worth adding and let the owner
choose before stage 2 is planned. Nothing from them is part of stage 1.

## 3. Approaches

- **A. Live preview.** The text is the document and formatting is painted on top. The symbols show only
  where the cursor is. Only what is typed changes. Cost: tables, images and diagrams need our own pieces.
- **B. MarkText's engine (`@muyajs/core`).** Ready-made toolbars and menus. It converts the file to its own
  model and writes the whole file back, so untouched parts can change; its README says it is "not yet
  recommended for production use".
- **C. Click-to-edit blocks.** A rendered page where clicking a block opens its source. Safe, less fluid.

**The owner chose "A + B".** This design reads that as: A underneath, with B's tools on top. The two engines
are not both run, because B's model is what causes the reformatting. Every tool from B is rebuilt as a small
text edit on A.

## 4. The window

```
┌───────────────────────────────────────────────────────────────────────────┐
│ ●●●  [ README.md ] [ setup.md ▾3 ] [ notes.txt • ]                     »  │ tab bar
├──────────────────┬────────────────────────────────────────────────────────┤
│ 📁 docs ▾        │  Contents   Preview                        1,240 words │ view switch
│──────────────────│             ───────                                    │
│ ▾ guides         │  Setup                                                 │
│    setup.md      │  Run the installer first.                              │
│    docker.md     │  [ diagram ]                                           │
│ ▸ images         │                                                        │
│   README.md      │                                                        │
│──────────────────│                                                        │
│ OUTLINE          │                                                        │
│   Setup          │                                                        │
│     Requirements │                                                        │
└──────────────────┴────────────────────────────────────────────────────────┘
```

### 4.1 Folder tree

- Shows the folder and all subfolders, folders first, natural name order. Each level loads when expanded.
- Lists every text file. A file is text if its type or extension says so; otherwise if its first 8 KB start
  with a UTF-16 mark or contain no NUL byte, which covers `Makefile` and `LICENSE`. Other files are hidden unless **Show All
  Files** is on. Double-click or Return then opens one in its default app; a single click only selects it.
  Programs, scripts and installers are never started from here, only shown in the Finder. **(my call, changed
  2026-12-30: a single click could start a program by accident)**
- Hides dotfiles unless **Show Hidden Files** is on.
- Follows changes on disk. Highlights the active tab's file. Parent folders stay pinned while scrolling.
- Click opens a temporary tab (italic name) that the next click reuses. Double-click, typing, pinning or
  piling makes it permanent.
- New file, new folder, rename, duplicate, drag to move, move to Trash, show in Finder, copy path. Open tabs
  follow a rename or move. Links inside documents are not rewritten.
- The outline of the active Markdown file sits below the tree and jumps on click. Both can be collapsed.

### 4.2 Folder switching

- The folder name at the top of the sidebar opens a menu: favorites, recent folders, **Open Folder…**. Typing
  filters it. Shortcut ⌃⌘O. Dropping a folder on the window also opens it.
- Click switches this window to that folder. ⌘-click opens it in a new window.
- **Each folder keeps its own tabs, piles, active file and scroll positions.** Flipping back restores them.
  Unsaved files stay in memory; the menu marks folders that have any. **(my call)**
- ⌃⌘← flips to the previous folder.

### 4.3 Windows

- Any number of windows, each with its own folders and tabs. Two windows may show the same folder.
- Dragging a tab to another window moves it. Dragging it out of any window makes a new one with the same folder.
- Tabs belong to a folder *in a window*. A second window on the same folder starts with no tabs. When a window
  closes, its folders' tabs are remembered, and opening such a folder again restores the last set. **(my call)**
- A file has one live copy in the whole app, so two versions can never diverge. **(my call)** Within a window it may
  be a tab in several folders, all showing that copy. Opening a file that is open in another window goes to that
  window, flipping it to the right folder if needed.
- A file opened from Finder goes to the window whose folder contains it (the closest match), otherwise to a new
  window showing the file's parent folder.
- Windows, folders, tabs, piles, views and scroll positions are restored at launch.

### 4.4 Tabs and piles

- Click to select, drag to reorder, ✕ or middle-click to close, right-click for Close Others, Close All, Pin,
  Copy Path, Show in Finder. A dot marks unsaved changes. Tabs that don't fit scroll; `»` lists all.
- Two tabs with the same file name also show their folder.

**Piles**

| Action | Result |
|---|---|
| Drop a tab on the middle of another tab | They form a pile. Near an edge, it reorders instead. The target shows which will happen. |
| Drop a tab or pile on a pile | Everything joins one pile |
| Drag a file from the tree onto a tab | Opens it in a pile with that tab |
| Look at a pile | One tab: the last used file's name and the count, drawn with stacked edges |
| Hover for about 200 ms | A list of all its files drops down, with folder, unsaved dot and ✕ |
| Click a file in the list | It becomes the active tab and the front of the pile |
| Click the pile itself | Selects its front file |
| Drag a file out of the list | It leaves the pile. A pile of one becomes a normal tab. |
| Right-click the pile | Name Pile, Unpile All, Close Pile, Pile Tabs From This Folder |

The list stays open while the pointer is on the tab, the list or the path between them, and closes on Escape.
It also opens from the keyboard (⌥⌘↓, arrows, Return) and is available to VoiceOver as a menu.

- ⌃Tab while holding ⌃ shows open files by recent use, piled ones included. ⇧⌘] and ⇧⌘[ move along the bar.

### 4.5 Responsive and clean

The owner asked for a responsive and clean design. The exact numbers are **(my call)**.

| Window width | Sidebar | Space beside the text |
|---|---|---|
| 680 px and up | docked, 240 px, can be dragged from 180 to 400 | 48 px |
| under 680 px | hidden; a button or ⌃⌘S slides it over the page, and picking a file closes it | 24 px |
| under 520 px | the same; the word count hides | 16 px |

- The smallest window is 420 × 320. Everything still works there.
- The text column is centered and at most 760 px wide. **The page never scrolls sideways:** pictures, video and
  diagrams shrink to fit; wide tables, code and formulas scroll inside their own box.
- Tabs shrink to 96 px, then the bar scrolls. The active tab is always in view. Contents | Preview never hides.
- The pile list and menus stay inside the window and scroll after 10 rows.
- Resizing keeps the line being read in place. Hiding the sidebar yourself is remembered per window.
- **Clean:** system font, one accent color (the Mac's own), hairline borders, no gradients or decoration. Above the page
  there are only the tabs, the view switch and the word count. Other controls appear on hover, in menus or by shortcut.

## 5. Contents and Preview

The switch sits above every file, as in the owner's screenshot. ⌘/ toggles it. The choice is kept per tab, and
the cursor, selection and reading position carry over.

- Markdown opens in Preview, other text in Contents; a setting changes this. **(my call)**
- **Contents** is the plain text: fixed-width font, line numbers, no formatting.
- **Preview** by kind of file:

| File | Preview |
|---|---|
| Markdown (`md markdown mdown mkd mkdn mdwn mdtxt mdtext mdx`) | the page, section 6. MDX components show as code. |
| `txt`, `log`, unknown text | readable wrapped text |
| Source code, JSON, YAML, HTML and similar | highlighted code, never executed |
| `svg` | the picture; not typed in |
| `csv`, `tsv` | a table; not typed in |

### 5.1 Typing in Preview

- A freshly opened file shows no cursor and no symbols: a clean page. Clicking puts the cursor there. Escape
  returns to the clean page.
- Symbols (`**`, `#`, link addresses) show only for the element holding the cursor.
- **Tables:** click a cell to type; Tab moves on. Only that cell's text changes; columns are not re-padded.
- **Math, diagrams, front matter:** click to open the source in place with a live result below.
  A mistake shows a short message and keeps the last good picture.
- **Things with their own click keep it:** an image zooms, video and audio controls play, `<details>` folds and
  unfolds. Their tools, and **Edit Source** for HTML, appear on hover. **(my call)**
- **Markdown inside HTML,** such as a `<details>` or `<div align="center">` section, shows as one finished block from
  the opening tag to its closing tag, and is edited as source. A tag that is never closed affects only itself.
  **(my call: typing in place there is much more work)**
- **Checkboxes** toggle on click. This edits the file like any other change.
- **Links:** click follows; hovering shows the address with Edit and Copy. **(my call)** Web links open in the
  browser, `#anchors` jump, text files open in a tab. A link outside the open folder asks first.
- **Read Only** (View menu, per tab) blocks typing. Files that can't be written open that way. **(my call)**

### 5.2 Tools from MarkText

| Tool | How it appears | What it does |
|---|---|---|
| Format bar | when text is selected | bold, italic, strike, code, highlight, link, math, clear |
| Insert menu | typing `/` on an empty line | headings, lists, table, code, quote, alert, math, diagram, image, rule |
| Block handle | left of a block on hover | turn into, duplicate, move by dragging, delete |
| Table bar | with the cursor in a table | add, remove and move rows and columns, align |
| Image bar | on an image, on hover | alt text, replace, size (writes an `<img width>` tag), show in Finder |
| Code language | on a code block | pick the language, copy, wrap |
| Emoji | typing `:` and a letter | search and insert |
| Footnotes | on a reference | read and edit the note |
| Paste | | an image is saved to `assets/` beside the file and linked; rich text becomes Markdown |

Each tool is one undo step and changes only the text it targets (moving a block changes two places). The usual shortcuts work in both
views (⌘B, ⌘I, ⌘K), as do continued lists and Tab to indent.

### 5.3 The promise about your files

1. Opening, switching views, flipping folders and saving with no edits leaves the file byte-for-byte the same.
   Saving with no edits writes nothing.
2. An edit changes only the text it covers. Nothing is re-padded or re-marked elsewhere.
   One exception: adding, moving or removing an item in a numbered list renumbers that list. **(my call)**
3. Encoding (UTF-8, UTF-8 with BOM, UTF-16 with BOM, otherwise Windows-1252), line endings, including files
   that mix them, and the final newline are kept. If typed characters don't fit Windows-1252, the app asks
   to save as UTF-8. **Reopen With Encoding** covers others, such as Shift-JIS. Windows-1252 uses our own reversible
   table, because Apple's decoder rejects five byte values.

### 5.4 Saving

- ⌘S saves. Autosave is a setting, off by default. **(my call)** Closing a changed tab or quitting asks.
- Unsaved text is copied to a recovery file two seconds after typing stops, and at least every five
  seconds during steady typing. It is offered after a crash.
- Saves are atomic, follow symbolic links and keep permissions.
- If another app changes the file: an unchanged tab reloads quietly and keeps its place; a changed tab shows a
  bar with **Keep Mine** and **Reload**. A save never overwrites a newer file without asking.
- If the file is deleted, the tab stays, says so, and saving recreates it.

## 6. What Preview shows

Everything here works offline.

- **CommonMark and GitHub:** headings, emphasis, lists, quotes, code, rules, links, images, tables with
  alignment, task lists, strikethrough, bare links, alerts (`> [!NOTE]`), footnotes.
- **Extras:** front matter (YAML, TOML, JSON), table of contents (`[TOC]`), highlight `==x==`, inserted `++x++`,
  superscript `^x^`, subscript `~x~`, definition lists, abbreviations, emoji `:smile:`, heading anchors,
  right-to-left text.
- **HTML in Markdown:** `<details>`, `<kbd>`, `<img>`, `<picture>`, `<video>`, `<audio>`, tables and other safe
  tags. Scripts, forms and event handlers are removed. Embedded frames become a link.
- **Pictures and motion:** PNG, JPEG, WebP, HEIC, AVIF, BMP, ICO, SVG; animated GIF, APNG, WebP and SVG; video
  (MP4, MOV, WebM) and audio (MP3, M4A, WAV, FLAC) with controls, also through `![](clip.mp4)`. Exact codecs are
  whatever WebKit on the Mac plays; an unplayable file shows its name and an Open button. Clicking zooms images.
- **Math:** `$x$`, `$$x$$`, `\(x\)`, `\[x\]` and `math` blocks, with KaTeX. `$5 and $10` stays text.
- **Diagrams:** `mermaid`, `dot`/`graphviz`, `flowchart`, `sequence` (drawn with Mermaid's sequence renderer
  where the syntax matches, otherwise shown as code), `vega-lite`.
- **Code:** highlighting for common languages, copy and wrap buttons.

Where dialects conflict: `~x~` is subscript and `~~x~~` is strikethrough. A single line break shows as a line
break, as in Markdown Preview, and exports do the same. **(my call)**

Images, video and audio from the web load by default, which tells that site your address; **Load Web Media** turns
all three off.
**(my call)** The app makes no other network request.

## 7. Finding things

- ⌘F finds in the file in either view, with match case, whole word and regular expressions. Replace
  works in Contents from stage 1 and in Preview from stage 2.
- ⌘P finds a file by name in the open folder.
- ⇧⌘F searches text across the folder; results are grouped by file and open at the match. It skips `.git`,
  `node_modules` and files over 10 MB.

## 8. Appearance, export, extras

- Light, dark or automatic, with a small set of themes; reading font, text size, page width. ⌘+ and ⌘− zoom.
- Export to PDF, HTML (one file, pictures included) and PNG; print.
- Finder Quick Look for Markdown, with images beside the file. A `mid` command: `mid .`, `mid notes.md`.
- MarkITDown can be set as the default app for Markdown. It never sets itself. **(my call)**

## 9. How it is built

The owner left the technology to the designer.

**Native Swift and AppKit shell, with one WebKit view per window for the text area.** Electron was rejected for
size and memory. A fully native renderer was rejected because math, Mermaid and Vega would need rewriting.

Facts checked on this Mac (macOS 27.0.1, Apple Silicon, Swift 6.4, no Xcode): a small AppKit and WebKit package
builds and its tests run with the Command Line Tools alone. SwiftUI's `@State` does not compile without Xcode, so
**no SwiftUI**. Minimum system: macOS 15, though only 27 can be tested here.

| Part | Job | Knows nothing about |
|---|---|---|
| `Core` (Swift, no interface) | text detection, encoding and line endings, saving, recovery, folder listing, search, the tab and pile model, folder workspaces, session | AppKit, WebKit |
| `App` (Swift, AppKit) | windows, tab bar, pile list, sidebar, menus, watching the disk | Markdown |
| `Editor` (TypeScript, CodeMirror 6) | Contents, Preview, tools, find in file | files and paths |
| `Render` (TypeScript) | Markdown to safe HTML for complex blocks, export and Quick Look; math and diagrams | the editor |

- **One document, two views.** Contents and Preview are the same CodeMirror state; switching turns the
  formatting layer on or off. Undo is shared and the two cannot disagree.
- **One web view per window** holds the state of each open file and swaps them. The app keeps a mirror of every
  file's text from the change messages; saving, recovery and restarting a crashed web view use the mirror.
- **Line endings.** The editor uses one form internally. For files that mix endings, the app keeps the
  original ones and applies edits to the original text.
- **Two parsers.** The editor needs Lezer's incremental one; complex blocks and export use markdown-it. A shared
  set of sample documents checks that both read each feature of section 6 the same way.
- **Safety.** Document HTML goes through DOMPurify. A strict content policy blocks inline and remote scripts, allowing
  WebAssembly only for Graphviz. Vega
  runs with its interpreter, so it needs no `eval`, and cannot load remote data. Pictures and media are served by the
  app through its own URL scheme with range requests, limited to the open folder and the document's own folder;
  others show a placeholder that asks. The bridge checks every message.
- **Sandbox.** The app is not sandboxed. **(my call: one local user, and folder access stays simple)** macOS may
  ask once for Documents, Desktop or Downloads, and may ask again after a rebuild because the app is signed locally.
- **Large files.** Over 5 MB, Preview starts as plain text with a button to format. Over 100 MB the app declines.

### Libraries

Bundled in the app, pinned by a lock file, never fetched at run time. Versions are the latest on 2026-12-29.

| Library | Version | Licence |
|---|---|---|
| CodeMirror (`state` 6.7.6, `view` 6.44.5, `lang-markdown` 6.5.3, `language-data`, `search`, `commands`, `autocomplete`), `@lezer/markdown` 1.8.3 | 6 | MIT |
| markdown-it 15.3.0 and its footnote, emoji, deflist, abbr, mark, ins, sub, sup and alert plugins | | MIT |
| KaTeX 0.19.5, Mermaid 13.0.0, `@viz-js/viz` 3.32.0, flowchart.js 1.18.1, turndown 7.2.5 | | MIT |
| Vega 6.4.6, Vega-Lite 6.5.0, `vega-interpreter` 2.3.6 | | BSD-3-Clause |
| DOMPurify 3.5.2 | | MPL-2.0 or Apache-2.0 |
| Build only: esbuild 0.28.2, TypeScript 7.1.2 | | MIT, Apache-2.0 |

**Approving this design allows downloading these with npm into the project folder.** Nothing is installed
elsewhere on the Mac. Diagram libraries load only when a document uses them.

## 10. Stages

Each stage is a working app and gets its own plan.

**Stage 1, reader.** Sections 4 and 7 (except folder search), Contents fully editable with all of 5.3 and 5.4, and
Preview showing everything in section 6 but not typed in, apart from checkboxes. Light and dark.

**Stage 2, typing in Preview.** 5.1 and 5.2: text first, then tables, then math and diagrams, then the tools.

**Stage 3, extras.** Folder search, themes and fonts, export and print, `mid`, Quick Look.

Stage 1 already uses the live-preview layer, with the document locked in Preview, so stage 2 adds to it.

### Done means

- The repository tests pass: `Core` with Swift Testing; text and state logic of `Editor` and `Render` with Node's test
  runner; everything that draws, and all safety checks, in a real web view driven by a test mode of the app. No extra
  packages are needed.
- **File promise:** a sample set (every feature, mixed endings, each encoding, no final newline, badly aligned tables)
  is opened, switched and saved with identical bytes. One word typed changes only that word.
- **Piles:** every row of the table in 4.4 has a test on the model and a check in the running app.
- **Safety:** sample documents with scripts, event handlers, `javascript:` links and frames run nothing.
- **Each item in section 6** has a sample, checked on screen in light and dark, at 1200, 640 and 420 px wide, with no
  sideways page scrolling.
- **Speed targets, not yet measured:** a 1 MB file on screen in 500 ms; typing in it under 16 ms a key; a
  20,000-file folder listed in 300 ms; a folder flip in 100 ms.

## 11. Risks

| Risk | Plan |
|---|---|
| Live preview of tables and nested blocks is the hardest part | Build tables early in stage 2, and check the file promise on every change |
| Scrolling jumps while pictures and diagrams load | Remember heights and keep the top visible line in place |
| Quick Look extensions normally come from Xcode | Try a small one first in stage 3; if it can't be built without Xcode, tell the owner before going on |
| Quick Look may not be allowed to read images beside the file | Markdown Preview's extension has a read-only file permission for this; try the same with local signing |
| HEIC, AVIF or WebM may not play everywhere | Test on this Mac; show the Open button when they don't |
| Microsoft has a well-known tool named MarkItDown | Harmless for personal use; reconsider the name before publishing. The command is `mid` to avoid a clash |

## 12. Left to the builder

File layout inside each part, message format of the bridge, exact colors, spacing and animation, icon drawing, the
theme list, shortcuts not named here, and how recovery files are stored.
