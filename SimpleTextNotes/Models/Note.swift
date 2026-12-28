import Foundation
import SwiftData

@Model
class Note {
    var id: UUID = UUID()
    var title: String = ""
    var content: String = ""
    var createdAt: Date = Date()
    var updatedAt: Date = Date()
    var deletedAt: Date? = nil
    var isPinned: Bool = false
    var isTrashed: Bool = false   // mirrors deletedAt != nil; stored as an explicit Bool for reliable CloudKit sync predicates

    static let trashRetentionDays: Int = 30

    init(
        id: UUID = UUID(),
        title: String = "",
        content: String = "",
        createdAt: Date = Date()
    ) {
        self.id = id
        self.title = title
        self.content = content
        self.createdAt = createdAt
        self.updatedAt = createdAt
        self.deletedAt = nil
        self.isPinned = false
        self.isTrashed = false
    }
}

// MARK: - Trash

extension Note {
    func moveToTrash(at date: Date = Date()) {
        deletedAt = date
        isTrashed = true
    }

    func restoreFromTrash() {
        deletedAt = nil
        isTrashed = false
    }
}

// MARK: - Deleted notes

extension Note {
    /// False once the note has been deleted for good. Its properties must not be touched
    /// then: SwiftData can stop the app when the data behind them is gone.
    var isUsable: Bool {
        modelContext != nil && !isDeleted
    }
}

extension ModelContext {
    /// Looks the note up again. Do this after every `await`: another device, another window
    /// or the trash purge may have removed it in the meantime.
    func note(id: UUID) throws -> Note? {
        var descriptor = FetchDescriptor<Note>(predicate: #Predicate<Note> { $0.id == id })
        descriptor.fetchLimit = 1
        return try fetch(descriptor).first
    }

    /// The note, unless it is gone or in the trash.
    func activeNote(id: UUID) throws -> Note? {
        var descriptor = FetchDescriptor<Note>(predicate: #Predicate<Note> { $0.id == id && $0.isTrashed == false })
        descriptor.fetchLimit = 1
        return try fetch(descriptor).first
    }
}
