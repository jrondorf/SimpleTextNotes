import Foundation
import Observation

/// The title generations in progress, by note. Held outside the views so that a task
/// outlives the editor that started it.
@MainActor
@Observable
final class TitleGenerationState {
    private var generatingNoteIDs: Set<UUID> = []
    @ObservationIgnored private var tasks: [UUID: Running] = [:]

    private struct Running {
        /// Tells a task apart from the one that replaced it for the same note.
        let token: UUID
        let task: Task<Void, Never>
    }

    /// Run `operation` for the note, cancelling a generation already under way for it.
    @discardableResult
    func start(
        for id: UUID,
        showIndicator: Bool,
        operation: @escaping @MainActor () async -> Void
    ) -> Task<Void, Never> {
        tasks[id]?.task.cancel()
        let token = UUID()
        let task = Task { @MainActor [weak self] in
            await operation()
            self?.finish(id, token: token)
        }
        tasks[id] = Running(token: token, task: task)
        if showIndicator {
            generatingNoteIDs.insert(id)
        } else {
            generatingNoteIDs.remove(id)
        }
        return task
    }

    /// Cancel and discard the task for the given note (e.g. it was moved to the trash).
    func cancelTask(for id: UUID) {
        tasks.removeValue(forKey: id)?.task.cancel()
        generatingNoteIDs.remove(id)
    }

    func isGenerating(_ id: UUID) -> Bool {
        generatingNoteIDs.contains(id)
    }

    /// A replaced task must not clear the entry of the one that replaced it.
    private func finish(_ id: UUID, token: UUID) {
        guard tasks[id]?.token == token else { return }
        tasks.removeValue(forKey: id)
        generatingNoteIDs.remove(id)
    }
}
