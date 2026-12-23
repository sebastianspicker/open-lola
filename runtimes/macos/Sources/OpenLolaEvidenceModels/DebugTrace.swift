// Provides DebugTrace diagnostic tracing, keeping optional observability out of normal control flow.
import Foundation

/// Records one timestamped Open LoLa diagnostic event after field-policy sanitization.
public struct DebugTraceEvent: Codable, Equatable, Sendable {
    public let capturedAt: String
    public let event: String
    public let fields: [String: String]

    public init(capturedAt: String, event: String, fields: [String: String]) {
        self.capturedAt = capturedAt
        self.event = event
        self.fields = fields
    }
}

/// Defines DebugTraceFieldPolicy acceptance rules so callers receive deterministic pass or failure evidence.
public struct DebugTraceFieldPolicy: Equatable, Sendable {
    public static let `default` = DebugTraceFieldPolicy(
        allowedFieldKeys: [
            "attempt",
            "attempts",
            "bindhost",
            "bindport",
            "bytes",
            "channelcount",
            "count",
            "debugoutputpath",
            "diagnostics",
            "dscp",
            "durationseconds",
            "error",
            "framesperpacket",
            "host",
            "observedexternalendpoint",
            "outputpath",
            "peer",
            "peerendpoint",
            "peerid",
            "peerport",
            "port",
            "receivetimeoutseconds",
            "relayendpoint",
            "role",
            "rttmicroseconds",
            "sampleformat",
            "sampleratehertz",
            "sequence",
            "sessionid",
            "sourceevent",
            "succeeded"
        ],
        alwaysAllowedFieldKeys: ["payloadhash"],
        unsafeFieldKeyFragments: [
            "credential",
            "key",
            "payload",
            "payloaddata",
            "payloadsample",
            "rawpayload",
            "secret",
            "token"
        ]
    )

    public var allowedFieldKeys: Set<String>
    public var alwaysAllowedFieldKeys: Set<String>
    public var unsafeFieldKeyFragments: [String]

    public init(
        allowedFieldKeys: Set<String>,
        alwaysAllowedFieldKeys: Set<String> = [],
        unsafeFieldKeyFragments: [String] = []
    ) {
        self.allowedFieldKeys = Set(allowedFieldKeys.map { $0.lowercased() })
        self.alwaysAllowedFieldKeys = Set(alwaysAllowedFieldKeys.map { $0.lowercased() })
        self.unsafeFieldKeyFragments = unsafeFieldKeyFragments.map { $0.lowercased() }
    }

    public func allows(_ fieldKey: String) -> Bool {
        let normalized = fieldKey.lowercased()
        if alwaysAllowedFieldKeys.contains(normalized) {
            return true
        }
        return !unsafeFieldKeyFragments.contains { normalized.contains($0) }
            && allowedFieldKeys.contains(normalized)
    }
}

/// Accumulates a bounded, sanitized Open LoLa event trace and renders it as JSON Lines.
///
/// A trace longer than its limit keeps the first and the last events and says how many are left out between them.
public struct DebugTrace: Equatable, Sendable {
    private enum Fields: Equatable, Sendable {
        case named([String: String])
        /// Numbers only, so that recording a packet allocates nothing.
        case packet(sequence: UInt64?, bytes: Int?)
    }

    private struct Entry: Equatable, Sendable {
        var capturedAt: Date
        var event: String
        var fields: Fields
    }

    private var head: [Entry] = []
    private var tail: [Entry] = []
    private var oldestTailIndex = 0
    private var lastDroppedAt: Date?
    public private(set) var droppedEvents: Int
    public let limit: Int
    public let fieldPolicy: DebugTraceFieldPolicy

    public init(limit: Int = 2_048, fieldPolicy: DebugTraceFieldPolicy = .default) {
        self.droppedEvents = 0
        self.limit = max(0, limit)
        self.fieldPolicy = fieldPolicy
    }

    public var events: [DebugTraceEvent] {
        (head + orderedTail).map(rendered)
    }

    public mutating func record(event: String, fields: [String: String] = [:]) {
        guard limit > 0 else {
            droppedEvents += 1
            return
        }
        keep(Entry(capturedAt: Date(), event: event, fields: .named(sanitized(fields, policy: fieldPolicy))))
    }

    /// The form for the packet loops.
    public mutating func recordPacket(event: String, sequence: UInt64? = nil, bytes: Int? = nil) {
        guard limit > 0 else {
            droppedEvents += 1
            return
        }
        keep(Entry(capturedAt: Date(), event: event, fields: .packet(sequence: sequence, bytes: bytes)))
    }

    public func jsonLines() -> String {
        var lines = head.map(rendered)
        if limit > 0, droppedEvents > 0, let lastDroppedAt {
            lines.append(DebugTraceEvent(
                capturedAt: Date.ISO8601FormatStyle().format(lastDroppedAt),
                event: "debug-trace-truncated",
                fields: ["count": "\(droppedEvents)"]
            ))
        }
        lines += orderedTail.map(rendered)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return lines.map { debugTraceJSONLine(event: $0, encoder: encoder) }.joined(separator: "\n")
    }

    private var orderedTail: [Entry] {
        Array(tail[oldestTailIndex...] + tail[..<oldestTailIndex])
    }

    private mutating func keep(_ entry: Entry) {
        let headCapacity = limit - limit / 2
        let tailCapacity = limit / 2
        if head.count < headCapacity {
            if head.isEmpty {
                head.reserveCapacity(headCapacity)
                tail.reserveCapacity(tailCapacity)
            }
            head.append(entry)
        } else if tail.count < tailCapacity {
            tail.append(entry)
        } else {
            droppedEvents += 1
            guard tailCapacity > 0 else {
                lastDroppedAt = entry.capturedAt
                return
            }
            lastDroppedAt = tail[oldestTailIndex].capturedAt
            tail[oldestTailIndex] = entry
            oldestTailIndex = (oldestTailIndex + 1) % tailCapacity
        }
    }

    private func rendered(_ entry: Entry) -> DebugTraceEvent {
        let fields: [String: String]
        switch entry.fields {
        case let .named(named):
            fields = named
        case let .packet(sequence, bytes):
            var numbers: [String: String] = [:]
            numbers["sequence"] = sequence.map { "\($0)" }
            numbers["bytes"] = bytes.map { "\($0)" }
            fields = sanitized(numbers, policy: fieldPolicy)
        }
        return DebugTraceEvent(
            capturedAt: Date.ISO8601FormatStyle().format(entry.capturedAt),
            event: entry.event,
            fields: fields
        )
    }

    public func write(to path: String) throws {
        let outputURL = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(
            at: outputURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try (jsonLines() + "\n").write(to: outputURL, atomically: true, encoding: .utf8)
    }
}

/// Couples a run failure description with the diagnostic trace captured before termination.
public struct DebugTracedRunFailure: Error, Equatable, Sendable {
    public let failureDescription: String
    public let debugTrace: DebugTrace

    public init(failureDescription: String, debugTrace: DebugTrace) {
        self.failureDescription = failureDescription
        self.debugTrace = debugTrace
    }
}

private func sanitized(_ fields: [String: String], policy: DebugTraceFieldPolicy) -> [String: String] {
    fields.filter { key, _ in
        policy.allows(key)
    }
}

private func debugTraceJSONLine(event: DebugTraceEvent, encoder: JSONEncoder) -> String {
    do {
        return debugTraceJSONLine(from: try encoder.encode(event))
    } catch {
        let failure: [String: Any] = [
            "capturedAt": Date.ISO8601FormatStyle().format(Date()),
            "event": "debug-trace-encoding-failed",
            "fields": [
                "error": String(describing: error),
                "sourceEvent": event.event
            ]
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: failure, options: [.sortedKeys]) else {
            return #"{"event":"debug-trace-encoding-failed"}"#
        }
        return debugTraceJSONLine(from: data)
    }
}

private func debugTraceJSONLine(from data: Data) -> String {
    String(data: data, encoding: .utf8) ?? #"{"event":"debug-trace-invalid-utf8"}"#
}
