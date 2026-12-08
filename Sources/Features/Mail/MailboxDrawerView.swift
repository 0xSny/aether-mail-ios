import SwiftUI

struct MailboxDrawerView: View {
    @Environment(AuthManager.self) private var authManager
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    let account: MailAccount
    let onOpenSettings: () -> Void

    @State private var showAccountSwitcher = false
    @State private var showAddAccount = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 12) {
                        Circle()
                            .fill(AetherTheme.brandGradient)
                            .frame(width: 42, height: 42)
                            .overlay(
                                Text(account.initials)
                                    .font(.headline.bold())
                                    .foregroundStyle(.white)
                            )

                        Button {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                showAccountSwitcher.toggle()
                            }
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 4) {
                                    Text(account.displayName)
                                        .font(.headline)
                                        .foregroundStyle(.primary)
                                    Image(systemName: showAccountSwitcher ? "chevron.up" : "chevron.down")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.secondary)
                                }
                                Text(account.email)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.plain)

                        Spacer()

                        Button {
                            onOpenSettings()
                        } label: {
                            Image(systemName: "gearshape.fill")
                                .foregroundStyle(AetherTheme.indigo)
                                .padding(8)
                                .background(AetherTheme.elevatedSurface)
                                .clipShape(Circle())
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.vertical, 4)

                    if showAccountSwitcher {
                        ForEach(authManager.accounts) { item in
                            Button {
                                authManager.switchAccount(to: item)
                                dismiss()
                            } label: {
                                HStack(spacing: 10) {
                                    Circle()
                                        .fill(AetherTheme.elevatedSurface)
                                        .frame(width: 28, height: 28)
                                        .overlay(
                                            Text(item.initials)
                                                .font(.caption.bold())
                                        )
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(item.displayName)
                                            .font(.subheadline)
                                            .foregroundStyle(.primary)
                                        Text(item.email)
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if item.id == authManager.activeAccountId {
                                        Image(systemName: "checkmark.circle.fill")
                                            .foregroundStyle(AetherTheme.indigo)
                                    }
                                }
                            }
                        }

                        Button {
                            showAddAccount = true
                        } label: {
                            Label("添加新邮箱账号", systemImage: "plus.circle.fill")
                                .font(.subheadline)
                                .foregroundStyle(AetherTheme.indigo)
                        }
                    }
                }

                Section("文件夹") {
                    if appState.isLoadingMailboxes && appState.mailboxes.isEmpty {
                        HStack {
                            ProgressView()
                            Text("正在加载文件夹...")
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        ForEach(appState.mailboxes) { mailbox in
                            Button {
                                Task {
                                    await appState.selectMailbox(mailbox)
                                }
                                dismiss()
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: mailbox.systemImage)
                                        .frame(width: 22)
                                        .foregroundStyle(
                                            appState.selectedMailboxId == mailbox.id
                                                ? AetherTheme.indigo
                                                : .secondary
                                        )

                                    Text(mailbox.displayName)
                                        .foregroundStyle(.primary)
                                        .fontWeight(appState.selectedMailboxId == mailbox.id ? .semibold : .regular)

                                    Spacer()

                                    if mailbox.unreadEmails > 0 {
                                        Text("\(mailbox.unreadEmails)")
                                            .font(.caption.weight(.semibold))
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 3)
                                            .background(AetherTheme.indigo.opacity(0.18))
                                            .foregroundStyle(AetherTheme.indigo)
                                            .clipShape(Capsule())
                                    } else if mailbox.totalEmails > 0 {
                                        Text("\(mailbox.totalEmails)")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("邮箱与文件夹")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .sheet(isPresented: $showAddAccount) {
                LoginView(isPresentedSheet: true)
            }
        }
    }
}
