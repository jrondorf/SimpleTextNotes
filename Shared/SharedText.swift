import Foundation
import UniformTypeIdentifiers
#if canImport(UIKit)
import UIKit
#endif

/// Turns whatever an app puts on the share sheet for text into a `String`. Apps hand over
/// plain text as a string, attributed string, raw data or a file, all under the same type.
enum SharedText {
    /// Larger files aren't read: the extension has little memory, and the inbox a limit.
    static let maxFileBytes = 1_000_000

    /// The text of an item loaded from an `NSItemProvider`, or nil if there is none.
    static func text(from item: Any?, type: UTType = .plainText) -> String? {
        let text: String?
        switch item {
        case let string as String:
            text = string
        case let attributed as NSAttributedString:
            text = attributed.string
        case let url as URL:
            text = url.isFileURL ? contents(ofFile: url) : url.absoluteString
        case let data as Data:
            text = decode(data, type: type)
        default:
            text = nil
        }
        guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return text
    }

    /// Reads a text file. Nil for other files: their path would be useless in a note.
    static func contents(ofFile url: URL) -> String? {
        let isSecurityScoped = url.startAccessingSecurityScopedResource()
        defer { if isSecurityScoped { url.stopAccessingSecurityScopedResource() } }

        let values = try? url.resourceValues(forKeys: [.contentTypeKey, .fileSizeKey])
        guard let type = values?.contentType ?? UTType(filenameExtension: url.pathExtension),
              type.conforms(to: .text),
              (values?.fileSize ?? 0) <= maxFileBytes,
              let data = try? Data(contentsOf: url), data.count <= maxFileBytes else { return nil }
        return decode(data, type: type)
    }

    static func decode(_ data: Data, type: UTType = .plainText) -> String? {
        #if canImport(UIKit)
        if type.conforms(to: .rtf) {
            return try? NSAttributedString(
                data: data,
                options: [.documentType: NSAttributedString.DocumentType.rtf],
                documentAttributes: nil
            ).string
        }
        #endif

        let text: String?
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) {
            text = String(data: data, encoding: .utf16)
        } else if let utf8 = String(data: data, encoding: .utf8) {
            text = utf8
        } else {
            // Neither Unicode format: let Foundation recognise an older encoding.
            var converted: NSString?
            let encoding = NSString.stringEncoding(for: data, encodingOptions: nil,
                                                   convertedString: &converted, usedLossyConversion: nil)
            text = encoding == 0 ? nil : converted as String?
        }
        // A NUL never appears in text, but in nearly every binary file.
        guard let text, !text.contains("\0") else { return nil }
        return text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text
    }
}
