// Names the command line for a session between two Macs and shows both commands for copying.
import OpenLolaCore
import SwiftUI

/// What the panel shows: both commands, or the one thing that is still missing for them.
enum AppTwoMacCommands: Equatable {
    case commands(responder: [String], initiator: [String])
    case missing(String)

    /// The run folder used in the shown commands; relative, so it fits whichever Mac the command is pasted on.
    static let runDirectory = "open-lola-run"

    /// The responder and initiator commands for the present settings.
    /// The stored second address is used as it is: these commands are meant for two Macs.
    @MainActor
    static func make(operatorSurface: NativeAppShellOperatorPrototypeState) -> Self {
        let fields = operatorSurface.directPeerCommandFields
        if let problem = addressProblem(local: fields.localHost, remote: fields.remoteHost) {
            return .missing(problem)
        }
        if let error = AppSettingsGroupValidation.directPeer.errors({ try fields.validateAppSettings() }).first {
            return .missing("\(error.label): \(error.message)")
        }
        guard [operatorSurface.inventory, operatorSurface.remoteInventory].allSatisfy(hasDevices) else {
            return .missing("Choose devices for both peers to see the commands.")
        }
        do {
            let report = try operatorSurface.twoPeerRunPlanReport(
                outputPath: runDirectory + "/plan.json",
                runDirectory: runDirectory
            )
            guard let responder = report.commands.first(where: { $0.role == .responder }),
                  let initiator = report.commands.first(where: { $0.role == .initiator }) else {
                return .missing("The run plan has no command for one of the two Macs.")
            }
            return .commands(responder: responder.arguments, initiator: initiator.arguments)
        } catch {
            return .missing(AppRunFailureMessage.describe(error))
        }
    }

    private static func hasDevices(_ inventory: NativeAppShellLocalMediaInventory) -> Bool {
        let selection = inventory.selection
        return [selection.audioInputUID, selection.audioOutputUID, selection.videoDeviceID]
            .allSatisfy { $0?.isEmpty == false }
    }

    /// Two Macs reach each other only through network addresses, which must differ.
    private static func addressProblem(local: String, remote: String) -> String? {
        for (host, owner) in [(local, "this Mac"), (remote, "the other Mac")] {
            guard DirectPeerManualEndpointValidator.isSupportedAdvertisedIPv4Host(host) else {
                return "Enter the IPv4 address of \(owner), such as 192.168.1.20."
            }
            guard !host.hasPrefix("127.") else {
                return "Enter the network address of \(owner). \(host) never leaves the Mac that uses it."
            }
        }
        return local == remote ? "Both addresses are the same. Enter the address of the other Mac." : nil
    }
}

struct AppTwoMacCommandsView: View {
    @Binding var operatorSurface: NativeAppShellOperatorPrototypeState
    let appSettings: AppSettings
    let inputsLocked: Bool

    var body: some View {
        DesignPanel(title: "Between two Macs") {
            VStack(alignment: .leading, spacing: AppSpacing.s) {
                Text("The app itself runs both ends on this Mac. For two Macs, enter both addresses and copy the commands: "
                    + "first start the responder on the other Mac, then the initiator on this one.")
                    .font(.appBody)
                    .foregroundStyle(.secondary)
                addressField("Address of this Mac (IPv4)", \.localHost, storage: \.localHost)
                addressField("Address of the other Mac (IPv4)", \.remoteHost, storage: \.remoteHost)
                switch AppTwoMacCommands.make(operatorSurface: operatorSurface) {
                case .commands(let responder, let initiator):
                    AppCommandReviewBlock(title: "Responder, on the other Mac", command: responder)
                    AppCommandReviewBlock(title: "Initiator, on this Mac", command: initiator)
                case .missing(let message):
                    Text(message)
                        .font(.appSmall)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func addressField(
        _ label: String,
        _ keyPath: WritableKeyPath<NativeAppShellDirectPeerCommandFields, String>,
        storage: ReferenceWritableKeyPath<AppSettings, String>
    ) -> some View {
        TextField(
            label,
            text: AppDirectPeerIdentityRow.textBinding(
                fields: $operatorSurface.directPeerCommandFields,
                appSettings: appSettings,
                keyPath,
                storage: storage
            )
        )
        .appConnectionFieldLabel(label)
        .disabled(inputsLocked)
        .frame(maxWidth: 340, alignment: .leading)
    }
}
