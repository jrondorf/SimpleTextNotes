# Simple Text Notes

A plain-text notes app for iPhone, iPad and Mac, built with SwiftUI, SwiftData and CloudKit.
Apple frameworks only, no external dependencies.

## Features

- **Notes** — Title and plain text, saved automatically as you type.
- **iCloud sync** — Notes sync between your devices through your private iCloud database.
- **Search, sort and pin** — Search titles and text, sort by last change, creation date or title,
  and keep important notes at the top.
- **Trash** — Deleted notes stay in the trash for 30 days and can be restored.
- **Share extension** — Save text and links from other apps as a new note, or add them to an
  existing one.
- **Copy, paste, share, print and export** — Export a note as a `.txt` file.
- **Apple Intelligence** (optional, on supported devices) — Generates titles for untitled notes
  and can add to a note at the touch of a button. Runs on the device; on iOS 27 and later it can
  use Private Cloud Compute, but only if you agree.
- **Editor settings** — Font style and size, with support for Dynamic Type.
- **34 languages**, including Arabic and Hebrew.

## Requirements

- iOS or iPadOS 26.0+, or a Mac (the Mac app is built with Mac Catalyst)
- Xcode 27 to build

## Project structure

```
SimpleTextNotes.xcodeproj/   # One project, three targets
SimpleTextNotes/             # The app: AppModel, Models/, AI/, Views/, translations
ShareExtension/              # The share extension, with its own translations
Shared/                      # Code used by both (handing shared text to the app)
SimpleTextNotesTests/        # Unit tests
scripts/generate_icons.sh    # Creates the app icon sizes from icon.png
```

`CLAUDE.md` describes the architecture and the rules in detail, `TODO.md` lists open points.

## Getting started

1. Open `SimpleTextNotes.xcodeproj` in Xcode.
2. Select the `SimpleTextNotes` scheme and a simulator, device or My Mac (Mac Catalyst).
3. Build and run (⌘R), or run the tests (⌘U).

GitHub Actions builds the app for iOS and Mac Catalyst and runs the tests on every pull request.
