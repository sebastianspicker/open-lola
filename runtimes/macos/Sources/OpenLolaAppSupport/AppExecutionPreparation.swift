// Supports AppExecutionPreparation launch and evidence handling, keeping process details out of the primary operator surface.
import Foundation
import OpenLolaCore

@MainActor
extension AppExecutionController {
    @discardableResult
    func writePlanOrLogError(from operatorSurface: NativeAppShellOperatorPrototypeState) -> Bool {
        do {
            let result = try operatorSurface.localRehearsal.writeTwoPeerRunPlanArtifactResult(
                to: URL(fileURLWithPath: settings.planPath),
                runDirectory: URL(fileURLWithPath: settings.planPath)
                    .deletingLastPathComponent()
                    .path,
                mode: .preserveExistingIfSemanticallyEqual
            )
            status = result.writtenCount == 0 ? "Plan unchanged." : "Plan written."
            phase = .planWritten
            lastError = nil
            return true
        } catch {
            lastError = AppRunFailureMessage.describe(error)
            status = "Plan write failed."
            phase = .runFailed
            return false
        }
    }

    func prepareExecution(from operatorSurface: NativeAppShellOperatorPrototypeState) -> Bool {
        switch operatorSurface.sessionMode.appExecutionRoute {
        case .directMacPeer:
            return writePlanOrLogError(from: operatorSurface)
        case .windowsLoLa, .externalConnector:
            return true
        case .unsupportedExternalConnector:
            return false
        }
    }
}
