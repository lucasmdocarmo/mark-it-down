import AppKit
import CryptoKit
import MarkITDownCore
import Testing
@testable import MarkITDown

// MARK: - Saving

@MainActor @Test func savingWaitsForWhatIsStillOnItsWay() async throws {
    let desk = try Desk()
    let file = try await desk.opened()
    desk.page.isSlow = true
    desk.page.type("not ", in: file)
    #expect(desk.documents.status(file) == .clean)
    try await desk.documents.save(file)
    #expect(desk.onDisk(file) == "not saved")
    #expect(desk.documents.status(file) == .clean)
}

@MainActor @Test func anUneditedDocumentIsNeverWritten() async throws {
    let desk = try Desk()
    let file = try await desk.opened()
    try await desk.documents.save(file)
    desk.page.type("x", in: file)
    desk.page.replace(0, 1, with: "", in: file)
    try await desk.documents.save(file)
    #expect(desk.disk.writes == 0)
}

@MainActor @Test func undoingBackToTheSavedTextMakesItCleanLineEndsIncluded() async throws {
    let desk = try Desk()
    let file = try await desk.opened("a.md", "one\ntwo\r\nthree\n")
    // Takes the CRLF away and brings a line end back; the app would guess LF from the line before.
    desk.page.replace(7, 8, with: "", in: file)
    #expect(desk.documents.status(file) == .changed)
    #expect(desk.documents.unsaved() == [file])
    desk.page.replace(7, 7, with: "\n", in: file)
    #expect(desk.documents.status(file) == .clean)
    #expect(desk.documents.unsaved().isEmpty)
    #expect(desk.changes == [file, file])
    desk.page.type("!", in: file)
    try await desk.documents.save(file)
    #expect(desk.onDisk(file) == "!one\ntwo\r\nthree\n")
}

@MainActor @Test func typingDuringASaveStays() async throws {
    let desk = try Desk()
    let file = try await desk.opened()
    let gate = Gate()
    desk.disk.before = { _ in gate.pass() }
    desk.page.type("1 ", in: file)
    let saving = Task { try await desk.documents.save(file) }
    try await desk.until { gate.arrived == 1 }
    desk.page.type("2 ", in: file)
    gate.open()
    try await saving.value
    #expect(desk.onDisk(file) == "1 saved")
    #expect(desk.documents.status(file) == .changed)
    try await desk.documents.save(file)
    #expect(desk.onDisk(file) == "2 1 saved")
    #expect(desk.documents.status(file) == .clean)
}

@MainActor @Test func undoingDuringASaveKeepsTheCopyUntilTheFileIsWhole() async throws {
    let desk = try Desk()
    let file = try await desk.opened()
    let gate = Gate()
    desk.disk.before = { _ in gate.pass() }
    desk.page.type("1 ", in: file)
    let saving = Task { try await desk.documents.save(file) }
    try await desk.until { gate.arrived == 1 }
    desk.page.replace(0, 2, with: "", in: file)
    try await desk.pause()
    #expect(await desk.copies() == ["1 saved"])
    #expect(desk.documents.unsaved() == [file])
    gate.open()
    try await saving.value
    #expect(desk.documents.status(file) == .changed)
}

@MainActor @Test func twoSavesOfOneFileNeverOverlap() async throws {
    let desk = try Desk()
    let file = try await desk.opened()
    let gate = Gate()
    desk.disk.before = { _ in gate.pass() }
    desk.page.type("1 ", in: file)
    let first = Task { try await desk.documents.save(file) }
    try await desk.until { gate.arrived == 1 }
    desk.page.type("2 ", in: file)
    let second = Task { try await desk.documents.save(file) }
    let third = Task { try await desk.documents.save(file) }
    try await desk.pause()
    gate.open()
    for save in [first, second, third] { try await save.value }
    #expect(!desk.disk.overlapped)
    #expect(desk.disk.writes == 2)
    #expect(desk.onDisk(file) == "2 1 saved")
    #expect(desk.documents.status(file) == .clean)
}

@MainActor @Test func aCopyIsOnTheDiskBeforeEveryWriteAndGoneAfterIt() async throws {
    let desk = try Desk()
    let file = try await desk.opened()
    let gate = Gate()
    desk.disk.before = { _ in gate.pass() }
    desk.page.type("1 ", in: file)
    let saving = Task { try await desk.documents.save(file) }
    try await desk.until { gate.arrived == 1 }
    // What the next run would find after a crash at this moment.
    #expect(await desk.copies() == ["1 saved"])
    gate.open()
    try await saving.value
    #expect(await desk.copies().isEmpty)
}

@MainActor @Test func aFailedSaveKeepsTextStatusAndCopy() async throws {
    let desk = try Desk()
    let file = try await desk.opened()
    desk.disk.before = { _ in throw DocumentError.writeFailed("No space left on device") }
    desk.page.type("1 ", in: file)
    await #expect(throws: DocumentFailure.notSaved("No space left on device.")) { try await desk.documents.save(file) }
    #expect(desk.documents.status(file) == .changed)
    #expect(await desk.copies() == ["1 saved"])
    // Nobody knows what the file holds now, so even the old text is not safe there.
    desk.page.replace(0, 2, with: "", in: file)
    #expect(desk.documents.unsaved() == [file])
    #expect(desk.onDisk(file) == "saved")
}

@MainActor @Test func aSaveThatOnlySeemedToFailCountsLater() async throws {
    let desk = try Desk()
    let file = try await desk.opened()
    desk.disk.after = { throw DocumentError.writeFailed("Timed out. The file may or may not have been saved.") }
    desk.page.type("1 ", in: file)
    await #expect(throws: DocumentFailure.self) { try await desk.documents.save(file) }
    #expect(desk.documents.status(file) == .changed)
    desk.disk.after = {}
    try await desk.documents.save(file)
    #expect(desk.documents.status(file) == .clean)

    // Also when the owner has typed on since.
    desk.disk.after = { throw DocumentError.writeFailed("Timed out") }
    desk.page.type("2 ", in: file)
    await #expect(throws: DocumentFailure.self) { try await desk.documents.save(file) }
    desk.disk.after = {}
    desk.page.type("3 ", in: file)
    try await desk.documents.save(file)
    #expect(desk.onDisk(file) == "3 2 1 saved")
    #expect(desk.documents.status(file) == .clean)
}

@MainActor @Test func charactersTheEncodingLacksLeadToUTF8() async throws {
    let desk = try Desk()
    let file = try desk.file("latin.txt", Data([0x63, 0x61, 0x66, 0xE9]))
    await desk.documents.open(file, in: desk.page)
    #expect(desk.shown(file) == "café")
    desk.page.type("日", in: file)
    do {
        try await desk.documents.save(file)
        Issue.record("saved")
    } catch DocumentFailure.needsUTF8(let reason) {
        #expect(reason.contains("日"))
    }
    #expect(try Data(contentsOf: file.url) == Data([0x63, 0x61, 0x66, 0xE9]))
    try await desk.documents.saveAsUTF8(file)
    #expect(desk.onDisk(file) == "日café")
    await desk.documents.fileChangedOnDisk(file)
    #expect(desk.documents.status(file) == .clean)

    // In Windows-1252 these two characters make the bytes of one UTF-8 character.
    let guessed = try desk.file("guessed.txt", Data([0xC3]))
    await desk.documents.open(guessed, in: desk.page)
    desk.page.replace(1, 1, with: "©", in: guessed)
    do {
        try await desk.documents.save(guessed)
        Issue.record("saved")
    } catch DocumentFailure.needsUTF8 {}
    try await desk.documents.saveAsUTF8(guessed)
    #expect(desk.onDisk(guessed) == "Ã©")
}

@MainActor @Test func autosaveWaitsForTypingToStopAndLeavesTroubleAlone() async throws {
    let desk = try Desk()
    let file = try await desk.opened()
    desk.page.type("1 ", in: file)
    desk.time += 60
    try await desk.pause()
    #expect(desk.onDisk(file) == "saved", "it is off by default")

    desk.documents.savesAutomatically = true
    try await desk.pause()
    desk.time += 1.5
    try await desk.pause()
    desk.page.type("2 ", in: file)
    try await desk.pause()
    desk.time += 1.5
    try await desk.pause()
    #expect(desk.onDisk(file) == "saved")
    desk.time += 1
    try await desk.until { desk.onDisk(file) == "2 1 saved" && desk.documents.status(file) == .clean }

    try desk.overwrite(file, "theirs")
    desk.page.type("3 ", in: file)
    await desk.documents.fileChangedOnDisk(file)
    desk.page.type("4 ", in: file)
    try await desk.pause()
    desk.time += 60
    try await desk.pause()
    #expect(desk.onDisk(file) == "theirs")
    #expect(desk.documents.status(file) == .conflict)

    // Not even if nobody has noticed yet that the file is gone.
    let gone = try await desk.opened("gone.md")
    desk.page.type("1 ", in: gone)
    try FileManager.default.removeItem(at: gone.url)
    try await desk.pause()
    desk.time += 60
    try await desk.until { desk.documents.status(gone) == .deleted }
    try await desk.pause()
    #expect(desk.onDisk(gone) == nil)
    #expect(desk.shown(gone) == "1 saved")
}

// MARK: - Other programs

@MainActor @Test func anOutsideChangeReloadsACleanDocumentOnly() async throws {
    let desk = try Desk()
    let clean = try await desk.opened("clean.md"), changed = try await desk.opened("changed.md")
    desk.page.type("mine ", in: changed)
    for file in [clean, changed] {
        try desk.overwrite(file, "theirs\r\n")
        await desk.documents.fileChangedOnDisk(file)
    }
    #expect(desk.documents.status(clean) == .clean)
    #expect(desk.shown(clean) == "theirs\n")
    #expect(desk.documents.status(changed) == .conflict)
    #expect(desk.shown(changed) == "mine saved")
    #expect(desk.documents.unsaved() == [changed])
    // The new text has the line ends of the file, not of the page.
    desk.page.type("!", in: clean)
    try await desk.documents.save(clean)
    #expect(desk.onDisk(clean) == "!theirs\r\n")
}

@MainActor @Test func aReportChecksEveryOpenFileBelowTheFolder() async throws {
    let desk = try Desk()
    let folder = desk.folder.appending(path: "in"), away = desk.folder.appending(path: "away")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    let inside = try await desk.opened("in/a.md"), outside = try await desk.opened("b.md")
    let root = FileID(folder)
    try desk.overwrite(outside, "theirs")
    try FileManager.default.moveItem(at: folder, to: away)
    await desk.documents.diskChanged(below: root)
    #expect(desk.documents.status(inside) == .deleted)
    #expect(desk.shown(outside) == "saved")
    try FileManager.default.moveItem(at: away, to: folder)
    await desk.documents.diskChanged(below: root)
    #expect(desk.documents.status(inside) == .clean)
}

@MainActor @Test func aSaveNeverOverwritesANewerFile() async throws {
    let desk = try Desk()
    let file = try await desk.opened()
    desk.page.type("mine ", in: file)
    // Between the flush and the write.
    desk.disk.before = { url in try Data("theirs".utf8).write(to: url) }
    await #expect(throws: DocumentFailure.conflict) { try await desk.documents.save(file) }
    desk.disk.before = { _ in }
    #expect(desk.documents.status(file) == .conflict)
    await #expect(throws: DocumentFailure.conflict) { try await desk.documents.save(file) }
    #expect(desk.onDisk(file) == "theirs")
    #expect(desk.shown(file) == "mine saved")
    #expect(await desk.copies() == ["mine saved"])
}

@MainActor @Test func keepMineOverwritesOnlyTheVersionTheOwnerWasShown() async throws {
    let desk = try Desk()
    let file = try await desk.opened()
    desk.page.type("mine ", in: file)
    try desk.overwrite(file, "theirs")
    await desk.documents.fileChangedOnDisk(file)
    desk.documents.keepMine(file)
    #expect(desk.documents.status(file) == .changed)
    #expect(desk.onDisk(file) == "theirs")
    try desk.overwrite(file, "theirs, later")
    await #expect(throws: DocumentFailure.conflict) { try await desk.documents.save(file) }
    #expect(desk.onDisk(file) == "theirs, later")
    desk.documents.keepMine(file)
    try await desk.documents.save(file)
    #expect(desk.onDisk(file) == "mine saved")
    #expect(desk.documents.status(file) == .clean)
}

@MainActor @Test func afterKeepMineTheOldTextIsNotTheSavedOne() async throws {
    let desk = try Desk()
    let file = try await desk.opened()
    desk.page.type("x", in: file)
    try desk.overwrite(file, "theirs")
    await desk.documents.fileChangedOnDisk(file)
    desk.documents.keepMine(file)
    desk.page.replace(0, 1, with: "", in: file)
    #expect(desk.documents.status(file) == .changed)
    try await desk.documents.save(file)
    #expect(desk.onDisk(file) == "saved")
}

@MainActor @Test func reloadDropsTheTextOnlyOnceThereIsACopy() async throws {
    let desk = try Desk()
    let file = try await desk.opened()
    desk.page.type("mine ", in: file)
    try desk.overwrite(file, "theirs")
    await desk.documents.fileChangedOnDisk(file)
    var atReload: [String] = []
    desk.page.during["reload"] = { [unowned desk] in atReload = await desk.copies() }
    try await desk.documents.reload(file)
    #expect(atReload == ["mine saved"])
    #expect(desk.shown(file) == "theirs")
    #expect(desk.documents.status(file) == .clean)
    #expect(desk.onDisk(file) == "theirs")
}

@MainActor @Test func reloadKeepsTheTextWhenNoCopyCanBeMade() async throws {
    let desk = try Desk()
    let file = try await desk.opened()
    try Data().write(to: desk.folder.appending(path: "recovery"))
    desk.page.type("mine ", in: file)
    do {
        try await desk.documents.reload(file)
        Issue.record("reloaded")
    } catch DocumentFailure.noCopy {}
    #expect(desk.shown(file) == "mine saved")
    #expect(desk.documents.status(file) == .changed)
    // Saving still works: refusing it would leave the text nowhere at all.
    try await desk.documents.save(file)
    #expect(desk.onDisk(file) == "mine saved")
    #expect(desk.errors.count == 1)
}

@MainActor @Test func aReloadThatMeetsTypingIsAConflict() async throws {
    let desk = try Desk()
    let file = try await desk.opened()
    desk.page.isSlow = true
    desk.page.type("mine ", in: file)
    try desk.overwrite(file, "theirs")
    await desk.documents.fileChangedOnDisk(file)
    #expect(desk.documents.status(file) == .conflict)
    #expect(desk.shown(file) == "mine saved")

    // The app has the text already, but only since it asked the page to reload.
    let other = try await desk.opened("b.md")
    desk.page.isSlow = false
    desk.page.during["reload"] = { [unowned desk] in desk.page.type("mine ", in: other) }
    try desk.overwrite(other, "theirs")
    await desk.documents.fileChangedOnDisk(other)
    #expect(desk.documents.status(other) == .conflict)
    #expect(desk.shown(other) == "mine saved")
}

@MainActor @Test func ourOwnSaveAndATouchedFileAreNoOutsideChange() async throws {
    let desk = try Desk()
    let file = try await desk.opened()
    desk.page.type("1 ", in: file)
    try await desk.documents.save(file)
    desk.page.type("2 ", in: file)
    await desk.documents.fileChangedOnDisk(file)
    #expect(desk.documents.status(file) == .changed)
    try desk.overwrite(file, "1 saved")
    await desk.documents.fileChangedOnDisk(file)
    #expect(desk.documents.status(file) == .changed)
    try desk.overwrite(file, "2 1 saved")
    await desk.documents.fileChangedOnDisk(file)
    #expect(desk.documents.status(file) == .clean)
    #expect(!desk.page.calls.contains("reload"))
}

@MainActor @Test func aDeletedFileKeepsItsTextAndIsRecreatedBySaving() async throws {
    let desk = try Desk()
    let file = try await desk.opened()
    try FileManager.default.removeItem(at: file.url)
    await desk.documents.fileChangedOnDisk(file)
    #expect(desk.documents.status(file) == .deleted)
    #expect(desk.documents.unsaved() == [file])
    #expect(desk.shown(file) == "saved")
    try await desk.pause()
    desk.time += 3
    try await desk.until { await desk.copies() == ["saved"] }
    try await desk.documents.save(file)
    #expect(desk.onDisk(file) == "saved")
    #expect(desk.documents.status(file) == .clean)
}

@MainActor @Test func recreatingNeverOverwritesWhatAppearedMeanwhile() async throws {
    let desk = try Desk()
    let file = try await desk.opened()
    try FileManager.default.removeItem(at: file.url)
    await desk.documents.fileChangedOnDisk(file)
    try desk.overwrite(file, "someone else's")
    await #expect(throws: DocumentFailure.conflict) { try await desk.documents.save(file) }
    #expect(desk.onDisk(file) == "someone else's")
    #expect(desk.shown(file) == "saved")
    #expect(desk.documents.status(file) == .conflict)
}

// MARK: - Opening and closing

@MainActor @Test func anUnreadableFileIsNeverSavedAndCanBeTriedAgain() async throws {
    let desk = try Desk()
    let file = try desk.file("a.md", "secret")
    chmod(file.path, 0)
    await desk.documents.open(file, in: desk.page)
    guard case .unreadable(let reason) = desk.documents.status(file) else {
        Issue.record("\(desk.documents.status(file))")
        return
    }
    #expect(reason == "Permission denied.")
    await #expect(throws: DocumentFailure.unreadable(reason)) { try await desk.documents.save(file) }
    await #expect(throws: DocumentFailure.unreadable(reason)) { try await desk.documents.saveAsUTF8(file) }
    #expect(desk.disk.writes == 0)
    try await desk.documents.reload(file)
    #expect(desk.documents.status(file) == .unreadable(reason))
    chmod(file.path, 0o644)
    try await desk.documents.reload(file)
    #expect(desk.documents.status(file) == .clean)
    #expect(desk.shown(file) == "secret")
}

@MainActor @Test func tryingAgainNeverDropsText() async throws {
    let desk = try Desk()
    let file = try await desk.opened()
    desk.page.type("mine ", in: file)
    chmod(file.path, 0)
    await desk.documents.fileChangedOnDisk(file)
    #expect(desk.documents.status(file) == .unreadable("Permission denied."))
    await #expect(throws: DocumentFailure.self) { try await desk.documents.save(file) }
    chmod(file.path, 0o644)
    try await desk.documents.reload(file)
    #expect(desk.documents.status(file) == .changed)
    #expect(desk.shown(file) == "mine saved")
}

@MainActor @Test func filesOver100MBAreDeclined() async throws {
    let desk = try Desk()
    let file = try desk.file("big.txt", "")
    truncate(file.path, 100_000_001)
    await desk.documents.open(file, in: desk.page)
    #expect(desk.documents.status(file)
        == .unreadable("It is larger than 100 MB, the most this app opens."))
    #expect(desk.page.files.isEmpty)
}

@MainActor @Test func aFileThatCannotBeWrittenOpensReadOnly() async throws {
    let desk = try Desk()
    let file = try desk.file("a.md", "saved")
    chmod(file.path, 0o444)
    await desk.documents.open(file, in: desk.page)
    #expect(desk.page.files[file]?.view.readOnly == true)
    #expect(desk.documents.readOnlyReason(file) != nil)
    chmod(file.path, 0o644)
    await desk.documents.fileChangedOnDisk(file)
    #expect(desk.page.files[file]?.view.readOnly == false)
}

@MainActor @Test(.timeLimit(.minutes(1))) func closingWhileOpeningGivesUpWaiting() async throws {
    let desk = try Desk()
    let file = try desk.file("a.md", "saved")
    // Whoever reads the file with coordination has to wait for this, as for a download.
    let gate = Gate(), url = file.url
    DispatchQueue.global().async {
        NSFileCoordinator().coordinate(writingItemAt: url, options: [], error: nil) { _ in gate.pass() }
    }
    defer { gate.open() }
    try await desk.until { gate.arrived == 1 }
    let opening = Task { await desk.documents.open(file, in: desk.page) }
    try await desk.pause()
    #expect(desk.page.files.isEmpty)
    try await desk.documents.close(file)
    // Ends although the file is still held.
    await opening.value
    #expect(desk.page.calls.isEmpty)
    gate.open()
    await desk.documents.open(file, in: desk.page)
    #expect(desk.shown(file) == "saved")
}

@MainActor @Test func closingUnsavedTextNeedsAChoice() async throws {
    let desk = try Desk()
    let file = try await desk.opened()
    desk.page.isSlow = true
    desk.page.type("1 ", in: file)
    await #expect(throws: DocumentFailure.unsaved) { try await desk.documents.close(file) }
    #expect(desk.shown(file) == "1 saved")
    #expect(desk.page.files[file]?.view.readOnly == false, "typing goes on")

    desk.page.files[file]?.view.topLine = 7
    let view = try await desk.documents.close(file, unsaved: .save)
    #expect(view == ViewState(topLine: 7))
    #expect(desk.onDisk(file) == "1 saved")
    #expect(desk.page.files.isEmpty)

    await desk.documents.open(file, in: desk.page)
    desk.page.isSlow = false
    desk.page.type("2 ", in: file)
    try await desk.pause()
    desk.time += 3
    try await desk.until { await desk.copies() == ["2 1 saved"] }
    try await desk.documents.close(file, unsaved: .discard)
    #expect(desk.onDisk(file) == "1 saved")
    #expect(await desk.copies().isEmpty)
    #expect(desk.documents.unsaved().isEmpty)
}

@MainActor @Test func aFailedSaveKeepsTheDocumentOpen() async throws {
    let desk = try Desk()
    let file = try await desk.opened()
    desk.page.type("1 ", in: file)
    desk.disk.before = { _ in throw DocumentError.writeFailed("No space left on device") }
    await #expect(throws: DocumentFailure.self) { try await desk.documents.close(file, unsaved: .save) }
    #expect(desk.shown(file) == "1 saved")
    #expect(desk.page.files[file]?.view.readOnly == false)
    #expect(desk.documents.status(file) == .changed)
}

@MainActor @Test func reopeningWithAnotherEncodingAsksFirst() async throws {
    let desk = try Desk()
    let shiftJIS = FileEncoding.system(String.Encoding.shiftJIS.rawValue)
    let bytes = try #require("日本".data(using: .shiftJIS))
    let file = try desk.file("jp.txt", bytes)
    await desk.documents.open(file, in: desk.page)
    desk.page.type("x", in: file)
    await #expect(throws: DocumentFailure.unsaved) { try await desk.documents.reopen(file, as: shiftJIS) }
    #expect(desk.shown(file)?.hasPrefix("x") == true)
    try await desk.documents.reopen(file, as: shiftJIS, discarding: true)
    #expect(desk.shown(file) == "日本")
    #expect(desk.documents.status(file) == .clean)
    // A later change is read the same way.
    try (bytes + bytes).write(to: file.url)
    await desk.documents.fileChangedOnDisk(file)
    #expect(desk.shown(file) == "日本日本")
    desk.page.type("本", in: file)
    try await desk.documents.save(file)
    #expect(try Data(contentsOf: file.url) == "本日本日本".data(using: .shiftJIS))
}

@MainActor @Test func aFileThatCannotBeRebuiltStaysReadOnly() async throws {
    let desk = try Desk()
    let bytes = Data([0x61, 0xFF, 0x62])
    let file = try desk.file("a.txt", bytes)
    await desk.documents.open(file, in: desk.page)
    try await desk.documents.reopen(file, as: .utf8)
    #expect(desk.page.files[file]?.view.readOnly == true)
    let reason = try #require(desk.documents.readOnlyReason(file))
    await #expect(throws: DocumentFailure.readOnly(reason)) { try await desk.documents.setReadOnly(file, false) }
    try await desk.documents.save(file)
    #expect(try Data(contentsOf: file.url) == bytes)
}

// MARK: - Moving

@MainActor @Test func movingKeepsUnsavedTextAndItsCopy() async throws {
    let desk = try Desk()
    let file = try await desk.opened(), new = FileID(desk.folder.appending(path: "b.md"))
    desk.page.type("1 ", in: file)
    try await desk.pause()
    desk.time += 3
    try await desk.until { await desk.copies() == ["1 saved"] }
    try FileManager.default.moveItem(at: file.url, to: new.url)
    // The watcher may notice first.
    await desk.documents.fileChangedOnDisk(file)
    try await desk.documents.moved(file, to: new)
    #expect(desk.documents.status(new) == .changed)
    #expect(desk.shown(new) == "1 saved")
    try await desk.until { await desk.recovery.pending().map(\.url) == [new.url] }
    desk.page.type("2 ", in: new)
    try await desk.documents.save(new)
    #expect(desk.onDisk(new) == "2 1 saved")
    #expect(desk.onDisk(file) == nil)
}

@MainActor @Test func movingAFolderTakesItsFilesAlong() async throws {
    let desk = try Desk()
    let old = desk.folder.appending(path: "old"), new = desk.folder.appending(path: "new")
    try FileManager.default.createDirectory(at: old, withIntermediateDirectories: false)
    let file = try await desk.opened("old/a.md")
    desk.page.type("1 ", in: file)
    let (from, to) = (FileID(old), FileID(new))
    try FileManager.default.moveItem(at: old, to: new)
    try await desk.documents.moved(from, to: to)
    let moved = FileID(new.appending(path: "a.md"))
    try await desk.documents.save(moved)
    #expect(desk.onDisk(moved) == "1 saved")
}

@MainActor @Test func aMoveByTheAppWaitsForTheSaveAndTheSaveForTheMove() async throws {
    let desk = try Desk()
    let file = try await desk.opened(), new = desk.folder.appending(path: "b.md"), old = file.url
    let writing = Gate(), moving = Gate()
    desk.disk.before = { _ in writing.pass() }
    desk.page.type("1 ", in: file)
    let first = Task { try await desk.documents.save(file) }
    try await desk.until { writing.arrived == 1 }
    let move = Task {
        try await desk.documents.move(old, to: new) {
            moving.pass()
            try FileManager.default.moveItem(at: old, to: new)
        }
    }
    try await desk.pause()
    #expect(moving.arrived == 0)
    writing.open()
    try await first.value
    try await desk.until { moving.arrived == 1 }
    desk.page.type("2 ", in: file)
    let second = Task { try await desk.documents.save(file) }
    try await desk.pause()
    moving.open()
    try await move.value
    try await second.value
    #expect(desk.onDisk(FileID(new)) == "2 1 saved")
    #expect(desk.onDisk(file) == nil)
    #expect(desk.documents.status(FileID(new)) == .clean)
}

/// Another program moved the file, and the save came before the news of it.
@MainActor @Test func aSaveBetweenAMoveAndItsNewsIsAConflictAndLosesNothing() async throws {
    let desk = try Desk()
    let file = try await desk.opened(), new = FileID(desk.folder.appending(path: "b.md"))
    desk.page.type("typed ", in: file)
    try FileManager.default.moveItem(at: file.url, to: new.url)
    try await desk.documents.save(file)
    try await desk.documents.moved(file, to: new)
    #expect(desk.documents.status(new) == .conflict)
    // No later report may take the text for saved either.
    await desk.documents.diskChanged(below: FileID(desk.folder))
    #expect(desk.documents.status(new) == .conflict)
    #expect(desk.shown(new) == "typed saved")
    #expect(desk.documents.unsaved() == [new])
}

@MainActor @Test func aFailedMoveChangesNothing() async throws {
    let desk = try Desk()
    let file = try await desk.opened()
    let other = try await desk.opened("b.md", "other")
    desk.page.type("1 ", in: file)
    await #expect(throws: CancellationError.self) {
        try await desk.documents.move(file.url, to: other.url) { throw CancellationError() }
    }
    #expect(desk.documents.status(file) == .changed)
    #expect(desk.page.files[other]?.view.readOnly == false)
    try await desk.documents.save(file)
    #expect(desk.onDisk(file) == "1 saved")
}

@MainActor @Test func aMoveOntoUnsavedTextIsRefusedBeforeItHappens() async throws {
    let desk = try Desk()
    let file = try await desk.opened("a.md"), target = try await desk.opened("b.md")
    try FileManager.default.removeItem(at: target.url)
    await desk.documents.fileChangedOnDisk(target)
    await #expect(throws: DocumentFailure.targetUnsaved("b.md")) {
        try await desk.documents.move(file.url, to: target.url) {
            try FileManager.default.moveItem(at: file.url, to: target.url)
        }
    }
    #expect(desk.onDisk(file) == "saved")
    #expect(desk.shown(target) == "saved")
    #expect(desk.page.files[target]?.view.readOnly == false)
}

/// The owner renames only the letter case, moves a link, and moves a file onto one that is open and saved but gone.
@MainActor @Test func movesThatAreEasyToGetWrong() async throws {
    let desk = try Desk()
    let file = try await desk.opened("note.md"), old = file.url, upper = desk.folder.appending(path: "NOTE.md")
    try await desk.documents.move(old, to: upper) { try FileManager.default.moveItem(at: old, to: upper) }
    #expect(desk.shown(FileID(upper)) == "saved")
    #expect(FileID(upper).path.hasSuffix("NOTE.md"))

    let link = desk.folder.appending(path: "link.md"), there = desk.folder.appending(path: "there.md")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: upper)
    try await desk.documents.move(link, to: there) { try FileManager.default.moveItem(at: link, to: there) }
    #expect(desk.shown(FileID(upper)) == "saved")
    desk.page.type("1 ", in: FileID(upper))
    try await desk.documents.save(FileID(upper))
    #expect(desk.onDisk(FileID(upper)) == "1 saved")
}

/// One file of the folder was still being read when the move began, so the move does not have its turn.
@MainActor @Test func aMoveAndARestoreNeverWaitForEachOther() async throws {
    let desk = try Desk()
    let old = desk.folder.appending(path: "old"), new = desk.folder.appending(path: "new")
    try FileManager.default.createDirectory(at: old, withIntermediateDirectories: false)
    let slow = try desk.file("old/slow.md", "slow"), url = slow.url
    let reading = Gate(), moving = Gate()
    // Whoever reads the file with coordination has to wait for this, as for a download.
    Thread.detachNewThread {
        NSFileCoordinator().coordinate(writingItemAt: url, options: [], error: nil) { _ in reading.pass() }
    }
    try await desk.until { reading.arrived == 1 }
    let opening = Task { await desk.documents.open(slow, in: desk.page) }
    // Only the older of the two is what the restore takes first.
    try await desk.until { desk.page.documents != nil }
    let quick = try await desk.opened("old/quick.md")
    var ended = 0
    _ = Task {
        try await desk.documents.move(old, to: new) {
            moving.pass()
            try FileManager.default.moveItem(at: old, to: new)
        }
        ended += 1
    }
    try await desk.until { moving.arrived == 1 }
    #expect(desk.shown(slow) == nil)
    reading.open()
    await opening.value
    #expect(desk.shown(slow) == "slow")
    desk.page.crash()
    _ = Task {
        try await desk.documents.restore(into: desk.page, [slow, quick])
        ended += 1
    }
    try await desk.pause()
    #expect(ended == 0)
    moving.open()
    // Not awaited, because without an end the whole run would have none.
    try await desk.until { ended == 2 }
    #expect(desk.shown(FileID(new.appending(path: "slow.md"))) == "slow")
    #expect(desk.shown(FileID(new.appending(path: "quick.md"))) == "saved")
    #expect(desk.documents.unsaved().isEmpty)
}

/// The file was opened after the move began, and its save made it anew under the old name.
@MainActor @Test func aSaveThatEndsUnderTheOldNameIsNotTakenForTheNewOne() async throws {
    let desk = try Desk()
    let file = try desk.file("a.md", "saved"), old = file.url, new = desk.folder.appending(path: "b.md")
    let start = Gate(), end = Gate(), writing = Gate()
    let move = Task {
        try await desk.documents.move(old, to: new) {
            start.pass()
            try FileManager.default.moveItem(at: old, to: new)
            end.pass()
        }
    }
    try await desk.until { start.arrived == 1 }
    await desk.documents.open(file, in: desk.page)
    desk.page.type("typed ", in: file)
    start.open()
    try await desk.until { end.arrived == 1 }
    await desk.documents.fileChangedOnDisk(file)
    #expect(desk.documents.status(file) == .deleted)
    desk.disk.after = { writing.pass() }
    let saving = Task { try await desk.documents.save(file) }
    try await desk.until { writing.arrived == 1 }
    end.open()
    // The new name is known, and the save is not over.
    try await desk.until { desk.shown(FileID(new)) != nil }
    writing.open()
    try await saving.value
    try await move.value
    #expect(desk.shown(FileID(new)) == "typed saved")
    #expect(desk.onDisk(FileID(new)) == "typed saved")
    #expect(desk.documents.status(FileID(new)) == .clean)
}

@MainActor @Test func aFileOpenedAtTheNewPlaceDuringTheMoveKeepsItsText() async throws {
    let desk = try Desk()
    let file = try await desk.opened("a.md"), target = try desk.file("b.md", "other")
    let old = file.url, new = target.url, moving = Gate()
    let move = Task {
        try await desk.documents.move(old, to: new) {
            moving.pass()
            try FileManager.default.removeItem(at: new)
            try FileManager.default.moveItem(at: old, to: new)
        }
    }
    try await desk.until { moving.arrived == 1 }
    await desk.documents.open(target, in: desk.page)
    desk.page.type("precious ", in: target)
    moving.open()
    await #expect(throws: DocumentFailure.targetUnsaved("b.md")) { try await move.value }
    #expect(desk.shown(target) == "precious other")
    #expect(desk.page.files[target]?.view.readOnly == false)
    #expect(desk.documents.unsaved().contains(target))
}

@MainActor @Test func movingOntoUnsavedTextIsRefused() async throws {
    let desk = try Desk()
    let file = try await desk.opened("a.md"), target = try await desk.opened("b.md")
    desk.page.isSlow = true
    desk.page.type("precious ", in: target)
    await #expect(throws: DocumentFailure.targetUnsaved("b.md")) { try await desk.documents.moved(file, to: target) }
    #expect(desk.shown(target) == "precious saved")
    #expect(desk.shown(file) == "saved")
    #expect(desk.documents.unsaved() == [target])
}

// MARK: - Crash of the page

@MainActor @Test func afterACrashEverythingReportedComesBack() async throws {
    let desk = try Desk()
    let file = try await desk.opened(), other = try await desk.opened("b.md")
    desk.page.type("1 ", in: file)
    let view = ViewState(mode: .preview, anchor: 3, head: 4, topLine: 2, topOffset: 0.5)
    desk.documents.pageReported(view, of: file)
    desk.page.crash()
    #expect(desk.documents.unsaved() == [file])
    // Saving does not need the page.
    try await desk.documents.save(file)
    #expect(desk.onDisk(file) == "1 saved")
    try await desk.documents.restore(into: desk.page, [file, other])
    #expect(desk.page.restarts == 1)
    #expect(desk.page.files[file]?.view == view)
    #expect(desk.shown(file) == "1 saved")
    #expect(desk.shown(other) == "saved")
    desk.page.type("2 ", in: file)
    #expect(desk.documents.status(file) == .changed)
}

@MainActor @Test func aCrashDuringASaveChangesNothingAboutIt() async throws {
    let desk = try Desk()
    let file = try await desk.opened()
    let gate = Gate()
    desk.disk.before = { _ in gate.pass() }
    desk.page.type("1 ", in: file)
    let saving = Task { try await desk.documents.save(file) }
    try await desk.until { gate.arrived == 1 }
    desk.page.type("2 ", in: file)
    desk.page.crash()
    let restoring = Task { try await desk.documents.restore(into: desk.page, [file]) }
    try await desk.pause()
    gate.open()
    try await saving.value
    try await restoring.value
    #expect(desk.onDisk(file) == "1 saved")
    #expect(desk.shown(file) == "2 1 saved")
    #expect(desk.documents.status(file) == .changed)
}

@MainActor @Test func aFileOpenedWhileThePageIsGoneIsShownToo() async throws {
    let desk = try Desk()
    let first = try await desk.opened()
    desk.page.crash()
    let second = try desk.file("b.md", "second")
    await desk.documents.open(second, in: desk.page)
    #expect(desk.documents.status(second) == .clean)
    try await desk.documents.restore(into: desk.page, [first])
    #expect(desk.shown(first) == "saved")
    #expect(desk.shown(second) == "second")
}

@MainActor @Test func aFileReadWhileTheRestoringWaitsIsShownToo() async throws {
    let desk = try Desk()
    let first = try await desk.opened()
    let gate = Gate()
    desk.disk.before = { _ in gate.pass() }
    desk.page.type("1 ", in: first)
    let saving = Task { try await desk.documents.save(first) }
    try await desk.until { gate.arrived == 1 }
    desk.page.crash()
    let restoring = Task { try await desk.documents.restore(into: desk.page, [first]) }
    try await desk.pause()
    let second = try desk.file("b.md", "second")
    await desk.documents.open(second, in: desk.page)
    gate.open()
    try await saving.value
    try await restoring.value
    #expect(desk.shown(first) == "1 saved")
    #expect(desk.shown(second) == "second")
}

@MainActor @Test func aPageThatKeepsCrashingIsLeftAlone() async throws {
    let desk = try Desk()
    let file = try await desk.opened()
    desk.page.type("1 ", in: file)
    desk.page.crash()
    try await desk.documents.restore(into: desk.page, [file])
    desk.time += 9
    desk.page.crash()
    await #expect(throws: DocumentFailure.pageKeepsEnding) { try await desk.documents.restore(into: desk.page, [file]) }
    #expect(desk.page.restarts == 1)
    #expect(desk.documents.unsaved() == [file])
    // The owner asks for another try.
    try await desk.documents.restore(into: desk.page, [file])
    #expect(desk.shown(file) == "1 saved")
    desk.time += 11
    desk.page.crash()
    try await desk.documents.restore(into: desk.page, [file])
    #expect(desk.shown(file) == "1 saved")
}

@MainActor @Test func aLivingPageIsEmptiedBeforeItStartsAgainOrAFileLeavesIt() async throws {
    let desk = try Desk()
    let file = try await desk.opened(), stays = try await desk.opened("b.md")
    desk.page.isSlow = true
    desk.page.type("1 ", in: file)
    desk.page.type("x ", in: stays)
    try await desk.documents.restore(into: desk.page, [file])
    #expect(desk.page.restarts == 1)
    #expect(desk.shown(file) == "1 saved")
    #expect(desk.shown(stays) == "x saved", "a file of the page that was not named")

    desk.page.type("2 ", in: file)
    let window = FakePage()
    try await desk.documents.restore(into: window, [file])
    #expect(desk.page.files[file] == nil)
    #expect(window.restarts == 0)
    window.type("3 ", in: file)
    try await desk.documents.save(file)
    #expect(desk.onDisk(file) == "3 2 1 saved")
    #expect(desk.shown(stays) == "x saved")
}

// MARK: - Recovery

@MainActor @Test func copiesAreMadeTwoSecondsAfterTypingAndEveryFiveDuringIt() async throws {
    let desk = try Desk()
    let file = try await desk.opened()
    desk.page.type("a", in: file)
    try await desk.pause()
    desk.time += 1.9
    try await desk.pause()
    #expect(await desk.copies().isEmpty)
    desk.time += 0.2
    try await desk.until { await desk.copies() == ["asaved"] }

    for _ in 0..<4 {
        desk.page.type("b", in: file)
        try await desk.pause()
        desk.time += 1.2
        try await desk.pause()
    }
    #expect(await desk.copies() == ["asaved"])
    desk.page.type("c", in: file)
    desk.time += 0.4
    try await desk.until { await desk.copies() == ["cbbbbasaved"] }

    desk.page.replace(0, 6, with: "", in: file)
    #expect(desk.documents.status(file) == .clean)
    try await desk.until { await desk.copies().isEmpty }
}

@MainActor @Test func textOfAnEarlierRunIsReadBeforeACopyTakesItsPlace() async throws {
    let desk = try Desk()
    let file = FileID(desk.folder.appending(path: "a.md"))
    let old = try TextBuffer(data: Data("old saved".utf8))
    try await desk.recovery.stash(RecoveryRecord(url: file.url, buffer: old, stamp: nil, date: Date()))
    _ = try desk.file("a.md", "saved")
    let next = desk.makeController()
    await next.open(file, in: desk.page)
    desk.page.type("new ", in: file)
    // At once, so that this copy and the first look at the old ones meet.
    try await next.save(file)
    #expect(await desk.copies() == ["old saved"])
    #expect(await next.recovered().map(\.text) == ["old saved"])
}

/// What an earlier run left of a file: the copy it made and the file as it was then.
@MainActor private func leaveBehind(_ desk: Desk, _ typed: String, on saved: String) async throws -> FileID {
    let file = try desk.file("a.md", saved)
    let stamp = try DocumentFile.load(file.url).1
    let buffer = try TextBuffer(data: Data((typed + saved).utf8))
    try await desk.recovery.stash(RecoveryRecord(url: file.url, buffer: buffer, stamp: stamp, date: Date()))
    return file
}

@MainActor @Test func recoveredTextOpensAsChanged() async throws {
    let desk = try Desk()
    let file = try await leaveBehind(desk, "1 ", on: "one\r\ntwo\n")
    // The next run finds the file as it was.
    var next = desk.makeController(), page = FakePage()
    let record = try #require(await next.recovered().first)
    try await next.openRecovered(record, in: page)
    #expect(next.status(file) == .changed)
    #expect(desk.onDisk(file) == "one\r\ntwo\n")
    #expect(await next.recovered().isEmpty)
    #expect(await desk.copies().count == 1)
    page.type("2 ", in: file)
    try await next.save(file)
    #expect(desk.onDisk(file) == "2 1 one\r\ntwo\n")
    #expect(await desk.copies().isEmpty)

    // Another run finds a file that someone has changed since.
    (next, page) = (desk.makeController(), FakePage())
    try await next.openRecovered(record, in: page)
    #expect(next.status(file) == .conflict)
    #expect(String(decoding: page.files[file]?.text ?? [], as: UTF16.self) == "1 one\ntwo\n")

    // The save had worked, and only the copy was left.
    try desk.overwrite(file, "1 one\r\ntwo\n")
    (next, page) = (desk.makeController(), FakePage())
    try await next.openRecovered(record, in: page)
    #expect(next.status(file) == .clean)

    // The file is gone.
    try FileManager.default.removeItem(at: file.url)
    (next, page) = (desk.makeController(), FakePage())
    try await next.openRecovered(record, in: page)
    #expect(next.status(file) == .deleted)
    try await next.save(file)
    #expect(desk.onDisk(file) == "1 one\r\ntwo\n")
}

@MainActor @Test func recoveredTextGoesIntoAnOpenCleanDocumentOnly() async throws {
    let desk = try Desk()
    let file = try await leaveBehind(desk, "old ", on: "saved")
    let next = desk.makeController(), page = FakePage()
    let record = try #require(await next.recovered().first)
    await next.open(file, in: page)
    page.type("new ", in: file)
    await #expect(throws: DocumentFailure.unsaved) { try await next.openRecovered(record, in: page) }
    #expect(String(decoding: page.files[file]?.text ?? [], as: UTF16.self) == "new saved")
    page.replace(0, 4, with: "", in: file)
    try await next.openRecovered(record, in: page)
    #expect(next.status(file) == .changed)
    #expect(String(decoding: page.files[file]?.text ?? [], as: UTF16.self) == "old saved")
    try await next.save(file)
    #expect(desk.onDisk(file) == "old saved")
}

@MainActor @Test func recoveredTextIsThrownAwayOnlyWhenTheOwnerSaysSo() async throws {
    let desk = try Desk()
    _ = try await leaveBehind(desk, "old ", on: "saved")
    let next = desk.makeController()
    let record = try #require(await next.recovered().first)
    #expect(await desk.copies() == ["old saved"])
    await next.discardRecovered(record)
    #expect(await desk.copies().isEmpty)
    #expect(await next.recovered().isEmpty)
}

@MainActor @Test func settlingFindsTheLastKeyPress() async throws {
    let desk = try Desk()
    let file = try await desk.opened()
    desk.page.isSlow = true
    desk.page.type("1 ", in: file)
    #expect(await desk.documents.settle().isEmpty)
    #expect(desk.documents.unsaved() == [file])
    #expect(desk.documents.unsaved(in: []) == [])
}

@MainActor @Test func unansweredTextSurvivesSavingTheSameFile() async throws {
    let desk = try Desk()
    let file = try await leaveBehind(desk, "old ", on: "saved")
    let second = desk.makeController(), page = FakePage()
    // At once, so that this run's first copy and the look at the old ones meet.
    await second.open(file, in: page)
    page.type("new ", in: file)
    try await second.save(file)
    try await second.close(file)
    let offered = await second.recovered()
    #expect(offered.map(\.text) == ["old saved"])

    let third = desk.makeController()
    #expect(await third.recovered().map(\.text) == ["old saved"])
    // Another text for the same file is a record of its own.
    page.files = [:]
    await third.open(file, in: page)
    page.type("newer ", in: file)
    try await desk.pause()
    desk.time += 3
    try await desk.until { await desk.copies().count == 2 }
    let fourth = desk.makeController()
    #expect(await fourth.recovered().map(\.text) == ["newer new saved", "old saved"])
    await fourth.discardRecovered(try #require(await fourth.recovered().last))
    #expect(await fourth.recovered().map(\.text) == ["newer new saved"])
    #expect(await desk.copies() == ["newer new saved"])
}

/// In an open document, in a file opened for it, and after the file was closed in between.
@MainActor @Test(arguments: ["open", "new", "closed"]) func recoveredTextHasACopyAllTheTime(how: String) async throws {
    let desk = try Desk()
    let file = try await leaveBehind(desk, "old ", on: "saved")
    let next = desk.makeController(), page = FakePage()
    let record = try #require(await next.recovered().first)
    if how != "new" {
        await next.open(file, in: page)
        page.type("new ", in: file)
        try await next.save(file)
    }
    if how == "closed" { try await next.close(file) }
    try await next.openRecovered(record, in: page)
    #expect(next.status(file) == (how == "new" ? .changed : .conflict))
    #expect(await desk.copies() == ["old saved"])
    #expect(await next.recovered().isEmpty)
    // And the next run still knows whether the file is a newer one.
    let last = desk.makeController(), window = FakePage()
    try await last.openRecovered(try #require(await last.recovered().first), in: window)
    #expect(last.status(file) == (how == "new" ? .changed : .conflict))
}

@MainActor @Test func theOldRecordStaysUntilThereIsANewCopy() async throws {
    let desk = try Desk()
    let file = try await leaveBehind(desk, "old ", on: "saved")
    let next = desk.makeController(), page = FakePage()
    let record = try #require(await next.recovered().first)
    let folder = desk.folder.appending(path: "recovery")
    // A folder in the place of the copy makes writing that fail, whatever its rights.
    let name = SHA256.hash(data: Data(file.path.utf8)).map { String(format: "%02x", $0) }.joined()
    let obstacle = folder.appending(path: name + ".json")
    try FileManager.default.createDirectory(at: obstacle.appending(path: "x"), withIntermediateDirectories: true)
    try await next.openRecovered(record, in: page)
    #expect(next.status(file) == .changed)
    #expect(desk.errors.count == 1)
    #expect(await desk.copies() == ["old saved"])
    #expect(await next.recovered().count == 1)
    // It is tried again without another key press.
    try FileManager.default.removeItem(at: obstacle)
    try await desk.until { desk.time += 1; return await desk.copies().count == 2 }
}

@MainActor @Test func throwingOldTextAwayLeavesThisRunsCopy() async throws {
    let desk = try Desk()
    let file = try await leaveBehind(desk, "old ", on: "saved")
    let next = desk.makeController(), page = FakePage()
    let record = try #require(await next.recovered().first)
    await next.open(file, in: page)
    page.type("new ", in: file)
    try await desk.pause()
    desk.time += 3
    try await desk.until { await desk.copies().contains("new saved") }
    await next.discardRecovered(record)
    #expect(await desk.copies() == ["new saved"])
}

// MARK: - Unlucky orders

@MainActor @Test func aDeletedDocumentStaysUnsavedWhateverTakesItsPlace() async throws {
    let desk = try Desk()
    let file = try await desk.opened()
    try FileManager.default.removeItem(at: file.url)
    await desk.documents.fileChangedOnDisk(file)
    try await desk.pause()
    desk.time += 3
    try await desk.until { await desk.copies() == ["saved"] }
    try FileManager.default.createDirectory(at: file.url, withIntermediateDirectories: false)
    await desk.documents.fileChangedOnDisk(file)
    guard case .unreadable = desk.documents.status(file) else { return #expect(Bool(false), "a folder was read") }
    #expect(desk.documents.unsaved() == [file])
    #expect(await desk.copies() == ["saved"])
    await #expect(throws: DocumentFailure.unsaved) { try await desk.documents.close(file) }
    try FileManager.default.removeItem(at: file.url)
    try desk.overwrite(file, "someone else's")
    await desk.documents.fileChangedOnDisk(file)
    #expect(desk.documents.status(file) == .conflict)
    #expect(desk.shown(file) == "saved")
}

@MainActor @Test(arguments: [DocumentController.Choice.save, .discard])
func openingWhileClosingWaitsAndOpensAnew(choice: DocumentController.Choice) async throws {
    let desk = try Desk()
    let file = try await desk.opened()
    desk.page.type("1 ", in: file)
    let gate = Gate(), window = FakePage()
    desk.page.during["close"] = { try await offMain { gate.pass() } }
    let closing = Task { try await desk.documents.close(file, unsaved: choice) }
    try await desk.until { gate.arrived == 1 }
    let opening = Task { await desk.documents.open(file, in: window) }
    try await desk.pause()
    // Were it open already, this copy would be there when the old document forgets its own.
    window.type("precious ", in: file)
    try await desk.pause()
    desk.time += 3
    try await desk.pause()
    gate.open()
    _ = try await closing.value
    await opening.value
    if window.files[file]?.version == 0 { window.type("precious ", in: file) }
    try await desk.pause()
    desk.time += 3
    let expected = choice == .save ? "precious 1 saved" : "precious saved"
    try await desk.until { await desk.copies() == [expected] }
    #expect(String(decoding: window.files[file]?.text ?? [], as: UTF16.self) == expected)
}

@MainActor @Test func openingDuringTheSaveOfAClosingFileLeavesItOpen() async throws {
    let desk = try Desk()
    let file = try await desk.opened()
    let gate = Gate()
    desk.disk.before = { _ in gate.pass() }
    desk.page.type("1 ", in: file)
    let closing = Task { try await desk.documents.close(file, unsaved: .save) }
    try await desk.until { gate.arrived == 1 }
    let opening = Task { await desk.documents.open(file, in: desk.page) }
    try await desk.pause()
    gate.open()
    _ = try await closing.value
    await opening.value
    #expect(desk.shown(file) == "1 saved")
}

@MainActor @Test func settlingNamesTheFilesWhosePageDidNotAnswer() async throws {
    let desk = try Desk()
    let file = try await desk.opened()
    desk.page.isSlow = true
    desk.page.type("typed ", in: file)
    desk.page.during["flush"] = { throw EditorBridge.Failure.noAnswer }
    #expect(await desk.documents.settle() == [file])
    // After a crash there is nothing more to wait for.
    desk.page.crash()
    #expect(await desk.documents.settle().isEmpty)
}

@MainActor @Test func aFileOpenedWhileALivingPageStartsAgainKeepsItsText() async throws {
    let desk = try Desk()
    let first = try await desk.opened()
    let gate = Gate()
    desk.disk.before = { _ in gate.pass() }
    desk.page.type("1 ", in: first)
    let saving = Task { try await desk.documents.save(first) }
    try await desk.until { gate.arrived == 1 }
    let restoring = Task { try await desk.documents.restore(into: desk.page, [first]) }
    try await desk.pause()
    let second = try desk.file("b.md", "second"), third = try desk.file("c.md", "third")
    await desk.documents.open(second, in: desk.page)
    desk.page.isSlow = true
    desk.page.type("typed ", in: second)
    // One more while the page is being emptied.
    var isFirst = true
    desk.page.during["view"] = { [unowned desk] in
        guard isFirst else { return }
        isFirst = false
        await desk.documents.open(third, in: desk.page)
        desk.page.type("typed ", in: third)
    }
    gate.open()
    try await saving.value
    try await restoring.value
    desk.page.during = [:]
    #expect(desk.page.restarts == 1)
    #expect(desk.shown(second) == "typed second")
    #expect(desk.shown(third) == "typed third")
    #expect(desk.documents.unsaved() == [second, third])
}

/// `restore` has to look for files again, and lets others have their turn before that.
@MainActor @Test(.timeLimit(.minutes(1))) func aFileClosedAndOpenedAgainWhileThePageStartsAgainIsNotLeftBehindInIt() async throws {
    let desk = try Desk()
    let first = try await desk.opened(), second = try desk.file("b.md", "second")
    var waiting: [Task<Void, any Error>] = [], isOpenAgain = false
    desk.page.during["view"] = { [unowned desk] in
        guard waiting.isEmpty else {
            // Lets them finish before the second look. The close itself comes by here, too, so not for ever.
            for _ in 0..<50 where !isOpenAgain { try await Task.sleep(for: .milliseconds(2)) }
            return
        }
        waiting = [Task { try await desk.documents.close(first, unsaved: .discard) }, Task {
            await desk.documents.open(first, in: desk.page)
            isOpenAgain = true
        }]
        await desk.documents.open(second, in: desk.page)
    }
    try await desk.documents.restore(into: desk.page, [first])
    for task in waiting { try await task.value }
    desk.page.during = [:]
    #expect(desk.documents.status(first) == .clean)
    #expect(desk.errors.isEmpty)
    desk.page.type("typed ", in: first)
    desk.page.type("typed ", in: second)
    #expect(desk.documents.unsaved() == [first, second])
}

/// The click means the text there was. What is typed while the file is being read is in no copy and not meant.
@MainActor @Test(.timeLimit(.minutes(1))) func typingAfterTheClickOnReloadIsNotDropped() async throws {
    let desk = try Desk()
    let file = try await desk.opened()
    desk.page.type("1 ", in: file)
    let gate = Gate(), url = file.url
    DispatchQueue.global().async {
        NSFileCoordinator().coordinate(writingItemAt: url, options: [], error: nil) { _ in gate.pass() }
    }
    defer { gate.open() }
    try await desk.until { gate.arrived == 1 }
    let reloading = Task { try await desk.documents.reload(file) }
    try await desk.pause()
    desk.page.type("2 ", in: file)
    gate.open()
    await #expect(throws: DocumentFailure.unsaved) { try await reloading.value }
    #expect(desk.shown(file) == "2 1 saved")
    #expect(desk.documents.status(file) == .changed)
}

@MainActor @Test func undoingDuringASaveShowsAsChangedAndIsSavedByItself() async throws {
    let desk = try Desk()
    let file = try await desk.opened()
    desk.documents.savesAutomatically = true
    let gate = Gate()
    desk.disk.before = { _ in gate.pass() }
    desk.page.type("1 ", in: file)
    let saving = Task { try await desk.documents.save(file) }
    try await desk.until { gate.arrived == 1 }
    desk.page.replace(0, 2, with: "", in: file)
    #expect(desk.documents.status(file) == .changed)
    gate.open()
    try await saving.value
    try await desk.pause()
    desk.time += 3
    try await desk.until { desk.onDisk(file) == "saved" && desk.documents.status(file) == .clean }
}

// MARK: - The bar

@MainActor @Test func theBarOffersWhatFitsAndSaysWhatWasClicked() throws {
    let expected: [(ConflictBar.Question, [ConflictBar.Answer])] = [
        (.conflict, [.keepMine, .reload]), (.deleted, []), (.unreadable("Permission denied."), [.tryAgain]),
        (.needsUTF8("“日” does not exist in this file’s encoding."), [.saveAsUTF8]),
    ]
    for (question, answers) in expected {
        var clicked: [ConflictBar.Answer] = []
        let bar = ConflictBar(question) { clicked.append($0) }
        bar.widthAnchor.constraint(equalToConstant: 420).isActive = true
        bar.frame.size = bar.fittingSize
        bar.layoutSubtreeIfNeeded()
        let row = try #require(bar.subviews.compactMap { $0 as? NSStackView }.first)
        let buttons = row.views.compactMap { $0 as? NSButton }
        #expect(buttons.map(\.title) == answers.map(\.rawValue))
        #expect(row.views.allSatisfy { row.bounds.contains($0.frame) && $0.frame.width > 0 }, "\(question)")
        buttons.forEach { $0.performClick(nil) }
        #expect(clicked == answers)
    }
}
