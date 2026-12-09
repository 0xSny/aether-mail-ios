import SwiftUI

struct EmailListView: View {
    @Environment(AppState.self) private var appState
    @Binding var selectedEmailId: String?
    @Binding var isEditMode: Bool
    @Binding var selectedIds: Set<String>
    var onContextCompose: (ComposeMode) -> Void

    /// Last query actually sent to the server, so the debounce does not re-query unchanged text.
    @State private var lastSearchedQuery = ""

    var body: some View {
        @Bindable var state = appState
        let visibleEmails = appState.filteredEmails

        ZStack {
            AetherTheme.background.ignoresSafeArea()

            VStack(spacing: 0) {
                if !appState.emails.isEmpty {
                    filterStrip
                }

                if appState.isLoadingEmails && appState.emails.isEmpty {
                    List {
                        ForEach(0..<8, id: \.self) { _ in
                            SkeletonEmailRow()
                                .listRowBackground(AetherTheme.background)
                        }
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                } else if visibleEmails.isEmpty {
                    ContentUnavailableView {
                        Label(
                            appState.activeFilter == .all ? "暂无邮件" : "无匹配筛选的邮件",
                            systemImage: appState.activeFilter == .all ? "tray" : appState.activeFilter.systemImage
                        )
                    } description: {
                        if appState.activeFilter != .all {
                            Text("当前“\(appState.activeFilter.title)”筛选条件下没有邮件。")
                        } else {
                            Text(appState.searchQuery.isEmpty ? "当前文件夹为空，下拉可刷新。" : "没有匹配“\(appState.searchQuery)”的邮件。")
                        }
                    } actions: {
                        if appState.activeFilter != .all {
                            Button("查看全部") {
                                withAnimation { appState.activeFilter = .all }
                            }
                            .buttonStyle(.borderedProminent)
                        } else {
                            Button("重新加载") {
                                Task { await appState.refreshAll() }
                            }
                            .buttonStyle(.borderedProminent)
                        }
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

                        ForEach(visibleEmails) { email in
                            let threadCount = email.threadId.flatMap { appState.threadCounts[$0] } ?? 1
                            let isSelected = selectedIds.contains(email.id)
                            Button {
                                if isEditMode {
                                    Haptics.selection()
                                    if isSelected {
                                        selectedIds.remove(email.id)
                                    } else {
                                        selectedIds.insert(email.id)
                                    }
                                } else {
                                    selectedEmailId = email.id
                                }
                            } label: {
                                EmailRowView(
                                    email: email,
                                    threadCount: threadCount,
                                    isEditMode: isEditMode,
                                    isSelected: isSelected
                                )
                            }
                            .listRowBackground(
                                isSelected ? AetherTheme.indigo.opacity(0.12) : AetherTheme.background
                            )
                            .swipeActions(edge: .leading, allowsFullSwipe: !isEditMode) {
                                if !isEditMode {
                                    Button {
                                        Haptics.light()
                                        Task {
                                            await appState.markRead(email.id, isRead: email.isUnread)
                                        }
                                    } label: {
                                        Label(
                                            email.isUnread ? "标为已读" : "标为未读",
                                            systemImage: email.isUnread ? "envelope.open" : "envelope.badge"
                                        )
                                    }
                                    .tint(AetherTheme.indigo)

                                    Button {
                                        Haptics.light()
                                        Task {
                                            await appState.toggleFlag(email.id)
                                        }
                                    } label: {
                                        Label(
                                            email.isFlagged ? "取消星标" : "加星标",
                                            systemImage: email.isFlagged ? "star.slash" : "star.fill"
                                        )
                                    }
                                    .tint(.orange)
                                }
                            }
                            .swipeActions(edge: .trailing, allowsFullSwipe: !isEditMode) {
                                if !isEditMode {
                                    Button(role: .destructive) {
                                        appState.scheduleDelete(ids: [email.id])
                                    } label: {
                                        Label("删除", systemImage: "trash")
                                    }

                                    if appState.archiveMailboxId != nil {
                                        Button {
                                            appState.scheduleArchive(ids: [email.id])
                                        } label: {
                                            Label("归档", systemImage: "archivebox")
                                        }
                                        .tint(AetherTheme.cyan)
                                    }
                                }
                            }
                            .contextMenu {
                                Button {
                                    Haptics.light()
                                    Task { await appState.markRead(email.id, isRead: email.isUnread) }
                                } label: {
                                    Label(email.isUnread ? "标为已读" : "标为未读", systemImage: email.isUnread ? "envelope.open" : "envelope.badge")
                                }

                                Button {
                                    Haptics.light()
                                    Task { await appState.toggleFlag(email.id) }
                                } label: {
                                    Label(email.isFlagged ? "取消星标" : "加星标", systemImage: email.isFlagged ? "star.slash" : "star.fill")
                                }

                                Divider()

                                Button {
                                    Task {
                                        if let detail = try? await appState.fetchDetail(emailId: email.id) {
                                            onContextCompose(.reply(detail))
                                        }
                                    }
                                } label: {
                                    Label("回复", systemImage: "arrowshape.turn.up.left")
                                }

                                Button {
                                    Task {
                                        if let detail = try? await appState.fetchDetail(emailId: email.id) {
                                            onContextCompose(.forward(detail))
                                        }
                                    }
                                } label: {
                                    Label("转发", systemImage: "arrowshape.turn.up.right")
                                }

                                if appState.archiveMailboxId != nil {
                                    Button {
                                        appState.scheduleArchive(ids: [email.id])
                                    } label: {
                                        Label("归档", systemImage: "archivebox")
                                    }
                                }

                                Divider()

                                Button(role: .destructive) {
                                    appState.scheduleDelete(ids: [email.id])
                                } label: {
                                    Label("删除", systemImage: "trash")
                                }
                            } preview: {
                                EmailContextPreview(email: email)
                            }
                        }

                        if appState.hasMoreEmails && appState.activeFilter == .all {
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
        }
        .safeAreaInset(edge: .bottom) {
            if isEditMode {
                batchActionBar
            }
        }
        .searchable(text: $state.searchQuery, prompt: "搜索主题、发件人或正文")
        .onSubmit(of: .search) {
            lastSearchedQuery = appState.searchQuery
            Task { await appState.loadEmails(reset: true) }
        }
        .task(id: appState.searchQuery) {
            // Search as you type, debounced; clearing the field restores the folder immediately.
            let query = appState.searchQuery
            guard query != lastSearchedQuery else { return }
            if !query.isEmpty {
                try? await Task.sleep(for: .milliseconds(450))
            }
            guard !Task.isCancelled, query == appState.searchQuery, query != lastSearchedQuery else { return }
            lastSearchedQuery = query
            await appState.loadEmails(reset: true)
        }
    }

    private var filterStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(MailFilter.allCases) { filter in
                    let isSelected = appState.activeFilter == filter
                    let count = appState.count(for: filter)
                    Button {
                        Haptics.selection()
                        withAnimation(.easeInOut(duration: 0.18)) {
                            appState.activeFilter = filter
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: filter.systemImage)
                                .font(.caption2.weight(.semibold))
                            Text(filter.title)
                                .font(.caption.weight(.semibold))
                            if count > 0 && filter != .all {
                                Text("\(count)")
                                    .font(.caption2.weight(.bold))
                                    .opacity(0.85)
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(isSelected ? AnyShapeStyle(AetherTheme.brandGradient) : AnyShapeStyle(AetherTheme.surface))
                        .foregroundStyle(isSelected ? .white : .secondary)
                        .clipShape(Capsule())
                        .overlay(
                            Capsule()
                                .stroke(AetherTheme.border, lineWidth: isSelected ? 0 : 1)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
        .background(AetherTheme.background)
        .overlay(Divider().overlay(AetherTheme.hairline), alignment: .bottom)
    }

    private var batchActionBar: some View {
        let targets = Array(selectedIds)
        let allSelected = !appState.filteredEmails.isEmpty && targets.count == appState.filteredEmails.count

        return HStack(spacing: 0) {
            Button {
                Haptics.selection()
                if allSelected {
                    selectedIds.removeAll()
                } else {
                    selectedIds = Set(appState.filteredEmails.map(\.id))
                }
            } label: {
                VStack(spacing: 4) {
                    Image(systemName: allSelected ? "checkmark.circle.fill" : "checkmark.circle")
                    Text(allSelected ? "取消全选" : "全选")
                        .font(.caption2)
                }
                .frame(maxWidth: .infinity)
            }

            Button {
                Haptics.light()
                Task {
                    await appState.batchMarkRead(ids: targets, isRead: true)
                    selectedIds.removeAll()
                    isEditMode = false
                }
            } label: {
                VStack(spacing: 4) {
                    Image(systemName: "envelope.open")
                    Text("已读")
                        .font(.caption2)
                }
                .frame(maxWidth: .infinity)
            }
            .disabled(targets.isEmpty)

            Button {
                Haptics.light()
                Task {
                    await appState.batchSetFlag(ids: targets, flagged: true)
                    selectedIds.removeAll()
                    isEditMode = false
                }
            } label: {
                VStack(spacing: 4) {
                    Image(systemName: "star.fill")
                    Text("星标")
                        .font(.caption2)
                }
                .frame(maxWidth: .infinity)
            }
            .disabled(targets.isEmpty)

            if appState.archiveMailboxId != nil {
                Button {
                    appState.scheduleArchive(ids: targets)
                    selectedIds.removeAll()
                    isEditMode = false
                } label: {
                    VStack(spacing: 4) {
                        Image(systemName: "archivebox")
                        Text("归档")
                            .font(.caption2)
                    }
                    .frame(maxWidth: .infinity)
                }
                .disabled(targets.isEmpty)
            }

            Button(role: .destructive) {
                appState.scheduleDelete(ids: targets)
                selectedIds.removeAll()
                isEditMode = false
            } label: {
                VStack(spacing: 4) {
                    Image(systemName: "trash")
                    Text("删除")
                        .font(.caption2)
                }
                .frame(maxWidth: .infinity)
            }
            .disabled(targets.isEmpty)
        }
        .padding(.vertical, 10)
        .background(.ultraThinMaterial)
        .overlay(Divider().overlay(AetherTheme.hairline), alignment: .top)
    }
}

private struct EmailContextPreview: View {
    let email: EmailSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Circle()
                    .fill(AetherTheme.avatarGradient(for: email.from?.first?.email ?? email.displaySender))
                    .frame(width: 36, height: 36)
                    .overlay(
                        Text(email.senderInitials)
                            .font(.subheadline.bold())
                            .foregroundStyle(.white)
                    )
                VStack(alignment: .leading, spacing: 2) {
                    Text(email.displaySender)
                        .font(.subheadline.weight(.semibold))
                    Text(email.receivedDate.formatted(date: .abbreviated, time: .shortened))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            Text(email.displaySubject)
                .font(.headline)
                .lineLimit(2)

            if let preview = email.preview, !preview.isEmpty {
                Text(preview)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(5)
            }
        }
        .padding(16)
        .frame(width: 320, alignment: .leading)
        .background(AetherTheme.surface)
    }
}
