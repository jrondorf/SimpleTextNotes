import Foundation
import Observation

/// What the title field and the text editor write through while a note is open.
///
/// Only the user's own edits go through these setters. A change that iCloud brings in is
/// written to the note directly, so it doesn't count as an edit here: it must neither get a
/// new `updatedAt` nor be sent back.
///
/// `Observable` only so that `Bindable` can make bindings from it. It announces nothing
/// itself; views observe the `Note` underneath.
@MainActor
final class NoteEditSession: Observable {
    let note: Note
    /// Kept so that the note doesn't have to be asked once it may be gone.
    let noteID: UUID

    /// Called after an edit has been stamped, not per keystroke.
    var onCommit: () -> Void = {}

    private let debounceInterval: Duration
    private var isPending: Bool = false
    private var task: Task<Void, Never>?

    init(note: Note, debounceInterval: Duration = .seconds(1)) {
        self.note = note
        self.noteID = note.id
        self.debounceInterval = debounceInterval
    }

    var title: String {
        get { note.title }
        set {
            guard newValue != note.title else { return }
            note.title = newValue
            scheduleCommit()
        }
    }

    var content: String {
        get { note.content }
        set {
            guard newValue != note.content else { return }
            note.content = newValue
            scheduleCommit()
        }
    }

    /// Coalesces the `updatedAt` write. Stamping every keystroke re-sorts the sidebar while
    /// the user types and sends a change to iCloud per character.
    private func scheduleCommit() {
        isPending = true
        task?.cancel()
        task = Task { [weak self, debounceInterval] in
            try? await Task.sleep(for: debounceInterval)
            guard !Task.isCancelled else { return }
            self?.commit()
        }
    }

    /// Stamps a pending edit right away (also called when the editor closes).
    func commit() {
        task?.cancel()
        task = nil
        guard isPending else { return }
        isPending = false
        guard note.isUsable else { return }
        note.updatedAt = Date()
        onCommit()
    }
}
