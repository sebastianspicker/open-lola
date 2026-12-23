import OpenLolaContracts
import OpenLolaSessionDomain
import OpenLolaEvidenceModels
import OpenLolaTransport
import OpenLolaMediaPlatform
// Converts spawned process state and captured streams into bounded connector process results.
import Foundation

func shouldStartLoLaControlRetryResponder(configuration: ExternalConnectorSessionConfiguration) -> Bool {
    configuration.connector == .lola
}

func externalAuxiliaryProcessRuntimeError(_ auxiliaries: [ExternalConnectorProcessResult]) -> String? {
    var errors: [String] = []
    for (index, auxiliary) in auxiliaries.enumerated() {
        appendExternalProcessRuntimeError(auxiliary, label: "auxiliary \(index)", to: &errors)
    }
    return errors.isEmpty ? nil : errors.joined(separator: "; ")
}

private func appendExternalProcessRuntimeError(
    _ result: ExternalConnectorProcessResult,
    label: String,
    to errors: inout [String]
) {
    if result.error == externalConnectorProcessNotStartedByStop {
        return
    }
    if !result.launched {
        errors.append("\(label) process launch failed: \(result.error ?? "unknown error")")
    } else if result.waitStatusKnown == false {
        errors.append("\(label) process exit status unknown")
    } else if let cleanupStatus = result.cleanupStatus, cleanupStatus.hasPrefix("failed:") {
        errors.append("\(label) process cleanup \(cleanupStatus)")
    } else if !result.terminatedAfterDuration, let signal = result.terminationSignal {
        errors.append("\(label) process \(externalConnectorSignalDescription(signal))")
    } else if !result.terminatedAfterDuration, let exitStatus = result.exitStatus {
        if exitStatus == 0 {
            errors.append("\(label) process exited before duration with status 0")
        } else {
            errors.append("\(label) process exited with status \(exitStatus)")
        }
    }
}

func lolaMediaRuntimeError(_ report: LoLaCompatibilityMediaSessionReport?) -> String? {
    guard let report, report.verdict == .fail else {
        return nil
    }
    return report.runtimeError ?? "LoLa media runtime failed"
}

func makeLoLaMediaSessionEvidence(
    _ configuration: ExternalConnectorSessionConfiguration,
    allowRealMedia: Bool,
    cancellation: LoLaSessionCancellation? = nil
) throws -> LoLaCompatibilityMediaSessionReport? {
    guard configuration.connector == .lola else {
        return nil
    }
    if configuration.dryRun {
        return try LoLaConnectorInMemoryMedia.build(configuration)
    }
    if allowRealMedia {
        switch configuration.role {
        case .tx:
            return try LoLaUdpMediaTransmitRunner.runCancellable(sessionConfiguration: configuration, cancellation: cancellation)
        case .rx:
            return try receiveLoLaLiveSocketMedia(configuration: configuration, cancellation: cancellation)
        case .txRx:
            return try LoLaUdpMediaBidirectionalRunner.run(
                configuration: configuration,
                cancellation: cancellation
            )
        }
    }
    return try LoLaConnectorInMemoryMedia.beforeHandshake(configuration)
}

private func lolaMediaFrameReadCount(_ configuration: ExternalConnectorSessionConfiguration) -> Int {
    LoLaCompatibilityMediaCodec.expectedDatagramCount(
        mediaMode: configuration.mediaMode,
        videoWidth: configuration.videoWidth,
        videoHeight: configuration.videoHeight,
        videoBitsPerPixel: configuration.videoBitsPerPixel,
        frameCountPerStream: configuration.mediaPacketCount
    )
}

func loLaMediaRuntimeFailureReport(
    configuration: ExternalConnectorSessionConfiguration,
    error: Error
) -> LoLaCompatibilityMediaSessionReport {
    LoLaCompatibilityMediaSessionReport(input: .init(
        identity: .init(
            id: "lola-media-\(configuration.role.rawValue)-runtime-fail",
            capturedAt: ISO8601DateFormatter().string(from: Date()),
            role: LoLaCompatibilityMediaSessionRole(rawValue: configuration.role.rawValue) ?? .tx,
            mediaMode: configuration.mediaMode
        ),
        execution: .init(
            frames: [],
            realLinkTransmitted: false,
            verdict: .fail,
            runtimeError: String(describing: error)
        ),
        endpoint: .init(
            localHost: configuration.localHost,
            peer: configuration.peer,
            audioPort: configuration.audioPort,
            videoPort: configuration.videoPort,
            timeoutSeconds: configuration.durationSeconds,
            expectedDatagramCount: lolaMediaFrameReadCount(configuration),
            sentBytesTotal: nil
        ),
        evidenceBoundary: LoLaCompatibilityMediaModel.evidenceBoundary,
        notes: "LoLa media runtime failed before a bounded payload set could be sent or decoded."
    ))
}
