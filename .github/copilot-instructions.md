# GitHub Copilot Instructions — Simple Text Notes

## Project Overview

**Simple Text Notes** is a lightweight, cross-platform note-taking app for iOS, iPadOS, and macOS. It is built entirely with native Apple frameworks and has no external dependencies. The built app is `Simple Text Notes.app` (`PRODUCT_NAME`); its executable and module are `SimpleTextNotes`.

## Tech Stack

- **Language:** Swift 5.9+
- **UI Framework:** SwiftUI (declarative)
- **Data Persistence:** SwiftData (`@Model`, `@Query`, `ModelContainer`, `ModelContext`)
- **Cloud Sync:** CloudKit via iCloud (configured through entitlements)
- **Testing:** XCTest
- **Minimum Deployment:** iOS 26.0 for the app, share extension and unit tests (Mac Catalyst); building needs Xcode 27
- **Architecture:** arm64 only

## Architecture

SwiftUI with `@Observable` objects. Work that must happen once for the whole app lives in `AppModel`; every window has its own `ContentView`:

```
SimpleTextNotesApp (@main), owns AppModel
  ├─ AppModel — ModelContainer (SwiftData + CloudKit), CloudKitSyncMonitor, shared-notes import,
  │             trash purge, notes list for the share extension, TitleGenerationState, NoteAssistant
  └─ RootView (one per window)
       ├─ DatabaseErrorView — retry when the database can't be opened
       └─ ContentView (NavigationSplitView)
             ├─ NoteListView   — @Query, search/filter/sort, swipe-to-delete, pin, trash toolbar, sync indicator
             ├─ NoteDetailView — edit title/content, clipboard, share, delete, pin, AI button, word count
             └─ TrashView      — sheet with NavigationStack; soft-deleted notes readable; restore / delete
```

- `@Model` — marks `Note` as a SwiftData persistent class
- `@Query` — fetches and observes notes reactively in `NoteListView`
- `@Bindable` — two-way binding; `NoteDetailView` binds to a `NoteEditSession`, not to the `Note`
- `@Binding` — passes state between parent and child views
- `@Observable` — used by `SimpleTextNotesAI`, `NoteAssistant`, `TitleGenerationState`, `CloudKitSyncMonitor` and `AppModel` for reactive state

## Project File Structure

```
Shared/                        # Compiled into the app AND the share extension
├── SharedInbox.swift          # App-group UserDefaults: pending entries, notes list, lock, notification
└── SharedText.swift           # Reads text from share attachments
SimpleTextNotes/
├── SimpleTextNotesApp.swift   # @main, RootView, DatabaseErrorView, menu commands
├── AppModel.swift             # App-wide work, once for all windows
├── ContentView.swift          # NavigationSplitView, selectedNote state, consent question
├── CloudKitSyncMonitor.swift  # Sync events and state
├── Models/                    # Note (the only @Model), TrashPurge, SharedNotesImporter, NoteEditSession,
│                              # NoteTextInsertion, NoteListOrder, NoteFile, PluralText
├── AI/                        # SimpleTextNotesAI (models, consent), NoteAssistant (requests and state),
│                              # NoteTitle (prompt, clean-up), TitleGenerationState (tasks)
└── Views/                     # NoteListView, NoteDetailView, TrashView, SettingsView
ShareExtension/                # Share sheet UI, own translations
SimpleTextNotesTests/          # NoteTests, note logic, shared inbox, AI with fake models, translations
```

Only `ShareExtension/` picks up new files by itself. A new Swift file anywhere else must be added to `project.pbxproj` by hand (file reference, build file, group, Sources phase), in `Shared/` for both targets.

In `NoteDetailView` only the private `NoteEditorFooter` (and the Mac's share link) observes `note.content`, so typing never re-renders the `TextEditor`. Keep it that way: don't read `note.content` in the view's `body`.

## Coding Conventions

### Naming
- **Types** (structs, classes, enums): `PascalCase` — e.g., `NoteDetailView`, `NoteListView`
- **Variables and properties**: `camelCase` — e.g., `selectedNote`, `shownNotes`, `updatedAt`
- **Private members**: marked with `private` keyword
- **File names**: match the primary type they contain, using `PascalCase`

### SwiftUI Patterns
- Use `@State` for local view state
- Use `@Binding` for state passed in from a parent
- Use `@Bindable` for two-way binding to a SwiftData `@Model` object
- Use `@Query` for fetching and observing SwiftData results
- Use `@Environment(\.modelContext)` to access the data context for insert/delete
- Use `@Environment(\.undoManager)` to register undos for programmatic content changes
- Use `@ScaledMetric(relativeTo:)` for font sizes that respect Dynamic Type
- Prefer computed properties for derived values (e.g., `shownNotes`)
- Use `.searchable()` modifier with a `searchText` state variable for search
- Use `ContentUnavailableView` for empty or unselected states
- Use `ShareLink` for sharing (the note toolbar's Share off Catalyst is the exception: it uses `UIActivityViewController` so the sheet can offer Print)

### SwiftData Patterns
- Define models with the `@Model` macro on a `class` (not `struct`)
- All model properties should have default values
- Access `ModelContext` via `@Environment(\.modelContext)`
- Use `modelContext.insert()` to add and `modelContext.delete()` to remove objects
- SwiftData auto-saves. Call `save()` only in `SharedNotesImporter` and `TrashPurge`, where something irreversible depends on the note being on disk
- Use `FetchDescriptor(predicate:)` (not `filter:`) when constructing descriptors for imperative fetches
- After any `await`, look the note up again with `context.activeNote(id:)`; without an `await`, check `note.isUsable`. Reading a deleted note can crash

### Platform-Specific Code
- Use conditional compilation for platform differences:
  ```swift
  #if canImport(UIKit)
      // iOS / iPadOS code
  #elseif canImport(AppKit)
      // macOS code
  #endif
  ```

### Style
- Declarative SwiftUI — avoid imperative patterns when a declarative equivalent exists
- Keep view bodies concise; extract reusable UI into subviews or helper methods
- Use trailing closure syntax for SwiftUI modifiers and view builders
- Use `if let` binding for optional unwrapping in view bodies
- Use `static` properties for shared formatters (e.g., `DateFormatter`)

## Data Model

```swift
@Model
class Note {
    var id: UUID = UUID()
    var title: String = ""
    var content: String = ""
    var createdAt: Date = Date()
    var updatedAt: Date = Date()
    var deletedAt: Date? = nil
    var isPinned: Bool = false
    var isTrashed: Bool = false   // mirrors deletedAt != nil

    static let trashRetentionDays: Int = 30
}
```

- Title and content default to empty strings (not optional)
- `updatedAt` changes only when the user (or an action they started) modifies the note, never because iCloud delivered a change: the editor's bindings go through `NoteEditSession`, don't use `onChange` of the title or text for it
- No property may be renamed, removed or retyped; a new one needs a default value and a deployed CloudKit schema
- Notes are sorted by the user's chosen sort option (Last Modified / Created Date / Title) with pinned notes always first
- `deletedAt` and `isTrashed` always change together: use `moveToTrash()` / `restoreFromTrash()`
- `isPinned` controls whether a note appears at the top of the list regardless of sort order
- `trashRetentionDays` (30) drives the UI countdown; the purge waits another `TrashPurge.graceDays` (7)
- `NoteListView` queries only active notes: `@Query(filter: #Predicate { $0.isTrashed == false })`

## Navigation & Selection

- `ContentView` holds `@State private var selectedNote: Note?` (direct model reference, no UUID lookup)
- `NoteListView` receives `@Binding var selectedNote: Note?` and uses `List(selection: $selectedNote)` with `NavigationLink(value: note)`
- When a note is moved to trash or deleted, `selectedNote` is explicitly set to `nil`
- `NoteListView` uses `.onChange(of: notes)` to clear `selectedNote` if it is no longer in the active notes array (e.g., deleted from another device via CloudKit)
- `TrashView` navigates by note id and leaves the detail page when the note is gone

## Apple Intelligence (AI)

The app integrates Apple Intelligence via `FoundationModels` (iOS 26 / macOS 26+). All AI code is gated behind `#if canImport(FoundationModels)` and `#available(iOS 26.0, macOS 26.0, *)` so the app remains fully functional on devices without Apple Intelligence.

- **`SimpleTextNotesAI`** — `@Observable` class, one instance owned by `NoteAssistant`; the models behind it are `NoteLanguageModel`s that tests replace:
  - `isAvailable: Bool` — static guard checked before rendering any AI UI
  - `respond(to:instructions:)` — runs a prompt and returns the trimmed text; sessions are built privately inside this class
  - Private Cloud Compute (iOS 27+): `respond` uses `PrivateCloudComputeLanguageModel` only when the user consented (`@AppStorage("aiPrivateCloudComputeConsent")`, `PrivateCloudComputeConsent` = `undecided`/`granted`/`denied`) and `isPrivateCloudComputeSupported`; otherwise, or when a PCC request fails, it falls back to the on-device model if that is ready. `isAvailable` is true when either path works (`isOnDeviceModelAvailable` or consented PCC). On `PrivateCloudComputeLanguageModel.Error.quotaLimitReached`, `respond` calls its `onQuotaLimitReached` callback; the sparkles button then shows a notice or error with a "Show Options" button (`showQuotaLimitIncreaseOptions()`). While PCC is in use, the editor footer shows a "AI via Private Cloud Compute" note. `ContentView` asks once via an alert while consent is `undecided`; `SettingsView` has a toggle to change it. Requires the `com.apple.developer.private-cloud-compute` entitlement in both entitlements files.
  - `wrap(_:)` — normalizes errors into `SimpleTextNotesAIError` (`.modelUnavailable` / `.noteTooLong` / `.generationFailed`)
- **`NoteAssistant`** — injected via the environment; runs auto-titles and sparkles requests and keeps their progress and errors by note id, so they survive closing the editor. Call `noteTrashed(_:)` when a note goes to the trash
- **`TitleGenerationState`** — stores the in-progress IDs (for the animated dots indicator) **and** the `Task` objects. Use `start(for:showIndicator:operation:)` / `cancelTask(for:)`
- **AI button in `NoteDetailView`** — only rendered when `SimpleTextNotesAI.isAvailable`; calls `improve(_:undoManager:)`; shows an informational alert if content is empty, and an error alert on failure
- **Auto title generation** — `generateTitleIfNeeded(for:showIndicator:)` when the editor closes on an untitled note and after a share; never for trashed notes. The title is in the note's language, cut at a word (`NoteTitle`)

### Conditional compilation pattern for FoundationModels

```swift
#if canImport(FoundationModels)
import FoundationModels
#endif

// ...

#if canImport(FoundationModels)
if #available(iOS 26.0, macOS 26.0, *) {
    // AI code
}
#endif
```

## Trash / Soft-Delete

Notes are soft-deleted (`moveToTrash()`) rather than removed from the store immediately.

- **Move to trash** — `note.moveToTrash()`; the note disappears from `NoteListView` immediately
- **`TrashView`** — accessible via a toolbar button in `NoteListView`; lists trashed notes, most recently deleted first, with a countdown of days remaining before permanent deletion; notes with `daysRemaining <= 0` show "Pending deletion" in red; swipe-left to **restore**, swipe-right to open a **confirmation alert** before permanently deleting; both are also in the context menu; tap to read the note via `TrashedNoteDetailView` (read-only, with a Restore button); "Empty Trash" toolbar button purges all trashed notes after confirmation
- **Purge** — `AppModel` runs `TrashPurge` only shortly after a successful iCloud *import* (or without an iCloud account), because another device may have restored a note in the meantime. Notes go 7 days after the countdown ends, so that a restore on an offline device can still arrive. Never purge at launch
- **Delete confirmation** — the delete action in `NoteDetailView` shows a confirmation alert before moving the note to trash

## iCloud Sync Status

`CloudKitSyncMonitor` observes `NSPersistentCloudKitContainer.eventChangedNotification` and exposes `syncState` (`.notSyncing`, `.syncing`, `.synced`, `.error`, `.noAccount`), worked out by the testable `CloudKitSyncStatus`. `NoteListView` shows it as a toolbar symbol; for `.error` and `.noAccount` it is a button that explains the problem.

## Share Extension

The extension never touches SwiftData. It writes entries to the app group through `SharedInbox`; `SharedNotesImporter` inserts the note, saves, and only then removes the entry. A repeated import must not duplicate anything, and entries of older extensions (without `id` or `action`) must keep importing.

## Pinning

Notes can be pinned via:
- Leading swipe action in `NoteListView` (pin / unpin with orange tint)
- Toolbar button in `NoteDetailView` (Cmd+Shift+P)

Pinned notes always appear at the top of the list regardless of the active sort option.

## Sorting

The active sort option is stored in `@AppStorage("noteSortOption")` and applied client-side in `NoteListOrder.displayed`. Options:
- **Last Modified** (`updatedAt` descending) — default
- **Created Date** (`createdAt` descending)
- **Title** (ascending, locale-aware, numbers by value, untitled notes last)

The sort is exposed as a `Menu` picker in the `NoteListView` toolbar.

## Undo Support

Paste and AI generation go through `NoteTextInsertion.append`. Its undo removes exactly the inserted text; never restore a copy of the old content, which would delete what was typed since. `NoteDetailView` drops a note's undo actions when it disappears. Native `TextEditor` typing undo is handled by the system.

## Keyboard Shortcuts (macOS / Hardware Keyboard)

| Shortcut | Action |
|----------|--------|
| Cmd+N | New note |
| Cmd+Delete | Move current note to trash |
| Cmd+Shift+C | Copy note (title + content) |
| Cmd+Shift+V | Paste from clipboard (append) |
| Cmd+Shift+S | Share note |
| Cmd+Shift+P | Pin / Unpin note |
| Cmd+P | Print note |
| Cmd+Shift+E | Export note as text file |

Cmd+N is the File menu's "New Note" command (`NoteCommands` in `SimpleTextNotesApp.swift`), which replaces `WindowGroup`'s "New Window" via `CommandGroup(replacing: .newItem)`. On Mac Catalyst the menu bar handles Cmd+N before any view-level `.keyboardShortcut`, so without it Cmd+N opens a new window. The command reaches the key window through `focusedSceneValue(\.newNoteAction, …)` set in `ContentView`. File ▸ Print… (Cmd+P, replacing `.printItem`) and File ▸ Export as Text… (Cmd+Shift+E, replacing `.importExport`) work the same way through `printNoteAction` / `exportNoteAction`, published by `NoteDetailView`; the toolbar has no Export or Print buttons. On iPhone and iPad the toolbar's Share button presents a `UIActivityViewController` (`presentShareSheet()`, not `ShareLink`) whose items are a `NoteShareItem` (`UIActivityItemSource`: plain text, the title as Mail subject, a `<title>.txt` file for Save to Files) plus a `UIPrintInfo` and the print formatter, so the sheet offers Print and Save to Files; it is presented from an invisible `ShareSheetAnchorView` (an arrowless centered popover on iPad). Mac Catalyst keeps `ShareLink`, and the File menu covers Print and Export there. Don't put Print/Export in a toolbar `Menu`: it did not work on iPhone inside the toolbar overflow. Both use `shareText` (title + content, as Copy and Share): print via `UIPrintInteractionController` + `UISimpleTextPrintFormatter`, export via `fileExporter` with the private `NoteTextDocument` (`.plainText`, UTF-8).

## Building and Testing

```bash
# Open in Xcode
open SimpleTextNotes.xcodeproj

# Build via command line (needs Xcode 27: the Private Cloud Compute code uses iOS 27 SDK types)
xcodebuild -scheme SimpleTextNotes -configuration Debug -destination 'platform=iOS Simulator,name=iPhone 17' build

# Run tests via command line
xcodebuild -scheme SimpleTextNotes -configuration Debug -destination 'platform=iOS Simulator,name=iPhone 17' test
```

CI: `.github/workflows/build.yml` builds and tests on an iPhone simulator and builds for Mac Catalyst on GitHub's `xcode-27` runner (Xcode pinned via `DEVELOPER_DIR`; no secrets — the test job signs to run locally with `CODE_SIGN_IDENTITY=-` because CloudKit crashes an app without entitlements, the Catalyst build is unsigned) for pushes to `main` and every pull request.

Tests live in `SimpleTextNotesTests/` and use XCTest with an in-memory `ModelContainer`. Put logic outside the views so it can be tested.

## Key Design Decisions

| Decision | Rationale |
|----------|-----------|
| SwiftData over Core Data | Modern, simpler API with built-in CloudKit sync support |
| `NavigationSplitView` | Single code path for iPhone (drawer), iPad (split view), and macOS (panels) |
| No external dependencies | Keeps the project lean and maintainable with only Apple frameworks |
| CloudKit via entitlements | Seamless iCloud sync without additional code |
| `NoteEditSession` for editing | Tells the user's edits from changes that iCloud delivers |
| Soft-delete (trash) | 30-day retention window; notes are recoverable before permanent purge |
| `FoundationModels` for AI | Uses on-device Apple Intelligence; fully gated so the app works without it |
| `@Observable` for AI state | `SimpleTextNotesAI`, `TitleGenerationState`, and `CloudKitSyncMonitor` use `@Observable` (not `ObservableObject`) |
| `Note?` selection (not `UUID?`) | Direct model reference eliminates the need for a secondary `@Query` in ContentView to resolve the selection |
| `@ScaledMetric` for font sizes | Editor font sizes scale with the system Dynamic Type / Accessibility setting |
| `ShareLink` for sharing | Native system share sheet; no custom code needed (except the note toolbar's Share off Catalyst, which needs `UIActivityViewController` for Print) |
| Client-side sort + filter | Simple and flexible; avoids needing multiple `@Query` instances for each sort direction |

## Localization

- 34 languages live in `SimpleTextNotes/*.lproj/Localizable.strings`, 95 keys each. `en` is the
  development language and the source of truth; every other file must carry the identical key set.
- The share extension has its own separate table under `ShareExtension/*.lproj`, 34 locales with
  13 `share_*` keys, resolved against the appex bundle. Keys do not cross between the two tables.
- Views pass the **key** straight to SwiftUI (`Text("untitled_note")`,
  `Label("copy_button", systemImage:)`), use `String(localized:)` when a `String` is needed
  imperatively. Texts with plural forms are in `Localizable.stringsdict`; format them with `PluralText`.
- Keys are `snake_case`, suffixed by role (`_button`, `_title`, `_message`, `_label`, `_prompt`,
  `_placeholder`, `_format`, `_navigation_title`).
- The 33 translation files share a key **order** that differs from `en` — follow the translations.
- Portuguese ships as `pt` (Brazilian wording, which Apple resolves a bare `pt` to) with
  `pt-PT` overriding it for European Portuguese. There is no `pt-BR` directory.
- `ar` and `he` are right-to-left. Shipping those `.lproj` directories is what makes iOS mirror
  the UI; the layout already mirrors cleanly because no view hardcodes a side.

## What to Avoid

- Do not use `CoreData` for app data — the project uses SwiftData
- Do not add external package dependencies without a clear reason
- Do not use `UIKit` or `AppKit` types directly in shared view code — use conditional compilation
- Do not call `modelContext.save()` outside `SharedNotesImporter` and `TrashPurge`
- Do not use `ObservableObject` / `@ObservedObject` — use `@Bindable` with `@Model` or `@Observable` instead
- Do not instantiate `SimpleTextNotesAI` inside a view — start requests through `@Environment(NoteAssistant.self)`
- Do not call `LanguageModelSession` directly — route through `SimpleTextNotesAI` so availability checks are centralized
- Do not hard-delete notes in response to user "delete" actions — move them to trash with `moveToTrash()`; only `TrashPurge` and the permanent-delete action in `TrashView` should hard-delete
- Do not use `FetchDescriptor(filter:)` — SwiftData uses `FetchDescriptor(predicate:)`
- Do not store `Task` references for title generation in `@State` inside `NoteDetailView` — use `NoteAssistant` so tasks survive the view lifecycle
- Do not use fixed numeric font sizes in the editor — use `effectiveFontSize` (derived from `@ScaledMetric` properties) so they scale with Dynamic Type
- Do not hardcode a user-facing English string in the main app or the share extension — add a
  localized key to all 34 `.strings` files of whichever table the code reads from
- Do not use `.left` / `.right`, `.offset(x:)`, or `semanticContentAttribute` in layout — they break RTL mirroring for `ar` and `he`; use `.leading` / `.trailing` and `.padding(.horizontal:)`
