// Renders AppOperatorPlanViews in the operator interface, keeping SwiftUI presentation distinct from execution and persistence state.
import OpenLolaCore
import SwiftUI

struct AppOperatorPrototypePlan {
    let sessionMode: NativeAppShellSessionMode
    let controlMode: NativeAppShellControlMode
    let report: DirectPeerTwoPeerRunPlanReport?
    let windowsLoLaCommand: [String]?
    let externalConnectorCommand: [String]?
    let macA: DirectPeerTwoPeerRunPlanPeer?
    let macB: DirectPeerTwoPeerRunPlanPeer?
    let validationError: String?
    let windowsLoLaFields: NativeAppShellWindowsLoLaPeerFields
    let externalConnectorFields: NativeAppShellExternalConnectorPeerFields
    let durationSeconds: Int
    let channelCount: Int
    let sampleRateHertz: Int
    let framesPerPacket: Int
    let sampleFormat: String
    let videoWidth: Int
    let videoHeight: Int
    let videoFrameRate: Int
    let audioTransport: DirectPeerSessionAudioTransport
    let videoCompression: DirectPeerSessionVideoCompression
    let avProfile: DirectPeerSessionAVProfile
    let rxBufferProfile: RxBufferProfile
    let preview: DirectPeerSessionPreviewMode
    var isConfigured: Bool {
        switch sessionMode.appExecutionRoute {
        case .directMacPeer:
            return report != nil
        case .windowsLoLa:
            return windowsLoLaCommand != nil
        case .externalConnector:
            return externalConnectorCommand != nil
        case .unsupportedExternalConnector:
            return false
        }
    }

    static func make(operatorSurface: NativeAppShellOperatorPrototypeState) -> AppOperatorPrototypePlan {
        let fields = operatorSurface.localRehearsal.directPeerCommandFields
        let configuration = directPeerConfiguration(operatorSurface: operatorSurface.localRehearsal)
        let twoPeerConfiguration = successValue(configuration)
        let directPeerReport = twoPeerConfiguration.map { configuration in
            Result { try DirectPeerTwoPeerRunPlanner.makeReport(configuration: configuration) }
        }
        let windowsCommand = windowsLoLaCommand(operatorSurface: operatorSurface)
        let externalConnector = operatorSurface.sessionMode.externalConnectorKind
        let externalCommand = externalConnectorCommand(
            operatorSurface: operatorSurface,
            connector: externalConnector
        )
        let validationError = validationError(
            operatorSurface: operatorSurface,
            configuration: configuration,
            directPeerReport: directPeerReport,
            windowsCommand: windowsCommand,
            externalCommand: externalCommand
        )
        let externalFields = externalConnector.map {
            operatorSurface.externalConnectorFields(connector: $0)
        } ?? .jackTripAppDefault
        return AppOperatorPrototypePlan(
            sessionMode: operatorSurface.sessionMode,
            controlMode: operatorSurface.controlMode,
            report: successValue(directPeerReport),
            windowsLoLaCommand: successValue(windowsCommand),
            externalConnectorCommand: successValue(externalCommand),
            macA: twoPeerConfiguration?.macA,
            macB: twoPeerConfiguration?.macB,
            validationError: validationError,
            windowsLoLaFields: operatorSurface.windowsLoLaPeerFields,
            externalConnectorFields: externalFields,
            durationSeconds: fields.durationSeconds,
            channelCount: fields.channelCount,
            sampleRateHertz: fields.sampleRateHertz,
            framesPerPacket: fields.framesPerPacket,
            sampleFormat: fields.sampleFormat,
            videoWidth: fields.videoWidth,
            videoHeight: fields.videoHeight,
            videoFrameRate: fields.videoFrameRate,
            audioTransport: fields.audioTransport,
            videoCompression: fields.videoCompression,
            avProfile: fields.avProfile,
            rxBufferProfile: fields.rxBufferProfile,
            preview: fields.preview
        )
    }

    private static func directPeerConfiguration(
        operatorSurface: NativeAppShellOperatorPrototypeState
    ) -> Result<DirectPeerTwoPeerRunPlanConfiguration, Error>? {
        guard operatorSurface.sessionMode == .directMacPeer else { return nil }

        return Result { try operatorSurface.twoPeerRunPlanConfiguration() }
    }

    private static func windowsLoLaCommand(
        operatorSurface: NativeAppShellOperatorPrototypeState
    ) -> Result<[String], Error>? {
        guard operatorSurface.sessionMode == .windowsLoLa else { return nil }

        return Result {
            try operatorSurface.windowsLoLaSessionArguments(
                executablePath: operatorSurface.windowsLoLaPeerFields.executablePath,
                dryRun: true
            )
        }
    }

    private static func externalConnectorCommand(
        operatorSurface: NativeAppShellOperatorPrototypeState,
        connector: ExternalConnectorKind?
    ) -> Result<[String], Error>? {
        guard operatorSurface.sessionMode.appExecutionRoute.supportsExecution,
              operatorSurface.sessionMode != .directMacPeer,
              operatorSurface.sessionMode != .windowsLoLa,
              let connector
        else {
            return nil
        }

        return Result {
            try operatorSurface.externalConnectorSessionArguments(
                connector: connector,
                executablePath: operatorSurface.externalConnectorFields(connector: connector).executablePath,
                dryRun: true
            )
        }
    }

    private static func validationError(
        operatorSurface: NativeAppShellOperatorPrototypeState,
        configuration: Result<DirectPeerTwoPeerRunPlanConfiguration, Error>?,
        directPeerReport: Result<DirectPeerTwoPeerRunPlanReport, Error>?,
        windowsCommand: Result<[String], Error>?,
        externalCommand: Result<[String], Error>?
    ) -> String? {
        if let unavailableReason = operatorSurface.sessionMode.appExecutionRoute.unavailableReason {
            return unavailableReason
        }
        return executableRouteValidationError(
            route: operatorSurface.sessionMode.appExecutionRoute,
            directPeerError: directPeerValidationError(
                configuration: configuration,
                report: directPeerReport
            ),
            windowsError: windowsCommand?.failureDescription,
            externalError: externalCommand?.failureDescription
        )
    }

    private static func executableRouteValidationError(
        route: NativeAppShellAppExecutionRoute,
        directPeerError: String?,
        windowsError: String?,
        externalError: String?
    ) -> String? {
        guard route.supportsExecution else { return nil }

        return route == .directMacPeer
            ? directPeerError
            : route == .windowsLoLa ? windowsError : externalError
    }

    private static func directPeerValidationError(
        configuration: Result<DirectPeerTwoPeerRunPlanConfiguration, Error>?,
        report: Result<DirectPeerTwoPeerRunPlanReport, Error>?
    ) -> String? {
        configuration?.failureDescription ?? report?.failureDescription
    }

    private static func successValue<Value>(_ result: Result<Value, Error>?) -> Value? {
        guard case .success(let value) = result else {
            return nil
        }
        return value
    }
}

struct AppOperatorCommandsView: View {
    let plan: AppOperatorPrototypePlan

    var body: some View {
        DesignPanel(title: "Commands", systemImage: "list.bullet.rectangle") {
            DisclosureGroup("Show generated commands") {
                VStack(alignment: .leading, spacing: AppSpacing.s) {
                    Text(
                        "Commands are generated from the current operator settings "
                            + "and executed only through the explicit Execution panel."
                    )
                        .foregroundStyle(.secondary)

                    ForEach(plan.report?.commands ?? [], id: \.peerID) { command in
                        AppCommandReviewBlock(
                            title: command.peerID,
                            detail: command.role.rawValue,
                            command: command.arguments
                        )
                        .padding(.vertical, AppSpacing.xxs)
                    }
                    if let windowsLoLaCommand = plan.windowsLoLaCommand {
                        AppCommandReviewBlock(
                            title: "Windows LoLa",
                            detail: "external-connector",
                            command: windowsLoLaCommand
                        )
                        .padding(.vertical, AppSpacing.xxs)
                    }
                    if let externalConnectorCommand = plan.externalConnectorCommand {
                        AppCommandReviewBlock(
                            title: plan.sessionMode.displayName,
                            detail: "external-connector",
                            command: externalConnectorCommand
                        )
                        .padding(.vertical, AppSpacing.xxs)
                    }
                    if let reason = plan.sessionMode.unavailableAppReason {
                        Label(reason, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}
