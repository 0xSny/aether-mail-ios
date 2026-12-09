import SwiftUI

struct SettingsView: View {
    @Environment(AuthManager.self) private var authManager
    @Environment(AppState.self) private var appState
    @Environment(AppLockManager.self) private var lockManager
    @Environment(\.dismiss) private var dismiss

    @AppStorage(BackgroundSyncManager.backgroundRefreshEnabledKey) private var backgroundRefreshEnabled: Bool = true

    @State private var showAddAccountSheet = false
    @State private var cacheBytes: Int64 = 0
    @State private var feedbackMessage: String?
    @State private var showSignOutConfirm = false

    private var appVersionLabel: String {
        let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "-"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "-"
        return "v\(short) (Build \(build))"
    }

    var body: some View {
        @Bindable var state = appState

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

                Section("安全与同步") {
                    Toggle("面容 ID / 密码应用锁", isOn: Binding(
                        get: { lockManager.isLockEnabled },
                        set: { newValue in
                            if newValue {
                                Task {
                                    if await lockManager.verifyBeforeEnabling() {
                                        lockManager.isLockEnabled = true
                                    }
                                }
                            } else {
                                lockManager.isLockEnabled = false
                            }
                        }
                    ))

                    Toggle("会话线程聚合", isOn: $state.collapseThreads)
                        .onChange(of: appState.collapseThreads) { _, _ in
                            Task { await appState.loadEmails(reset: true) }
                        }

                    Toggle("后台定时拉取与本地通知", isOn: $backgroundRefreshEnabled)
                        .onChange(of: backgroundRefreshEnabled) { _, enabled in
                            if enabled {
                                Task {
                                    _ = await BackgroundSyncManager.shared.requestNotificationPermission()
                                    BackgroundSyncManager.shared.scheduleNextRefresh()
                                }
                            }
                        }

                    Button {
                        Task {
                            let granted = await BackgroundSyncManager.shared.requestNotificationPermission()
                            if granted {
                                await BackgroundSyncManager.shared.sendTestNotification()
                                feedbackMessage = "已发送测试通知（2 秒后弹出）"
                            } else {
                                feedbackMessage = "未获得通知权限，请在系统设置中开启"
                            }
                        }
                    } label: {
                        Label("发送测试本地通知", systemImage: "bell.badge")
                    }
                }

                Section("离线缓存") {
                    HStack {
                        Text("本地缓存占用")
                        Spacer()
                        Text(ByteCountFormatter.string(fromByteCount: cacheBytes, countStyle: .file))
                            .foregroundStyle(.secondary)
                    }

                    Button(role: .destructive) {
                        Task {
                            await appState.clearLocalCache()
                            cacheBytes = await appState.localCacheSizeBytes()
                            feedbackMessage = "已清空本地离线缓存"
                        }
                    } label: {
                        Text("清除本地缓存")
                    }
                }

                if let feedbackMessage {
                    Section {
                        Text(feedbackMessage)
                            .font(.caption)
                            .foregroundStyle(AetherTheme.cyan)
                    }
                }

                Section("关于") {
                    HStack {
                        Text("版本")
                        Spacer()
                        Text(appVersionLabel)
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
                            showSignOutConfirm = true
                        } label: {
                            Text("退出当前账号")
                                .frame(maxWidth: .infinity, alignment: .center)
                        }
                        .confirmationDialog(
                            "退出后将删除此账号在本机的登录信息和离线缓存。",
                            isPresented: $showSignOutConfirm,
                            titleVisibility: .visible
                        ) {
                            Button("退出当前账号", role: .destructive) {
                                authManager.signOutActive()
                                dismiss()
                            }
                            Button("取消", role: .cancel) {}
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
            .task {
                cacheBytes = await appState.localCacheSizeBytes()
            }
            .sheet(isPresented: $showAddAccountSheet) {
                LoginView(isPresentedSheet: true)
            }
        }
    }
}
