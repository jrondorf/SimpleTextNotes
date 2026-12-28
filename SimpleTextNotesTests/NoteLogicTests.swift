import SwiftData
import XCTest
@testable import SimpleTextNotes

@MainActor
func makeInMemoryContainer() throws -> ModelContainer {
    let configuration = ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
    return try ModelContainer(for: Note.self, configurations: configuration)
}

// MARK: - Sort and search

final class NoteListOrderTests: XCTestCase {
    private func note(_ title: String, content: String = "", updated: TimeInterval = 0, pinned: Bool = false) -> Note {
        let note = Note(title: title, content: content, createdAt: Date(timeIntervalSince1970: -updated))
        note.updatedAt = Date(timeIntervalSince1970: updated)
        note.isPinned = pinned
        return note
    }

    private func titles(_ notes: [Note], search: String = "", by option: NoteSortOption) -> [String] {
        NoteListOrder.displayed(notes, searchText: search, sortedBy: option).map(\.title)
    }

    func testPinnedNotesComeFirstInEveryOrder() {
        let notes = [note("A", updated: 3), note("B", updated: 2), note("C", updated: 1, pinned: true)]
        XCTAssertEqual(titles(notes, by: .updatedAt), ["C", "A", "B"])
        XCTAssertEqual(titles(notes, by: .createdAt), ["C", "B", "A"])
        XCTAssertEqual(titles(notes, by: .title), ["C", "A", "B"])
    }

    func testTitleOrderComparesNumbersByValueAndPutsUntitledLast() {
        let notes = [note(""), note("Note 10"), note("  "), note("Note 2"), note("apple")]
        XCTAssertEqual(titles(notes, by: .title).prefix(3), ["apple", "Note 2", "Note 10"])
        XCTAssertTrue(titles(notes, by: .title).suffix(2).allSatisfy { $0.trimmingCharacters(in: .whitespaces).isEmpty })
    }

    func testSearchIgnoresCaseAccentsAndWidth() {
        let notes = [note("Café"), note("x", content: "ＡＢＣ"), note("other")]
        XCTAssertEqual(titles(notes, search: "cafe", by: .title), ["Café"])
        XCTAssertEqual(titles(notes, search: "abc", by: .title), ["x"])
        XCTAssertEqual(titles(notes, search: "nothing", by: .title), [])
    }

    func testTrashShowsMostRecentlyDeletedFirst() {
        let old = note("old", updated: 100)
        let recent = note("recent", updated: 1)
        let undated = note("undated", updated: 200)
        old.moveToTrash(at: Date(timeIntervalSince1970: 1_000))
        recent.moveToTrash(at: Date(timeIntervalSince1970: 2_000))
        undated.isTrashed = true
        XCTAssertEqual(NoteListOrder.trash([old, undated, recent]).map(\.title), ["recent", "old", "undated"])
    }
}

// MARK: - Trash purge

final class TrashPurgeTests: XCTestCase {
    private let day: TimeInterval = 24 * 60 * 60

    func testWaitsForARecentSuccessfulImport() {
        let now = Date()
        func isAllowed(imported: Date?, isImporting: Bool = false) -> Bool {
            TrashPurge.isAllowed(hasNoAccount: false, lastSuccessfulImport: imported, isImporting: isImporting, now: now)
        }
        XCTAssertFalse(isAllowed(imported: nil), "nothing imported yet, or offline")
        XCTAssertFalse(isAllowed(imported: now.addingTimeInterval(-3600)), "what another device did since is unknown")
        XCTAssertFalse(isAllowed(imported: now.addingTimeInterval(-10), isImporting: true), "more changes are coming in")
        XCTAssertTrue(isAllowed(imported: now.addingTimeInterval(-10)))
    }

    func testPurgesWithoutAnICloudAccount() {
        XCTAssertTrue(TrashPurge.isAllowed(hasNoAccount: true, lastSuccessfulImport: nil, isImporting: false))
    }

    @MainActor
    func testDeletesOnlyExpiredNotes() throws {
        let container = try makeInMemoryContainer()
        let context = container.mainContext
        let now = Date()
        func add(_ title: String, _ change: (Note) -> Void) {
            let note = Note(title: title)
            context.insert(note)
            change(note)
        }
        add("active") { _ in }
        add("expired") { $0.moveToTrash(at: now.addingTimeInterval(-37.1 * self.day)) }
        add("grace period") { $0.moveToTrash(at: now.addingTimeInterval(-36.9 * self.day)) }
        add("recent") { $0.moveToTrash(at: now.addingTimeInterval(-29 * self.day)) }
        add("restored") {
            $0.moveToTrash(at: now.addingTimeInterval(-40 * self.day))
            $0.restoreFromTrash()
        }
        // Trashed by version 1.5, which didn't know isTrashed: shown as an active note.
        add("version 1.5") { $0.deletedAt = now.addingTimeInterval(-200 * self.day) }
        // Restored by version 1.5: still in the trash here, but without a date.
        add("undated") { $0.isTrashed = true }
        try context.save()

        XCTAssertEqual(try TrashPurge.purge(in: container, now: now), 1)
        let remaining = try context.fetch(FetchDescriptor<Note>()).map(\.title).sorted()
        XCTAssertEqual(remaining, ["active", "grace period", "recent", "restored", "undated", "version 1.5"])
    }

    @MainActor
    func testKeepsANoteRestoredButNotYetSaved() throws {
        let container = try makeInMemoryContainer()
        let note = Note(title: "restored a moment ago")
        container.mainContext.insert(note)
        note.moveToTrash(at: Date(timeIntervalSinceNow: -40 * day))
        try container.mainContext.save()

        note.restoreFromTrash()
        XCTAssertEqual(try TrashPurge.purge(in: container), 0)
        XCTAssertEqual(try container.mainContext.fetchCount(FetchDescriptor<Note>()), 1)
    }

    /// Another context stands in for the import of a restore done on another device.
    @MainActor
    func testKeepsANoteRestoredInTheStore() throws {
        let container = try makeInMemoryContainer()
        let note = Note(title: "restored elsewhere")
        container.mainContext.insert(note)
        note.moveToTrash(at: Date(timeIntervalSinceNow: -40 * day))
        try container.mainContext.save()

        let other = ModelContext(container)
        let copy = try XCTUnwrap(other.fetch(FetchDescriptor<Note>()).first)
        copy.restoreFromTrash()
        try other.save()

        XCTAssertEqual(try TrashPurge.purge(in: container), 0)
        XCTAssertEqual(try ModelContext(container).fetchCount(FetchDescriptor<Note>()), 1)
    }
}

// MARK: - Sync state

final class CloudKitSyncStatusTests: XCTestCase {
    private func event(
        _ id: UUID = UUID(), _ kind: CloudKitSyncStatus.EventKind = .import,
        ended: Bool = true, succeeded: Bool = true, error: Bool = false
    ) -> CloudKitSyncStatus.Event {
        .init(id: id, kind: kind, endDate: ended ? Date() : nil, succeeded: ended && succeeded && !error, hasError: error)
    }

    func testRunningAndFinishedEvents() {
        var status = CloudKitSyncStatus()
        XCTAssertEqual(status.state, .notSyncing)
        let first = UUID(), second = UUID()
        status.handle(event(first, ended: false))
        status.handle(event(second, .export, ended: false))
        XCTAssertTrue(status.isImporting)
        status.handle(event(first))
        XCTAssertEqual(status.state, .syncing, "the export is still running")
        XCTAssertFalse(status.isImporting)
        status.handle(event(second, .export))
        XCTAssertEqual(status.state, .synced)
        status.returnToIdle()
        XCTAssertEqual(status.state, .notSyncing)
    }

    func testEndWithoutAKnownStartDoesNotEndAnotherEvent() {
        var status = CloudKitSyncStatus()
        status.handle(event(ended: false))
        status.handle(event(.init(), .setup))
        XCTAssertEqual(status.state, .syncing)
    }

    func testEndWithNeitherSuccessNorErrorStopsTheSpinner() {
        var status = CloudKitSyncStatus()
        let id = UUID()
        status.handle(event(id, ended: false))
        status.handle(event(id, succeeded: false))
        XCTAssertEqual(status.state, .notSyncing)
        XCTAssertNil(status.lastSuccessfulImport)
    }

    func testErrorStaysUntilTheSameKindSucceeds() {
        var status = CloudKitSyncStatus()
        status.handle(event(.init(), .import, error: true))
        XCTAssertNil(status.lastSuccessfulImport)
        status.handle(event(.init(), .export))
        XCTAssertEqual(status.state, .error)
        status.handle(event(.init(), .import))
        XCTAssertEqual(status.state, .synced)
        XCTAssertNotNil(status.lastSuccessfulImport)
    }

    func testMissingAccountIsNotAnError() {
        var status = CloudKitSyncStatus()
        status.handle(event(.init(), .setup, error: true))
        XCTAssertEqual(status.state, .error)
        status.hasNoAccount = true
        XCTAssertEqual(status.state, .noAccount)
        status.handle(event())
        XCTAssertEqual(status.state, .synced, "an import proves there is an account")
    }
}

// MARK: - Undo

final class NoteTextInsertionTests: XCTestCase {
    @MainActor
    private func makeNote(_ content: String) throws -> (Note, ModelContainer) {
        let container = try makeInMemoryContainer()
        let note = Note(content: content)
        container.mainContext.insert(note)
        return (note, container)
    }

    @MainActor
    func testUndoAndRedo() throws {
        let (note, container) = try makeNote("Text")
        let undo = UndoManager()
        NoteTextInsertion.append("pasted", to: note, undoManager: undo, actionName: "Paste")
        XCTAssertEqual(note.content, "Text\n\npasted")
        undo.undo()
        XCTAssertEqual(note.content, "Text")
        undo.redo()
        XCTAssertEqual(note.content, "Text\n\npasted")
        undo.undo()
        XCTAssertEqual(note.content, "Text")
        withExtendedLifetime(container) {}
    }

    @MainActor
    func testUndoKeepsWhatWasTypedSince() throws {
        let (note, container) = try makeNote("")
        let undo = UndoManager()
        NoteTextInsertion.append("pasted", to: note, undoManager: undo, actionName: "Paste")
        note.content = "before " + note.content + " typed later"
        undo.undo()
        XCTAssertEqual(note.content, "before  typed later")
        withExtendedLifetime(container) {}
    }

    @MainActor
    func testUndoLeavesEditedInsertionsAlone() throws {
        let (note, container) = try makeNote("Text")
        let undo = UndoManager()
        NoteTextInsertion.append("pasted", to: note, undoManager: undo, actionName: "Paste")
        note.content = "Text\n\npa-sted and edited"
        undo.undo()
        XCTAssertEqual(note.content, "Text\n\npa-sted and edited")
        withExtendedLifetime(container) {}
    }

    @MainActor
    func testUndoOnADeletedNoteDoesNothing() throws {
        let (note, container) = try makeNote("Text")
        try container.mainContext.save()
        let undo = UndoManager()
        NoteTextInsertion.append("pasted", to: note, undoManager: undo, actionName: "Paste")
        container.mainContext.delete(note)
        XCTAssertFalse(note.isUsable)
        undo.undo()
        try container.mainContext.save()
        XCTAssertFalse(note.isUsable)
        XCTAssertEqual(try container.mainContext.fetchCount(FetchDescriptor<Note>()), 0)
    }
}

// MARK: - Edit session

final class NoteEditSessionTests: XCTestCase {
    @MainActor
    func testOnlyEditsThroughTheSessionCount() throws {
        let container = try makeInMemoryContainer()
        let note = Note(title: "Title", content: "Text", createdAt: Date(timeIntervalSince1970: 0))
        container.mainContext.insert(note)
        let session = NoteEditSession(note: note)
        var commits = 0
        session.onCommit = { commits += 1 }

        note.content = "changed by another device"
        session.content = "changed by another device" // the editor echoing it back
        session.commit()
        XCTAssertEqual(note.updatedAt, Date(timeIntervalSince1970: 0))
        XCTAssertEqual(commits, 0)

        session.content = "changed here"
        XCTAssertEqual(note.content, "changed here")
        session.commit()
        XCTAssertGreaterThan(note.updatedAt, Date(timeIntervalSince1970: 0))
        XCTAssertEqual(commits, 1)
    }

    @MainActor
    func testCommitAfterDeletionDoesNothing() throws {
        let container = try makeInMemoryContainer()
        let note = Note(content: "Text")
        container.mainContext.insert(note)
        try container.mainContext.save()
        let session = NoteEditSession(note: note)
        session.content = "edited"
        container.mainContext.delete(note)
        try container.mainContext.save()
        session.commit()
        XCTAssertEqual(try container.mainContext.fetchCount(FetchDescriptor<Note>()), 0)
    }
}

// MARK: - Files

final class NoteFileTests: XCTestCase {
    private func name(_ title: String) -> String {
        NoteFile.name(forTitle: title, fallback: "Untitled")
    }

    func testUnsafeCharactersAndDots() {
        XCTAssertEqual(name("a/b:c\\d\ne"), "a-b-c-d-e")
        XCTAssertEqual(name(".hidden"), "hidden")
        XCTAssertEqual(name(" .. "), "Untitled")
        XCTAssertEqual(name(""), "Untitled")
        XCTAssertEqual(name("Version 1.2"), "Version 1.2")
        XCTAssertEqual(name("👩‍💻 می‌خواهم"), "👩‍💻 می‌خواهم", "joiners aren't control characters")
        XCTAssertEqual(name("a\tb"), "a-b")
    }

    func testLongNamesFitInto255Bytes() {
        for character in ["a", "汉", "한", "é", "👨‍👩‍👧‍👦"] {
            let long = name(String(repeating: character, count: 200))
            let bytes = (long + ".txt").decomposedStringWithCanonicalMapping.utf8.count
            XCTAssertLessThanOrEqual(bytes, 255)
            XCTAssertLessThanOrEqual(long.count, 100)
            XCTAssertTrue(long.allSatisfy { String($0) == character }, "no character is split")
            XCTAssertGreaterThan(long.count, 5)
        }
    }

    func testTemporaryFilesAreRemoved() throws {
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent("NoteFileTests-\(UUID().uuidString)")
        defer { try? manager.removeItem(at: directory) }

        let long = name(String(repeating: "한", count: 200))
        let file = try XCTUnwrap(NoteFile.writeTemporary(text: "text", name: long, in: directory))
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "text")
        NoteFile.removeTemporary(file)
        XCTAssertFalse(manager.fileExists(atPath: file.path))

        // Left behind by version 1.7.1, and folders of other origin.
        let legacy = directory.appendingPathComponent(UUID().uuidString)
        let unrelated = directory.appendingPathComponent(UUID().uuidString)
        for (folder, fileName) in [(legacy, "Note.txt"), (unrelated, "data.bin")] {
            try manager.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data().write(to: folder.appendingPathComponent(fileName))
        }
        let current = try XCTUnwrap(NoteFile.writeTemporary(text: "text", name: "Note", in: directory))
        NoteFile.removeAllTemporary(in: directory)
        XCTAssertFalse(manager.fileExists(atPath: current.path))
        XCTAssertFalse(manager.fileExists(atPath: legacy.path))
        XCTAssertTrue(manager.fileExists(atPath: unrelated.path))
    }
}
