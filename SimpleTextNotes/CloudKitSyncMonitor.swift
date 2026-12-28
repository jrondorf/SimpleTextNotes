//
//  CloudKitSyncMonitor.swift
//  SimpleTextNotes
//
//  Observes NSPersistentCloudKitContainer sync events, logs errors, and
//  exposes the current sync state for display in the UI.
//

import CoreData
import OSLog
import Observation

enum CloudKitSyncState {
    case notSyncing
    case syncing
    case synced
    case error
    /// Nobody is signed in to iCloud (or it is off for this app). Not a failure.
    case noAccount
}

// MARK: - CloudKitSyncStatus

/// Works out the state to show from the stream of sync events.
struct CloudKitSyncStatus {
    enum EventKind {
        case setup, `import`, export, unknown
    }

    struct Event {
        let id: UUID
        let kind: EventKind
        /// Nil while the event is running.
        let endDate: Date?
        let succeeded: Bool
        let hasError: Bool
    }

    /// Set from the iCloud account status, not from events.
    var hasNoAccount: Bool = false
    private(set) var lastSuccessfulImport: Date?
    private var runningEvents: [UUID: EventKind] = [:]
    private var failedKinds: Set<EventKind> = []
    private var showsSynced: Bool = false

    var state: CloudKitSyncState {
        if hasNoAccount { return .noAccount }
        if !runningEvents.isEmpty { return .syncing }
        if !failedKinds.isEmpty { return .error }
        return showsSynced ? .synced : .notSyncing
    }

    var isImporting: Bool {
        runningEvents.values.contains(.import)
    }

    /// The end of an event whose start was never seen is fine, and so is an end that reports
    /// neither success nor an error: running events are told apart by id, not just counted.
    mutating func handle(_ event: Event) {
        showsSynced = false
        guard let endDate = event.endDate else {
            runningEvents[event.id] = event.kind
            return
        }
        runningEvents[event.id] = nil
        if event.hasError {
            failedKinds.insert(event.kind)
        } else if event.succeeded {
            hasNoAccount = false
            failedKinds.remove(event.kind)
            // Importing or exporting is impossible without a finished setup.
            failedKinds.remove(.setup)
            showsSynced = true
            if event.kind == .import {
                lastSuccessfulImport = endDate
            }
        }
    }

    /// Drops the "synced" checkmark.
    mutating func returnToIdle() {
        showsSynced = false
    }
}

// MARK: - CloudKitSyncMonitor

/// One instance serves the whole app. Create it before the `ModelContainer`, whose first
/// events are posted right away.
@Observable
final class CloudKitSyncMonitor {
    private var status = CloudKitSyncStatus()

    /// Called after changes from iCloud were imported successfully.
    @ObservationIgnored var onImportFinished: () -> Void = {}

    var syncState: CloudKitSyncState { status.state }
    var isImporting: Bool { status.isImporting }
    var lastSuccessfulImport: Date? { status.lastSuccessfulImport }

    var hasNoAccount: Bool {
        get { status.hasNoAccount }
        set { if newValue != status.hasNoAccount { status.hasNoAccount = newValue } }
    }

    /// How long the "synced" checkmark stays up before the indicator goes back to idle.
    private static let syncedDisplayDuration: TimeInterval = 3

    @ObservationIgnored private let logger = Logger(subsystem: "de.futural.simpletextnotes", category: "CloudKitSync")
    @ObservationIgnored private var observer: NSObjectProtocol?
    @ObservationIgnored private var idleTask: Task<Void, Never>?

    init() {
        observer = NotificationCenter.default.addObserver(
            forName: NSPersistentCloudKitContainer.eventChangedNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            self?.handleSyncEvent(notification)
        }
    }

    deinit {
        idleTask?.cancel()
        if let observer {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    private func handleSyncEvent(_ notification: Notification) {
        guard let event = notification.userInfo?[NSPersistentCloudKitContainer.eventNotificationUserInfoKey]
                as? NSPersistentCloudKitContainer.Event else { return }

        if let error = event.error {
            logger.error("CloudKit sync error [\(self.typeName(event.type), privacy: .public)]: \(error)")
        } else if event.succeeded {
            logger.debug("CloudKit sync succeeded [\(self.typeName(event.type), privacy: .public)]")
        }

        idleTask?.cancel()
        idleTask = nil
        status.handle(CloudKitSyncStatus.Event(
            id: event.identifier,
            kind: kind(event.type),
            endDate: event.endDate,
            succeeded: event.succeeded,
            hasError: event.error != nil
        ))
        if case .synced = syncState {
            scheduleReturnToIdle()
        }
        if event.type == .import, event.endDate != nil, event.succeeded, event.error == nil {
            onImportFinished()
        }
    }

    /// Drop back to the neutral icon so the checkmark doesn't sit in the toolbar
    /// for the rest of the session.
    private func scheduleReturnToIdle() {
        idleTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(Self.syncedDisplayDuration))
            guard !Task.isCancelled else { return }
            self?.status.returnToIdle()
        }
    }

    private func kind(_ type: NSPersistentCloudKitContainer.EventType) -> CloudKitSyncStatus.EventKind {
        switch type {
        case .setup:  return .setup
        case .import: return .import
        case .export: return .export
        @unknown default: return .unknown
        }
    }

    private func typeName(_ type: NSPersistentCloudKitContainer.EventType) -> String {
        switch type {
        case .setup:  return "setup"
        case .import: return "import"
        case .export: return "export"
        @unknown default: return "unknown(\(type.rawValue))"
        }
    }
}
