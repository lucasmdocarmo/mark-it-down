import Foundation
import MarkITDownCore
import Testing
@testable import MarkITDown

private func folder(_ path: String) -> FileID { FileID(URL(filePath: "/no-such-place" + path)) }

private func list(_ favorites: [String], _ recents: [String]) -> FolderList {
    FolderList(current: folder("/a"), favorites: favorites.map(folder), recents: recents.map(folder))
}

@Test func listsFavoritesOnceAndFirst() {
    let entries = list(["/b", "/a"], ["/a", "/c", "/b"]).entries
    #expect(entries.map(\.name) == ["b", "a", "c"])
    #expect(entries.map(\.isFavorite) == [true, true, false])
    #expect(entries.allSatisfy { $0.parent == nil })
}

@Test func tellsFoldersOfTheSameNameApart() {
    let entries = list(["/work/docs"], ["/home/docs", "/x/one/notes", "/y/one/notes", "/other"]).entries
    #expect(entries.map(\.parent) == ["work", "home", "x/one", "y/one", nil])
    // One inside the other, up to the top.
    let nested = FolderList(current: FileID(URL(filePath: "/zz")), recents: ["/zz/q/zz", "/zz"].map { FileID(URL(filePath: $0)) })
    #expect(nested.entries.map(\.parent) == ["q", "/"])
}

@Test(arguments: [
    ("", true), ("  ", true), ("resu", true), ("RÉSU", true), ("sume", true), ("work", true), ("résumex", false),
])
func filtersWithoutAccentsAndCase(query: String, found: Bool) {
    // The accents as separate characters, as some disks keep them.
    let entry = FolderList.Entry(folder: folder("/x"), name: "Re\u{301}sume\u{301}", parent: "Work", isFavorite: false)
    #expect(FolderList.matches(entry, query) == found)
}
