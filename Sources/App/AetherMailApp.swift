import SwiftUI

@main
struct AetherMailApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("appearance_mode") private var appearanceRaw: String = AppearanceMode.dark.rawValue

    @State private var authManager = AuthManager()
    @State private var appState = AppState()

    private var appearance: AppearanceMode {
        AppearanceMode(rawValue: appearanceRaw) ?? .dark
    }

    var body: some Scene {
        WindowGroup {
            Group {
                if let account = authManager.activeAccount {
                    MailRootView(account: account)
                } else {
                    LoginView()
                }
            }
            .environment(authManager)
            .environment(appState)
            .preferredColorScheme(appearance.colorScheme)
            .tint(AetherTheme.indigo)
            .onAppear {
                appState.bind(authManager: authManager)
            }
            .onOpenURL { url in
                authManager.handleIncomingURL(url)
            }
            .onChange(of: scenePhase) { _, newPhase in
                switch newPhase {
                case .active:
                    if authManager.activeAccount != nil {
                        appState.startLiveSync()
                    }
                case .background:
                    appState.stopLiveSync()
                default:
                    break
                }
            }
        }
    }
}
