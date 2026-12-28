import Foundation
import NaturalLanguage

/// The prompt for generated note titles, and the clean-up of what the model answers.
enum NoteTitle {
    static let maxLength = 60
    private static let maxContentLength = 1000

    // MARK: - Prompt

    static func prompt(for content: String) -> String {
        let excerpt = String(content.prefix(maxContentLength))
        // The prompt is English, and so is the title of a German note unless told otherwise.
        var language = "Write the title in the same language as the note."
        if let name = languageName(of: excerpt) {
            language += " The note is written in \(name)."
        }
        return "Generate a very short title (maximum \(maxLength) characters) for this note. \(language) Reply with only the title text, no quotes, no punctuation at the end, no explanation:\n\n\(excerpt)"
    }

    private static let minLanguageConfidence = 0.6

    /// The English name of the text's language, or nil if it can't be told reliably.
    static func languageName(of text: String) -> String? {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        guard let (language, confidence) = recognizer.languageHypotheses(withMaximum: 1).first,
              confidence >= minLanguageConfidence else { return nil }
        return Locale(identifier: "en").localizedString(forIdentifier: language.rawValue)
    }

    // MARK: - Clean-up

    private static let quotes = CharacterSet(charactersIn: "\"'“”„‟‘’‚«»‹›「」『』")
    private static let endPunctuation = CharacterSet(charactersIn: ".,;:。、，；：")

    /// The first line of the answer, without quotes around it, at most `maxLength` long.
    /// Empty if there is nothing usable in it.
    static func cleaned(_ answer: String) -> String {
        var title = answer
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty } ?? ""
        if let first = title.unicodeScalars.first, let last = title.unicodeScalars.last,
           title.unicodeScalars.count > 1, quotes.contains(first), quotes.contains(last) {
            title = String(title.dropFirst().dropLast())
        }
        return trimmedEnd(shortened(title))
    }

    /// Cuts after the last word that fits. Finds words in languages without spaces too.
    static func shortened(_ title: String) -> String {
        guard title.count > maxLength else { return title }
        let limit = title.index(title.startIndex, offsetBy: maxLength)
        var end = title.startIndex
        title.enumerateSubstrings(in: title.startIndex..., options: [.byWords, .substringNotRequired]) { _, range, _, stop in
            if range.upperBound <= limit {
                end = range.upperBound
            } else {
                stop = true
            }
        }
        return String(title[..<(end == title.startIndex ? limit : end)])
    }

    private static func trimmedEnd(_ title: String) -> String {
        var title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        while let last = title.unicodeScalars.last, endPunctuation.contains(last) {
            title.unicodeScalars.removeLast()
        }
        return title.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
