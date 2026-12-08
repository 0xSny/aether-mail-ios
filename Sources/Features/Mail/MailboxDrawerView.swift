import SwiftUI

struct MailboxSidebarView: View {
    @Environment(AuthManager.self) private var authManager
    @Environment(AppState.self) private var appState

    let account: MailAccount
    let onSelectMailbox: () -> Void
    let onOpenSettings: () -> Void

    @State private var showAccountSwitcher = false
    @State private var showAddAccount = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            accountHeader
                .padding(.horizontal, 16)
                .padding(.top, 16)
                .padding(.bottom, 12)

            Divider()
                .overlay(AetherTheme.hairline)

            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    Text("文件夹")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 16)
                        .padding(.top, 14)
                        .padding(.bottom, 4)

                    if appState.isLoadingMailboxes && appState.mailboxes.isEmpty {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("正在加载...")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                    } else {
                        ForEach(appState.mailboxes) { mailbox in
                            let isSelected = appState.selectedMailboxId == mailbox.id
                            Button {
                                Haptics.selection()
                                onSelectMailbox()
                                Task {
                                    await appState.selectMailbox(mailbox)
                                }
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: mailbox.systemImage)
                                        .font(.system(size: 16, weight: .medium))
                                        .frame(width: 24)
                                        .foregroundStyle(isSelected ? AetherTheme.indigo : .secondary)

                                    Text(mailbox.displayName)
                                        .font(.subheadline.weight(isSelected ? .semibold : .regular))
                                        .foregroundStyle(.primary)

                                    Spacer()

                                    if mailbox.unreadEmails > 0 {
                                        Text("\(mailbox.unreadEmails)")
                                            .font(.caption2.weight(.bold))
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 3)
                                            .background(isSelected ? AetherTheme.indigo : AetherTheme.indigo.opacity(0.18))
                                            .foregroundStyle(isSelected ? .white : AetherTheme.indigo)
                                            .clipShape(Capsule())
                                    } else if mailbox.totalEmails > 0 {
                                        Text("\(mailbox.totalEmails)")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 11)
                                .background(isSelected ? AetherTheme.indigo.opacity(0.14) : Color.clear)
                                .clipShape(RoundedRectangle(cornerRadius: 12))
                                .padding(.horizontal, 8)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(.bottom, 20)
            }

            Divider()
                .overlay(AetherTheme.hairline)

            HStack {
                HStack(spacing: 6) {
                    Circle()
                        .fill(appState.isSSEConnected ? Color.green : Color.orange)
                        .frame(width: 7, height: 7)
                    Text(appState.isSSEConnected ? "SSE 实时推送中" : "同步待命")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Button {
                    Haptics.light()
                    onOpenSettings()
                } label: {
                    Label("设置", systemImage: "gearshape.fill")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(AetherTheme.indigo)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
        }
        .background(AetherTheme.surface)
        .sheet(isPresented: $showAddAccount) {
            LoginView(isPresentedSheet: true)
        }
    }

    private var accountHeader: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Circle()
                    .fill(AetherTheme.avatarGradient(for: account.email))
                    .frame(width: 42, height: 42)
                    .overlay(
                        Text(account.initials)
                            .font(.headline.bold())
                            .foregroundStyle(.white)
                    )

                Button {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                        showAccountSwitcher.toggle()
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 4) {
                            Text(account.displayName)
                                .font(.headline)
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Image(systemName: showAccountSwitcher ? "chevron.up" : "chevron.down")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.secondary)
                        }
                        Text(account.email)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .buttonStyle(.plain)

                Spacer()
            }

            if showAccountSwitcher {
                VStack(spacing: 6) {
                    ForEach(authManager.accounts) { item in
                        Button {
                            Haptics.selection()
                            authManager.switchAccount(to: item)
                            onSelectMailbox()
                        } label: {
                            HStack(spacing: 10) {
                                Circle()
                                    .fill(AetherTheme.avatarGradient(for: item.email))
                                    .frame(width: 28, height: 28)
                                    .overlay(
                                        Text(item.initials)
                                            .font(.caption.bold())
                                            .foregroundStyle(.white)
                                    )
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(item.displayName)
                                        .font(.caption.weight(.semibold))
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
                            .padding(.vertical, 6)
                            .padding(.horizontal, 8)
                            .background(AetherTheme.elevatedSurface)
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                        }
                        .buttonStyle(.plain)
                    }

                    Button {
                        showAddAccount = true
                    } label: {
                        Label("添加新邮箱账号", systemImage: "plus.circle.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(AetherTheme.indigo)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 6)
                            .padding(.horizontal, 8)
                    }
                    .buttonStyle(.plain)
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }
}
