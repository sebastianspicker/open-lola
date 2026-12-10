import OpenLolaContracts
import OpenLolaSessionDomain
import OpenLolaEvidenceModels
import OpenLolaTransport
import OpenLolaMediaPlatform
// Encodes and validates JackTrip TCP hub handshakes, keeping byte-level authentication and port negotiation outside session orchestration.
import Foundation

/// Enumerates the supported operating modes for JackTrip hub TCP handshake.
public enum JackTripHubTCPHandshakeMode: String, Codable, Equatable, Sendable {
    case none
    case unauthenticated
    case authenticatedTLS = "authenticated-tls"
}

/// Defines the supported choices for JackTrip TCP handshake state.
public enum JackTripTCPHandshakeState: String, Codable, Equatable, Sendable {
    case notApplicable = "not-applicable"
    case clientRequestReady = "client-request-ready"
    case serverResponseReady = "server-response-ready"
    case authenticationRequestReady = "authentication-request-ready"
    case authenticatedClientInfoReady = "authenticated-client-info-ready"
}

/// Defines the supported choices for JackTrip auth response.
public enum JackTripAuthResponse: Int32, Codable, Equatable, Sendable {
    // swiftlint:disable:next identifier_name
    case ok = 65_536
    case required = 131_072
    case notRequired = 196_608
    case wrongCredentials = 262_144
    case wrongTime = 327_680
}

/// Records the evidence and outcome for JackTrip TCP handshake report.
public struct JackTripTCPHandshakeReport: Codable, Equatable, Sendable {
    public var mode: JackTripHubTCPHandshakeMode
    public var state: JackTripTCPHandshakeState
    public var clientUDPPort: UInt16
    public var serverUDPPort: UInt16
    public var remoteClientName: String?
    public var authResponse: JackTripAuthResponse?
    public var clientRequestByteCount: Int
    public var serverResponseByteCount: Int
    public var credentialFrameByteCount: Int
    public var notes: String

    public func validate(fieldPrefix: String) throws {
        try requireExternalConnectorSessionNonEmpty(notes, "\(fieldPrefix).notes")
        if mode == .none {
            guard state == .notApplicable else {
                throw ExternalConnectorSessionError.unsupportedRuntimeMode(
                    "jacktrip-tcp-handshake-state-\(state.rawValue)"
                )
            }
            return
        }

        try validatePorts(fieldPrefix: fieldPrefix)
        try validateByteCounts(fieldPrefix: fieldPrefix)
        try validateAuthentication(fieldPrefix: fieldPrefix)
    }

    private func validatePorts(fieldPrefix: String) throws {
        guard clientUDPPort > 0 else {
            throw ExternalConnectorSessionError.invalidPort("\(fieldPrefix).clientUDPPort", String(clientUDPPort))
        }
        guard serverUDPPort > 0 else {
            throw ExternalConnectorSessionError.invalidPort("\(fieldPrefix).serverUDPPort", String(serverUDPPort))
        }
    }

    private func validateByteCounts(fieldPrefix: String) throws {
        guard clientRequestByteCount == 4
            || clientRequestByteCount == JackTripTCPHandshakeCodec.clientRequestByteCount
        else {
            throw ExternalConnectorSessionError.invalidPositiveInteger(
                "\(fieldPrefix).clientRequestByteCount",
                String(clientRequestByteCount)
            )
        }
        guard serverResponseByteCount == 4 else {
            throw ExternalConnectorSessionError.invalidPositiveInteger(
                "\(fieldPrefix).serverResponseByteCount",
                String(serverResponseByteCount)
            )
        }
    }

    private func validateAuthentication(fieldPrefix: String) throws {
        guard mode == .authenticatedTLS else {
            return
        }
        guard authResponse != nil else {
            throw ExternalConnectorSessionError.emptyField("\(fieldPrefix).authResponse")
        }
        guard credentialFrameByteCount == 0
            || credentialFrameByteCount >= JackTripTCPHandshakeCodec.authenticatedClientInfoMinimumByteCount else {
            throw ExternalConnectorSessionError.invalidPositiveInteger(
                "\(fieldPrefix).credentialFrameByteCount",
                String(credentialFrameByteCount)
            )
        }
    }
}

/// Encodes and decodes JackTrip TCP handshake requests, responses, and authentication fields.
public enum JackTripTCPHandshakeCodec {
    public static let remoteNameByteCount = 64
    public static let clientRequestByteCount = 4 + remoteNameByteCount
    public static let authenticatedClientInfoMinimumByteCount = clientRequestByteCount + 10

    public static func encodeClientRequest(
        clientUDPPort: UInt16,
        remoteClientName: String?
    ) throws -> Data {
        var data = Data()
        appendJackTripInt32LE(Int32(clientUDPPort), to: &data)
        guard let remoteClientName, !remoteClientName.isEmpty else {
            return data
        }
        guard let nameData = remoteClientName.data(using: .utf8),
              nameData.count < remoteNameByteCount else {
            throw ExternalConnectorSessionError.invalidProcessArgument("jackTrip.remoteClientName", remoteClientName)
        }
        data.append(nameData)
        data.append(0)
        data.append(Data(repeating: 0, count: remoteNameByteCount - nameData.count - 1))
        return data
    }

    public static func encodeServerResponse(serverUDPPort: UInt16) -> Data {
        var data = Data()
        appendJackTripInt32LE(Int32(serverUDPPort), to: &data)
        return data
    }

}

func parseJackTripHubTCPHandshakeMode(_ value: String) throws -> JackTripHubTCPHandshakeMode {
    switch value {
    case "none", "off", "disabled":
        return .none
    case "unauthenticated", "tcp", "plain":
        return .unauthenticated
    case "authenticated-tls", "auth", "tls":
        return .authenticatedTLS
    default:
        throw ExternalConnectorSessionError.unknownArgument("--jacktrip-hub-tcp-handshake \(value)")
    }
}

func appendJackTripInt32LE(_ value: Int32, to data: inout Data) {
    let unsigned = UInt32(bitPattern: value)
    data.append(UInt8(unsigned & 0xff))
    data.append(UInt8((unsigned >> 8) & 0xff))
    data.append(UInt8((unsigned >> 16) & 0xff))
    data.append(UInt8((unsigned >> 24) & 0xff))
}
