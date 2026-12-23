// Declares the operator app scene, keeping application lifecycle setup separate from operator screens.
import AppKit
import OpenLolaCore
import SwiftUI

/// Owns the operator scene state, menus, persisted settings, and runtime controllers.
public struct OpenLolaAppScene: Scene {
    @Environment(\.openWindow) private var openWindow
    @State var report = NativeAppShellReport.placeholder()
    @State var operatorSurface: NativeAppShellOperatorPrototypeState
    @State var executionController: AppExecutionController
    @State var previewState: AppPreviewReceiverState
    @State var inventoryController = AppLocalOperatorInventoryController()
    @State var appSettings: AppSettings
    @State var syntheticMetricsRefreshState = AppSyntheticMetricsRefreshState.idle
    @State var stopConfirmation = AppStopConfirmation()
    @State var mainWindow = AppMainWindow()
    let surfaceContract = NativeAppShellSurfaceContract.releaseReadiness
    let appDelegate: OpenLolaApplicationDelegate?

    public init() {
        self.init(appDelegate: nil)
    }

    public init(appDelegate: OpenLolaApplicationDelegate) {
        self.init(appDelegate: Optional(appDelegate))
    }

    private init(appDelegate: OpenLolaApplicationDelegate?) {
        self.appDelegate = appDelegate
        AppMenuActionHandling.logOmittedActions(from: NativeAppShellSurfaceContract.releaseReadiness.actions)
        let previewState = AppShellStoredDefaults.previewReceiverState()
        let executionController = AppExecutionController(settings: AppShellStoredDefaults.executionSettings())
        let appSettings = AppSettings()
        let remoteInventory = AppShellStoredDefaults.remoteInventoryLoad()
        appSettings.storedSettingsNotices.append(contentsOf: remoteInventory.notices)
        _operatorSurface = State(
            initialValue: AppShellStoredDefaults.placeholderOperatorSurface(remoteInventory: remoteInventory.fields)
        )
        _executionController = State(initialValue: executionController)
        _previewState = State(initialValue: previewState)
        _appSettings = State(initialValue: appSettings)
    }

}

extension OpenLolaAppScene {
    @ViewBuilder
    func appMenuActionButton(_ action: NativeAppShellSurfaceAction) -> some View {
        switch AppMenuActionGroup(actionID: action.id) {
        case .refresh:
            refreshMenuActionButton(action)
        case .preparation:
            preparationMenuActionButton(action)
        case .transport:
            transportMenuActionButton(action)
        case .validation:
            validationMenuActionButton(action)
        case .preview:
            previewMenuActionButton(action)
        case .unsupported:
            EmptyView()
        }
    }

    @ViewBuilder
    func refreshMenuActionButton(_ action: NativeAppShellSurfaceAction) -> some View {
        switch action.id {
        case "refresh-synthetic-metrics":
            menuButton(action) { refreshSyntheticMetrics() }
        case "refresh-local-media-inventory":
            menuButton(action) { refreshInventory() }
        default:
            EmptyView()
        }
    }

    @ViewBuilder
    func preparationMenuActionButton(_ action: NativeAppShellSurfaceAction) -> some View {
        switch action.id {
        case "arm-execution":
            let reason = AppMenuActionPolicy.armDisabledReason(
                sessionMode: operatorSurface.sessionMode,
                isRunning: executionController.isRunning
            )
            menuButton(action, disabled: reason != nil, help: reason) {
                executionController.armedForExecution.toggle()
            }
        case "write-two-peer-plan":
            let reason = AppMenuActionPolicy.writePlanDisabledReason(
                sessionMode: operatorSurface.sessionMode,
                isRunning: executionController.isRunning
            )
            menuButton(action, disabled: reason != nil, help: reason) {
                _ = executionController.writePlanOrLogError(from: operatorSurface)
            }
        case "dry-run-supervisor":
            let reason = AppMenuActionPolicy.dryRunDisabledReason(
                sessionMode: operatorSurface.sessionMode,
                planIsConfigured: operatorPlanIsConfigured,
                isRunning: executionController.isRunning
            )
            menuButton(action, disabled: reason != nil, help: reason) {
                if executionController.prepareExecution(from: operatorSurface) {
                    operatorSurface.commandIntent = .handoffRequested
                    executionController.dryRun(operatorSurface: operatorSurface)
                }
            }
        case "set-handoff-intent":
            let reason = AppMenuActionPolicy.handoffIntentDisabledReason(
                planIsConfigured: operatorPlanIsConfigured,
                isRunning: executionController.isRunning
            )
            menuButton(action, disabled: reason != nil, help: reason) {
                operatorSurface.commandIntent = .handoffRequested
            }
        default:
            EmptyView()
        }
    }

    @ViewBuilder
    func transportMenuActionButton(_ action: NativeAppShellSurfaceAction) -> some View {
        switch action.id {
        case "start-armed-supervisor":
            let readiness = AppStartReadiness(
                sessionMode: operatorSurface.sessionMode,
                planIsConfigured: operatorPlanIsConfigured,
                isRunning: executionController.isRunning,
                armedForExecution: executionController.armedForExecution,
                lastValidationResult: executionController.lastValidationResult,
                hasValidatedRuntimeEvidence: executionController.hasValidatedRuntimeEvidence
            )
            let reason = AppMenuActionPolicy.startDisabledReason(readiness)
            menuButton(action, disabled: reason != nil, help: reason) {
                if executionController.prepareExecution(from: operatorSurface) {
                    if executionController.startArmed(operatorSurface: operatorSurface) {
                        operatorSurface.commandIntent = .runRequested
                    } else {
                        operatorSurface.commandIntent = .idle
                    }
                }
            }
        case "stop-supervisor-run":
            let reason = AppMenuActionPolicy.stopDisabledReason(isRunning: executionController.isRunning)
            menuButton(action, disabled: reason != nil, help: reason) {
                requestStop()
            }
        default:
            EmptyView()
        }
    }

    @ViewBuilder
    func validationMenuActionButton(_ action: NativeAppShellSurfaceAction) -> some View {
        switch action.id {
        case "validate-supervisor-report":
            let validationReadiness = executionController.validationReadiness(operatorSurface: operatorSurface)
            let reason = AppMenuActionPolicy.validateDisabledReason(
                validationUnavailableMessage: validationReadiness.unavailableMessage
            )
            menuButton(action, disabled: reason != nil, help: reason) {
                executionController.validateReport(operatorSurface: operatorSurface)
            }
        case "clear-command-intent":
            menuButton(action) { operatorSurface.commandIntent = .idle }
        default:
            EmptyView()
        }
    }

    @ViewBuilder
    func previewMenuActionButton(_ action: NativeAppShellSurfaceAction) -> some View {
        switch action.id {
        case "open-local-preview-window":
            menuButton(action, help: AppPreviewWindowRequestFeedback.menuHelp) {
                previewState.requestPreviewWindow()
                openWindow(id: "receiver")
            }
        default:
            EmptyView()
        }
    }

    func menuButton(
        _ action: NativeAppShellSurfaceAction,
        disabled: Bool = false,
        help: String? = nil,
        perform: @escaping () -> Void
    ) -> some View {
        Button(action.title, action: perform)
            .disabled(disabled)
            .help(help ?? action.title)
            .modifier(AppMenuKeyboardShortcut(shortcut: action.keyboardShortcut))
    }

    func refreshInventory() {
        inventoryController.refresh(currentSurface: operatorSurface) { nextSurface in
            operatorSurface = AppLocalOperatorInventoryRefreshMergePolicy.merge(
                current: operatorSurface,
                refreshResult: nextSurface
            )
        }
    }

    func refreshSyntheticMetrics() {
        Task { await refreshSyntheticMetricsAsync() }
    }

    @MainActor
    func refreshSyntheticMetricsAsync() async {
        guard !syntheticMetricsRefreshState.isRefreshing else {
            return
        }
        syntheticMetricsRefreshState = .refreshing
        report = await Task.detached {
            NativeAppShellSyntheticSmoke.run()
        }.value
        syntheticMetricsRefreshState = .refreshed
    }

    var operatorPlanIsConfigured: Bool {
        AppOperatorPrototypePlan.make(operatorSurface: operatorSurface).isConfigured
    }

    @MainActor
    func installQuitGuard() {
        mainWindow.open = { openWindow(id: "main") }
        stopConfirmation.window = mainWindow.questionWindow
        stopConfirmation.actions = AppStopQuestionActions(
            isRunning: { executionController.isRunning },
            needsStopConfirmation: {
                AppTransportStopConfirmationPolicy.requiresConfirmation(
                    isRunning: executionController.isRunning,
                    lastRunWasDryRun: executionController.lastRunWasDryRun
                )
            },
            stop: {
                executionController.stop()
                operatorSurface.commandIntent = .stopRequested
            },
            quit: {
                Task {
                    await mainWindow.sheetHasClosed()
                    appDelegate?.allowNextTerminate = true
                    NSApplication.shared.terminate(nil)
                    // Reached only when the app stays open: the next quit during a run has to ask again.
                    appDelegate?.allowNextTerminate = false
                }
            }
        )
        guard let appDelegate else {
            return
        }
        appDelegate.shouldRequestTerminationConfirmation = {
            executionController.isRunning && !appDelegate.allowNextTerminate
        }
        appDelegate.requestTerminationConfirmation = {
            stopConfirmation.request(.quit)
        }
        appDelegate.willTerminate = {
            if AppSessionStopPolicy.stopsRunningSession(for: .applicationTermination) {
                executionController.tearDown()
            }
        }
    }

    @MainActor
    func requestStop() {
        guard executionController.isRunning else {
            return
        }
        installQuitGuard()
        stopConfirmation.request(.stop)
    }
}

@MainActor
/// Coordinates application-level termination with the operator stop-confirmation flow.
public final class OpenLolaApplicationDelegate: NSObject, NSApplicationDelegate {
    var allowNextTerminate = false
    var shouldRequestTerminationConfirmation: () -> Bool = { false }
    var requestTerminationConfirmation: () -> Void = {}
    var willTerminate: () -> Void = {}

    public override init() {
        super.init()
    }

    public func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard shouldRequestTerminationConfirmation() else {
            return .terminateNow
        }
        requestTerminationConfirmation()
        return .terminateCancel
    }

    public func applicationWillTerminate(_ notification: Notification) {
        willTerminate()
    }
}

struct AppStartReadiness {
    var sessionMode: NativeAppShellSessionMode
    var planIsConfigured: Bool
    var isRunning: Bool
    var armedForExecution: Bool
    var lastValidationResult: AppValidationResult
    var hasValidatedRuntimeEvidence: Bool
}
