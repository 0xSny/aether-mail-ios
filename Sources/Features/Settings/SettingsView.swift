import SwiftUI

struct SettingsView: View {
    @Environment(AuthManager.self) private var authManager
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    @AppStorage("appearance_mode") private var appearanceRaw: String = AppearanceMode.dark.rawValue
    @State private var showAddAccountSheet = false

    var body: some View {
        NavigationStack {
            List {
                if let active = authManager.activeAccount {
                    Section("当前账号") {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(active.displayName)
                                .font(.headline)
                            Text(active.email)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            HStack(spacing: 8) {
                                Label(active.serverURL, systemImage: "server.rack")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            HStack(spacing: 8) {
                                Text(active.auth.label)
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(AetherTheme.indigo.opacity(0.18))
                                    .foregroundStyle(AetherTheme.indigo)
                                    .clipShape(Capsule())

                                HStack(spacing: 4) {
                                    Circle()
                                        .fill(appState.isSSEConnected ? Color.green : Color.orange)
                                        .frame(width: 7, height: 7)
                                    Text(appState.isSSEConnected ? "SSE 实时推送已连接" : "SSE 待命")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }

                Section("多账号切换") {
                    ForEach(authManager.accounts) { account in
                        Button {
                            authManager.switchAccount(to: account)
                            dismiss()
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(account.displayName)
                                        .foregroundStyle(.primary)
                                    Text(account.email)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if account.id == authManager.activeAccountId {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(AetherTheme.indigo)
                                }
                            }
                        }
                    }

                    Button {
                        showAddAccountSheet = true
                    } label: {
                        Label("添加其他邮箱账号", systemImage: "plus.circle.fill")
                            .foregroundStyle(AetherTheme.indigo)
                    }
                }

                Section("外观") {
                    Picker("主题模式", selection: $appearanceRaw) {
                        ForEach(AppearanceMode.allCases) { mode in
                            Text(mode.title).tag(mode.rawValue)
                        }
                    }
                }

                Section("关于") {
                    HStack {
                        Text("版本")
                        Spacer()
                        Text("v0.1.0 (Build 100)")
                            .foregroundStyle(.secondary)
                    }
                    HStack {
                        Text("协议")
                        Spacer()
                        Text("JMAP (RFC 8620 / 8621)")
                            .foregroundStyle(.secondary)
                    }
                }

                if authManager.activeAccount != nil {
                    Section {
                        Button(role: .destructive) {
                            authManager.signOutActive()
                            dismiss()
                        } label: {
                            Text("退出当前账号")
                                .frame(maxWidth: .infinity, alignment: .center)
                        }
                    }
                }
            }
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .sheet(isPresented: $showAddAccountSheet) {
                LoginView(isPresentedSheet: true)
            }
        }
    }
}
