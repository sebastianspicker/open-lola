// Recovers invalid persisted settings field by field and reports what was reset, instead of silently resetting a whole group.
import Foundation
import OpenLolaCore

/// Fields loaded from persistence together with operator-visible notes about anything that had to be reset.
struct AppStoredSettingsLoad<Fields> {
    var fields: Fields
    var notices: [String]
}

/// Resets one named field of `Fields` to the value held by a known-good fallback.
typealias AppStoredFieldReset<Fields> = (inout Fields, Fields) -> Void

enum AppStoredSettingsRecovery {
    /// Builds a reset action for a single writable field.
    static func reset<Fields, Value>(_ keyPath: WritableKeyPath<Fields, Value>) -> AppStoredFieldReset<Fields> {
        { fields, fallback in fields[keyPath: keyPath] = fallback[keyPath: keyPath] }
    }

    /// Validates `fields`, resetting only the offending field to its default until validation passes.
    ///
    /// Falls back to the complete default group, with a note, only when an invalid field cannot be named or
    /// resetting it makes no progress (for example when the default itself is rejected in this combination).
    static func recover<Fields: Equatable>(
        _ fields: Fields,
        fallback: Fields,
        group: String,
        resets: [String: AppStoredFieldReset<Fields>],
        validate: (Fields) throws -> Void
    ) -> AppStoredSettingsLoad<Fields> {
        var current = fields
        var notices: [String] = []
        for _ in 0...resets.count {
            do {
                try validate(current)
                return AppStoredSettingsLoad(fields: current, notices: notices)
            } catch {
                let names = offendingFields(error)
                let before = current
                for name in names {
                    resets[name]?(&current, fallback)
                }
                guard current != before else {
                    return wholeGroupReset(fallback, group: group, notices: notices, error: error)
                }
                notices += names.map {
                    "\(group) setting \"\($0)\" was invalid (\(reason(error))) and was reset to its default."
                }
            }
        }
        return wholeGroupReset(fallback, group: group, notices: notices, error: nil)
    }

    /// The stored fields a validation error is about; empty when it names none.
    static func offendingFields(_ error: Error) -> [String] {
        if error as? JPEGXSReferenceCodecError == .notBuiltIn {
            return ["videoCompression"]
        }
        if case .unsupportedRXBufferProfile = error as? DirectPeerSessionAVRuntimeError {
            return ["rxBufferProfile"]
        }
        switch error as? NativeAppShellSurfaceValidationError {
        case .invalidCommandField("mediaPacketCount"):
            return ["durationSeconds"]
        case .invalidCommandField(let field), .duplicateCommandPort(let field), .emptyField(let field):
            return [field]
        case .unsafeVideoPacketBudget:
            return ["videoWidth", "videoHeight"]
        default:
            return []
        }
    }

    private static func reason(_ error: Error) -> String {
        if error as? JPEGXSReferenceCodecError == .notBuiltIn {
            return "JPEG XS is not built in"
        }
        switch error as? NativeAppShellSurfaceValidationError {
        case .invalidCommandField, .emptyField:
            return "value not allowed"
        case .duplicateCommandPort:
            return "port is used twice"
        case .unsafeVideoPacketBudget:
            return "video too large for the profile"
        default:
            if case .unsupportedRXBufferProfile = error as? DirectPeerSessionAVRuntimeError {
                return "buffer does not fit the AV profile"
            }
            return error.localizedDescription
        }
    }

    private static func wholeGroupReset<Fields>(
        _ fallback: Fields,
        group: String,
        notices: [String],
        error: Error?
    ) -> AppStoredSettingsLoad<Fields> {
        let cause = error.map { ": \(reason($0))" } ?? ""
        return AppStoredSettingsLoad(
            fields: fallback,
            notices: notices + ["\(group) settings could not be repaired field by field\(cause); all were reset to defaults."]
        )
    }
}
