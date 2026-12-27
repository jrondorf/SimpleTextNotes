import CloudKit
import Observation
import OSLog
import SwiftData

/// What the app does once, no matter how many windows are open: the database, importing
/// shared notes, purging the trash, the note titles for the share extension, sync state, AI.
@MainActor
@Observable
final class AppModel {
    private static let cloudKitContainerID = "iCloud.de.futural.simpletextnotes.v2"
    private static let logger = Logger(subsystem: "de.futural.simpletextnotes", category: "AppModel")

    /// Nil while the database can't be opened.
    private(set) var container: ModelContainer?
    private(set) var databaseError: String?

    @ObservationIgnored let syncMonitor: CloudKitSyncMonitor
    @ObservationIgnored let titleGenerationState: TitleGenerationState
    @ObservationIgnored let assistant: NoteAssistant

    @ObservationIgnored private let inbox = SharedInbox()
    @ObservationIgnored private var purgeTask: Task<Void, Never>?
    @ObservationIgnored private var publishTask: Task<Void, Never>?
    @ObservationIgnored private var publishedNotes: [SharedInbox.ListedNote]?
    @ObservationIgnored private var hasStarted: Bool = false

    init() {
        // The monitor comes first: the container's initial sync events follow immediately.
        syncMonitor = CloudKitSyncMonitor()
        titleGenerationState = TitleGenerationState()
        let database = Database()
        self.database = database
        assistant = NoteAssistant(ai: SimpleTextNotesAI(), titles: titleGenerationState) {
            database.container?.mainContext
        }
        openDatabase()

        assistant.onTitleChange = { [weak self] in self?.notesListDidChange() }
        syncMonitor.onImportFinished = { [weak self] in
            MainActor.assumeIsolated { self?.schedulePurge() }
        }
    }

    // MARK: - Database

    /// The container, where the assistant can reach it without holding on to the app model.
    private final class Database {
        var container: ModelContainer?
    }

    @ObservationIgnored private let database: Database

    /// Opens the database, or tries again after a failure. A launch in the background right
    /// after a restart of the device fails, for example: files are locked until it is
    /// unlocked for the first time.
    func openDatabase() {
        guard container == nil else { return }
        let schema = Schema([Note.self])
        let configuration = ModelConfiguration(schema: schema, cloudKitDatabase: .private(Self.cloudKitContainerID))
        do {
            let container = try ModelContainer(for: schema, configurations: [configuration])
            database.container = container
            self.container = container
            databaseError = nil
        } catch {
            Self.logger.error("Could not open the database: \(error)")
            databaseError = error.localizedDescription
        }
    }

    // MARK: - Lifecycle

    /// Called by every window as it appears; does its work once.
    func start() {
        guard !hasStarted else { return }
        hasStarted = true
        NoteFile.removeAllTemporary()
        SharedInbox.forwardChanges()
        importSharedNotes()
        publishNotesList()
    }

    /// A window became active. Cheap enough for every window and every activation.
    func windowBecameActive() {
        openDatabase()
        importSharedNotes()
        Task { await checkAccount() }
    }

    /// A window went to the background or another app came to the front.
    func windowResignedActive() {
        guard publishTask != nil else { return }
        publishNotesList()
    }

    // MARK: - Shared notes

    /// Runs without suspending, so two windows can never import the same entry twice.
    func importSharedNotes() {
        guard let context = container?.mainContext else { return }
        let result = SharedNotesImporter(context: context, inbox: inbox).importPending()
        guard result.importedCount > 0 else { return }
        for id in result.createdNoteIDs {
            assistant.generateTitleIfNeeded(for: id, showIndicator: false)
        }
        publishNotesList()
    }

    // MARK: - Notes list for the share extension

    /// The picker has no search, so there is no point in offering more.
    private static let maxListedNotes = 200
    private static let publishDelay: Duration = .seconds(1)

    /// A note was added, removed or renamed. Publishes the list a moment later.
    func notesListDidChange() {
        publishTask?.cancel()
        publishTask = Task { [weak self] in
            try? await Task.sleep(for: Self.publishDelay)
            guard !Task.isCancelled else { return }
            self?.publishNotesList()
        }
    }

    private func publishNotesList() {
        publishTask?.cancel()
        publishTask = nil
        guard let context = container?.mainContext else { return }
        var descriptor = FetchDescriptor<Note>(
            predicate: #Predicate<Note> { $0.isTrashed == false },
            sortBy: [SortDescriptor(\.updatedAt, order: .reverse)]
        )
        descriptor.fetchLimit = Self.maxListedNotes
        guard let notes = try? context.fetch(descriptor) else { return }
        let list = notes.map {
            SharedInbox.ListedNote(id: $0.id.uuidString, title: $0.title, updatedAt: $0.updatedAt)
        }
        guard list != publishedNotes else { return }
        publishedNotes = list
        inbox.publishNotesList(list)
    }

    // MARK: - iCloud account and trash

    private func checkAccount() async {
        guard container != nil else { return }
        let status = try? await CKContainer(identifier: Self.cloudKitContainerID).accountStatus()
        // Only a definite "no": a status that can't be determined says nothing.
        syncMonitor.hasNoAccount = status == .noAccount
        if status == .noAccount {
            purgeTrashIfAllowed()
        }
    }

    /// An import finished. Purge once no further batch has followed for a while.
    private func schedulePurge() {
        purgeTask?.cancel()
        purgeTask = Task { [weak self] in
            try? await Task.sleep(for: TrashPurge.quietPeriod)
            guard !Task.isCancelled else { return }
            self?.purgeTrashIfAllowed()
        }
    }

    private func purgeTrashIfAllowed() {
        guard let container, TrashPurge.isAllowed(
            hasNoAccount: syncMonitor.hasNoAccount,
            lastSuccessfulImport: syncMonitor.lastSuccessfulImport,
            isImporting: syncMonitor.isImporting
        ) else { return }
        do {
            try TrashPurge.purge(in: container)
        } catch {
            Self.logger.error("Could not purge old notes from the trash: \(error)")
        }
    }
}
