// Builds the operator-facing notices that make external-connector dry-run and default-duration behaviour explicit.
extension ExternalConnectorSessionConfiguration {
    /// Returns the notices an operator must see before this configuration runs.
    /// - Parameter durationSecondsWasExplicit: whether `--duration-seconds` was passed on the command line.
    public func operatorNotices(durationSecondsWasExplicit: Bool) -> [String] {
        if dryRun {
            return ["DRY RUN: nothing was launched; pass --dry-run false to start the connector session."]
                + ineffectiveOptionNotices()
        }
        var notices: [String] = []
        if !durationSecondsWasExplicit {
            notices.append("NOTICE: --duration-seconds was not given; the session will run for the default \(durationSeconds) second(s).")
        }
        if connector == .lola, role.transmits, mediaMode.hasAudio, audioCapture == nil {
            notices.append("NOTICE: --audio-capture was not given; the session sends silence as its audio.")
        }
        return notices + ineffectiveOptionNotices()
    }

    private func ineffectiveOptionNotices() -> [String] {
        let others = connector != .lola
        let modelsControl = connector == .mvtpUltraGrid && ultraGridControlMode != .disabled
        return externalConnectorNoEffectNotices([
            ("--executable", executable != nil, externalConnectorNativeMediaReason),
            ("--video-executable", videoExecutable != nil && !(connector == .jackTrip && mediaMode.hasVideo),
             externalConnectorVideoProgramReason),
            ("--control-port", others && !modelsControl && controlPort != defaultControlPort(for: connector),
             externalConnectorLoLaOnlyReason),
            ("--session-id", others && sessionID != "1", externalConnectorLoLaOnlyReason)
        ])
    }
}

let externalConnectorNativeMediaReason =
    "open-lola sends and receives this media itself and starts no program for it"
let externalConnectorVideoProgramReason = "a video program is started only for JackTrip with video"
let externalConnectorLoLaOnlyReason = "only LoLa uses it"

/// One line for each option that was given and that nothing reads.
func externalConnectorNoEffectNotices(_ options: [(name: String, ignored: Bool, reason: String)]) -> [String] {
    options.filter(\.ignored).map { "NOTICE: \($0.name) has no effect: \($0.reason)." }
}

extension ExternalConnectorConnectionPlanConfiguration {
    /// Returns the given options that neither the plan nor its endpoint commands put to use.
    public func operatorNotices() -> [String] {
        let others = connector != .lola
        return externalConnectorNoEffectNotices([
            ("--executable", executable != nil, externalConnectorNativeMediaReason),
            ("--video-executable", videoExecutable != nil && !(connector == .jackTrip && mediaMode.hasVideo),
             externalConnectorVideoProgramReason),
            ("--control-port", others && (controlPort ?? 0) != 0, externalConnectorLoLaOnlyReason),
            ("--session-id", others && sessionID != "1", externalConnectorLoLaOnlyReason)
        ])
    }
}

extension ExternalConnectorNmpPlanConfiguration {
    /// Returns the given options that no connector of the plan puts to use.
    public func operatorNotices() -> [String] {
        let videoProgram = connectors.contains(.jackTrip) && mediaMode.hasVideo
        let others = !connectors.contains(.lola)
        return externalConnectorNoEffectNotices([
            ("--ultragrid-executable",
             ultraGridExecutable != nil && !(videoProgram && jackTripVideoExecutable == nil),
             "it names only the video program of JackTrip with video, unless --jacktrip-video-executable does"),
            ("--jacktrip-executable", jackTripExecutable != nil, externalConnectorNativeMediaReason),
            ("--jacktrip-video-executable", jackTripVideoExecutable != nil && !videoProgram,
             externalConnectorVideoProgramReason),
            ("--session-id", others && sessionID != "1", externalConnectorLoLaOnlyReason)
        ])
    }
}
