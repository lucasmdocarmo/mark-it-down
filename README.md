# MarkITDown

A Mac app for reading and editing folders of Markdown and text files.

![A Markdown file in Preview, with the folder on the left and tabs on top](docs/images/preview.png)

## Install

**[Download MarkITDown.dmg](https://github.com/lucasmdocarmo/Mark-it-Down/releases/latest/download/MarkITDown.dmg)** (21 MB)

You need a Mac with Apple silicon (M1 or later) and macOS 15 or later.

1. Open the file and drag **MarkITDown** onto **Applications**.
2. Open the app. macOS blocks it the first time, because it isn't signed with an Apple Developer account.
3. Go to **System Settings ▸ Privacy & Security** and click **Open Anyway**.

You can also [build it yourself](#build-it).

## What it does

- **Folders:** open a folder and browse everything in it, subfolders included. Switch folders quickly, or show a different folder in each window or split. The star beside the folder's name saves it in **Saved Folders**, where you can give it a name of your own.
- **Tabs and piles:** files open in tabs. Drop one tab on another to pile them, then hover over the pile to pick a file.
- **Contents and Preview:** see any file as plain text or as a finished page.
- **Split view:** show two or three files side by side.
- **Preview** shows pictures, animations, video, sound, tables, task lists, footnotes, alerts, formulas, colored code and diagrams (Mermaid, Graphviz, Vega-Lite, flowcharts and sequences).
- **Search** in a file, or open any file by typing part of its name.
- **Themes:** Light, Dark, Darker, or the same as your Mac.
- **Picks up where you left off:** windows, tabs, piles and splits come back the next time you open the app.

**In Markdown formulas** (KaTeX):

- Chemistry with `\ce{…}` and `\pu{…}`.
- Macros for the whole document, from `\newcommand` in any formula or from the front matter:

  ```yaml
  ---
  macros:
    "\\R": "\\mathbb{R}"
  ---
  ```

  `macros: {"\\R": "\\mathbb{R}"}` works too. At most 200 of them, of 500 characters each; a formula whose macros would repeat without end is not drawn.
- A selected formula in Preview copies as its LaTeX, with the dollar signs. So does **Copy as LaTeX** in its right-click menu.

There is no AI chat.

### LaTeX

`.tex` and `.ltx` files have three views: **Contents**, **Side by Side** and **PDF**. The PDF is made as you type and belongs to the whole project, so another chapter keeps it in place. If a compile takes more than 3 seconds, the next ones wait until you save (autosave counts). Where the PDF is older than the text and typing won't bring it up to date, it is marked **Behind the text**.

- **Errors** are listed in the bar under the text, with the common ones in plain words. A click goes to the line. While TeX has errors, the last good PDF stays and is marked **Old PDF**; with no good one yet, you see an **Unfinished PDF**. Errors from BibTeX or Biber alone don't hold the new PDF back.
- **Jumps:** ⌃⌘J or **Show in PDF** in the right-click menu goes from the text to the PDF, and a double click in the PDF goes back to the text.
- **LaTeX menu:** compile or stop, pick the engine (pdfLaTeX, XeLaTeX, LuaLaTeX, Tectonic), compile automatically, on save or by hand, and choose the main file.
- **File ▸ Export PDF…** saves a copy. The app never puts the PDF into your project by itself.
- **File ▸ New From Template:** an article, a report, slides or a letter, in a new folder inside the open one. Nothing that is there is replaced.

**Writing help** in `.tex`, `.ltx`, `.sty` and `.cls` files:

- LaTeX is colored, and so are `.bib` files.
- Suggestions for commands, environments, packages, and for your project's labels, citations, files and own commands (⌃Space asks for them).
- `\begin{…}` gets its `\end{…}`, and brackets and `$` close by themselves.
- Resting the pointer on a formula shows it, drawn with your project's macros.
- The word count leaves out commands, comments, formulas and code.

**What you need:** TeX Live (MacTeX or the smaller BasicTeX), which you install yourself. A missing package is named with its `tlmgr` command, which you can copy; the app never runs it. Without TeX Live, or for one project when you choose it, the app uses the Tectonic that comes with it. TeX Live is used whenever it is there unless you chose Tectonic, and the bar names the engine.

**Tectonic** downloads LaTeX packages from `relay.fullyjustified.net`: about 20 MB at first, and more when a document needs more. Nothing is downloaded before you allow it once, and **LaTeX ▸ Let Tectonic Download Packages** takes that back. It is XeTeX only, with LaTeX of 2021–22 (older than some papers expect, newer than others), and it makes no Biber bibliographies, glossaries or nomenclature.

**The sandbox:** every TeX program runs in the macOS sandbox. It can read a copy of the project (the main file's folder and what is below it), your own TeX folder (`~/Library/texmf`) and fonts, and it can write only in the app's own folder. Shell commands are off and your project is only read. If the sandbox is missing, nothing is compiled. The home folder, Desktop, Documents and Downloads are never a whole project.

**Known limits**

- `minted` and TikZ's external mode need shell commands, so they don't work.
- `.eps` pictures don't work with pdfLaTeX, which needs a converter that BasicTeX leaves out. Save them as PDF.
- Overleaf pins its TeX Live version, so line breaks can differ slightly from yours.
- T1 text and pixel fonts work without the `cm-super` package (BasicTeX leaves it out): Latin Modern stands in for the outlines, so some letters look slightly different, and other missing fonts are made from their Metafont sources.
- With TeX Live, indexes, glossaries and nomenclature are made; Tectonic makes none of them.
- A compile is stopped after 120 seconds, when it has written 1 GB, or when it takes 4 GB of memory.

### Contents

Edit the plain text. Preview is for reading.

![The same file in Contents, as plain text with line numbers](docs/images/contents.png)

### Piles

![A pile of three tabs, with the list of its files open](docs/images/piles.png)

### Split view

Right-click the tab bar to split the window or to move a tab to another pane. Each split can show its own folder: click the folder's name above it to change it.

![Three files side by side: a page, a diagram and a Python file](docs/images/split.png)

### Darker theme

Choose it in **View ▸ Theme**.

![A diagram in the Darker theme](docs/images/darker.png)

## Shortcuts

| Keys | Action |
|---|---|
| ⌘O | Open a folder |
| ⇧⌘O | Open a folder in a new window |
| ⌃⌘O | Switch folder |
| ⌘P | Open a file by name |
| ⌘N | New file, with any extension |
| ⌃Space | Suggestions in a LaTeX file |
| ⌘S | Save |
| ⌘/ | Switch between Contents and Preview (or the PDF) |
| ⌘B | Compile a LaTeX file |
| ⌃⌘J | Show in PDF |
| ⌘F | Find in the file |
| ⇧⌘] and ⇧⌘[ | Next and previous tab |
| ⌥⌘↓ | Show the files in a pile |
| ⌥⌘1, ⌥⌘2, ⌥⌘3 | One, two or three panes |
| ⌃⌘S | Show or hide the sidebar |

## Build it

You need macOS 15 or later, Swift 6 (Xcode or its Command Line Tools) and Node.js with npm.

```bash
scripts/build-app.sh
open build/MarkITDown.app
```

To make the disk image, give `scripts/make-installer.sh` the built app and a new folder:

```bash
scripts/make-installer.sh build/MarkITDown.app build/installer
```

The first build downloads the web libraries into `web/node_modules`, and Tectonic 0.17.0 (about 21 MB, checked against its SHA-256) into `build/tectonic`; the built app is about 54 MB bigger for it. The app is signed for your own Mac only.

To build with the caches kept inside the folder, into a place that doesn't exist yet:

```bash
scripts/dev.sh app build/try/MarkITDown.app
```

To build and run every check:

```bash
scripts/check.sh
```

To draw the pictures on this page again, after a build:

```bash
build/MarkITDown.app/Contents/MacOS/MarkITDown --self-test readme --support-dir /tmp/markitdown-readme
```

They are saved in `/tmp/markitdown-readme/pictures`; copy them to `docs/images`.

## More

- Software used and its licenses: [Resources/NOTICES.txt](Resources/NOTICES.txt)
