import SwiftUI

struct MailRootView: View {
    @Environment(AuthManager.self) private var authManager
    @Environment(AppState.self) private var appState

    let account: MailAccount

    @State private var showMailboxSheet = false
    @State private var showComposeSheet = false
    @State private var showSettingsSheet = false
    @State private var selectedEmailId: String?

    var body: some View {
        NavigationStack {
            EmailListView(selectedEmailId: $selectedEmailId)
                .navigationTitle(appState.selectedMailbox?.displayName ?? "收件箱")
                .navigationBarTitleDisplayMode(.large)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button {
                            showMailboxSheet = true
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "line.3.horizontal")
                                if appState.isSSEConnected {
                                    Circle()
                                        .fill(Color.green)
                                        .frame(width: 7, height: 7)
                                }
                            }
                        }
                        .accessibilityLabel("切换文件夹")
                    }

                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            showComposeSheet = true
                        } label: {
                            Image(systemName: "square.and.pencil")
                                .fontWeight(.semibold)
                        }
                        .accessibilityLabel("写新邮件")
                    }
                }
                .navigationDestination(item: $selectedEmailId) { emailId in
                    EmailDetailView(emailId: emailId)
                }
        }
        .task(id: account.id) {
            await appState.bootstrapIfNeeded(for: account)
            consumePendingDeepLink()
        }
        .onChange(of: authManager.pendingDeepLinkEmailId) { _, _ in
            consumePendingDeepLink()
        }
        .sheet(isPresented: $showMailboxSheet) {
            MailboxDrawerView(
                account: account,
                onOpenSettings: {
                    showMailboxSheet = false
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                        showSettingsSheet = true
                    }
                }
            )
            .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showComposeSheet) {
            ComposeView(mode: .new)
        }
        .sheet(isPresented: $showSettingsSheet) {
            SettingsView()
        }
    }

    private func consumePendingDeepLink() {
        if let id = authManager.pendingDeepLinkEmailId {
            selectedEmailId = id
            authManager.pendingDeepLinkEmailId = nil
        }
    }
}
