# MarkITDown

A Mac app for reading and editing folders of Markdown and text files.

![A Markdown file in Preview, with the folder on the left and tabs on top](docs/images/preview.png)

## Install

**[Download MarkITDown.dmg](https://github.com/lucasmdocarmo/Mark-it-Down/releases/latest/download/MarkITDown.dmg)** (7 MB)

You need a Mac with Apple silicon (M1 or later) and macOS 15 or later.

1. Open the file and drag **MarkITDown** onto **Applications**.
2. Open the app. macOS blocks it the first time, because it isn't signed with an Apple Developer account.
3. Go to **System Settings ▸ Privacy & Security** and click **Open Anyway**.

You can also [build it yourself](#build-it).

## What it does

- **Folders:** open a folder and browse everything in it, subfolders included. Switch folders quickly, or open several windows with a different folder in each.
- **Tabs and piles:** files open in tabs. Drop one tab on another to pile them, then hover over the pile to pick a file.
- **Contents and Preview:** see any file as plain text or as a finished page.
- **Split view:** show two or three files side by side.
- **Preview** shows pictures, animations, video, sound, tables, task lists, footnotes, alerts, formulas, colored code and diagrams (Mermaid, Graphviz, Vega-Lite, flowcharts and sequences).
- **Search** in a file, or open any file by typing part of its name.
- **Themes:** Light, Dark, Darker, or the same as your Mac.
- **Picks up where you left off:** windows, tabs, piles and splits come back the next time you open the app.

There is no AI chat.

### Contents

Edit the plain text. Preview is for reading.

![The same file in Contents, as plain text with line numbers](docs/images/contents.png)

### Piles

![A pile of three tabs, with the list of its files open](docs/images/piles.png)

### Split view

Right-click the tab bar to split the window or to move a tab to another pane.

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
| ⌘S | Save |
| ⌘/ | Switch between Contents and Preview |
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

The first build downloads the web libraries into `web/node_modules`. The app is signed for your own Mac only.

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
