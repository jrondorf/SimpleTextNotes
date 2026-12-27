import Foundation
import Observation
import SwiftData

/// The AI features for notes: automatic titles and the sparkles button.
///
/// One instance serves the whole app. A request keeps running when its editor closes, so its
/// progress and its error live here, by note, and not in the view.
@MainActor
@Observable
final class NoteAssistant {
    /// What the sparkles button has to tell the user after a request.
    enum Notice: Equatable {
        case failed(message: String, quotaLimitReached: Bool)
        /// The daily Private Cloud Compute limit was reached; the on-device model answered.
        case answeredOnDevice
    }

    private(set) var improvingNoteIDs: Set<UUID> = []
    /// Kept until dismissed: if the editor is closed, it shows when the note is next opened.
    private(set) var notices: [UUID: Notice] = [:]

    @ObservationIgnored let titles: TitleGenerationState
    /// Called after a title was generated.
    @ObservationIgnored var onTitleChange: () -> Void = {}

    @ObservationIgnored private let ai: SimpleTextNotesAI
    @ObservationIgnored private let context: @MainActor () -> ModelContext?
    @ObservationIgnored private var improveTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var quotaLimitedNoteIDs: Set<UUID> = []
    /// How many windows have the note open.
    @ObservationIgnored private var openEditors: [UUID: Int] = [:]

    init(ai: SimpleTextNotesAI, titles: TitleGenerationState, context: @escaping @MainActor () -> ModelContext?) {
        self.ai = ai
        self.titles = titles
        self.context = context
    }

    private func activeNote(_ id: UUID) -> Note? {
        try? context()?.activeNote(id: id)
    }

    // MARK: - Editor

    func editorOpened(_ id: UUID) {
        openEditors[id, default: 0] += 1
    }

    /// Generates a title if the note was left without one.
    func editorClosed(_ id: UUID) {
        let remaining = (openEditors[id] ?? 0) - 1
        openEditors[id] = remaining > 0 ? remaining : nil
        generateTitleIfNeeded(for: id, showIndicator: true)
    }

    private func isEditorOpen(_ id: UUID) -> Bool {
        openEditors[id] != nil
    }

    /// Stops all work on a note the user has just thrown away.
    func noteTrashed(_ id: UUID) {
        titles.cancelTask(for: id)
        improveTasks[id]?.cancel()
        notices[id] = nil
    }

    // MARK: - Title

    /// Titles an untitled note in the background. Never for a note in the trash (its text must
    /// not go anywhere any more), and not while the sparkles button is still working on it.
    /// Failures are silent: the note just keeps an empty title.
    @discardableResult
    func generateTitleIfNeeded(for id: UUID, showIndicator: Bool) -> Task<Void, Never>? {
        guard !improvingNoteIDs.contains(id), ai.isAvailable, contentToTitle(id) != nil else { return nil }
        return titles.start(for: id, showIndicator: showIndicator) { [weak self] in
            await self?.generateTitle(for: id)
        }
    }

    private func contentToTitle(_ id: UUID) -> String? {
        guard let note = activeNote(id), note.title.isEmpty else { return nil }
        let content = note.content.trimmingCharacters(in: .whitespacesAndNewlines)
        return content.isEmpty ? nil : content
    }

    private func generateTitle(for id: UUID) async {
        guard !Task.isCancelled, let content = contentToTitle(id),
              let answer = try? await ai.respond(to: NoteTitle.prompt(for: content)),
              !Task.isCancelled else { return }
        let title = NoteTitle.cleaned(answer)
        // The note may have been deleted, trashed or given a title in the meantime.
        guard !title.isEmpty, let note = activeNote(id), note.title.isEmpty else { return }
        note.title = title
        note.updatedAt = Date()
        onTitleChange()
    }

    // MARK: - Sparkles button

    func isImproving(_ id: UUID) -> Bool {
        improvingNoteIDs.contains(id)
    }

    func dismissNotice(for id: UUID) {
        notices[id] = nil
    }

    /// Sends the note's text to the model and appends the answer. One request per note at a time.
    @discardableResult
    func improve(_ id: UUID, undoManager: UndoManager?) -> Task<Void, Never>? {
        guard !improvingNoteIDs.contains(id), ai.isAvailable, let note = activeNote(id) else { return nil }
        let prompt = note.content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else { return nil }

        notices[id] = nil
        quotaLimitedNoteIDs.remove(id)
        improvingNoteIDs.insert(id)
        let task = Task { @MainActor [weak self, weak undoManager] in
            guard let self else { return }
            do {
                let answer = try await self.answer(to: prompt, noteID: id)
                try Task.checkCancellation()
                self.insert(answer, noteID: id, undoManager: undoManager)
            } catch {
                self.report(error, noteID: id)
            }
            self.improvingNoteIDs.remove(id)
            self.improveTasks[id] = nil
            // The editor closed while the request was running, and left the title to us.
            if !self.isEditorOpen(id) {
                self.generateTitleIfNeeded(for: id, showIndicator: true)
            }
        }
        improveTasks[id] = task
        return task
    }

    private func answer(to prompt: String, noteID id: UUID) async throws -> String {
        try await ai.respond(
            to: prompt,
            instructions: "You are a helpful writing assistant. Improve, expand, or process the given note content.",
            onQuotaLimitReached: { [weak self] in self?.quotaLimitedNoteIDs.insert(id) }
        )
    }

    private func insert(_ answer: String, noteID id: UUID, undoManager: UndoManager?) {
        guard let note = activeNote(id) else { return }
        if quotaLimitedNoteIDs.contains(id) {
            // Getting an answer after the limit means the on-device model gave it.
            notices[id] = .answeredOnDevice
        }
        guard !answer.isEmpty else { return }
        NoteTextInsertion.append(
            answer,
            to: note,
            // With the editor closed there is nothing on screen the undo could belong to.
            undoManager: isEditorOpen(id) ? undoManager : nil,
            actionName: String(localized: "ai_button")
        )
    }

    private func report(_ error: Error, noteID id: UUID) {
        guard !(error is CancellationError), !Task.isCancelled, activeNote(id) != nil else { return }
        notices[id] = .failed(
            message: ai.wrap(error).localizedDescription,
            quotaLimitReached: quotaLimitedNoteIDs.contains(id)
        )
    }
}
