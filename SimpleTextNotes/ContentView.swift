import SwiftUI
import SwiftData

// MARK: - ContentView

struct ContentView: View {
    @Environment(\.modelContext) private var modelContext
    @Query(filter: #Predicate<Note> { $0.isTrashed == false }) private var notes: [Note]
    @State private var selectedNote: Note?
    @State private var showSettings: Bool = false
    @Environment(AppModel.self) private var appModel
    @AppStorage(PrivateCloudComputeConsent.storageKey) private var pccConsent: PrivateCloudComputeConsent = .undecided
    @State private var pccConsentRequested: Bool = false

    var body: some View {
        NavigationSplitView {
            NoteListView(selectedNote: $selectedNote)
        } detail: {
            if let note = selectedNote, note.isUsable {
                NoteDetailView(note: note, selectedNote: $selectedNote)
                    .id(note.id)
            } else {
                ContentUnavailableView("no_note_selected_title", systemImage: "note.text", description: Text("no_note_selected_description"))
            }
        }
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button {
                    showSettings = true
                } label: {
                    Label("settings_button", systemImage: "gearshape")
                }
                .help("settings_button")
            }
        }
        .sheet(isPresented: $showSettings) {
            NavigationStack {
                SettingsView()
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("done_button") { showSettings = false }
                        }
                    }
            }
        }
        .alert("ai_pcc_consent_title", isPresented: pccConsentAlertBinding) {
            Button("ai_pcc_consent_allow_button") { pccConsent = .granted }
            Button("ai_pcc_consent_deny_button", role: .cancel) { pccConsent = .denied }
        } message: {
            Text("ai_pcc_consent_message")
        }
        .focusedSceneValue(\.newNoteAction, createNote)
        .task {
            requestPrivateCloudComputeConsentIfNeeded()
        }
        // Fires when notes come and go. A new title doesn't: SwiftData compares notes by
        // identity. Those are reported by the editor and the AI.
        .onChange(of: notes) { _, _ in
            appModel.notesListDidChange()
        }
    }

    /// Target of the File ▸ New Note command (⌘N) for this window.
    private func createNote() {
        let note = Note()
        modelContext.insert(note)
        selectedNote = note
    }

    // MARK: - Private Cloud Compute Consent

    /// Shown while this window asked and nobody has answered yet. Keyed off the stored
    /// consent too, so answering in one window dismisses the question in every other.
    private var pccConsentAlertBinding: Binding<Bool> {
        Binding(
            get: { pccConsentRequested && pccConsent == .undecided },
            set: { if !$0 { pccConsentRequested = false } }
        )
    }

    /// Asks once, on the first launch where Private Cloud Compute is available (iOS 27+).
    /// Until the user answers, all AI requests stay on device.
    private func requestPrivateCloudComputeConsentIfNeeded() {
        guard pccConsent == .undecided, SimpleTextNotesAI.isPrivateCloudComputeSupported else { return }
        pccConsentRequested = true
    }
}
