import OpenLolaEvidenceModels
import OpenLolaSessionDomain
import OpenLolaContracts
// Coordinates UDP media execution and its result lifecycle, keeping runtime side effects separate from protocol values and validation policy.
import Darwin
import Dispatch
import Foundation

/// Runs UdpPcmContinuousRouteRunner while keeping its stateful execution separate from report validation.
public enum UdpPcmContinuousRouteRunner {
    public static func runSender(
        configuration: UdpPcmRouteRunConfiguration
    ) throws -> UdpPcmRouteRunSummary {
        try configuration.validate()
        let descriptor = try makeUdpSocket(receiveTimeoutSeconds: 0)
        defer { close(descriptor) }
        try setNonBlocking(descriptor)
        if let dscp = configuration.dscp {
            try setDscp(dscp, socket: descriptor)
        }
        try bindIPv4(descriptor, host: configuration.bindHost, port: 0)
        try connectUdpSocket(
            descriptor,
            host: configuration.peer,
            port: configuration.port.bigEndian
        )

        let result = try runConnectedSenderLoop(
            socket: descriptor,
            configuration: configuration
        )
        return UdpPcmRouteRunSummary(
            id: "m05-continuous-sender-\(UUID().uuidString)",
            capturedAt: ISO8601DateFormatter().string(from: Date()),
            hostName: Host.current().localizedName ?? "localhost",
            role: .sender,
            configuration: configuration,
            packetsSent: result.packetsSent,
            packetsReceived: 0,
            sendErrors: result.sendErrors,
            receiveErrors: 0,
            verdict: .partial,
            notes: "Continuous UDP PCM sender completed. Receiver report and packet capture are required for M05 PASS."
        )
    }

    public static func runReceiver(
        configuration: UdpPcmRouteRunConfiguration
    ) throws -> UdpPcmRouteReport {
        try configuration.validate()
        let descriptor = try makeUdpSocket(receiveTimeoutSeconds: 1)
        defer { close(descriptor) }
        try bindIPv4(descriptor, host: configuration.bindHost, port: configuration.port.bigEndian)
        try setNonBlocking(descriptor)

        return try runReceiverLoop(socket: descriptor, configuration: configuration)
    }
}
