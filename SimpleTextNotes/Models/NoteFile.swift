import Foundation

/// Names and temporary copies of notes saved as text files.
enum NoteFile {
    // MARK: - File name

    private static let maxNameLength = 100
    /// File names are limited to 255 bytes. Leaves room for ".txt" and a number the system
    /// adds when the name is taken.
    private static let maxNameBytes = 240

    /// Not `CharacterSet.controlCharacters`: that also has the invisible joiners that hold emoji
    /// and words in Persian or Hindi together.
    private static let controlCharacters = CharacterSet(charactersIn: "\u{0}"..."\u{1F}")
        .union(CharacterSet(charactersIn: "\u{7F}"..."\u{9F}"))

    /// The note title made safe for a file name, without extension; `fallback` if nothing is
    /// left of it.
    static func name(forTitle title: String, fallback: String) -> String {
        let unsafe = CharacterSet(charactersIn: "/\\:").union(.newlines).union(controlCharacters)
        let cleaned = title.components(separatedBy: unsafe).joined(separator: "-")
        // A leading dot would hide the file.
        let start = cleaned.drop { $0 == "." || $0.isWhitespace }

        var name = ""
        var bytes = 0
        for character in start.prefix(maxNameLength) {
            // Counted decomposed, the way the system may store it: "é" or a Korean syllable
            // takes more bytes than in the string.
            bytes += String(character).decomposedStringWithCanonicalMapping.utf8.count
            guard bytes <= maxNameBytes else { break }
            name.append(character)
        }
        name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? fallback : name
    }

    // MARK: - Temporary files

    private static let directoryName = "SharedNoteFiles"

    /// Writes the text as UTF-8 to `<directory>/SharedNoteFiles/<UUID>/<name>.txt`.
    static func writeTemporary(
        text: String,
        name: String,
        in directory: URL = FileManager.default.temporaryDirectory
    ) -> URL? {
        let folder = directory
            .appendingPathComponent(directoryName, isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let fileURL = folder.appendingPathComponent(name).appendingPathExtension("txt")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(text.utf8).write(to: fileURL, options: .atomic)
            return fileURL
        } catch {
            return nil
        }
    }

    static func removeTemporary(_ fileURL: URL) {
        try? FileManager.default.removeItem(at: fileURL.deletingLastPathComponent())
    }

    /// Removes every temporary note file, including those of versions up to 1.7.1, which wrote
    /// to `<directory>/<UUID>/<name>.txt`. Call at launch, before anything can be shared.
    static func removeAllTemporary(in directory: URL = FileManager.default.temporaryDirectory) {
        let manager = FileManager.default
        try? manager.removeItem(at: directory.appendingPathComponent(directoryName, isDirectory: true))

        for name in (try? manager.contentsOfDirectory(atPath: directory.path)) ?? [] where UUID(uuidString: name) != nil {
            let folder = directory.appendingPathComponent(name, isDirectory: true)
            let files = (try? manager.contentsOfDirectory(atPath: folder.path)) ?? []
            if files.count == 1, files[0].hasSuffix(".txt") {
                try? manager.removeItem(at: folder)
            }
        }
    }
}
