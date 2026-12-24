// Composes the app scene body, separating window and command setup from the root content view.
import SwiftUI

extension OpenLolaAppScene {
    @SceneBuilder
    public var body: some Scene {
        mainWindowScene
        receiverWindowScene
        settingsScene
    }

    private var mainWindowScene: some Scene {
        Window("Open LoLa", id: "main") {
            mainWindowContent.modifier(AppAppearanceModifier())
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1280, height: 860)
        .commands {
            CommandMenu("Open LoLa") {
                ForEach(AppMenuActionHandling.renderedActions(from: surfaceContract.actions), id: \.id) { action in
                    appMenuActionButton(action)
                }
            }
        }
    }

    private var receiverWindowScene: some Scene {
        Window("Local Preview", id: "receiver") {
            AppReceiverWindowView(
                operatorSurface: $operatorSurface,
                previewState: previewState
            )
            .onAppear(perform: installQuitGuard)
            .modifier(AppAppearanceModifier())
        }
        .defaultSize(width: 920, height: 680)
    }

    private var settingsScene: some Scene {
        Settings {
            AppShellSettingsView(
                configuration: report.configuration,
                operatorSurface: $operatorSurface,
                executionController: executionController,
                previewState: previewState,
                appSettings: appSettings
            )
            .modifier(AppAppearanceModifier())
        }
    }

    private var mainWindowContent: some View {
        AppShellRootView(
            report: report,
            operatorSurface: $operatorSurface,
            dependencies: AppShellRootDependencies(
                executionController: executionController,
                previewState: previewState,
                inventoryController: inventoryController,
                appSettings: appSettings,
                contract: surfaceContract,
                syntheticMetricsRefreshState: syntheticMetricsRefreshState,
                refreshReport: refreshSyntheticMetrics,
                refreshInventory: refreshInventory,
                requestStop: requestStop
            )
        )
        .task { await refreshSyntheticMetricsAsync() }
        .task { refreshInventory() }
        .onAppear(perform: installQuitGuard)
        .background(AppMainWindowReader(mainWindow: mainWindow))
        .modifier(AppStopConfirmationDialog(confirmation: stopConfirmation, question: .quit))
        .modifier(AppStopConfirmationDialog(confirmation: stopConfirmation, question: .stop))
    }
}
