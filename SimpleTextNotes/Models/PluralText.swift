import Foundation

/// Texts whose wording depends on a number. The forms are in `Localizable.stringsdict`.
///
/// Formatting goes through the `Bundle` lookup and a locale on purpose: that is the
/// combination that picks the plural form.
enum PluralText {
    static func wordCount(words: Int, characters: Int, bundle: Bundle = .main, locale: Locale = .current) -> String {
        String(format: format("word_count_format", in: bundle), locale: locale, words, characters)
    }

    static func daysUntilDeletion(_ days: Int, bundle: Bundle = .main, locale: Locale = .current) -> String {
        String(format: format("days_until_deletion_format", in: bundle), locale: locale, days)
    }

    private static func format(_ key: String, in bundle: Bundle) -> String {
        bundle.localizedString(forKey: key, value: nil, table: nil)
    }
}
