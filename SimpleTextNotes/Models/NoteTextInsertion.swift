import Foundation

/// Appends text to a note on the user's behalf (paste, AI) so that it can be undone.
///
/// Undo takes out exactly the inserted text. Putting the old content back instead would also
/// delete everything typed since. If the inserted text has been edited, undo leaves the note
/// alone.
@MainActor
enum NoteTextInsertion {
    static func append(_ text: String, to note: Note, undoManager: UndoManager?, actionName: String) {
        guard note.isUsable else { return }
        let insertion = note.content.isEmpty ? text : "\n\n" + text
        insert(insertion, into: note, undoManager: undoManager, actionName: actionName)
    }

    private static func insert(_ insertion: String, into note: Note, undoManager: UndoManager?, actionName: String) {
        note.content += insertion
        note.updatedAt = Date()
        undoManager?.registerUndo(withTarget: note) { [weak undoManager] note in
            remove(insertion, from: note, undoManager: undoManager, actionName: actionName)
        }
        undoManager?.setActionName(actionName)
    }

    private static func remove(_ insertion: String, from note: Note, undoManager: UndoManager?, actionName: String) {
        guard note.isUsable, !note.isTrashed,
              let range = note.content.range(of: insertion, options: [.literal, .backwards]) else { return }
        note.content.removeSubrange(range)
        note.updatedAt = Date()
        // Registered while undoing, so this becomes the redo.
        undoManager?.registerUndo(withTarget: note) { [weak undoManager] note in
            guard note.isUsable, !note.isTrashed else { return }
            insert(insertion, into: note, undoManager: undoManager, actionName: actionName)
        }
        undoManager?.setActionName(actionName)
    }
}
