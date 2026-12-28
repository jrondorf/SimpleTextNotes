import SwiftData
import XCTest
@testable import SimpleTextNotes

@MainActor
private final class FakeModel: NoteLanguageModel {
    var isAvailable: Bool
    var answer: Result<String, Error>
    private(set) var prompts: [String] = []
    /// While set, requests wait until it is called.
    var isPaused: Bool = false
    /// Runs when a request arrives.
    var onRequest: () -> Void = {}

    init(_ answer: Result<String, Error> = .success("answer"), isAvailable: Bool = true) {
        self.answer = answer
        self.isAvailable = isAvailable
    }

    func respond(to prompt: String, instructions: String?) async throws -> String {
        prompts.append(prompt)
        onRequest()
        while isPaused {
            try await Task.sleep(for: .milliseconds(5))
        }
        return try answer.get()
    }
}

private struct FakeError: Error {}

// MARK: - Consent and fallback

@MainActor
final class SimpleTextNotesAITests: XCTestCase {
    func testNothingLeavesTheDeviceWithoutConsent() async throws {
        for consent in [PrivateCloudComputeConsent.undecided, .denied] {
            let device = FakeModel(.success(" on device\n")), cloud = FakeModel()
            let ai = SimpleTextNotesAI(onDeviceModel: device, privateCloudModel: cloud) { consent }
            let answer = try await ai.respond(to: "prompt")
            XCTAssertEqual(answer, "on device")
            XCTAssertEqual(cloud.prompts, [])

            // Not even when the on-device model can't do it.
            device.answer = .failure(FakeError())
            await assertThrows { _ = try await ai.respond(to: "prompt") }
            device.isAvailable = false
            XCTAssertFalse(ai.isAvailable)
            await assertThrows { _ = try await ai.respond(to: "prompt") }
            XCTAssertEqual(cloud.prompts, [])
        }
    }

    func testTakingConsentBackWorksAtOnce() async throws {
        let device = FakeModel(), cloud = FakeModel()
        var consent = PrivateCloudComputeConsent.granted
        let ai = SimpleTextNotesAI(onDeviceModel: device, privateCloudModel: cloud) { consent }
        _ = try await ai.respond(to: "1")
        consent = .denied
        _ = try await ai.respond(to: "2")
        XCTAssertEqual(cloud.prompts, ["1"])
        XCTAssertEqual(device.prompts, ["2"])
    }

    func testFallsBackToTheDevice() async throws {
        let device = FakeModel(.success("on device"))
        let cloud = FakeModel(.failure(PrivateCloudComputeQuotaError(underlying: FakeError())))
        let ai = SimpleTextNotesAI(onDeviceModel: device, privateCloudModel: cloud) { .granted }
        var quotaCalls = 0
        let answer = try await ai.respond(to: "prompt", onQuotaLimitReached: { quotaCalls += 1 })
        XCTAssertEqual(answer, "on device")
        XCTAssertEqual(quotaCalls, 1)

        cloud.answer = .failure(FakeError())
        _ = try await ai.respond(to: "prompt", onQuotaLimitReached: { quotaCalls += 1 })
        XCTAssertEqual(quotaCalls, 1, "not every failure is the limit")

        device.isAvailable = false
        do {
            _ = try await ai.respond(to: "prompt")
            XCTFail("expected an error")
        } catch {
            XCTAssertTrue(error is FakeError)
        }
    }

    private func assertThrows(_ body: () async throws -> Void, line: UInt = #line) async {
        do {
            try await body()
            XCTFail("expected an error", line: line)
        } catch {}
    }
}

// MARK: - Titles

@MainActor
final class TitleTests: XCTestCase {
    func testCleanUp() {
        XCTAssertEqual(NoteTitle.cleaned("„Einkaufsliste“\nMehr Text"), "Einkaufsliste")
        XCTAssertEqual(NoteTitle.cleaned("\n  Shopping list. "), "Shopping list")
        XCTAssertEqual(NoteTitle.cleaned("Really?"), "Really?")
        XCTAssertEqual(NoteTitle.cleaned(" \n "), "")
    }

    func testCutsAtAWord() {
        let title = NoteTitle.cleaned(String(repeating: "wonderful ", count: 10))
        XCTAssertEqual(title, "wonderful wonderful wonderful wonderful wonderful wonderful")
        let chinese = NoteTitle.cleaned(String(repeating: "会议记录", count: 30))
        XCTAssertLessThanOrEqual(chinese.count, NoteTitle.maxLength)
        XCTAssertGreaterThan(chinese.count, NoteTitle.maxLength - 10)
        XCTAssertEqual(NoteTitle.cleaned(String(repeating: "x", count: 100)).count, NoteTitle.maxLength)
    }

    func testPromptNamesTheLanguage() {
        XCTAssertTrue(NoteTitle.prompt(for: "Morgen müssen wir noch Brot, Milch und Käse für das Frühstück einkaufen.").contains("German"))
        XCTAssertTrue(NoteTitle.prompt(for: "明日は病院に行って、それから買い物をします。").contains("Japanese"))
        XCTAssertNil(NoteTitle.languageName(of: "12345"))
    }

    func testReplacedTaskDoesNotClearTheNewOne() async {
        let state = TitleGenerationState()
        let id = UUID()
        var isSecondReleased = false
        let first = state.start(for: id, showIndicator: true) {}
        let second = state.start(for: id, showIndicator: true) {
            while !isSecondReleased { await Task.yield() }
        }
        await first.value
        XCTAssertTrue(first.isCancelled)
        XCTAssertTrue(state.isGenerating(id))
        isSecondReleased = true
        await second.value
        XCTAssertFalse(state.isGenerating(id))
    }
}

// MARK: - Assistant

@MainActor
final class NoteAssistantTests: XCTestCase {
    private var container: ModelContainer!
    private var model: FakeModel!
    private var assistant: NoteAssistant!

    private var context: ModelContext { container.mainContext }

    override func setUp() async throws {
        let container = try makeInMemoryContainer()
        self.container = container
        model = FakeModel(.success("Generated"))
        let ai = SimpleTextNotesAI(onDeviceModel: model, privateCloudModel: FakeModel(isAvailable: false)) { .undecided }
        assistant = NoteAssistant(ai: ai, titles: TitleGenerationState()) { container.mainContext }
    }

    private func addNote(title: String = "", _ content: String) -> Note {
        let note = Note(title: title, content: content)
        context.insert(note)
        return note
    }

    func testTitlesAnUntitledNote() async throws {
        let note = addNote("Text")
        var changes = 0
        assistant.onTitleChange = { changes += 1 }
        await assistant.generateTitleIfNeeded(for: note.id, showIndicator: true)?.value
        XCTAssertEqual(note.title, "Generated")
        XCTAssertEqual(changes, 1)
        XCTAssertFalse(assistant.titles.isGenerating(note.id))
        XCTAssertNil(assistant.generateTitleIfNeeded(for: note.id, showIndicator: true), "it has a title now")
    }

    func testTrashedNoteIsNotSentToTheModel() {
        let note = addNote("Text")
        assistant.editorOpened(note.id)
        note.moveToTrash()
        assistant.editorClosed(note.id)
        XCTAssertNil(assistant.generateTitleIfNeeded(for: note.id, showIndicator: true))
        XCTAssertNil(assistant.improve(note.id, undoManager: nil))
        XCTAssertEqual(model.prompts, [])
    }

    func testNoteChangedWhileTheTitleIsGenerated() async throws {
        let titled = addNote("Text")
        model.onRequest = { titled.title = "Mine" }
        await assistant.generateTitleIfNeeded(for: titled.id, showIndicator: true)?.value
        XCTAssertEqual(titled.title, "Mine")

        let trashed = addNote("Text")
        model.onRequest = { trashed.moveToTrash() }
        await assistant.generateTitleIfNeeded(for: trashed.id, showIndicator: true)?.value
        XCTAssertEqual(trashed.title, "")

        let deleted = addNote("Text")
        try context.save()
        let context = context
        model.onRequest = {
            context.delete(deleted)
            try? context.save()
        }
        await assistant.generateTitleIfNeeded(for: deleted.id, showIndicator: true)?.value
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Note>()), 2)
    }

    func testImproveKeepsTextTypedMeanwhileAndUndoesOnlyItself() async throws {
        let note = addNote(title: "Title", "Text")
        let undo = UndoManager()
        assistant.editorOpened(note.id)
        model.onRequest = {
            XCTAssertFalse(undo.canUndo, "nothing has been inserted yet")
            note.content += " typed"
        }
        await assistant.improve(note.id, undoManager: undo)?.value
        XCTAssertEqual(note.content, "Text typed\n\nGenerated")
        note.content += " more"
        undo.undo()
        XCTAssertEqual(note.content, "Text typed more")
    }

    func testFailedRequestLeavesNothingToUndo() async {
        let note = addNote(title: "Title", "Text")
        let undo = UndoManager()
        assistant.editorOpened(note.id)
        model.answer = .failure(FakeError())
        await assistant.improve(note.id, undoManager: undo)?.value
        XCTAssertFalse(undo.canUndo)
        XCTAssertEqual(note.content, "Text")
        guard case .failed = assistant.notices[note.id] else { return XCTFail("the error is shown") }
        assistant.dismissNotice(for: note.id)
        XCTAssertNil(assistant.notices[note.id])
    }

    func testLeavingTheNoteDuringARequest() async throws {
        let note = addNote("Text")
        let undo = UndoManager()
        assistant.editorOpened(note.id)
        model.isPaused = true
        let task = try XCTUnwrap(assistant.improve(note.id, undoManager: undo))
        assistant.editorClosed(note.id)
        XCTAssertTrue(assistant.isImproving(note.id), "the spinner is back when the note is reopened")
        XCTAssertNil(assistant.improve(note.id, undoManager: undo), "no second request")
        XCTAssertFalse(assistant.titles.isGenerating(note.id), "no title at the same time")

        model.isPaused = false
        await task.value
        XCTAssertEqual(note.content, "Text\n\nGenerated")
        XCTAssertFalse(undo.canUndo, "the note isn't on screen")
        XCTAssertFalse(assistant.isImproving(note.id))
        // The title follows. It may be finished already.
        while assistant.titles.isGenerating(note.id) { await Task.yield() }
        XCTAssertEqual(note.title, "Generated")
    }

    func testDeletingTheNoteDuringARequest() async throws {
        let note = addNote(title: "Title", "Text")
        try context.save()
        let id = note.id
        let context = context
        assistant.editorOpened(id)
        model.onRequest = {
            context.delete(note)
            try? context.save()
        }
        await assistant.improve(id, undoManager: nil)?.value
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Note>()), 0)
        XCTAssertNil(assistant.notices[id])
    }

    func testTrashingTheNoteCancelsTheRequest() async throws {
        let note = addNote(title: "Title", "Text")
        assistant.editorOpened(note.id)
        model.isPaused = true
        let task = try XCTUnwrap(assistant.improve(note.id, undoManager: nil))
        await Task.yield()
        note.moveToTrash()
        assistant.noteTrashed(note.id)
        await task.value
        XCTAssertEqual(note.content, "Text")
        XCTAssertNil(assistant.notices[note.id])
        XCTAssertFalse(assistant.isImproving(note.id))
    }
}
