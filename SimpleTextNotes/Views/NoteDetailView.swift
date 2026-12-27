import SwiftUI
import SwiftData
import UniformTypeIdentifiers
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

struct NoteDetailView: View {
    let note: Note
    @Binding var selectedNote: Note?
    @Environment(\.undoManager) private var undoManager
    @Environment(AppModel.self) private var appModel
    @Environment(NoteAssistant.self) private var assistant
    @State private var showPasteConfirmation: Bool = false
    @State private var showAINoContent: Bool = false
    @State private var showDeleteConfirmation: Bool = false
    // Read so the AI button's help updates when consent changes in Settings.
    @AppStorage(PrivateCloudComputeConsent.storageKey) private var pccConsent: PrivateCloudComputeConsent = .undecided
    /// Takes the user's edits and debounces the `updatedAt` write. A reference that announces
    /// no changes of its own, so typing doesn't invalidate this view.
    @State private var session: NoteEditSession
    @State private var exportDocument: NoteTextDocument?
    @State private var showExporter: Bool = false
    @State private var exportError: String?
    #if canImport(UIKit) && !targetEnvironment(macCatalyst)
    @State private var shareSheetAnchor = ShareSheetAnchor()
    #endif
    @AppStorage("editorFontName") private var editorFontName: String = "system"
    @AppStorage("editorFontSize") private var editorFontSize: Double = 16.0

    // @ScaledMetric props so each base size scales with the system Dynamic Type setting
    @ScaledMetric(relativeTo: .body) private var scaledSmall: CGFloat = 14
    @ScaledMetric(relativeTo: .body) private var scaledMedium: CGFloat = 16
    @ScaledMetric(relativeTo: .body) private var scaledLarge: CGFloat = 18
    @ScaledMetric(relativeTo: .body) private var scaledExtraLarge: CGFloat = 20

    init(note: Note, selectedNote: Binding<Note?>) {
        self.note = note
        self._selectedNote = selectedNote
        self._session = State(initialValue: NoteEditSession(note: note))
    }

    private var effectiveFontSize: CGFloat {
        switch editorFontSize {
        case 14.0: return scaledSmall
        case 18.0: return scaledLarge
        case 20.0: return scaledExtraLarge
        default:   return scaledMedium
        }
    }

    private var editorFont: Font {
        switch editorFontName {
        case "monospaced": return .system(size: effectiveFontSize, design: .monospaced)
        case "serif":      return .system(size: effectiveFontSize, design: .serif)
        default:           return .system(size: effectiveFontSize)
        }
    }

    /// AI requests from this note go to Private Cloud Compute (consented and available).
    private var usesPrivateCloudCompute: Bool {
        pccConsent == .granted && SimpleTextNotesAI.isPrivateCloudComputeSupported
    }

    // The view is built in stages (editor → toolbar and lifecycle → export and print →
    // alerts) because one long modifier chain is too much for the Swift type checker.
    var body: some View {
        editorWithExport
            .alert("ai_no_content_title", isPresented: $showAINoContent) {
                Button("ok_button", role: .cancel) { }
            } message: {
                Text("ai_no_content_message")
            }
            .alert("ai_generation_failed_title", isPresented: aiErrorIsPresented) {
                aiErrorActions
            } message: {
                aiErrorMessage
            }
            .alert("ai_pcc_quota_title", isPresented: quotaNoticeIsPresented) {
                pccQuotaNoticeActions
            } message: {
                Text("ai_pcc_quota_fallback_message")
            }
            .alert("delete_note_alert_title", isPresented: $showDeleteConfirmation) {
                Button("move_to_trash_button", role: .destructive) {
                    moveToTrash()
                }
                Button("cancel_button", role: .cancel) { }
            } message: {
                Text("delete_note_alert_message")
            }
            .alert("paste_from_clipboard_alert_title", isPresented: $showPasteConfirmation) {
                Button("paste_alert_action", role: .destructive) {
                    pasteFromClipboard()
                }
                Button("cancel_button", role: .cancel) { }
            } message: {
                Text("paste_clipboard_message")
            }
    }

    // MARK: - Editor

    private var editor: some View {
        // Bindings into the session, not the note: only what the user types goes through its
        // setters, so a change arriving from iCloud isn't taken for an edit made here.
        let edited = Bindable(session)
        return VStack(spacing: 0) {
            TextField("note_title_placeholder", text: edited.title)
                .font(.title2.bold())
                .textFieldStyle(.plain)
                .padding()

            Divider()

            TextEditor(text: edited.content)
                .font(editorFont)
                .accessibilityLabel(Text("note_content_label"))
                .padding(.horizontal, 12)
                .padding(.vertical, 8)

            Divider()

            // Only the footer observes `note.content`, so typing and recounting re-render the
            // footer alone, never this view and its `TextEditor` (which made large notes jump).
            NoteEditorFooter(note: note)
        }
    }

    private var navigationTitleText: String {
        note.title.isEmpty ? String(localized: "untitled_note") : note.title
    }

    private var editorWithToolbar: some View {
        editor
            .navigationTitle(navigationTitleText)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .onAppear { editorDidAppear() }
            .onDisappear { editorDidDisappear() }
            .toolbar { toolbarContent }
            #if canImport(UIKit) && !targetEnvironment(macCatalyst)
            // The view the share sheet is presented from (see `presentShareSheet()`).
            .background { ShareSheetAnchorView(anchor: shareSheetAnchor) }
            #endif
    }

    private func editorDidAppear() {
        session.onCommit = { [weak appModel] in appModel?.notesListDidChange() }
        assistant.editorOpened(session.noteID)
    }

    /// Flush pending work and, if the note has no title, start generating one. The note may
    /// be in the trash or gone by now, so this uses the session's copy of its id.
    private func editorDidDisappear() {
        session.commit()
        // Undo would now change a note that isn't on screen. The undo manager also doesn't
        // keep the note alive, and would crash once it is gone.
        undoManager?.removeAllActions(withTarget: note)
        assistant.editorClosed(session.noteID)
    }

    private func moveToTrash() {
        selectedNote = nil
        guard note.isUsable else { return }
        note.moveToTrash()
        assistant.noteTrashed(session.noteID)
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            pinButton

            shareButton

            aiButton

            // Copy
            Button {
                copyToClipboard()
            } label: {
                Label("copy_button", systemImage: "doc.on.doc")
            }
            .help("copy_button")
            .keyboardShortcut("c", modifiers: [.command, .shift])

            // Paste
            Button {
                showPasteConfirmation = true
            } label: {
                Label("paste_button", systemImage: "doc.on.clipboard")
            }
            .help("paste_button")
            .keyboardShortcut("v", modifiers: [.command, .shift])

            // Delete
            Button(role: .destructive) {
                showDeleteConfirmation = true
            } label: {
                Label("delete_button", systemImage: "trash")
            }
            .help("delete_button")
            .keyboardShortcut(.delete, modifiers: .command)
        }
    }

    private var pinButton: some View {
        let titleKey: LocalizedStringKey = note.isPinned ? "unpin_note_button" : "pin_note_button"
        let systemImage: String = note.isPinned ? "pin.slash.fill" : "pin"
        return Button {
            note.isPinned.toggle()
        } label: {
            Label(titleKey, systemImage: systemImage)
        }
        .help(titleKey)
        .keyboardShortcut("p", modifiers: [.command, .shift])
    }

    @ViewBuilder
    private var aiButton: some View {
        if SimpleTextNotesAI.isAvailable {
            if assistant.isImproving(session.noteID) {
                ProgressView()
                    .accessibilityLabel(Text("ai_button"))
            } else {
                Button {
                    improveWithAI()
                } label: {
                    Label("ai_button", systemImage: "sparkles")
                }
                .help(aiButtonHelp)
            }
        }
    }

    private var aiButtonHelp: LocalizedStringKey {
        usesPrivateCloudCompute ? "ai_improve_pcc_help" : "ai_improve_help"
    }

    private func improveWithAI() {
        let content = note.content.trimmingCharacters(in: .whitespacesAndNewlines)
        if content.isEmpty {
            showAINoContent = true
        } else {
            assistant.improve(session.noteID, undoManager: undoManager)
        }
    }

    // MARK: - Export and print wiring

    /// Print for the menu bar, or nil (menu item disabled) where printing isn't available.
    private var printAction: (@MainActor () -> Void)? {
        guard Self.isPrintingAvailable else { return nil }
        return { printNote() }
    }

    private var exportAction: @MainActor () -> Void {
        { exportNote() }
    }

    private var editorWithExport: some View {
        editorWithToolbar
            // Menu bar: File ▸ Export as Text… and File ▸ Print… (see `NoteCommands`).
            .focusedSceneValue(\.exportNoteAction, exportAction)
            .focusedSceneValue(\.printNoteAction, printAction)
            .fileExporter(
                isPresented: $showExporter,
                document: exportDocument,
                contentType: .plainText,
                defaultFilename: exportFilename,
                onCompletion: handleExportResult
            )
            .alert("export_failed_title", isPresented: exportErrorIsPresented) {
                Button("ok_button", role: .cancel) { }
            } message: {
                Text(exportError ?? "")
            }
    }

    private func handleExportResult(_ result: Result<URL, Error>) {
        exportDocument = nil
        guard case .failure(let error) = result else { return }
        if (error as? CocoaError)?.code == .userCancelled { return }
        exportError = error.localizedDescription
    }

    // MARK: - Alert helpers

    private var exportErrorIsPresented: Binding<Bool> {
        Binding(
            get: { exportError != nil },
            set: { if !$0 { exportError = nil } }
        )
    }

    private var aiNotice: NoteAssistant.Notice? {
        assistant.notices[session.noteID]
    }

    private var aiErrorIsPresented: Binding<Bool> {
        Binding(
            get: { if case .failed = aiNotice { true } else { false } },
            set: { if !$0 { assistant.dismissNotice(for: session.noteID) } }
        )
    }

    private var quotaNoticeIsPresented: Binding<Bool> {
        Binding(
            get: { aiNotice == .answeredOnDevice },
            set: { if !$0 { assistant.dismissNotice(for: session.noteID) } }
        )
    }

    @ViewBuilder
    private var aiErrorActions: some View {
        if case .failed(_, true) = aiNotice, SimpleTextNotesAI.canShowQuotaLimitIncreaseOptions {
            Button("ai_pcc_quota_options_button") { SimpleTextNotesAI.showQuotaLimitIncreaseOptions() }
        }
        Button("ok_button", role: .cancel) { }
    }

    @ViewBuilder
    private var aiErrorMessage: some View {
        if case .failed(let message, _) = aiNotice { Text(message) } else { Text("ai_generation_failed_message") }
    }

    @ViewBuilder
    private var pccQuotaNoticeActions: some View {
        if SimpleTextNotesAI.canShowQuotaLimitIncreaseOptions {
            Button("ai_pcc_quota_options_button") { SimpleTextNotesAI.showQuotaLimitIncreaseOptions() }
        }
        Button("ok_button", role: .cancel) { }
    }

    // MARK: - Print and export

    /// Share. On iPhone and iPad it opens the UIKit share sheet, which also offers Print and
    /// Save to Files, so the toolbar needs no buttons of its own for them. Mac Catalyst keeps
    /// `ShareLink`: its share menu has neither, and File ▸ Print… / Export as Text… cover both.
    @ViewBuilder
    private var shareButton: some View {
        #if canImport(UIKit) && !targetEnvironment(macCatalyst)
        Button {
            presentShareSheet()
        } label: {
            Label("share_button", systemImage: "square.and.arrow.up")
        }
        .help("share_button")
        .keyboardShortcut("s", modifiers: [.command, .shift])
        #else
        // Its own view, so only it re-renders as `shareText` changes while the user types.
        NoteShareLink(note: note)
        #endif
    }

    #if canImport(UIKit) && !targetEnvironment(macCatalyst)
    /// `ShareLink` can only share `Transferable` items, and plain text isn't printable, so its
    /// sheet has no Print. Sharing a print formatter next to the text adds Print, formatted
    /// exactly like `printNote()`; every other activity ignores the formatter.
    private func presentShareSheet() {
        var items: [Any] = [NoteShareItem(text: shareText, subject: note.title, filename: exportFilename)]
        if Self.isPrintingAvailable {
            items.append(makePrintInfo())
            items.append(makePrintFormatter())
        }
        shareSheetAnchor.present(activityItems: items)
    }
    #endif

    /// Saves `shareText` (the same title + content as Copy and Share) as a UTF-8 .txt file.
    private func exportNote() {
        exportDocument = NoteTextDocument(text: shareText)
        showExporter = true
    }

    /// The note title, made safe for a file name; "Untitled" if there is none.
    private var exportFilename: String {
        NoteFile.name(forTitle: note.title, fallback: String(localized: "untitled_note"))
    }

    private static var isPrintingAvailable: Bool {
        #if canImport(UIKit)
        UIPrintInteractionController.isPrintingAvailable
        #else
        true
        #endif
    }

    /// Prints `shareText` with the system print panel: the title in bold, then the content,
    /// in the editor's font style. Always black text, so dark mode doesn't print white.
    private func printNote() {
        #if canImport(UIKit)
        let controller = UIPrintInteractionController.shared
        controller.printInfo = makePrintInfo()
        controller.printFormatter = makePrintFormatter()
        _ = controller.present(animated: true, completionHandler: nil)
        #elseif canImport(AppKit)
        let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 468, height: 648))
        textView.string = shareText
        NSPrintOperation(view: textView).run()
        #endif
    }

    #if canImport(UIKit)
    private static let printBodySize: CGFloat = 12
    private static let printTitleSize: CGFloat = 16
    private static let printPageInset: CGFloat = 72

    private func makePrintInfo() -> UIPrintInfo {
        let printInfo = UIPrintInfo(dictionary: nil)
        printInfo.outputType = .general
        printInfo.jobName = navigationTitleText
        return printInfo
    }

    /// A new formatter each time: a print formatter can only belong to one print job.
    private func makePrintFormatter() -> UISimpleTextPrintFormatter {
        let formatter = UISimpleTextPrintFormatter(attributedText: printableText)
        let inset = Self.printPageInset
        formatter.perPageContentInsets = UIEdgeInsets(top: inset, left: inset, bottom: inset, right: inset)
        return formatter
    }

    private var printableText: NSAttributedString {
        let text = NSMutableAttributedString()
        if !note.title.isEmpty {
            text.append(NSAttributedString(string: note.title + (note.content.isEmpty ? "" : "\n\n"), attributes: [
                .font: printFont(size: Self.printTitleSize, weight: .bold),
                .foregroundColor: UIColor.black,
            ]))
        }
        text.append(NSAttributedString(string: note.content, attributes: [
            .font: printFont(size: Self.printBodySize, weight: .regular),
            .foregroundColor: UIColor.black,
        ]))
        return text
    }

    /// The editor's font style (system / monospaced / serif) at a fixed print size:
    /// paper doesn't follow Dynamic Type.
    private func printFont(size: CGFloat, weight: UIFont.Weight) -> UIFont {
        let base = UIFont.systemFont(ofSize: size, weight: weight)
        let design: UIFontDescriptor.SystemDesign
        switch editorFontName {
        case "monospaced": design = .monospaced
        case "serif":      design = .serif
        default:           design = .default
        }
        guard let descriptor = base.fontDescriptor.withDesign(design) else { return base }
        return UIFont(descriptor: descriptor, size: size)
    }
    #endif

    // MARK: - Clipboard

    private var shareText: String {
        Self.shareText(title: note.title, content: note.content)
    }

    /// Title, blank line, content — the text Copy, Share, Print and Export all use.
    fileprivate static func shareText(title: String, content: String) -> String {
        if title.isEmpty { return content }
        if content.isEmpty { return title }
        return "\(title)\n\n\(content)"
    }

    private func copyToClipboard() {
        let text = shareText
        #if canImport(UIKit)
        UIPasteboard.general.string = text
        #elseif canImport(AppKit)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #endif
    }

    private func pasteFromClipboard() {
        let clipboard: String?
        #if canImport(UIKit)
        clipboard = UIPasteboard.general.string
        #elseif canImport(AppKit)
        clipboard = NSPasteboard.general.string(forType: .string)
        #endif
        guard let text = clipboard, !text.isEmpty else { return }
        NoteTextInsertion.append(text, to: note, undoManager: undoManager,
                                 actionName: String(localized: "paste_button"))
    }
}

// MARK: - NoteEditorFooter

/// The Private Cloud Compute note and the word / character counts below the editor.
///
/// It is the only part of the editor that observes `note.content`: typing re-renders this
/// small view, not `NoteDetailView` with its `TextEditor`, toolbar and menu commands.
private struct NoteEditorFooter: View {
    let note: Note

    // Read so the PCC note appears and disappears when consent changes in Settings.
    @AppStorage(PrivateCloudComputeConsent.storageKey) private var pccConsent: PrivateCloudComputeConsent = .undecided
    /// Nil until the first count finishes.
    @State private var textCounts: NoteTextCounts?
    @State private var countTask: Task<Void, Never>?

    private static let countDebounceInterval: Duration = .milliseconds(500)

    var body: some View {
        HStack {
            if pccConsent == .granted && SimpleTextNotesAI.isPrivateCloudComputeSupported {
                privateCloudComputeNote
            }
            Spacer()
            Text(wordCountText)
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .layoutPriority(1)
                // Keep the footer's height while the first count runs, without flashing "0 words".
                .opacity(textCounts == nil ? 0 : 1)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .onChange(of: note.content) {
            scheduleCountUpdate(after: Self.countDebounceInterval)
        }
        .task { scheduleCountUpdate(after: nil) }
        .onDisappear {
            countTask?.cancel()
            countTask = nil
        }
    }

    /// Says where AI requests go, like the note next to HoroDrift's Analyze button.
    private var privateCloudComputeNote: some View {
        Label("ai_pcc_footer_label", systemImage: "lock.icloud")
            .font(.caption2)
            .foregroundStyle(.tertiary)
            .lineLimit(1)
            .help("ai_pcc_privacy_message")
            .accessibilityHint(Text("ai_pcc_privacy_message"))
    }

    private var wordCountText: String {
        let words: Int = textCounts?.words ?? 0
        let characters: Int = textCounts?.characters ?? 0
        return PluralText.wordCount(words: words, characters: characters)
    }

    /// Recount once typing pauses. Counting walks the whole note, so it runs off the main
    /// actor and never inside `body`; a newer edit cancels the pending or running count.
    private func scheduleCountUpdate(after delay: Duration?) {
        countTask?.cancel()
        countTask = Task { @MainActor in
            if let delay {
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled else { return }
            }
            guard note.isUsable else { return }
            let text = note.content
            guard let counts = await NoteTextCounts.count(text), !Task.isCancelled else { return }
            textCounts = counts
        }
    }
}

// MARK: - NoteShareLink

/// Mac Catalyst's Share button. `ShareLink` needs the text up front, so whatever builds it
/// observes `note.content`; keeping that here keeps typing from re-rendering the editor.
private struct NoteShareLink: View {
    let note: Note

    var body: some View {
        ShareLink(item: NoteDetailView.shareText(title: note.title, content: note.content)) {
            Label("share_button", systemImage: "square.and.arrow.up")
        }
        .help("share_button")
        .keyboardShortcut("s", modifiers: [.command, .shift])
    }
}

// MARK: - NoteTextCounts

/// Word and character counts of a note, as shown in the editor footer.
private struct NoteTextCounts: Equatable, Sendable {
    let words: Int
    let characters: Int

    /// How many characters to count between cancellation checks.
    private static let cancellationCheckInterval = 16_384

    /// Counts in a single pass without allocating per word. A word is a run of characters
    /// that are not whitespace or newlines (`Character.isWhitespace` covers both).
    /// Returns nil if the calling task was cancelled part-way.
    ///
    /// `@concurrent` keeps it on the global executor, off the main actor, even if the target
    /// later turns on main-actor default isolation or `NonisolatedNonsendingByDefault`.
    @concurrent
    static func count(_ text: String) async -> NoteTextCounts? {
        var words = 0
        var characters = 0
        var isInWord = false
        for character in text {
            characters += 1
            if character.isWhitespace {
                isInWord = false
            } else if !isInWord {
                isInWord = true
                words += 1
            }
            if characters % cancellationCheckInterval == 0, Task.isCancelled {
                return nil
            }
        }
        return NoteTextCounts(words: words, characters: characters)
    }
}

#if canImport(UIKit) && !targetEnvironment(macCatalyst)

// MARK: - Share sheet

/// Holds the UIView the share sheet is presented from. A plain reference box, not
/// `@Observable`: nothing on screen depends on it.
@MainActor
private final class ShareSheetAnchor {
    weak var view: UIView?

    /// Presents the share sheet over whatever the window currently shows. On iPad it opens
    /// as a popover centered over the note, without an arrow: SwiftUI doesn't expose the
    /// toolbar button's frame, and an arrow pointing at the wrong button looks broken.
    func present(activityItems: [Any]) {
        guard let view, let presenter = Self.topViewController(of: view.window) else { return }
        let controller = UIActivityViewController(activityItems: activityItems, applicationActivities: nil)
        controller.completionWithItemsHandler = { _, _, _, _ in
            for case let item as NoteShareItem in activityItems {
                item.removeTemporaryFile()
            }
        }
        if let popover = controller.popoverPresentationController {
            popover.sourceView = view
            popover.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 0, height: 0)
            popover.permittedArrowDirections = []
        }
        presenter.present(controller, animated: true)
    }

    private static func topViewController(of window: UIWindow?) -> UIViewController? {
        var controller = window?.rootViewController
        while let presented = controller?.presentedViewController, !presented.isBeingDismissed {
            controller = presented
        }
        return controller
    }
}

/// An invisible view behind the note that registers itself with a `ShareSheetAnchor`.
private struct ShareSheetAnchorView: UIViewRepresentable {
    let anchor: ShareSheetAnchor

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        anchor.view = view
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        anchor.view = uiView
    }
}

/// The note's text for the share sheet. Every activity gets plain text, as with `ShareLink`,
/// except Save to Files, which gets a .txt file named after the note (otherwise iOS names
/// the file generically). Mail also gets the title as its subject.
private final class NoteShareItem: NSObject, UIActivityItemSource {
    /// The system's Save to Files activity; it has no public constant.
    private static let saveToFilesActivity = UIActivity.ActivityType("com.apple.DocumentManagerUICore.SaveToFiles")

    private let text: String
    private let subject: String
    private let filename: String

    init(text: String, subject: String, filename: String) {
        self.text = text
        self.subject = subject
        self.filename = filename
    }

    func activityViewControllerPlaceholderItem(_ activityViewController: UIActivityViewController) -> Any {
        text
    }

    func activityViewController(_ activityViewController: UIActivityViewController,
                                itemForActivityType activityType: UIActivity.ActivityType?) -> Any? {
        if activityType == Self.saveToFilesActivity, let fileURL = writeTemporaryFile() {
            return fileURL
        }
        return text
    }

    func activityViewController(_ activityViewController: UIActivityViewController,
                                subjectForActivityType activityType: UIActivity.ActivityType?) -> String {
        subject
    }

    /// The file handed to Save to Files, if that was chosen.
    private var temporaryFile: URL?

    /// Falls back to plain text (a generically named file) if the file can't be written.
    private func writeTemporaryFile() -> URL? {
        if let temporaryFile { return temporaryFile }
        temporaryFile = NoteFile.writeTemporary(text: text, name: filename)
        return temporaryFile
    }

    private static let temporaryFileLifetime: Duration = .seconds(60)

    /// Deletes the file, with some delay in case the system is still copying it. Whatever is
    /// left when the app quits is removed at the next launch.
    func removeTemporaryFile() {
        guard let file = temporaryFile else { return }
        temporaryFile = nil
        Task {
            try? await Task.sleep(for: Self.temporaryFileLifetime)
            NoteFile.removeTemporary(file)
        }
    }
}

#endif

// MARK: - NoteTextDocument

/// A note as a plain-text file, for `fileExporter`.
private struct NoteTextDocument: FileDocument, Sendable {
    static let readableContentTypes: [UTType] = [.plainText]

    let text: String

    init(text: String) {
        self.text = text
    }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents,
              let text = String(data: data, encoding: .utf8) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        self.text = text
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(text.utf8))
    }
}
