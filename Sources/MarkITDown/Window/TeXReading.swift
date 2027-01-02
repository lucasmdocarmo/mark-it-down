import Foundation
import MarkITDownCore

/// What a pane has read of the shown TeX file's project, for its outline and its completion.
struct TeXReading {
    var file: FileID?
    var index: TeXIndex?
    /// The folder whose files may change what was read.
    var root: FileID?
    /// Where the lines of `file` start, to tell the cursor's line.
    var lineStarts: [Int] = [0]
    var task: Task<Void, Never>?
}

/// Reads one project at a time, off the main thread.
actor TeXReadingRoom {
    private var indexer = TeXIndexer()

    /// Nil `project`: the file alone. Nil if this was no longer wanted by the time its turn came.
    func read(_ project: TeXProject?, file: FileID, buffer: TextBuffer,
              texts: [FileID: Data]) -> (TeXIndex, [Int])? {
        guard !Task.isCancelled else { return nil }
        let text = buffer.text
        let index = project.map { indexer.index($0, texts: texts) }
            ?? indexer.index(alone: file, data: Data(text.utf8))
        return (index, TeXIndex.lineStarts(text))
    }
}

extension WindowController {
    /// Reads the shown TeX file's project, once `delay` has passed without another call. Without a project that is
    /// known, the file alone. It needs no TeX, and waits for no compile.
    func readTeX(after delay: Duration = .zero) {
        reading.task?.cancel()
        guard let file = activeFile, file == fileInPage, TextKind.isTeX(file.url.lastPathComponent) else {
            if reading.file != activeFile { reading = TeXReading() }
            return
        }
        reading.task = Task { [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled, let self, let buffer = app.documents.buffer(of: file) else { return }
            let project = texJob.map(\.project).flatMap { $0.contains(file) ? $0 : nil }
            let texts = if let project { await app.documents.unsavedTexts(below: project.root) }
                        else { [FileID: Data]() }
            let room = app.texDesk()?.reader(for: project?.main ?? file) ?? TeXReadingRoom()
            guard let (index, lineStarts) = await room.read(project, file: file, buffer: buffer, texts: texts),
                  !Task.isCancelled, file == activeFile, file == fileInPage
            else { return }
            reading.file = file
            reading.index = index
            reading.root = project.map { FileID($0.root) }
            reading.lineStarts = lineStarts
            showSections()
            try? await bridge.setProject(file, index)
        }
    }

    /// Something was typed in `file`, or saved. Reads again if it may be part of what is shown.
    func texEdited(_ file: FileID) {
        guard let shown = activeFile, TextKind.isTeX(shown.url.lastPathComponent),
              file == shown || reading.root.map(file.isBelow) == true else { return }
        readTeX(after: .milliseconds(300))
    }

    func stopReadingTeX() {
        reading.task?.cancel()
        reading = TeXReading()
    }

    private func showSections() {
        guard let file = reading.file, let index = reading.index else { return }
        let headings = index.sections.map { Heading(level: $0.level, text: $0.title, line: $0.line) }
        showOutline(headings, of: file, cursorRow: .some(section(at: cursor(of: file))))
    }

    private func section(at head: Int) -> Int? {
        guard let file = reading.file else { return nil }
        return reading.index?.section(at: file, line: TeXIndex.line(of: head, in: reading.lineStarts))
    }

    /// The cursor is elsewhere. The rows stay as they are, and so does the list's place.
    func markCursor(_ head: Int, of file: FileID) {
        guard file == reading.file, file == outlined else { return }
        outlineCursor = .some(section(at: head))
        guard isFocused else { return }
        sidebar.outline.cursorRow = outlineCursor
        sidebar.outline.markCursor()
    }

    /// A click on a row of the outline. False if the outline is not a TeX project's.
    func choseSection(_ row: Int) -> Bool {
        guard outlineCursor != nil, let shown = fileInPage, let sections = reading.index?.sections,
              sections.indices.contains(row) else { return false }
        let section = sections[row]
        sidebar.onPick?(true)
        if section.file == shown, !showsPDFAlone {
            Task { try? await bridge.reveal(shown, line: section.line) }
        } else {
            goTo(section.file, line: section.line)
        }
        return true
    }
}
