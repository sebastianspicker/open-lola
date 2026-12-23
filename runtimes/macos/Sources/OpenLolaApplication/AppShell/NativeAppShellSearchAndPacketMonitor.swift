import OpenLolaContracts
import OpenLolaSessionDomain
import OpenLolaEvidenceModels
import OpenLolaTransport
import OpenLolaMediaPlatform
import OpenLolaIntegrations
// Defines native-app shell packet, frame, or monitor values and conversion helpers so producers and consumers agree on their exchanged representation.
import Foundation

/// Defines the supported choices for native app packet stream filter.
public enum NativeAppPacketStreamFilter: String, CaseIterable, Codable, Equatable, Identifiable, Sendable {
    case all = "All"
    case audio = "Audio"
    case video = "Video"

    public var id: String { rawValue }
}

/// Defines the validated fields for native app packet monitor row.
public struct NativeAppPacketMonitorRow: Equatable, Identifiable, Sendable {
    public let id: Int
    public let streamType: LoLaCompatibilityCaptureStream
    public let stream: String
    public let source: String
    public let destination: String
    public let payload: String
    public let candidate: String
    public let accessibilityLabel: String

    public init(packet: LoLaCompatibilityCapturePacketReport) {
        id = packet.index
        streamType = packet.stream
        stream = packet.stream.rawValue
        source = Self.endpoint(packet.sourceIP, packet.sourcePort)
        destination = Self.endpoint(packet.destinationIP, packet.destinationPort)
        payload = packet.payloadLength.map { "\($0) B" } ?? "n/a"
        candidate = Self.candidate(packet)
        accessibilityLabel = [
            "Packet \(packet.index)",
            "stream \(stream)",
            "from \(source) to \(destination)",
            "payload \(payload)",
            "candidate \(candidate)"
        ].joined(separator: ", ")
    }

    fileprivate static func candidate(_ packet: LoLaCompatibilityCapturePacketReport) -> String {
        packet.mediaPayloadCandidate?.rawValue ?? packet.controlMessageName ?? "n/a"
    }

    fileprivate static func endpoint(_ host: String?, _ port: UInt16?) -> String {
        guard let host, let port else {
            return "n/a"
        }
        return "\(host):\(port)"
    }
}

/// Defines failures reported when native app packet monitor rows error cannot continue.
public enum NativeAppPacketMonitorRowsError: Error, Equatable, Sendable {
    case negativeLimit(Int)
}

/// The first matching rows, and how many packets match in the whole capture.
public struct NativeAppPacketMonitorPage: Equatable, Sendable {
    public let rows: [NativeAppPacketMonitorRow]
    public let matchCount: Int
}

/// Defines the values accepted for native app packet monitor rows.
public enum NativeAppPacketMonitorRows {
    public static func rows(
        report: LoLaCompatibilityCaptureReport,
        streamFilter: NativeAppPacketStreamFilter = .all,
        searchText: String = "",
        limit: Int
    ) throws -> [NativeAppPacketMonitorRow] {
        try page(report: report, streamFilter: streamFilter, searchText: searchText, limit: limit).rows
    }

    /// Filters and searches every packet before cutting off at `limit`; a cancelled task stops early.
    public static func page(
        report: LoLaCompatibilityCaptureReport,
        streamFilter: NativeAppPacketStreamFilter = .all,
        searchText: String = "",
        limit: Int
    ) throws -> NativeAppPacketMonitorPage {
        guard limit >= 0 else {
            throw NativeAppPacketMonitorRowsError.negativeLimit(limit)
        }
        let query = normalized(searchText.trimmingCharacters(in: .whitespacesAndNewlines))
        guard streamFilter != .all || !query.isEmpty else {
            return NativeAppPacketMonitorPage(
                rows: report.packets.prefix(limit).map(NativeAppPacketMonitorRow.init(packet:)),
                matchCount: report.packets.count
            )
        }

        var rows: [NativeAppPacketMonitorRow] = []
        var matchCount = 0
        for (offset, packet) in report.packets.enumerated() {
            if offset % 1_024 == 0 {
                try Task.checkCancellation()
            }
            guard matches(packet, streamFilter: streamFilter, query: query) else {
                continue
            }
            matchCount += 1
            if rows.count < limit {
                rows.append(NativeAppPacketMonitorRow(packet: packet))
            }
        }
        return NativeAppPacketMonitorPage(rows: rows, matchCount: matchCount)
    }

    private static func matches(
        _ packet: LoLaCompatibilityCapturePacketReport,
        streamFilter: NativeAppPacketStreamFilter,
        query: String
    ) -> Bool {
        switch streamFilter {
        case .audio where packet.stream != .audio, .video where packet.stream != .video:
            return false
        default:
            break
        }
        return query.isEmpty
            || normalizedContains(packet.stream.rawValue, query)
            || normalizedContains(NativeAppPacketMonitorRow.endpoint(packet.sourceIP, packet.sourcePort), query)
            || normalizedContains(
                NativeAppPacketMonitorRow.endpoint(packet.destinationIP, packet.destinationPort), query
            )
            || normalizedContains(NativeAppPacketMonitorRow.candidate(packet), query)
    }
}

private func normalized(_ value: String) -> String {
    value.precomposedStringWithCanonicalMapping
}

private func normalizedContains(_ value: String, _ query: String) -> Bool {
    normalized(value).localizedCaseInsensitiveContains(query)
}
