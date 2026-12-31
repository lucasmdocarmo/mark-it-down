# MarkITDown Stage 1 (Reader) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A working Mac app that opens folders, shows text files in tabs and piles, edits them safely in Contents, and shows the finished page in Preview.

**Architecture:** A Swift package with `MarkITDownCore` (all rules, no interface) and `MarkITDown` (AppKit). One WebKit view per window runs a TypeScript bundle: CodeMirror 6 holds each document, and Preview is a formatting layer over the same document. The app mirrors every document's text from edit messages and does all disk work itself.

**Tech Stack:** Swift 6 with SwiftPM and Swift Testing, AppKit, WebKit, TypeScript, CodeMirror 6, markdown-it, KaTeX, Mermaid, Viz, Vega, esbuild, Node's test runner.

**Spec:** `docs/superpowers/specs/2026-12-29-markitdown-design.md` (approved 2026-12-30). Look: `docs/mockups/markitdown-window.html` is a throwaway sketch. Copy its layout, not its code.

## Global Constraints

- macOS 15 minimum, Apple Silicon, Command Line Tools only: no `xcodebuild`, no asset catalogs, **no SwiftUI**.
- No AI features, analytics, crash reporting, auto-update, or network requests, except web media inside a document.
- Libraries and versions exactly as in spec section 9. No other packages, including for tests. `npm ci` only inside `web/`. Install nothing outside the project.
- Zed and Overleaf are GPL and AGPL: copy no code from them. MIT and Apache code needs its notice in `Resources/NOTICES.txt`.
- **The file promise (5.3):** no edits means identical bytes and no write. An edit changes only the text it covers.
- Text crossing the bridge uses `\n` only, and offsets are UTF-16 units.
- Never compare file content with Swift `String ==`, which treats differently encoded accents as equal. Compare `Data` or `Array(s.utf16)`.
- Layout numbers from 4.5: sidebar docks at 680 px and up (240 px, 180–400); margins 48, 24 (<680), 16 (<520); smallest window 420 × 320; text column 760 px; tabs shrink to 96 px; lists scroll after 10 rows.
- Colors are system colors with the Mac's accent color. Hairline borders, no gradients.
- **Git: the owner makes every commit.** No agent runs any git command, read-only ones included. Each task ends with a suggested commit message for the owner.
- After each task append one line to `.claude/progress.log` (date, change, how verified).

**Already proven on this Mac (2026-12-30), so don't re-investigate:** AppKit and WebKit packages build and test without Xcode. With a custom scheme and a strict policy, module scripts load, inline scripts, `onerror` handlers and `eval` are blocked, WebAssembly compiles with `'wasm-unsafe-eval'`, and local video plays and seeks when the scheme handler answers `Range` with 206.

## Review Focus

1. The same file reached two ways (a symbolic link, or `Notes.md` and `notes.md` on a case-insensitive disk): one live copy, not two. → Task 6
2. The open folder disappears (drive unplugged, folder deleted): the sidebar says so, and open tabs keep their unsaved text. → Task 16
3. A file that can't be read (no permission, iCloud download failing): the tab explains it with Try Again, never a blank page that could be saved over the file. → Task 8
4. Emoji, combined accents and right-to-left text while typing: saved text matches the screen exactly. → Task 2
5. One enormous line (2 MB of minified JSON): opens and scrolls without freezing. → Task 7

## File Structure

```
Package.swift
Sources/MarkITDownCore/   TextCodec, TextBuffer, DocumentFile, Recovery, TextKind, FolderLister,
                          NameSearch, FileOperations, FileID, TabStrip, Workspace, SessionStore
Sources/MarkITDown/       main, AppDelegate, Menus, SelfTest/…
  Window/                 WindowController, LayoutMode, SidebarView, FolderTreeView, FolderMenu, OutlineView
  Tabs/                   TabBarView, TabView, PileListPanel, TabDrag, SwitcherPanel
  Documents/              DocumentController, ConflictBar, DiskWatcher
  Web/                    EditorWebView, EditorBridge, SchemeHandlers
web/src/bridge.ts         message types and dispatch
web/src/editor/           documents, contents, preview (blocks, inline, widgets), find, outline
web/src/render/           markdown, sanitize, context, math, code, diagrams/{mermaid,graphviz,flowchart,vega}
web/test/                 Node tests, *.test.ts
Tests/MarkITDownCoreTests/, Tests/MarkITDownTests/
Fixtures/files/ (byte-exact), Fixtures/samples/ (one Markdown file per feature, plus media)
Resources/                Info.plist, AppIcon.icns, NOTICES.txt
scripts/                  build-app.sh, check.sh
```

`check.sh` runs, in order: `swift build`, `swift test`, `npm test` in `web/`, `build-app.sh`, every self-test suite. It stops at the first failure and fails if any suite ran zero checks.

---

### Task 1: Skeleton that builds, launches and tests itself

**Files:** Create `Package.swift`, `Sources/MarkITDown/{main,AppDelegate}.swift`, `SelfTest/SelfTest.swift`, `Web/{EditorWebView,SchemeHandlers}.swift`, `web/{package.json,package-lock.json,tsconfig.json,build.mjs,index.html}`, `web/src/main.ts`, `Resources/*`, `scripts/*`, `.gitignore` (`.build/`, `build/`, `web/node_modules/`, `web/dist/`).

**Interfaces — Produces:**
- `scripts/build-app.sh` → `build/MarkITDown.app` (bundle id `local.markitdown`, ad-hoc signed)
- `MarkITDown --self-test <suite> [--support-dir <dir>]` prints one JSON line per check, exits 0 only if at least one ran and all passed. It always uses a temporary support folder, so the owner's session is never touched.
- `@MainActor struct SelfTestSuite { let name: String; let run: (SelfTestContext) async throws -> Void }`; `SelfTestContext.check(_ name: String, _ ok: Bool, _ detail: String = "")`
- Schemes `mid-app://app/…` (bundle files only) and `mid-file://…` (Task 14)

- [ ] **Step 1:** Write suite `boot` with checks: page posts `ready`; inline script did not run; `new Function` throws; `WebAssembly.compile` works; `../` in a `mid-app` path returns 404.
- [ ] **Step 2:** Create the package, web build and scheme handler. Build with esbuild: ESM, code splitting, target `safari18`. Tests are `.ts` files run by `node --test`, so use erasable syntax only and `.ts` import endings. Policy header on `index.html`: `default-src 'none'; script-src mid-app: 'wasm-unsafe-eval'; style-src mid-app: 'unsafe-inline'; font-src mid-app:; connect-src mid-app:; img-src mid-app: mid-file: data: blob: https:; media-src mid-file: https:`.
- [ ] **Step 3:** Run `scripts/check.sh`. Expected: `boot` passes 5 checks, exit 0. Break one check on purpose, confirm a non-zero exit, restore it.
- [ ] **Step 4:** Suggested commit message (owner commits): `feat: app skeleton with self-test`

### Task 2: Text in and out without changing a byte

**Files:** Create `Core/TextCodec.swift`, `Core/TextBuffer.swift`. Test: `TextCodecTests.swift`, `TextBufferTests.swift`, `Fixtures/files/*`.

**Interfaces — Produces:**
```swift
enum FileEncoding: Hashable, Codable, Sendable { case utf8, utf8BOM, utf16LE, utf16BE, windows1252, system(UInt) }
enum LineEnding: String, Codable, Sendable { case lf, crlf, cr }
struct TextEdit: Codable, Equatable, Sendable { var from: Int; var to: Int; var insert: String }   // UTF-16, old text
struct TextBuffer: Sendable {
  init(data: Data, encoding: FileEncoding? = nil) throws      // nil = detect as in 5.3
  var text: String { get }                                     // "\n" only
  var encoding: FileEncoding; var isReversible: Bool { get }
  mutating func apply(_ edits: [TextEdit]) throws             // sorted, not overlapping
  func encoded() throws -> Data                                // CodecError.unencodable(Character)
}
```

- [ ] **Step 1:** Write failing tests:
  - `roundTripIsIdentical`, for UTF-8, UTF-8 BOM, UTF-16 LE/BE BOM, all 256 byte values as Windows-1252, LF, CRLF, CR, mixed endings, no final newline, empty file, BOM only, decomposed `é`: `TextBuffer(data: d).encoded() == d`.
  - `mixedEndingsSurviveEdits`: `"a\r\nb\nc\rd"`, insert `X` at 2 → bytes `"a\r\nXb\nc\rd"`. Delete the first newline → `"ab\nc\rd"`. Insert `"\n"` after `b` → the new newline takes the ending of the line before it, `\r\n`.
  - `offsetsAreUTF16` (**Review Focus 4**): `"👩‍💻é"`, insert `"!"` at 5 → the text's UTF-16 is `Array("👩‍💻!é".utf16)`. Repeat with Arabic text.
  - `unencodable`: Windows-1252 buffer, insert `"漢"` → `encoded()` throws `.unencodable("漢")`.
  - `badUTF16IsNotReversible`: an odd byte count → `isReversible == false`, and the document opens read only.
  - `editOutOfRangeThrows`: the buffer is unchanged afterwards.
- [ ] **Step 2:** Run `swift test --filter TextCodecTests` and `TextBufferTests`. Expected: they fail to compile, the types are missing.
- [ ] **Step 3:** Implement. Keep one ending when they are all the same, otherwise one per newline. Windows-1252 is our own 256-entry table, where 81, 8D, 8F, 90 and 9D map to the same code point. Set `isReversible` by re-encoding once on load.
- [ ] **Step 4:** Run again. Expected: PASS. Suggested commit message (owner commits): `feat: byte-exact text buffer`

### Task 3: Loading, saving and recovery

**Files:** Create `Core/DocumentFile.swift`, `Core/Recovery.swift`. Test: `DocumentFileTests.swift`, `RecoveryTests.swift`.

**Interfaces — Consumes:** `TextBuffer`. **Produces:**
```swift
struct FileStamp: Codable, Equatable, Sendable { size, modified, inode, sha256 }
enum DocumentError: Error { case unreadable(String), tooLarge(Int), changedOnDisk, deleted, notWritable, unencodable(Character) }
enum DocumentFile {
  static func load(_ url: URL, as: FileEncoding? = nil) throws -> (TextBuffer, FileStamp, isWritable: Bool)
  static func save(_ buffer: TextBuffer, to url: URL, replacing: FileStamp?, force: Bool = false) throws -> FileStamp
}
struct RecoveryTiming { static func nextWrite(firstUnsaved: Date, lastTyped: Date) -> Date }  // min(last+2 s, first+5 s)
actor RecoveryStore { init(directory: URL); func stash(_: RecoveryRecord) throws; func pending() -> [RecoveryRecord]; func clear(_: URL) }
struct RecoveryRecord: Codable { url, text, encoding, stamp, date }
```

- [ ] **Step 1:** Write failing tests: a save through a symbolic link changes the target and keeps the link; mode `0640` and an extended attribute survive; saving over a file changed since loading throws `.changedOnDisk` and leaves it alone, `force` overwrites; a touched file with the same contents still saves; saving a deleted file with `force` recreates it; over 100 MB throws `.tooLarge`; a failed write leaves the original intact and no temporary file; recovery timing for a pause (2 s) and steady typing (5 s); a damaged recovery file is skipped and kept on disk.
- [ ] **Step 2:** Run `swift test --filter DocumentFileTests`. Expected: fails to compile.
- [ ] **Step 3:** Implement. Resolve the link, write a temporary file in the same folder, copy metadata with `copyfile(COPYFILE_METADATA)`, `fsync`, then `rename`. If only the folder is read only, write in place after stashing a recovery copy.
- [ ] **Step 4:** Run both suites. Expected: PASS. Suggested commit message (owner commits): `feat: safe saving and crash recovery`

### Task 4: What's in a folder

**Files:** Create `Core/{TextKind,FolderLister,NameSearch,FileOperations}.swift`. Test: one test file each.

**Interfaces — Produces:**
```swift
enum DocumentKind: Codable, Equatable { case markdown, plain, code(String), svg, table(Character) }
enum TextKind { static func kind(ofName: String) -> DocumentKind; static func isText(_ url: URL) -> Bool }
struct FileNode: Equatable, Sendable { let url: URL; let name: String; let isFolder: Bool; let isText: Bool }
struct ListingOptions: Codable { var allFiles = false; var hidden = false }
enum FolderLister { static func children(of: URL, _: ListingOptions) throws -> [FileNode] }
actor NameSearch { init(root: URL); func refresh() async; func find(_ query: String, limit: Int = 50) -> [URL] }
enum FileOperations { newFile(in:), newFolder(in:), rename(_:to:), duplicate(_:), move(_:into:), trash(_:) } // each throws -> URL
```

- [ ] **Step 1:** Write failing tests: the nine Markdown extensions of section 5 in any case; `Makefile`, `LICENSE` and UTF-16 with a BOM are text, a PNG named `x.dat` isn't; folders first, then `2.md` before `10.md`; dotfiles only with `hidden`; non-text only with `allFiles`; a folder linking to itself doesn't loop in `NameSearch`; `find("stp")` ranks `setup.md` above `last-stop.md`; search skips `.git` and `node_modules`; rename and move refuse to replace an existing file; `rename("a.md", to: "A.md")` works; names with `/` or empty are refused.
- [ ] **Step 2:** Run. Expected: fails to compile. **Step 3:** Implement; `trash` uses `FileManager.trashItem`, never a permanent delete.
- [ ] **Step 4:** Run. Expected: PASS. A timing test lists a generated folder of 20,000 files; it prints the time and fails over 300 ms in a release build. Suggested commit message (owner commits): `feat: folder listing and file operations`

### Task 5: Tabs and piles, the rules

**Files:** Create `Core/FileID.swift`, `Core/TabStrip.swift`. Test: `TabStripTests.swift`.

**Interfaces — Produces:**
```swift
struct FileID: Hashable, Codable, Sendable { let path: String; init(_ url: URL); var url: URL { get } }
struct TabItem: Identifiable, Codable, Equatable { let id: UUID; files: [FileID]; front: FileID; isTemporary, isPinned: Bool; pileName: String?; var isPile: Bool }
enum DropZone { case before, onto, after; static func at(_ fraction: Double) -> DropZone }   // <0.25, middle, >0.75
struct TabStrip: Codable, Equatable {
  items: [TabItem]; active: UUID?; recent: [FileID]; var activeFile: FileID? { get }
  mutating func open(_: FileID, permanent: Bool)
  mutating func select(_ item: UUID); mutating func select(file: FileID)
  mutating func close(file: FileID); mutating func close(item: UUID); mutating func closeOthers(than: UUID); mutating func closeAll()
  mutating func makePermanent(_: FileID); mutating func setPinned(_ item: UUID, _: Bool)
  mutating func move(item: UUID, before: UUID?)
  mutating func pile(item: UUID, onto: UUID); mutating func pile(file: FileID, onto: UUID)
  mutating func pull(file: FileID, before: UUID?); mutating func unpile(_ item: UUID)
  mutating func name(_ item: UUID, _: String?); mutating func pileFolder(of: FileID)
  mutating func rename(_: FileID, to: FileID)
  func label(for: FileID) -> (name: String, folder: String?)   // folder only when names clash
}
```

- [ ] **Step 1:** Write failing tests, one per row of the pile table in 4.4 plus:
  - a second temporary open replaces the first; opening a file that's already in a pile selects it there;
  - piling keeps the target's position, adds files in order, brings the dropped front to the front, and makes it permanent;
  - dropping an item or file on its own pile changes nothing;
  - pulling from a two-file pile leaves a normal tab without a pile name;
  - closing the front of a pile shows its most recently used file; closing the active tab selects the right neighbor, else the left;
  - pinned items stay left of the others whatever `move` asks for;
  - `DropZone.at` for 0.24, 0.25, 0.75, 0.76 gives before, onto, onto, after;
  - after 2,000 random operations with a fixed seed: no file appears twice, no empty item, `front` is in `files`, `active` exists whenever there are items.
- [ ] **Step 2:** Run `swift test --filter TabStripTests`. Expected: fails to compile. **Step 3:** Implement as a pure value type.
- [ ] **Step 4:** Run. Expected: PASS. Suggested commit message (owner commits): `feat: tab and pile model`

### Task 6: Folders, windows and the session

**Files:** Create `Core/Workspace.swift`, `Core/SessionStore.swift`; complete `FileID.init`. Test: `WorkspaceTests.swift`, `SessionStoreTests.swift`, `FileIDTests.swift`.

**Interfaces — Consumes:** `TabStrip`, `FileID`. **Produces:**
```swift
enum ViewMode: String, Codable { case contents, preview }
struct ViewState: Codable, Equatable { mode; anchor, head: Int; topLine: Int; topOffset: Double; readOnly: Bool }
struct Workspace: Codable { let folder: URL; strip: TabStrip; views: [FileID: ViewState]; expanded: Set<String> }
struct WindowState: Identifiable, Codable { id; current: URL; workspaces: [URL: Workspace]; history: [URL]; frame: CGRect; sidebarHidden: Bool?; sidebarWidth: Double }
struct Preferences: Codable { markdownOpensIn = .preview; otherOpensIn = .contents; autosave = false; webMedia = true; listing = ListingOptions() }
struct AppSession: Codable {
  windows: [WindowState]; favorites, recents: [URL]; closed: [URL: Workspace]; preferences: Preferences
  mutating func newWindow(folder: URL) -> UUID
  mutating func switchFolder(_ window: UUID, to: URL); mutating func flipBack(_ window: UUID)
  mutating func closeWindow(_: UUID)
  func locate(_: FileID) -> (window: UUID, folder: URL)?
  func windowFor(_: FileID) -> UUID?                          // closest containing folder
  func openFiles(in: UUID) -> Set<FileID>                      // all of that window's folders
}
struct SessionStore { init(directory: URL); func load() -> AppSession; func save(_: AppSession) throws }
```

- [ ] **Step 1:** Write failing tests:
  - flip A → B → A restores tabs, piles, active file and views exactly; `flipBack` toggles between the two;
  - a second window on an open folder starts empty; closing a window then opening its folder again restores the last set;
  - `windowFor("/a/b/c.md")` with windows on `/a` and `/a/b` picks `/a/b`; `/ab` doesn't contain `/a`'s files;
  - **Review Focus 1:** a file, a symbolic link to it, and its name in another case on a case-insensitive disk give equal `FileID`s; on a missing file, the ID is stable;
  - a session with folders that no longer exist loads and keeps them; damaged JSON gives an empty session and the bad file is kept as `session.damaged.json`.
- [ ] **Step 2:** Run. Expected: fails to compile. **Step 3:** Implement. `FileID` resolves links and uses the disk's own spelling (`canonicalPathKey`). Recents keep 20.
- [ ] **Step 4:** Run. Expected: PASS. Suggested commit message (owner commits): `feat: folder workspaces and session`

### Task 7: Contents, and the bridge to the app

**Files:** Create `web/src/bridge.ts`, `web/src/editor/{documents,contents}.ts`, `Web/EditorBridge.swift`. Test: `web/test/{bridge,documents}.test.ts`, `EditorBridgeTests.swift`, suite `contents`.

**Interfaces — Produces (the only messages between the two sides; later tasks extend these types):**
```ts
// app → page, on window.mid
open(d: {id: string, text: string, kind: string, view: ViewState, base: string}): void
show(id: string | null): void;  close(id: string): void;  setMode(id: string, mode: 'contents'|'preview'): void
reload(id: string, text: string): void                 // smallest change, keeps the reading place
flush(id: string): number                              // last edit version
text(id: string): string;  view(id: string): ViewState;  command(name: string, arg?: unknown): void
// page → app
{type:'ready'} | {type:'edit', id, version: number, length: number, edits: TextEdit[]}
{type:'view', id, view: ViewState} | {type:'stats', id, words: number}
```
```swift
@MainActor final class EditorBridge { init(webView: WKWebView); var onMessage: (EditorMessage) -> Void
  func open(...), show, close, setMode, reload; func flush(_: FileID) async throws -> Int; func text(_: FileID) async throws -> String }
```

- [ ] **Step 1:** Write failing Node tests: a transaction with two changes becomes edits in old-text offsets; versions rise by one; switching between two documents keeps each one's undo history; `reload` of a text with one changed line sends one small change and is not an undo step; unknown or malformed messages are rejected.
- [ ] **Step 2:** Write failing suite `contents`: open, type `👋`, undo, redo, `flush`, and the app's `TextBuffer` equals `text(id)` in UTF-16; switching modes changes nothing; typing in a read-only document sends no edit; **Review Focus 5:** a 2 MB single line opens and answers `view` within 3 s.
- [ ] **Step 3:** Implement: one `EditorView`, a map of `EditorState`s, line numbers, wrapped lines, the system fixed-width font, no formatting. Undo and redo menu items go through `command`. Turn wrapping and highlighting off when a line is over 50,000 characters. The app checks version and length on every `edit`; on a mismatch it takes the full `text(id)`.
- [ ] **Step 4:** Run `npm test` and the suite. Expected: PASS. Suggested commit message (owner commits): `feat: plain text editor and bridge`

### Task 8: Live documents

**Files:** Create `Documents/{DocumentController,ConflictBar}.swift`. Test: `DocumentControllerTests.swift`, suite `documents`.

**Interfaces — Consumes:** Tasks 2, 3, 6, 7. **Produces:**
```swift
@MainActor final class DocumentController {      // one per app: the single live copy of every file
  enum Status: Equatable { case clean, changed, conflict, deleted, unreadable(String) }
  func open(_: FileID, in: EditorBridge) async; func close(_: FileID)
  func status(_: FileID) -> Status; var onChange: (FileID) -> Void
  func save(_: FileID) async throws; func reopen(_: FileID, as: FileEncoding) async throws
  func fileChangedOnDisk(_: FileID) async; func keepMine(_: FileID); func reload(_: FileID) async
  func restore(into: EditorBridge, _: Set<FileID>) async      // after a web view crash
  func unsaved(in: Set<FileID>? = nil) -> [FileID]; func moved(_: FileID, to: FileID)
}
```

- [ ] **Step 1:** Write failing tests with a fake bridge: save waits until the mirror has the version `flush` reports; saving a clean document doesn't touch the file's modified time; undoing back to the saved text makes it clean; an outside change reloads a clean document and turns a changed one into `.conflict`, whose text is kept; Keep Mine then save overwrites; a deleted file becomes `.deleted` and saving recreates it; `.unencodable` offers UTF-8; moving a file keeps its unsaved text; **Review Focus 3:** a file with mode `000` is `.unreadable`, `save` refuses, and Try Again works once it's readable.
- [ ] **Step 2:** Write failing suite `documents`: kill the page's process with unsaved text; the text, mode and reading place come back.
- [ ] **Step 3:** Implement. Reads happen off the main thread, with file coordination so iCloud files download first. Autosave, when on, saves two seconds after typing stops and never during a conflict.
- [ ] **Step 4:** Run. Expected: PASS. Suggested commit message (owner commits): `feat: live documents, conflicts and crash recovery`

### Task 9: The window

**Files:** Create `Window/{WindowController,LayoutMode,SidebarView,FolderTreeView,FolderMenu}.swift`, `Menus.swift`. Test: `LayoutModeTests.swift`, suite `window`.

**Interfaces — Produces:**
```swift
struct LayoutMode: Equatable { let sidebar: Sidebar; let margin: CGFloat; let showsWordCount: Bool
  enum Sidebar { case docked(CGFloat), overlay, hidden }
  static func of(width: CGFloat, sidebarWidth: CGFloat, hiddenByUser: Bool?, summoned: Bool) -> LayoutMode }
@MainActor final class WindowController: NSWindowController { func openFile(_: FileID, permanent: Bool); func switchFolder(_: URL); func apply(_: WindowState) }
```

- [ ] **Step 1:** Write failing `LayoutMode` tests at 420, 519, 520, 679, 680 and 1200 px, with and without a user choice, and a dragged width clamped to 180–400.
- [ ] **Step 2:** Write failing suite `window`: from 1200 to 600 px hides the sidebar; ⌃⌘S slides it over; picking a file closes it; back to 1200 docks it; the window refuses to go below 420 × 320; the active file is highlighted in the tree; expanding a subfolder lists it; single click gives a temporary tab, double-click a permanent one; the folder menu lists favorites, recents and Open Folder…, filters while typing, and a star adds or removes a favorite; picking a folder flips; ⌘-click makes a second window; ⌃⌘← flips back; a folder with unsaved files is marked.
- [ ] **Step 3:** Implement with an `NSOutlineView` that loads each level when opened and keeps parent rows pinned. The title bar is transparent and the tab bar sits beside the window buttons. The Contents | Preview switch and word count are native, above the web view; ⌘/ toggles. Any mode change keeps the reading place.
- [ ] **Step 4:** Run. Expected: PASS. Compare with the mockup at 1100, 640 and 420 px. Suggested commit message (owner commits): `feat: responsive window with folder tree and switching`

### Task 10: The tab bar and piles

**Files:** Create `Tabs/{TabBarView,TabView,PileListPanel,TabDrag}.swift`. Test: `TabLayoutTests.swift`, suite `tabs`.

**Interfaces — Consumes:** `TabStrip`, `DropZone`. **Produces:**
```swift
enum TabLayout { static func widths(natural: [CGFloat], available: CGFloat) -> [CGFloat] }   // never under 96
struct HoverTiming { static let open = 0.20, close = 0.28 }
enum TabPayload: Codable { case item(window: UUID, UUID), file(window: UUID?, FileID) }      // drag content
```

- [ ] **Step 1:** Write failing tests: widths fit when they can, shrink evenly to 96, then overflow; the active tab's scroll position is always fully visible.
- [ ] **Step 2:** Write failing suite `tabs`, driving the views' own mouse handlers: every row of the pile table in 4.4; the highlight shows "onto" or "between" before the drop; the list opens after 200 ms, survives the move from tab to list, and closes on Escape; in a 420 px window the list is inside the window; 15 files scroll after 10; ⌥⌘↓, arrows and Return work without a mouse; a drag to another window moves the tab with its unsaved text; a drag to the desktop makes a window on the same folder; closing a changed tab asks; middle-click closes; the right-click menu has Close Others, Close All, Pin, Copy Path and Show in Finder, plus the four pile actions on a pile; `»` appears when tabs overflow and lists every file; same-name tabs show their folder.
- [ ] **Step 3:** Implement as custom `NSView`s with system drag sessions, so drags work between windows. The pile list is a child `NSPanel` that doesn't take focus. A pile has the accessibility role of a pop-up button and its list that of a menu. Animations are off when Reduce Motion is on.
- [ ] **Step 4:** Run. Expected: PASS. Try it by hand in light and dark. Suggested commit message (owner commits): `feat: tab bar with piles`

### Task 11: Markdown to safe HTML

**Files:** Create `web/src/render/{markdown,context,sanitize,code}.ts`, `Fixtures/samples/*.md`. Test: `web/test/render.test.ts`, suite `safety`.

**Interfaces — Produces:**
```ts
interface RenderContext { refs: Record<string,{href:string,title?:string}>; footnotes: Map<string,string>; abbreviations: Map<string,string>; headings: {level:number,text:string,slug:string,line:number}[] }
function collectContext(text: string): RenderContext
function renderBlock(source: string, ctx: RenderContext): string        // not yet safe
function sanitize(html: string): DocumentFragment                       // the only way HTML enters the page
```

- [ ] **Step 1:** Write failing tests, one per item in the first three bullets of section 6, each with a sample file. Include: `~x~` is subscript, `~~x~~` strikethrough; a single newline gives `<br>`; `$5 and $10` stays text; YAML, TOML and JSON front matter; `[TOC]`; repeated headings get `-1`; a reference link defined at the end of the file resolves.
- [ ] **Step 2:** Write failing suite `safety`: a document with `<script>`, `onerror`, `javascript:` and `data:text/html` links, `<iframe>`, `<form>`, `<meta http-equiv>`, `<base>`, `<style>`, SVG with a script and with `foreignObject`, and names such as `id="mid"`, runs nothing, changes nothing outside its block and sends no request. The iframe becomes a link.
- [ ] **Step 3:** Implement with markdown-it and the listed plugins; small rules of our own for front matter, `[TOC]` and task lists. DOMPurify uses an allow list, removes `style` and prefixes `id`s. Highlight code with CodeMirror's languages.
- [ ] **Step 4:** Run. Expected: PASS. Suggested commit message (owner commits): `feat: safe Markdown rendering`

### Task 12: Preview over the live document

**Files:** Create `web/src/editor/preview/{blocks,inline,widgets,theme}.ts`. Test: `web/test/preview.test.ts`, suite `preview`.

**Interfaces — Consumes:** `renderBlock`, `sanitize`, `RenderContext`. **Produces:**
```ts
type BlockPlan = {from: number, to: number, kind: string, as: 'text' | 'widget'}
function planBlocks(state: EditorState): BlockPlan[]      // whole lines, in order, no overlap
function previewLayer(kind: string): Extension            // added and removed with a Compartment
abstract class LiveWidget extends WidgetType { estimatedHeight: number }  // remembers its measured height
```

- [ ] **Step 1:** Write failing tests: for every sample, `planBlocks` covers each non-blank line once; headings, paragraphs, lists and quotes are `text`; tables, front matter, math, diagrams, definition lists and pictures on their own line are `widget`; `<details>` with Markdown and blank lines inside is one widget up to its closing tag; an unclosed `<div>` covers only itself; both parsers agree on the kind of every block in every sample.
- [ ] **Step 2:** Write failing suite `preview`: no `**`, `#` or link address is visible; typing is refused; a checkbox click changes exactly one character of the text and marks the file changed; switching to Contents and back keeps the top line within 2 px; `.txt`, `.json`, `.svg`, `.csv` and `.html` show as the table in section 5 says; a 6 MB file starts as plain text with a Format button.
- [ ] **Step 3:** Implement. Block decorations come from a `StateField`, because CodeMirror doesn't accept them from view plugins. Symbols are hidden with `Decoration.replace`; line classes carry list and quote depth. The document stays locked with `readOnly`, and the checkbox's own change is marked as allowed. When something above the reading line changes height, keep that line in place.
- [ ] **Step 4:** Run. Expected: PASS. Suggested commit message (owner commits): `feat: live Preview`

### Task 13: Math, diagrams and code blocks

**Files:** Create `web/src/render/math.ts`, `web/src/render/diagrams/*.ts`. Test: `web/test/math.test.ts`, suite `diagrams`.

**Interfaces — Produces:** `interface DiagramRenderer { languages: string[]; render(source: string, dark: boolean): Promise<SVGElement> }` and `diagramFor(language: string): Promise<DiagramRenderer | null>`, which loads the library on first use.

- [ ] **Step 1:** Write failing tests for the four math delimiters and `math` blocks, `$` followed by a space, escaped `\$`, and math inside code left alone.
- [ ] **Step 2:** Write failing suite `diagrams`: Mermaid (flowchart, sequence, Gantt, class), `dot`, `graphviz`, `flowchart`, `sequence` and `vega-lite` each give a visible drawing; a mistake shows a one-line message and the source; changing appearance redraws; a document without diagrams loads no diagram library; Vega with a `data.url` sends no request; a wide diagram shrinks to fit and a wide formula scrolls in its own box at 420 px; Copy and Wrap work on code.
- [ ] **Step 3:** Implement. Mermaid runs with `securityLevel: 'strict'`, Vega with `ast: true` and the interpreter and a loader that refuses. All drawings go through `sanitize` with its SVG profile. If Mermaid 13's output needs tags that `sanitize` removes, extend the list for that renderer only and add the case to `safety`. Render only near the visible area, one diagram at a time; replace one that takes over 5 s with its source.
- [ ] **Step 4:** Run `diagrams` and `safety`. Expected: PASS. Suggested commit message (owner commits): `feat: math and diagrams`

### Task 14: Pictures, video, sound and links

**Files:** Complete `Web/SchemeHandlers.swift`; create `web/src/editor/preview/media.ts`, `Fixtures/samples/media/*` (small files made for this project). Test: `FileSchemeTests.swift`, suite `media`.

**Interfaces — Produces:**
```swift
struct FileAccess { func resolve(_ request: URL, folder: URL, document: URL) -> Decision   // .allow(URL), .ask(URL), .missing
}
```
```ts
// page → app
{type:'link', id, href} | {type:'askAccess', url} | {type:'openExternally', url}
```

- [ ] **Step 1:** Write failing tests for `FileAccess`: beside the document and inside the folder are allowed; `../../x.png` outside both asks; a link inside the folder that points outside asks; spaces, `%20`, accents and `#` in names; missing files. For ranges: `bytes=0-1`, `bytes=5-`, `bytes=-5`, past the end (416).
- [ ] **Step 2:** Write failing suite `media`: every picture and motion format in section 6 shows, or shows its name with an Open button; GIF, APNG and WebP change between two captures; video and sound play and seek; `![](clip.mp4)` gives a player; click zooms and Escape closes; a big picture never widens the page; with **Load Web Media** off no request leaves, and a placeholder offers the address; anchors jump, `.md` links open a tab, web links go to the browser, links outside the folder ask first.
- [ ] **Step 3:** Implement. Stream files in pieces off the main thread and stop when WebKit cancels. Turning web media off or on recreates the page through `DocumentController.restore` with a policy that leaves out `https:`.
- [ ] **Step 4:** Run `media` and `safety`. Expected: PASS. If HEIC or AVIF doesn't show, record it in the spec's risk table. Suggested commit message (owner commits): `feat: media and links`

### Task 15: Finding your way

**Files:** Create `web/src/editor/{find,outline}.ts`, `Window/{OutlineView,FindBar,OpenByNamePanel}.swift`, `Tabs/SwitcherPanel.swift`. Test: `web/test/find.test.ts`, suite `finding`.

- [ ] **Step 1:** Write failing tests: case, whole word and regular expression; an invalid expression reports an error and doesn't throw; replace all is one undo step.
- [ ] **Step 2:** Write failing suite `finding`: ⌘F in Preview finds text inside a table and scrolls to it; Replace is disabled in Preview; the match count is right; ⌘P opens by partial name; the outline follows scrolling and jumps; holding ⌃ and pressing Tab lists recent files, piled ones included, and letting go opens the choice; every panel fits a 420 px window.
- [ ] **Step 3:** Implement. Matches inside widgets highlight the whole block, because hidden symbols have no place on screen. The outline comes from `RenderContext.headings` through a new message `{type:'outline', id, headings}`.
- [ ] **Step 4:** Run. Expected: PASS. Suggested commit message (owner commits): `feat: find, open by name, outline and switcher`

### Task 16: Changing files, and noticing changes

**Files:** Create `Documents/DiskWatcher.swift`; extend `FolderTreeView.swift`. Test: `DiskWatcherTests.swift`, suite `files`.

**Interfaces — Produces:** `final class DiskWatcher { init(root: URL, onChange: @escaping @MainActor (Set<URL>, rootGone: Bool) -> Void) }`, one per open folder, using FSEvents and joining changes within 100 ms.

- [ ] **Step 1:** Write failing tests: create, change, rename and delete are each reported once; an app that saves by replacing the file reports a change, not a deletion; our own saves don't raise a conflict.
- [ ] **Step 2:** Write failing suite `files`: New File, New Folder, Rename, Duplicate, Move to Trash, Show in Finder and Copy Path from the tree's right-click menu, and dragging a file into another folder; a rename or move, here or in Finder, carries the open tab, its pile and its unsaved text along; the tree keeps its open folders and scroll position when it refreshes; Trash asks if the file has unsaved text; **Review Focus 2:** with the folder moved away the sidebar shows "This folder isn't available" and a Locate button, unsaved text stays and can be saved elsewhere, and the tree returns when the folder does.
- [ ] **Step 3:** Implement. Match a moved file by inode. **Step 4:** Run. Expected: PASS. Suggested commit message (owner commits): `feat: file actions and disk watching`

### Task 17: Launch, quit, settings and Finder

**Files:** Extend `AppDelegate.swift`, `Menus.swift`, `Resources/Info.plist`; create `Window/SettingsWindow.swift`. Test: suite `session`.

- [ ] **Step 1:** Write failing suite `session`: two windows with different folders, piles, modes and places come back after a relaunch; quitting with unsaved files, including in a folder that's flipped away, lists them all with Save All, Discard and Cancel; after a forced kill the recovered text is offered and the file on disk is untouched until saved; opening a file from Finder goes to the closest window, else a new one on its folder; a folder dropped on a window switches to it; a file open in another window brings that window forward; each setting takes effect at once.
- [ ] **Step 2:** Implement. The settings window holds the five `Preferences`. File menu: New, Open Folder…, Open Recent, Save, Reopen With Encoding, Close. View menu: Contents, Preview, Read Only, Sidebar, Show All Files, Show Hidden Files. Register for Markdown and plain text as an alternate editor, so the app never makes itself the default.
- [ ] **Step 3:** Run. Expected: PASS. Every menu item has a shortcut or a plain name, and every control a VoiceOver label. Suggested commit message (owner commits): `feat: session, settings and Finder`

### Task 18: Prove it

**Files:** Create suites `promise`, `gallery`, `speed`; `README.md`; fill `Resources/NOTICES.txt`.

- [ ] **Step 1:** Suite `promise`: for each file in `Fixtures/`, open, switch views twice, flip folders and back, save: identical bytes and modified time. Then type one word in the middle, save, and check that only that word differs.
- [ ] **Step 2:** Suite `gallery`: for every sample at 1200, 640 and 420 px, light and dark, check `scrollWidth <= clientWidth` for the page and save a picture to `build/gallery/`. **Look at every picture** and fix what's wrong; a passing check doesn't replace looking.
- [ ] **Step 3:** Suite `speed`, release build, median of 10: a 1 MB file on screen (500 ms), a key press in it (16 ms), a folder flip (100 ms). Report measured numbers. A missed target is reported to the owner, not hidden or loosened.
- [ ] **Step 4:** Use the app for real on this project's own folder: piles, two windows, editing, an outside change, quit and relaunch. Write down anything that feels wrong.
- [ ] **Step 5:** Run `scripts/check.sh` from a clean copy. Expected: every suite passes with a non-zero count. Suggested commit message (owner commits): `test: acceptance suites and README`

---

**Left for later stages, on purpose:** typing in Preview and MarkText's tools (stage 2); folder text search, themes, fonts, text size, export, print, `mid`, Quick Look (stage 3).
