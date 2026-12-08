import SwiftUI

@main
struct AetherMailApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("appearance_mode") private var appearanceRaw: String = AppearanceMode.dark.rawValue

    @State private var authManager = AuthManager()
    @State private var appState = AppState()
    @State private var lockManager = AppLockManager()

    private var appearance: AppearanceMode {
        AppearanceMode(rawValue: appearanceRaw) ?? .dark
    }

    var body: some Scene {
        WindowGroup {
            ZStack {
                Group {
                    if let account = authManager.activeAccount {
                        MailRootView(account: account)
                    } else {
                        LoginView()
                    }
                }
                .environment(authManager)
                .environment(appState)
                .environment(lockManager)

                if lockManager.isLocked {
                    AppLockView()
                        .environment(lockManager)
                        .transition(.opacity)
                        .zIndex(99)
                }
            }
            .preferredColorScheme(appearance.colorScheme)
            .tint(AetherTheme.indigo)
            .onAppear {
                appState.bind(authManager: authManager)
                BackgroundSyncManager.shared.onNotificationEmailTapped = { emailId in
                    authManager.pendingDeepLinkEmailId = emailId
                }
            }
            .onOpenURL { url in
                authManager.handleIncomingURL(url)
            }
            .onChange(of: scenePhase) { _, newPhase in
                switch newPhase {
                case .active:
                    if authManager.activeAccount != nil {
                        appState.startLiveSync()
                        Task { await appState.incrementalSync() }
                    }
                    if lockManager.isLocked {
                        Task { await lockManager.authenticate() }
                    }
                case .background:
                    appState.stopLiveSync()
                    lockManager.lockIfEnabled()
                    BackgroundSyncManager.shared.scheduleNextRefresh()
                default:
                    break
                }
            }
        }
    }
}
