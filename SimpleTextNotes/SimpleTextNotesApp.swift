import SwiftUI
import SwiftData

@main
struct SimpleTextNotesApp: App {
    private let model: AppModel

    init() {
        // Opens the database right here rather than with the first window: iCloud also
        // launches the app in the background, without any window.
        model = AppModel()
    }

    var body: some Scene {
        WindowGroup {
            RootView(model: model)
        }
        .commands {
            NoteCommands()
        }
    }
}

// MARK: - RootView

/// One window: the notes, or the error screen while the database can't be opened.
private struct RootView: View {
    let model: AppModel
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Group {
            if let container = model.container {
                ContentView()
                    .modelContainer(container)
                    .task { model.start() }
            } else {
                DatabaseErrorView(
                    message: model.databaseError ?? String(localized: "database_error_unknown_message"),
                    retry: model.openDatabase
                )
            }
        }
        .environment(model)
        .environment(model.assistant)
        .environment(model.titleGenerationState)
        .environment(model.syncMonitor)
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase == .active {
                model.windowBecameActive()
            } else {
                model.windowResignedActive()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .sharedInboxDidChange)) { _ in
            model.importSharedNotes()
        }
    }
}

// MARK: - Menu commands

/// Creates a note in one scene's window. `ContentView` publishes it with
/// `focusedSceneValue`, so a menu command acts on the key window only.
private struct NewNoteActionKey: FocusedValueKey {
    typealias Value = @MainActor () -> Void
}

/// Print and export the note open in one scene's window. `NoteDetailView` publishes them,
/// so the menu items are disabled while no note is open.
private struct PrintNoteActionKey: FocusedValueKey {
    typealias Value = @MainActor () -> Void
}

private struct ExportNoteActionKey: FocusedValueKey {
    typealias Value = @MainActor () -> Void
}

extension FocusedValues {
    var newNoteAction: (@MainActor () -> Void)? {
        get { self[NewNoteActionKey.self] }
        set { self[NewNoteActionKey.self] = newValue }
    }

    var printNoteAction: (@MainActor () -> Void)? {
        get { self[PrintNoteActionKey.self] }
        set { self[PrintNoteActionKey.self] = newValue }
    }

    var exportNoteAction: (@MainActor () -> Void)? {
        get { self[ExportNoteActionKey.self] }
        set { self[ExportNoteActionKey.self] = newValue }
    }
}

/// `WindowGroup` puts "New Window" (⌘N) in the File menu on Mac Catalyst and iPadOS, and
/// the menu bar claims ⌘N before any view's `.keyboardShortcut` sees it. Replace that item
/// with "New Note" so ⌘N creates a note in the key window instead of opening a window.
/// Print… (⌘P) and Export as Text… (⇧⌘E) act on the key window's open note the same way.
private struct NoteCommands: Commands {
    @FocusedValue(\.newNoteAction) private var newNoteAction
    @FocusedValue(\.printNoteAction) private var printNoteAction
    @FocusedValue(\.exportNoteAction) private var exportNoteAction

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("new_note_button") {
                newNoteAction?()
            }
            .keyboardShortcut("n", modifiers: .command)
            .disabled(newNoteAction == nil)
        }
        CommandGroup(replacing: .importExport) {
            Button("export_text_button") {
                exportNoteAction?()
            }
            .keyboardShortcut("e", modifiers: [.command, .shift])
            .disabled(exportNoteAction == nil)
        }
        CommandGroup(replacing: .printItem) {
            Button("print_button") {
                printNoteAction?()
            }
            .keyboardShortcut("p", modifiers: .command)
            .disabled(printNoteAction == nil)
        }
    }
}

private struct DatabaseErrorView: View {
    let message: String
    let retry: () -> Void

    var body: some View {
        // Scrolls, so that the button stays reachable at the largest text sizes.
        ScrollView {
            content
                .frame(maxWidth: .infinity)
                .padding(32)
        }
        .defaultScrollAnchor(.center)
    }

    private var content: some View {
        VStack(spacing: 20) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 56))
                .foregroundStyle(.red)
            Text("database_error_title")
                .font(.title2.bold())
            Text("database_error_description")
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Text("database_error_safe_message")
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("retry_button", action: retry)
                .buttonStyle(.borderedProminent)
            Text(message)
                .font(.caption)
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
        }
    }
}
