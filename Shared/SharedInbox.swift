import CryptoKit
import Foundation

/// The hand-over between the share extension and the app: two keys in the app group's
/// `UserDefaults`. Compiled into both targets, so both sides always agree on the format.
///
/// - `pendingSharedNotes`: texts the extension saved and the app hasn't imported yet.
/// - `notesList`: the notes the extension offers as a destination, written by the app.
///
/// Both hold `[[String: String]]`. An older share extension may have left entries without
/// `id`, `action` or `noteId`, so every key but `content` is optional when reading.
struct SharedInbox {
    static let appGroupID = "group.de.futural.simpletextnotes"
    static let entriesKey = "pendingSharedNotes"
    static let notesListKey = "notesList"

    /// Preferences refuse to store a value of 4 MB or more, and do so silently.
    static let maxPendingBytes = 3_000_000

    private let defaults: UserDefaults?
    private let lockURL: URL?

    init(
        defaults: UserDefaults? = UserDefaults(suiteName: SharedInbox.appGroupID),
        lockURL: URL? = SharedInbox.defaultLockURL
    ) {
        self.defaults = defaults
        self.lockURL = lockURL
    }

    // MARK: - Entry

    struct Entry: Equatable {
        private enum Key {
            static let id = "id"
            static let content = "content"
            static let action = "action"
            static let noteID = "noteId"
            static let timestamp = "timestamp"
            static let digestBeforeAppend = "digestBeforeAppend"
        }

        private static let appendAction = "append"

        fileprivate private(set) var fields: [String: String]

        fileprivate init(content: String, noteID: String?) {
            fields = [
                Key.id: UUID().uuidString,
                Key.content: content,
                Key.timestamp: ISO8601DateFormatter().string(from: Date()),
                Key.action: noteID == nil ? "new" : Self.appendAction,
            ]
            fields[Key.noteID] = noteID
        }

        /// Nil if `value` isn't a dictionary with strings in it.
        fileprivate init?(_ value: Any) {
            guard let dictionary = value as? [String: Any] else { return nil }
            fields = dictionary.compactMapValues { $0 as? String }
        }

        var content: String { fields[Key.content] ?? "" }

        /// The note to append to, or nil if the entry becomes a new note.
        var targetNoteID: UUID? {
            guard fields[Key.action] == Self.appendAction else { return nil }
            return fields[Key.noteID].flatMap(UUID.init(uuidString:))
        }

        /// Identifies the entry across launches, and becomes the id of the note it creates:
        /// that is how an import repeated after a crash recognises its own note. Entries from
        /// older extensions have no id, so theirs is derived from what they contain.
        var id: UUID {
            if let id = fields[Key.id].flatMap(UUID.init(uuidString:)) { return id }
            let text = fields
                .filter { $0.key != Key.digestBeforeAppend }
                .sorted { $0.key < $1.key }
                .map { "\($0.key)=\($0.value)" }
                .joined(separator: "\n")
            let bytes = Array(SHA256.hash(data: Data(text.utf8)))
            return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                               bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
        }

        /// Set right before the app appends the entry to a note: the digest of that note's
        /// text at the time. If the import is repeated, a different digest means the append
        /// may already be saved.
        var digestBeforeAppend: String? { fields[Key.digestBeforeAppend] }

        fileprivate func markedBeforeAppend(digest: String) -> Entry {
            var copy = self
            copy.fields[Key.digestBeforeAppend] = digest
            return copy
        }

        /// Preferences store text that isn't plain ASCII as UTF-16.
        fileprivate var storedBytes: Int {
            fields.reduce(0) { $0 + ($1.key.utf16.count + $1.value.utf16.count) * 2 }
        }
    }

    static func digest(of text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - Pending entries

    /// Adds a shared text. Returns false, storing nothing, if the inbox would get too large.
    func add(content: String, appendingTo noteID: String?) -> Bool {
        let entry = Entry(content: content, noteID: noteID)
        return withLock {
            let values = storedValues()
            let pendingBytes = values.compactMap(Entry.init).reduce(0) { $0 + $1.storedBytes }
            guard pendingBytes + entry.storedBytes <= Self.maxPendingBytes else { return false }
            store(values + [entry.fields])
            return true
        }
    }

    /// The oldest entry. It stays in the inbox until `remove(_:)`.
    func firstEntry() -> Entry? {
        withLock { storedValues().lazy.compactMap(Entry.init).first }
    }

    func remove(_ entry: Entry) {
        withLock {
            var values = storedValues()
            guard let index = values.firstIndex(where: { Entry($0) == entry }) else { return }
            values.remove(at: index)
            store(values)
        }
    }

    /// Records in the stored entry what its target note looks like before the append.
    /// Returns the updated entry; use that one from here on.
    func markBeforeAppend(_ entry: Entry, digest: String) -> Entry {
        let marked = entry.markedBeforeAppend(digest: digest)
        withLock {
            var values = storedValues()
            guard let index = values.firstIndex(where: { Entry($0) == entry }) else { return }
            values[index] = marked.fields
            store(values)
        }
        return marked
    }

    private func storedValues() -> [Any] {
        defaults?.array(forKey: Self.entriesKey) ?? []
    }

    private func store(_ values: [Any]) {
        if values.isEmpty {
            defaults?.removeObject(forKey: Self.entriesKey)
        } else {
            defaults?.set(values, forKey: Self.entriesKey)
        }
        // The extension's process ends right after this; don't leave the write to chance.
        defaults?.synchronize()
    }

    // MARK: - Notes list

    struct ListedNote: Equatable {
        let id: String
        let title: String
        let updatedAt: Date
    }

    func publishNotesList(_ notes: [ListedNote]) {
        let formatter = ISO8601DateFormatter()
        let list: [[String: String]] = notes.map {
            ["id": $0.id, "title": $0.title, "updatedAt": formatter.string(from: $0.updatedAt)]
        }
        defaults?.set(list, forKey: Self.notesListKey)
    }

    /// The published notes, in the order the app wrote them.
    func publishedNotes() -> [(id: String, title: String)] {
        let list = defaults?.array(forKey: Self.notesListKey) as? [[String: String]] ?? []
        return list.compactMap { note in
            note["id"].map { (id: $0, title: note["title"] ?? "") }
        }
    }

    // MARK: - Lock

    /// Sentinel file that serialises changes to `pendingSharedNotes` between the two
    /// processes. Older versions use the same file.
    static var defaultLockURL: URL? {
        FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: appGroupID)?
            .appendingPathComponent("pendingSharedNotes.lock")
    }

    private func withLock<Result>(_ body: () -> Result) -> Result {
        guard let lockURL else { return body() }
        if !FileManager.default.fileExists(atPath: lockURL.path) {
            FileManager.default.createFile(atPath: lockURL.path, contents: nil)
        }
        var result: Result?
        var coordinationError: NSError?
        NSFileCoordinator().coordinate(writingItemAt: lockURL, options: [], error: &coordinationError) { _ in
            result = body()
        }
        // Coordination itself failed: better uncoordinated than a lost share or a stuck inbox.
        return result ?? body()
    }

    // MARK: - Change signal

    /// Tells a running app that something was added. The app can be in the foreground all the
    /// while (Mac, iPad Split View), so no activation would make it look.
    private static let changeNotification = "group.de.futural.simpletextnotes.pendingSharedNotes"

    static func postChange() {
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName(changeNotification as CFString),
            nil, nil, true
        )
    }

    /// Forwards the signal as `Notification.Name.sharedInboxDidChange` within this process.
    /// Call once; it stays registered for the life of the process.
    static func forwardChanges() {
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            nil,
            { _, _, _, _, _ in
                NotificationCenter.default.post(name: .sharedInboxDidChange, object: nil)
            },
            changeNotification as CFString,
            nil,
            .deliverImmediately
        )
    }
}

extension Notification.Name {
    static let sharedInboxDidChange = Notification.Name("SharedInboxDidChange")
}
