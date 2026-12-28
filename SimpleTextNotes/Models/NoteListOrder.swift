import Foundation

enum NoteSortOption: String {
    case updatedAt, createdAt, title
}

/// Which notes the lists show, and in what order.
enum NoteListOrder {
    /// Matching notes, pinned ones first. An empty `searchText` matches everything.
    static func displayed(_ notes: [Note], searchText: String, sortedBy option: NoteSortOption) -> [Note] {
        let matching = searchText.isEmpty ? notes : notes.filter {
            matches(searchText, in: $0.title) || matches(searchText, in: $0.content)
        }
        // Reading a model property is slow compared to a struct's, so read each one once, and
        // only what this order needs: the list updates whenever something read here changes.
        switch option {
        case .updatedAt:
            return sorted(matching, by: \.updatedAt, >)
        case .createdAt:
            return sorted(matching, by: \.createdAt, >)
        case .title:
            return sorted(matching, by: { TitleKey($0) }, <)
        }
    }

    /// Most recently deleted first.
    static func trash(_ notes: [Note]) -> [Note] {
        notes.map { (note: $0, deletedAt: $0.deletedAt ?? .distantPast) }
            .sorted { $0.deletedAt > $1.deletedAt }
            .map(\.note)
    }

    /// Ignores case, accents and character width. `localizedStandardContains` only promises the
    /// first two.
    static func matches(_ searchText: String, in text: String) -> Bool {
        text.range(
            of: searchText,
            options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
            locale: .current
        ) != nil
    }

    private static func sorted<Key>(
        _ notes: [Note],
        by key: (Note) -> Key,
        _ isOrdered: (Key, Key) -> Bool
    ) -> [Note] {
        notes.map { (note: $0, isPinned: $0.isPinned, key: key($0)) }
            .sorted { $0.isPinned == $1.isPinned ? isOrdered($0.key, $1.key) : $0.isPinned }
            .map(\.note)
    }

    /// Untitled notes come last; numbers sort by value ("Note 2" before "Note 10").
    private struct TitleKey {
        let title: String
        let updatedAt: Date

        init(_ note: Note) {
            title = note.title.trimmingCharacters(in: .whitespacesAndNewlines)
            updatedAt = note.updatedAt
        }

        static func < (a: TitleKey, b: TitleKey) -> Bool {
            if a.title.isEmpty != b.title.isEmpty { return b.title.isEmpty }
            let order = a.title.localizedStandardCompare(b.title)
            return order == .orderedSame ? a.updatedAt > b.updatedAt : order == .orderedAscending
        }
    }
}
