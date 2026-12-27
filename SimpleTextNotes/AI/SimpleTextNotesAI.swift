import Foundation
import Observation
import OSLog

#if canImport(FoundationModels)
import FoundationModels
#endif

enum SimpleTextNotesAIError: Error {
    case modelUnavailable
    /// The note doesn't fit into the model's context window.
    case noteTooLong
    case generationFailed(underlying: Error)
}

extension SimpleTextNotesAIError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .modelUnavailable:
            return String(localized: "ai_error_unavailable_message")
        case .noteTooLong:
            return String(localized: "ai_error_too_long_message")
        case .generationFailed(let underlying):
            return String(format: String(localized: "ai_error_generation_failed_format"),
                          underlying.localizedDescription)
        }
    }
}

// MARK: - Private Cloud Compute consent

/// The user's answer to "may Simple Text Notes use Private Cloud Compute?".
/// Persisted in `UserDefaults.standard` under `storageKey` (read via `@AppStorage` in views).
enum PrivateCloudComputeConsent: String {
    /// Not asked yet — on-device only until the user answers.
    case undecided
    /// The user allowed Private Cloud Compute.
    case granted
    /// The user declined — on-device only.
    case denied

    static let storageKey = "aiPrivateCloudComputeConsent"

    static var current: PrivateCloudComputeConsent {
        UserDefaults.standard.string(forKey: storageKey).flatMap(Self.init(rawValue:)) ?? .undecided
    }
}

// MARK: - Models

/// A model that `SimpleTextNotesAI` can ask. Tests use their own.
@MainActor
protocol NoteLanguageModel {
    var isAvailable: Bool { get }
    func respond(to prompt: String, instructions: String?) async throws -> String
}

/// Thrown by the Private Cloud Compute model when the daily limit is reached.
struct PrivateCloudComputeQuotaError: Error {
    let underlying: Error
}

/// The on-device system model (iOS 26+, Apple Intelligence enabled, assets downloaded).
struct OnDeviceNoteModel: NoteLanguageModel {
    nonisolated init() {}

    var isAvailable: Bool { SimpleTextNotesAI.isOnDeviceModelAvailable }

    func respond(to prompt: String, instructions: String?) async throws -> String {
#if canImport(FoundationModels)
        if #available(iOS 26.0, macOS 26.0, *) {
            let session = instructions.map { LanguageModelSession(instructions: $0) } ?? LanguageModelSession()
            return try await session.respond(to: prompt).content
        }
#endif
        throw SimpleTextNotesAIError.modelUnavailable
    }
}

/// Apple's server model (iOS 27+). It has no idea about consent: only `SimpleTextNotesAI` may
/// use it, and only after checking.
struct PrivateCloudNoteModel: NoteLanguageModel {
    nonisolated init() {}

    var isAvailable: Bool { SimpleTextNotesAI.isPrivateCloudComputeSupported }

    func respond(to prompt: String, instructions: String?) async throws -> String {
#if canImport(FoundationModels)
        if #available(iOS 27.0, macOS 27.0, *) {
            let model = PrivateCloudComputeLanguageModel()
            let session = instructions.map { LanguageModelSession(model: model, instructions: $0) }
                ?? LanguageModelSession(model: model)
            do {
                return try await session.respond(to: prompt).content
            } catch let error as PrivateCloudComputeLanguageModel.Error {
                if case .quotaLimitReached = error {
                    throw PrivateCloudComputeQuotaError(underlying: error)
                }
                throw error
            }
        }
#endif
        throw SimpleTextNotesAIError.modelUnavailable
    }
}

// MARK: - SimpleTextNotesAI

@Observable
final class SimpleTextNotesAI {
    private static let logger = Logger(subsystem: "de.futural.simpletextnotes", category: "AI")

    /// Gates all AI UI: true when at least one model this app may use is ready — the
    /// on-device model, or Private Cloud Compute once the user has consented.
    static var isAvailable: Bool {
        isOnDeviceModelAvailable || usesPrivateCloudCompute
    }

    /// The on-device system model (iOS 26+, Apple Intelligence enabled, assets downloaded).
    static var isOnDeviceModelAvailable: Bool {
#if canImport(FoundationModels)
        if #available(iOS 26.0, macOS 26.0, *) {
            return SystemLanguageModel.default.isAvailable
        }
#endif
        return false
    }

    /// True when the OS ships Apple's server model (iOS 27+) and this device and app may use it.
    /// Gates the consent question and the Settings toggle. Same check as HoroDrift's
    /// `HoroDriftAI.isAvailable`; deliberately independent of the on-device model.
    static var isPrivateCloudComputeSupported: Bool {
#if canImport(FoundationModels)
        if #available(iOS 27.0, macOS 27.0, *) {
            return PrivateCloudComputeLanguageModel().isAvailable
        }
#endif
        return false
    }

    /// Private Cloud Compute is used only with explicit consent; otherwise everything stays on device.
    static var usesPrivateCloudCompute: Bool {
        PrivateCloudComputeConsent.current == .granted && isPrivateCloudComputeSupported
    }

    // MARK: - Requests

    private let onDeviceModel: any NoteLanguageModel
    private let privateCloudModel: any NoteLanguageModel
    private let consent: () -> PrivateCloudComputeConsent

    init(
        onDeviceModel: any NoteLanguageModel = OnDeviceNoteModel(),
        privateCloudModel: any NoteLanguageModel = PrivateCloudNoteModel(),
        consent: @escaping () -> PrivateCloudComputeConsent = { .current }
    ) {
        self.onDeviceModel = onDeviceModel
        self.privateCloudModel = privateCloudModel
        self.consent = consent
    }

    /// Read for every request, so taking the consent back works at once.
    @MainActor
    private var mayUsePrivateCloud: Bool {
        consent() == .granted && privateCloudModel.isAvailable
    }

    /// Like the static `isAvailable`, for the models this instance uses.
    @MainActor
    var isAvailable: Bool {
        onDeviceModel.isAvailable || mayUsePrivateCloud
    }

    /// Runs a single prompt and returns the trimmed text response.
    ///
    /// Uses Private Cloud Compute when the user consented and it is available, and falls
    /// back to the on-device model, if that is ready, when the server request fails
    /// (offline, quota, outage). `onQuotaLimitReached` runs when the failure was the daily
    /// Private Cloud Compute limit, before falling back or rethrowing, so a caller can tell
    /// the user and offer `showQuotaLimitIncreaseOptions()` (as HoroDrift's drift insight does).
    @MainActor
    func respond(
        to prompt: String,
        instructions: String? = nil,
        onQuotaLimitReached: (@MainActor () -> Void)? = nil
    ) async throws -> String {
        guard isAvailable else {
            throw SimpleTextNotesAIError.modelUnavailable
        }

        if mayUsePrivateCloud {
            do {
                return try await privateCloudModel.respond(to: prompt, instructions: instructions)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            } catch {
                try Task.checkCancellation()
                let quotaError = error as? PrivateCloudComputeQuotaError
                if quotaError != nil {
                    onQuotaLimitReached?()
                }
                guard onDeviceModel.isAvailable else { throw quotaError?.underlying ?? error }
                Self.logger.error("Private Cloud Compute failed, falling back to on-device model: \(error.localizedDescription, privacy: .public)")
            }
        }

        return try await onDeviceModel.respond(to: prompt, instructions: instructions)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Private Cloud Compute quota

    /// Whether the system offers options for raising the daily Private Cloud Compute limit
    /// (an iCloud+ upgrade). Check before showing a "Show Options" button.
    @MainActor
    static var canShowQuotaLimitIncreaseOptions: Bool {
#if canImport(FoundationModels)
        if #available(iOS 27.0, macOS 27.0, *) {
            return PrivateCloudComputeLanguageModel().quotaUsage.limitIncreaseSuggestion != nil
        }
#endif
        return false
    }

    /// Presents the system's options for raising the daily Private Cloud Compute limit.
    @MainActor
    static func showQuotaLimitIncreaseOptions() {
#if canImport(FoundationModels)
        if #available(iOS 27.0, macOS 27.0, *) {
            PrivateCloudComputeLanguageModel().quotaUsage.limitIncreaseSuggestion?.show()
        }
#endif
    }

    // MARK: - Errors

    func wrap(_ error: Error) -> SimpleTextNotesAIError {
        if let appError = error as? SimpleTextNotesAIError {
            return appError
        }
        return Self.isTooLongError(error) ? .noteTooLong : .generationFailed(underlying: error)
    }

    private static func isTooLongError(_ error: Error) -> Bool {
#if canImport(FoundationModels)
        if #available(iOS 27.0, macOS 27.0, *),
           let modelError = error as? LanguageModelError,
           case .contextSizeExceeded = modelError {
            return true
        }
        // iOS 26 throws this one instead; iOS 27 deprecates it.
        if #available(iOS 26.0, macOS 26.0, *),
           let generationError = error as? LanguageModelSession.GenerationError,
           case .exceededContextWindowSize = generationError {
            return true
        }
#endif
        return false
    }
}
