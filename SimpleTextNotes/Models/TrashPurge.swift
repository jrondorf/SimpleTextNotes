import Foundation
import SwiftData

/// Permanently deletes notes whose time in the trash is up.
///
/// Another device may have restored such a note while this one was offline, so nothing is
/// deleted on the strength of old local data: iCloud changes must have been imported a moment
/// ago. If that never succeeds, expired notes simply stay in the trash. Without an iCloud
/// account there is no other device, and the local data is all there is.
enum TrashPurge {
    /// How long a finished import counts as up to date.
    static let importValidity: TimeInterval = 5 * 60

    /// One launch can import in several batches; wait this long for the next one.
    static let quietPeriod: Duration = .seconds(10)

    static func isAllowed(
        hasNoAccount: Bool,
        lastSuccessfulImport: Date?,
        isImporting: Bool,
        now: Date = Date()
    ) -> Bool {
        if hasNoAccount { return true }
        guard !isImporting, let lastSuccessfulImport else { return false }
        return (0...importValidity).contains(now.timeIntervalSince(lastSuccessfulImport))
    }

    /// Days a note stays after its time in the trash is up, shown as "Pending deletion". If it
    /// was restored on a device that is offline, that device has this long to say so.
    static let graceDays: Int = 7

    static func isExpired(_ note: Note, now: Date = Date()) -> Bool {
        guard note.isTrashed, let deletedAt = note.deletedAt else { return false }
        let retention = TimeInterval(Note.trashRetentionDays + graceDays) * 24 * 60 * 60
        return now.timeIntervalSince(deletedAt) > retention
    }

    /// Deletes expired notes and saves. Call only if `isAllowed`.
    @MainActor
    @discardableResult
    static func purge(in container: ModelContainer, now: Date = Date()) throws -> Int {
        let context = container.mainContext
        // A restore done in this app a moment ago has to be in the store first.
        if context.hasChanges { try context.save() }

        // Only what is on disk *and* in the app's own context as expired trash goes: either
        // one may already know about a restore the other hasn't seen.
        let descriptor = FetchDescriptor<Note>(predicate: #Predicate<Note> { $0.isTrashed == true })
        let stored = try ModelContext(container).fetch(descriptor).filter { isExpired($0, now: now) }
        guard !stored.isEmpty else { return 0 }
        let storedIDs = Set(stored.map(\.persistentModelID))

        let expired = try context.fetch(descriptor).filter {
            isExpired($0, now: now) && storedIDs.contains($0.persistentModelID)
        }
        for note in expired {
            context.delete(note)
        }
        try context.save()
        return expired.count
    }
}
