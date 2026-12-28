import Foundation
import OSLog
import SwiftData

/// Moves shared texts from the inbox into notes. The order is insert, save, remove: an entry
/// leaves the inbox only once its text is on disk. A crash in between repeats the import, and
/// `Entry.id` and `Entry.digestBeforeAppend` keep the repeat from adding the text twice.
@MainActor
struct SharedNotesImporter {
    let context: ModelContext
    let inbox: SharedInbox

    private static let logger = Logger(subsystem: "de.futural.simpletextnotes", category: "SharedInbox")

    /// Upper bound on one run, so an entry that can't be removed doesn't block the app.
    private static let maxEntriesPerRun = 100

    struct Result {
        var createdNoteIDs: [UUID] = []
        var importedCount: Int = 0
    }

    func importPending() -> Result {
        var result = Result()
        for _ in 0..<Self.maxEntriesPerRun {
            guard let entry = inbox.firstEntry() else { break }
            guard !entry.content.isEmpty else {
                inbox.remove(entry)
                continue
            }
            let imported: ImportedEntry
            do {
                imported = try insert(entry)
            } catch {
                // Not on disk (storage full, for example). The entry stays for the next run,
                // which finds the unsaved note and saves it instead of adding another.
                Self.logger.error("Could not save a shared note: \(error)")
                break
            }
            inbox.remove(imported.entry)
            result.importedCount += 1
            if let id = imported.createdNoteID {
                result.createdNoteIDs.append(id)
            }
        }
        return result
    }

    struct ImportedEntry {
        /// The entry as it is now stored in the inbox.
        let entry: SharedInbox.Entry
        let createdNoteID: UUID?
    }

    /// Puts the entry's text into a note and saves. Leaves the entry in the inbox. Safe to
    /// call again for the same entry.
    func insert(_ entry: SharedInbox.Entry) throws -> ImportedEntry {
        var entry = entry
        var createdNoteID: UUID?
        if try context.note(id: entry.id) != nil {
            // Already inserted by a run that ended before removing the entry.
        } else if let target = try entry.targetNoteID.flatMap({ try context.activeNote(id: $0) }) {
            entry = append(entry, to: target)
        } else {
            // A new note, or an append whose note has been deleted in the meantime.
            let note = Note(id: entry.id, content: entry.content)
            context.insert(note)
            createdNoteID = note.id
        }
        try context.save()
        return ImportedEntry(entry: entry, createdNoteID: createdNoteID)
    }

    private func append(_ entry: SharedInbox.Entry, to note: Note) -> SharedInbox.Entry {
        let digest = SharedInbox.digest(of: note.content)
        if let before = entry.digestBeforeAppend, before != digest, note.content.contains(entry.content) {
            return entry
        }
        let marked = inbox.markBeforeAppend(entry, digest: digest)
        note.content = note.content.isEmpty ? entry.content : note.content + "\n\n" + entry.content
        note.updatedAt = Date()
        return marked
    }
}
