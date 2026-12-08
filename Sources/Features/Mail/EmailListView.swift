import SwiftUI
import UIKit

struct EmailListView: View {
    @Environment(AppState.self) private var appState
    @Binding var selectedEmailId: String?

    var body: some View {
        @Bindable var state = appState

        ZStack {
            AetherTheme.background.ignoresSafeArea()

            if appState.isLoadingEmails && appState.emails.isEmpty {
                VStack(spacing: 12) {
                    ProgressView()
                    Text("正在同步邮件...")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            } else if appState.emails.isEmpty {
                ContentUnavailableView {
                    Label("暂无邮件", systemImage: "tray")
                } description: {
                    Text(appState.searchQuery.isEmpty ? "当前文件夹为空，下拉可刷新。" : "没有匹配“\(appState.searchQuery)”的邮件。")
                } actions: {
                    if let banner = appState.errorBanner {
                        Text(banner)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                    Button("重新加载") {
                        Task { await appState.refreshAll() }
                    }
                    .buttonStyle(.borderedProminent)
                }
            } else {
                List {
                    if appState.isOfflineMode {
                        Section {
                            HStack(spacing: 8) {
                                Image(systemName: "wifi.slash")
                                    .foregroundStyle(.orange)
                                Text("离线模式 · 当前显示本地缓存邮件")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .listRowBackground(AetherTheme.surface)
                    } else if let error = appState.errorBanner {
                        Section {
                            HStack(spacing: 8) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundStyle(.orange)
                                Text(error)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .listRowBackground(AetherTheme.surface)
                    }

                    ForEach(appState.emails) { email in
                        let threadCount = email.threadId.flatMap { appState.threadCounts[$0] } ?? 1
                        Button {
                            selectedEmailId = email.id
                        } label: {
                            EmailRowView(email: email, threadCount: threadCount)
                        }
                        .listRowBackground(AetherTheme.background)
                        .swipeActions(edge: .leading, allowsFullSwipe: true) {
                            Button {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                Task {
                                    await appState.markRead(email.id, isRead: email.isUnread)
                                }
                            } label: {
                                Label(email.isUnread ? "标为已读" : "标为未读", systemImage: email.isUnread ? "envelope.open" : "envelope.badge")
                            }
                            .tint(AetherTheme.indigo)

                            Button {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                Task {
                                    await appState.toggleFlag(email.id)
                                }
                            } label: {
                                Label(email.isFlagged ? "取消星标" : "加星标", systemImage: email.isFlagged ? "star.slash" : "star.fill")
                            }
                            .tint(.orange)
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            Button(role: .destructive) {
                                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                                Task {
                                    await appState.deleteEmail(email.id)
                                }
                            } label: {
                                Label("删除", systemImage: "trash")
                            }

                            if appState.archiveMailboxId != nil {
                                Button {
                                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                    Task {
                                        await appState.archiveEmail(email.id)
                                    }
                                } label: {
                                    Label("归档", systemImage: "archivebox")
                                }
                                .tint(AetherTheme.cyan)
                            }
                        }
                    }

                    if appState.hasMoreEmails {
                        HStack {
                            Spacer()
                            if appState.isLoadingMore {
                                ProgressView()
                            } else {
                                Button("加载更多邮件") {
                                    Task { await appState.loadEmails(reset: false) }
                                }
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(AetherTheme.indigo)
                            }
                            Spacer()
                        }
                        .listRowBackground(AetherTheme.background)
                        .onAppear {
                            Task { await appState.loadEmails(reset: false) }
                        }
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .refreshable {
                    await appState.refreshAll()
                }
            }
        }
        .searchable(text: $state.searchQuery, prompt: "搜索主题、发件人或正文")
        .onSubmit(of: .search) {
            Task { await appState.loadEmails(reset: true) }
        }
        .onChange(of: appState.searchQuery) { _, newValue in
            if newValue.isEmpty {
                Task { await appState.loadEmails(reset: true) }
            }
        }
    }
}
