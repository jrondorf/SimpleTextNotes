import SwiftData
import UniformTypeIdentifiers
import XCTest
@testable import SimpleTextNotes

@MainActor
final class SharedInboxTests: XCTestCase {
    private var suiteName = ""
    private var defaults: UserDefaults!
    private var inbox: SharedInbox!
    private var container: ModelContainer!

    private var context: ModelContext { container.mainContext }
    private var importer: SharedNotesImporter { SharedNotesImporter(context: context, inbox: inbox) }

    override func setUp() async throws {
        suiteName = "SharedInboxTests-\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let lock = FileManager.default.temporaryDirectory.appendingPathComponent("\(suiteName).lock")
        inbox = SharedInbox(defaults: defaults, lockURL: lock)
        container = try makeInMemoryContainer()
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: FileManager.default.temporaryDirectory.appendingPathComponent("\(suiteName).lock"))
    }

    private func contents() throws -> [String] {
        try context.fetch(FetchDescriptor<Note>()).map(\.content).sorted()
    }

    private func addNote(_ content: String) throws -> Note {
        let note = Note(content: content)
        context.insert(note)
        try context.save()
        return note
    }

    // MARK: Import

    func testNewNoteAndAppend() throws {
        let note = try addNote("Text")
        XCTAssertTrue(inbox.add(content: "new", appendingTo: nil))
        XCTAssertTrue(inbox.add(content: "more", appendingTo: note.id.uuidString))
        let result = importer.importPending()
        XCTAssertEqual(result.importedCount, 2)
        XCTAssertEqual(result.createdNoteIDs.count, 1, "only new notes get a generated title")
        XCTAssertEqual(try contents(), ["Text\n\nmore", "new"])
        XCTAssertNil(defaults.array(forKey: SharedInbox.entriesKey))
        XCTAssertFalse(context.hasChanges, "imported notes are saved, not just inserted")
    }

    /// The formats version 1.6.1 (no action) and 1.7 (no id) wrote.
    func testEntriesFromOlderExtensions() throws {
        let note = try addNote("Text")
        defaults.set([
            ["content": "from 1.6.1", "timestamp": "2026-05-30T10:00:00Z"],
            ["content": "from 1.7", "timestamp": "2026-06-10T10:00:00Z", "action": "new"],
            ["content": "appended", "timestamp": "2026-06-10T10:00:01Z", "action": "append", "noteId": note.id.uuidString],
            ["content": "", "timestamp": "2026-06-10T10:00:02Z"],
        ], forKey: SharedInbox.entriesKey)
        XCTAssertEqual(importer.importPending().importedCount, 3)
        XCTAssertEqual(try contents(), ["Text\n\nappended", "from 1.6.1", "from 1.7"])
        XCTAssertNil(inbox.firstEntry())
    }

    func testAppendToAMissingOrTrashedNoteCreatesANewOne() throws {
        let trashed = try addNote("trashed")
        trashed.moveToTrash()
        XCTAssertTrue(inbox.add(content: "a", appendingTo: UUID().uuidString))
        XCTAssertTrue(inbox.add(content: "b", appendingTo: trashed.id.uuidString))
        XCTAssertEqual(importer.importPending().createdNoteIDs.count, 2)
        XCTAssertEqual(try contents(), ["a", "b", "trashed"])
    }

    func testUnreadableEntryDoesNotBlockTheOthers() throws {
        defaults.set(["garbage", ["content": "fine"]] as [Any], forKey: SharedInbox.entriesKey)
        XCTAssertEqual(importer.importPending().importedCount, 1)
        XCTAssertTrue(inbox.add(content: "added after", appendingTo: nil))
        XCTAssertEqual(importer.importPending().importedCount, 1)
        XCTAssertEqual(try contents(), ["added after", "fine"])
    }

    // MARK: Crash between saving and removing

    func testNewNoteIsNotDuplicatedAfterACrash() throws {
        XCTAssertTrue(inbox.add(content: "new", appendingTo: nil))
        defaults.set(try XCTUnwrap(defaults.array(forKey: SharedInbox.entriesKey))
            + [["content": "old entry", "timestamp": "2026-06-10T10:00:00Z"]], forKey: SharedInbox.entriesKey)

        // Saved, but the app ends before the entry is removed, for each of the two.
        for _ in 0..<2 {
            let entry = try XCTUnwrap(inbox.firstEntry())
            _ = try importer.insert(entry)
            XCTAssertEqual(inbox.firstEntry(), entry)
            _ = try importer.insert(entry)
            inbox.remove(entry)
        }
        XCTAssertEqual(try contents(), ["new", "old entry"])
    }

    func testAppendIsNotRepeatedAfterACrash() throws {
        let note = try addNote("Text")
        XCTAssertTrue(inbox.add(content: "more", appendingTo: note.id.uuidString))
        _ = try importer.insert(try XCTUnwrap(inbox.firstEntry()))
        XCTAssertNotNil(inbox.firstEntry())
        note.content += " and typed since"

        XCTAssertEqual(importer.importPending().importedCount, 1)
        XCTAssertEqual(try contents(), ["Text\n\nmore and typed since"])
        XCTAssertNil(inbox.firstEntry())
    }

    func testAppendIsRepeatedIfTheCrashCameBeforeSaving() throws {
        let note = try addNote("Text already with more in it")
        XCTAssertTrue(inbox.add(content: "more", appendingTo: note.id.uuidString))
        let entry = try XCTUnwrap(inbox.firstEntry())
        _ = inbox.markBeforeAppend(entry, digest: SharedInbox.digest(of: note.content))

        XCTAssertEqual(importer.importPending().importedCount, 1)
        XCTAssertEqual(try contents(), ["Text already with more in it\n\nmore"])
    }

    func testSharingTheSameTextTwiceKeepsBoth() throws {
        let note = try addNote("")
        for _ in 0..<2 {
            XCTAssertTrue(inbox.add(content: "same", appendingTo: note.id.uuidString))
            XCTAssertTrue(inbox.add(content: "same", appendingTo: nil))
        }
        XCTAssertEqual(importer.importPending().importedCount, 4)
        XCTAssertEqual(try contents(), ["same", "same", "same\n\nsame"])
    }

    // MARK: Inbox

    func testRefusesMoreThanPreferencesCanStore() throws {
        XCTAssertTrue(inbox.add(content: "small", appendingTo: nil))
        XCTAssertFalse(inbox.add(content: String(repeating: "x", count: SharedInbox.maxPendingBytes), appendingTo: nil))
        XCTAssertEqual(importer.importPending().importedCount, 1)
    }

    func testNotesListRoundTrip() {
        inbox.publishNotesList([
            .init(id: "1", title: "First", updatedAt: Date()),
            .init(id: "2", title: "", updatedAt: Date()),
        ])
        XCTAssertEqual(inbox.publishedNotes().map(\.id), ["1", "2"])
        XCTAssertEqual(inbox.publishedNotes().map(\.title), ["First", ""])
    }

    // MARK: Shared text

    func testTextFromEveryKindOfItem() throws {
        XCTAssertEqual(SharedText.text(from: "text" as NSString), "text")
        XCTAssertEqual(SharedText.text(from: NSAttributedString(string: "text")), "text")
        XCTAssertEqual(SharedText.text(from: Data("täxt".utf8)), "täxt")
        XCTAssertEqual(SharedText.text(from: Data([0xEF, 0xBB, 0xBF]) + Data("text".utf8)), "text")
        XCTAssertEqual(SharedText.text(from: "text".data(using: .utf16)), "text")
        XCTAssertEqual(SharedText.text(from: "täxt".data(using: .isoLatin1)), "täxt")
        XCTAssertEqual(SharedText.text(from: URL(string: "https://example.com/a")!, type: .url), "https://example.com/a")
        XCTAssertEqual(SharedText.text(from: Data(#"{\rtf1\ansi text}"#.utf8), type: .rtf), "text")
        XCTAssertNil(SharedText.text(from: Data([0, 1, 2, 3])))
        XCTAssertNil(SharedText.text(from: "  \n"))
        XCTAssertNil(SharedText.text(from: nil))
    }

    func testTextFilesAreReadAndOthersRefused() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(suiteName)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let text = folder.appendingPathComponent("Note.txt")
        let image = folder.appendingPathComponent("Image.png")
        let large = folder.appendingPathComponent("Large.txt")
        try Data("from a file".utf8).write(to: text)
        try Data("not really a picture".utf8).write(to: image)
        try Data(count: SharedText.maxFileBytes + 1).write(to: large)
        XCTAssertEqual(SharedText.text(from: text, type: .url), "from a file")
        XCTAssertNil(SharedText.text(from: image, type: .url), "a file:// path is no use in a note")
        XCTAssertNil(SharedText.text(from: large))
    }
}
