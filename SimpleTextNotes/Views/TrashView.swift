import SwiftUI
import SwiftData

// MARK: - Read-only view for a trashed note

private struct TrashedNoteDetailView: View {
    /// Looked up by id: the note can be purged, or restored on another device, while it is
    /// on screen, and a deleted note must not be read any more.
    @Query private var matches: [Note]
    @Environment(\.dismiss) private var dismiss

    init(noteID: UUID) {
        _matches = Query(filter: #Predicate<Note> { $0.id == noteID && $0.isTrashed == true })
    }

    var body: some View {
        Group {
            if let note = matches.first {
                content(of: note)
            } else {
                ContentUnavailableView("no_note_selected_title", systemImage: "trash")
            }
        }
        .onChange(of: matches.isEmpty) { _, isGone in
            if isGone { dismiss() }
        }
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    private func content(of note: Note) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if !note.title.isEmpty {
                    Text(note.title)
                        .font(.title2.bold())
                        .padding(.horizontal)
                        .padding(.top)
                }
                Text(note.content.isEmpty ? String(localized: "empty_note_message") : note.content)
                    .font(.body)
                    .foregroundStyle(note.content.isEmpty ? .secondary : .primary)
                    .padding(.horizontal)
                    .padding(.bottom)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .navigationTitle(note.title.isEmpty ? String(localized: "untitled_note") : note.title)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    // Leaves this view through the query above.
                    note.restoreFromTrash()
                } label: {
                    Label("restore_note_button", systemImage: "arrow.uturn.backward")
                }
                .help("restore_note_button")
            }
        }
    }
}

// MARK: - TrashView

struct TrashView: View {
    @Query(filter: #Predicate<Note> { $0.isTrashed == true }) private var trashedNotes: [Note]
    @Environment(\.modelContext) private var modelContext
    @State private var showEmptyTrashConfirmation: Bool = false
    @State private var noteToDelete: Note?

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()

    private func daysInTrash(for note: Note) -> Int {
        guard let deletedAt = note.deletedAt else { return 0 }
        return Calendar.current.dateComponents([.day], from: deletedAt, to: Date()).day ?? 0
    }

    var body: some View {
        Group {
            if trashedNotes.isEmpty {
                ContentUnavailableView(
                    "empty_trash_title",
                    systemImage: "trash",
                    description: Text("empty_trash_description")
                )
            } else {
                List {
                    ForEach(NoteListOrder.trash(trashedNotes)) { note in
                        NavigationLink(destination: TrashedNoteDetailView(noteID: note.id)) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(note.title.isEmpty ? String(localized: "untitled_note") : note.title)
                                    .font(.headline)
                                    .lineLimit(1)
                                if let deletedAt = note.deletedAt {
                                    Text(Self.dateFormatter.string(from: deletedAt))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                let daysRemaining = Note.trashRetentionDays - daysInTrash(for: note)
                                if daysRemaining > 0 {
                                    Text(PluralText.daysUntilDeletion(daysRemaining))
                                        .font(.caption2)
                                        .foregroundStyle(.tertiary)
                                } else {
                                    Text("overdue_deletion_label")
                                        .font(.caption2)
                                        .foregroundStyle(.red)
                                }
                            }
                            .padding(.vertical, 4)
                        }
                        .swipeActions(edge: .leading) {
                            restoreButton(for: note)
                                .tint(.green)
                        }
                        .swipeActions(edge: .trailing) {
                            deleteButton(for: note)
                        }
                        .contextMenu {
                            restoreButton(for: note)
                            deleteButton(for: note)
                        }
                    }
                }
            }
        }
        .navigationTitle("trash_navigation_title")
        .toolbar {
            if !trashedNotes.isEmpty {
                ToolbarItem(placement: .primaryAction) {
                    Button(role: .destructive) {
                        showEmptyTrashConfirmation = true
                    } label: {
                        Label("empty_trash_button", systemImage: "trash.slash")
                    }
                    .help("empty_trash_button")
                }
            }
        }
        .confirmationDialog(
            "empty_trash_confirm_title",
            isPresented: $showEmptyTrashConfirmation,
            titleVisibility: .visible
        ) {
            Button("empty_trash_confirm_action", role: .destructive) {
                for note in trashedNotes {
                    modelContext.delete(note)
                }
            }
            Button("cancel_button", role: .cancel) { }
        } message: {
            Text("empty_trash_confirm_message")
        }
        .alert(
            "delete_permanently_confirm_title",
            isPresented: Binding(
                get: { noteToDelete != nil },
                set: { if !$0 { noteToDelete = nil } }
            )
        ) {
            Button("delete_permanently_confirm_action", role: .destructive) {
                if let note = noteToDelete, note.isUsable, note.isTrashed {
                    modelContext.delete(note)
                }
                noteToDelete = nil
            }
            Button("cancel_button", role: .cancel) { noteToDelete = nil }
        } message: {
            Text("delete_permanently_confirm_message")
        }
    }

    private func restoreButton(for note: Note) -> some View {
        Button {
            note.restoreFromTrash()
        } label: {
            Label("restore_note_button", systemImage: "arrow.uturn.backward")
        }
    }

    private func deleteButton(for note: Note) -> some View {
        Button(role: .destructive) {
            noteToDelete = note
        } label: {
            Label("delete_permanently_button", systemImage: "trash.fill")
        }
    }
}
