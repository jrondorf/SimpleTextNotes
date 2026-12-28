import SwiftData
import XCTest
@testable import SimpleTextNotes

/// The texts as they end up in the built app.
final class LocalizationTests: XCTestCase {
    private func bundle(_ language: String) throws -> Bundle {
        let path = try XCTUnwrap(Bundle.main.path(forResource: language, ofType: "lproj"), language)
        return try XCTUnwrap(Bundle(path: path))
    }

    private func keys(_ bundle: Bundle, table: String) throws -> Set<String> {
        let path = try XCTUnwrap(bundle.path(forResource: table, ofType: "strings"))
        let strings = try XCTUnwrap(NSDictionary(contentsOfFile: path) as? [String: String])
        return Set(strings.keys)
    }

    private func words(_ count: Int, _ language: String) throws -> String {
        PluralText.wordCount(words: count, characters: count, bundle: try bundle(language), locale: Locale(identifier: language))
    }

    func testEveryLanguageHasEveryText() throws {
        let languages = Bundle.main.localizations.filter { $0 != "Base" }
        XCTAssertEqual(languages.count, 34)
        let english = try keys(bundle("en"), table: "Localizable")
        XCTAssertEqual(english.count, 95)
        for language in languages {
            XCTAssertEqual(try keys(bundle(language), table: "Localizable"), english, language)
            XCTAssertNotNil(try bundle(language).path(forResource: "Localizable", ofType: "stringsdict"), language)
        }
    }

    func testPluralForms() throws {
        XCTAssertEqual(try words(1, "en"), "1 word, 1 character")
        XCTAssertEqual(try words(2, "en"), "2 words, 2 characters")
        XCTAssertEqual(try words(1, "de"), "1 Wort, 1 Zeichen")
        XCTAssertEqual(try words(1, "ru"), "1 слово, 1 символ")
        XCTAssertEqual(try words(3, "ru"), "3 слова, 3 символа")
        XCTAssertEqual(try words(5, "ru"), "5 слов, 5 символов")
        XCTAssertEqual(try words(21, "ru"), "21 слово, 21 символ")
        XCTAssertEqual(try words(5, "cs"), "5 slov, 5 znaků")
        XCTAssertEqual(try words(20, "ro"), "20 de cuvinte, 20 de caractere")
        XCTAssertEqual(try words(0, "fr"), "0 mot, 0 caractère")
        XCTAssertEqual(try words(2, "ja"), "2語、2文字")
        XCTAssertEqual(PluralText.daysUntilDeletion(1, bundle: try bundle("de"), locale: Locale(identifier: "de")),
                       "1 Tag bis zur endgültigen Löschung")
        XCTAssertEqual(PluralText.daysUntilDeletion(3, bundle: try bundle("pl"), locale: Locale(identifier: "pl")),
                       "3 dni do trwałego usunięcia")
        XCTAssertEqual(PluralText.daysUntilDeletion(2, bundle: try bundle("he"), locale: Locale(identifier: "he")),
                       "יומיים עד למחיקה לצמיתות")
    }

    func testSettingsAppTexts() throws {
        let settings = try XCTUnwrap(Bundle.main.url(forResource: "Settings", withExtension: "bundle"))
        for language in Bundle.main.localizations where language != "Base" {
            let url = settings.appendingPathComponent("\(language).lproj/Root.strings")
            let strings = try XCTUnwrap(NSDictionary(contentsOf: url) as? [String: String], language)
            XCTAssertEqual(strings.count, 10, language)
        }
    }

    /// The app's only: the share extension, with its own manifest, is embedded in archives
    /// but not in the build that the tests run in.
    func testPrivacyManifestIsBundled() {
        XCTAssertNotNil(Bundle.main.url(forResource: "PrivacyInfo", withExtension: "xcprivacy"))
    }

    /// The Mac's menu bar shows the bundle name, Finder and Spotlight the file name.
    func testAppNameIsSpelledWithSpaces() {
        XCTAssertEqual(Bundle.main.infoDictionary?["CFBundleName"] as? String, "Simple Text Notes")
        XCTAssertEqual(Bundle.main.infoDictionary?["CFBundleDisplayName"] as? String, "Simple Text Notes")
        XCTAssertEqual(Bundle.main.bundleURL.lastPathComponent, "Simple Text Notes.app")
        XCTAssertEqual(Bundle.main.bundleIdentifier, "de.futural.simpletextnotes")
    }

    /// Where people's notes are. If this path depended on the app's name, a new name would
    /// open an empty database.
    func testDatabaseLocationDoesNotDependOnTheAppName() throws {
        let configuration = ModelConfiguration(
            schema: Schema([Note.self]),
            cloudKitDatabase: .private("iCloud.de.futural.simpletextnotes.v2")
        )
        let appGroup = try XCTUnwrap(FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: "group.de.futural.simpletextnotes"
        ))
        XCTAssertEqual(configuration.url.standardizedFileURL.path,
                       appGroup.appendingPathComponent("Library/Application Support/default.store").standardizedFileURL.path)
    }
}
