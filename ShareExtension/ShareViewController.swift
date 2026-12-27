import UIKit
import SwiftUI
import UniformTypeIdentifiers
import LinkPresentation

// MARK: - Share Action

enum ShareAction {
    case newNote
    case appendToNote(id: String)
}

// MARK: - Link Preview Card

struct LinkPreviewCard: UIViewRepresentable {
    let url: URL

    func makeUIView(context: Context) -> LPLinkView {
        let linkView = LPLinkView(url: url)
        let provider = LPMetadataProvider()
        context.coordinator.provider = provider
        // Weak from the outer closure on: capturing it strongly here would keep the link
        // view alive until the fetch finishes, making the inner weak capture pointless.
        provider.startFetchingMetadata(for: url) { [weak linkView] metadata, _ in
            guard let metadata else { return }
            DispatchQueue.main.async { [weak linkView] in
                linkView?.metadata = metadata
            }
        }
        return linkView
    }

    func updateUIView(_ uiView: LPLinkView, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator() }

    class Coordinator {
        var provider: LPMetadataProvider?
        deinit { provider?.cancel() }
    }
}

// MARK: - Share Picker View

struct SharePickerView: View {
    let sharedContent: String
    let existingNotes: [(id: String, title: String)]
    let onSave: (ShareAction, String) -> Void
    let onCancel: () -> Void

    @State private var additionalText: String = ""
    @State private var selectedNoteId: String? = nil
    @State private var showNotePicker: Bool = false

    private var sharedURL: URL? {
        guard let url = URL(string: sharedContent),
              let scheme = url.scheme,
              scheme.hasPrefix("http") else { return nil }
        return url
    }

    private var destinationTitle: String {
        if let id = selectedNoteId,
           let note = existingNotes.first(where: { $0.id == id }) {
            return note.title.isEmpty ? String(localized: "share_untitled_note") : note.title
        }
        return String(localized: "share_new_note_title")
    }

    private var destinationSubtitle: String {
        selectedNoteId != nil
            ? String(localized: "share_append_message")
            : String(localized: "share_new_note_message")
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    destinationSection
                    contentInputArea
                }
                .padding()
            }
        }
        .sheet(isPresented: $showNotePicker) {
            notePickerSheet
        }
    }

    private var headerBar: some View {
        HStack(spacing: 0) {
            Button(action: onCancel) {
                Image(systemName: "xmark")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.primary)
                    .frame(width: 30, height: 30)
                    .background(Color(.systemGray5))
                    .clipShape(Circle())
            }
            .accessibilityLabel(Text("share_cancel_button"))
            Spacer()
            Text(verbatim: "Simple Text Notes")
                .font(.headline)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
            Spacer()
            Button {
                let action: ShareAction = selectedNoteId.map { .appendToNote(id: $0) } ?? .newNote
                onSave(action, additionalText)
            } label: {
                Text("share_save_button")
                    .font(.headline)
                    .lineLimit(1)
                    .fixedSize()
                    .foregroundStyle(.black)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(Color.accentColor)
                    .clipShape(Capsule())
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 12)
    }

    private var destinationSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("share_save_to_label")
                .font(.caption)
                .fontWeight(.semibold)
                .foregroundStyle(.secondary)
                .padding(.leading, 4)

            Button {
                showNotePicker = true
            } label: {
                HStack {
                    Text(destinationTitle)
                        .foregroundStyle(.primary)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .padding()
                .background(Color(.secondarySystemBackground))
                .clipShape(RoundedRectangle(cornerRadius: 12))
            }

            Text(destinationSubtitle)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .padding(.leading, 4)
        }
    }

    private var contentInputArea: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .topLeading) {
                if additionalText.isEmpty {
                    Text("share_text_placeholder")
                        .font(.body)
                        .foregroundStyle(Color(.placeholderText))
                        .padding(.horizontal, 4)
                        .padding(.vertical, 8)
                }
                TextEditor(text: $additionalText)
                    .frame(minHeight: 72)
                    .scrollContentBackground(.hidden)
            }

            Divider()

            if let url = sharedURL {
                LinkPreviewCard(url: url)
                    .frame(maxWidth: .infinity)
                    .frame(height: 120)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
            } else {
                Text(sharedContent)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(6)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding()
        .background(Color(.secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private var notePickerSheet: some View {
        NavigationStack {
            List {
                Button {
                    selectedNoteId = nil
                    showNotePicker = false
                } label: {
                    HStack {
                        Text("share_new_note_title")
                            .foregroundStyle(.primary)
                        Spacer()
                        if selectedNoteId == nil {
                            Image(systemName: "checkmark")
                                .foregroundStyle(.tint)
                                .accessibilityHidden(true)
                        }
                    }
                }
                .accessibilityAddTraits(selectedNoteId == nil ? .isSelected : [])

                if !existingNotes.isEmpty {
                    Section("share_existing_notes_label") {
                        ForEach(existingNotes, id: \.id) { note in
                            Button {
                                selectedNoteId = note.id
                                showNotePicker = false
                            } label: {
                                HStack {
                                    Text(note.title.isEmpty ? String(localized: "share_untitled_note") : note.title)
                                        .foregroundStyle(.primary)
                                    Spacer()
                                    if selectedNoteId == note.id {
                                        Image(systemName: "checkmark")
                                            .foregroundStyle(.tint)
                                            .accessibilityHidden(true)
                                    }
                                }
                            }
                            .accessibilityAddTraits(selectedNoteId == note.id ? .isSelected : [])
                        }
                    }
                }
            }
            .navigationTitle("share_save_to_navigation_title")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("share_done_button") { showNotePicker = false }
                }
            }
        }
    }
}

// MARK: - ShareViewController

class ShareViewController: UIViewController {

    private let inbox = SharedInbox()
    private var hasStarted: Bool = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // Runs again when a full-screen cover closes, as the note picker is on an iPhone in
        // landscape. A second picker on top would hide the text typed so far.
        guard !hasStarted else { return }
        hasStarted = true
        handleSharedContent()
    }

    private func handleSharedContent() {
        guard let extensionItems = extensionContext?.inputItems as? [NSExtensionItem] else {
            complete()
            return
        }

        Task {
            var lines: [String] = []

            for item in extensionItems {
                var itemLines: [String] = []

                for provider in item.attachments ?? [] {
                    if let text = await Self.loadText(from: provider) {
                        itemLines.append(text)
                    }
                }

                // Most share sources put the same text in both an attachment and
                // attributedContentText — only use the latter as a fallback, or the
                // note ends up with the shared text twice.
                if itemLines.isEmpty, let text = item.attributedContentText?.string, !text.isEmpty {
                    itemLines.append(text)
                }

                lines.append(contentsOf: itemLines)
            }

            let content = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)

            await MainActor.run {
                if content.isEmpty {
                    showCannotSave { [weak self] in self?.complete() }
                } else {
                    presentPicker(for: content)
                }
            }
        }
    }

    /// Types tried in order.
    private static let supportedTypes: [UTType] = [.plainText, .rtf, .url]

    private static func loadText(from provider: NSItemProvider) async -> String? {
        for type in supportedTypes where provider.hasItemConformingToTypeIdentifier(type.identifier) {
            let item = try? await provider.loadItem(forTypeIdentifier: type.identifier)
            if let text = SharedText.text(from: item, type: type) {
                return text
            }
        }
        return nil
    }

    /// Says that nothing can be saved, instead of closing without a word.
    private func showCannotSave(then completion: (() -> Void)? = nil) {
        let alert = UIAlertController(
            title: String(localized: "share_unsupported_title"),
            message: String(localized: "share_unsupported_message"),
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: String(localized: "share_done_button"), style: .default) { _ in
            completion?()
        })
        present(alert, animated: true)
    }

    private func presentPicker(for content: String) {
        let existingNotes = inbox.publishedNotes()

        let hostingController = UIHostingController(
            rootView: SharePickerView(
                sharedContent: content,
                existingNotes: existingNotes,
                onSave: { [weak self] action, additionalText in
                    guard let self else { return }
                    if self.saveNote(content: content, additionalText: additionalText, action: action) {
                        self.complete()
                    } else {
                        self.showCannotSave()
                    }
                },
                onCancel: { [weak self] in
                    self?.complete()
                }
            )
        )

        addChild(hostingController)
        hostingController.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(hostingController.view)
        NSLayoutConstraint.activate([
            hostingController.view.topAnchor.constraint(equalTo: view.topAnchor),
            hostingController.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            hostingController.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            hostingController.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        hostingController.didMove(toParent: self)
    }

    /// Returns false if the text is too large to hand over.
    private func saveNote(content: String, additionalText: String, action: ShareAction) -> Bool {
        let trimmed = additionalText.trimmingCharacters(in: .whitespacesAndNewlines)
        let combined = trimmed.isEmpty ? content : trimmed + "\n\n" + content
        let noteID: String?
        switch action {
        case .newNote:               noteID = nil
        case .appendToNote(let id):  noteID = id
        }
        guard inbox.add(content: combined, appendingTo: noteID) else { return false }
        SharedInbox.postChange()
        return true
    }

    private func complete() {
        extensionContext?.completeRequest(returningItems: nil)
    }
}
