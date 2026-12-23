import OpenLolaContracts

/// One value of a report that claims PASS but does not support it, in the words an operator reads.
public struct PassContradiction: Equatable, Sendable, CustomStringConvertible {
    public let field, found, needed: String

    public init(field: String, found: String, needed: String) {
        (self.field, self.found, self.needed) = (field, found, needed)
    }

    public var description: String {
        "\(field) is \(found), but PASS needs \(needed)"
    }

    /// The first named limit that is looser than the one allowed; a report may be stricter, never looser.
    public static func looserLimit<Value: Comparable & Sendable>(
        _ limits: [(field: String, value: Value, allowed: Value)]
    ) -> PassContradiction? {
        limits.first { $0.value > $0.allowed }.map {
            PassContradiction(field: $0.field, found: "\($0.value)", needed: "at most \($0.allowed)")
        }
    }

    /// The first named count above zero.
    public static func nonZero(_ counts: [(field: String, value: Int)]) -> PassContradiction? {
        counts.first { $0.value != 0 }.map {
            PassContradiction(field: $0.field, found: "\($0.value)", needed: "0")
        }
    }
}

/// Centralizes duration and forbidden-condition rules for validating PASS verdicts.
public enum VerdictValidationPolicy {
    private static let secondsPerMinute = 60
    // Hardware PASS requires a 30-minute field run so short smoke fixtures cannot
    // be promoted as physical reference-rig validation evidence.
// swiftlint:disable:next identifier_name
private static let hardwareValidationMinimumPassDurationMinutes = 30
    // Faster-than-LoLa closure requires a 60-minute comparison run to cover
    // sustained drift, jitter, and packet-loss behavior.
    private static let fasterThanLoLaMinimumPassDurationMinutes = 60
    /// Two audio interfaces that are each up to 50 ppm off drift apart by this much.
    public static let fasterThanLoLaMaximumPassDriftPpm = 100.0

// swiftlint:disable:next identifier_name
 public static let hardwareValidationMinimumPassDurationSeconds =
        Double(hardwareValidationMinimumPassDurationMinutes * secondsPerMinute)
    public static let fasterThanLoLaMinimumPassDurationSeconds =
        fasterThanLoLaMinimumPassDurationMinutes * secondsPerMinute

    public static func validatePass(
        _ verdict: MeasurementVerdict,
        rules: () throws -> Void
    ) rethrows {
        if verdict == .pass {
            try rules()
        }
    }

    public static func passRequires(
        _ condition: Bool,
        _ failure: @autoclosure () -> any Error
    ) throws {
        if !condition {
            throw failure()
        }
    }

    public static func passForbids(
        _ condition: Bool,
        _ failure: @autoclosure () -> any Error
    ) throws {
        if condition {
            throw failure()
        }
    }
}
