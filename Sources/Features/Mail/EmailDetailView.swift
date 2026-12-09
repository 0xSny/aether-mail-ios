import SwiftUI

struct EmailDetailView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    let emailId: String
    var onNavigateToEmail: ((String) -> Void)? = nil

    @State private var threadMessages: [EmailDetail] = []
    @State private var expandedMessageIds: Set<String> = []
    @State private var isLoading = true
    @State private var errorMessage: String?

    @State private var allowRemoteImages = false
    /// Messages of the thread whose HTML referenced remote content that was blocked.
    @State private var blockedImageMessageIds: Set<String> = []
    @State private var showFullRecipients = false
    @State private var messageHeights: [String: CGFloat] = [:]

    @State private var downloadingBlobId: String?
    @State private var downloadedURLs: [String: URL] = [:]
    @State private var previewItem: PreviewItem?
    @State private var attachmentError: String?

    @State private var composeMode: ComposeMode?

    private var primaryDetail: EmailDetail? {
        threadMessages.first(where: { $0.id == emailId }) ?? threadMessages.last
    }

    private var prevEmailId: String? {
        appState.adjacentEmailId(from: emailId, offset: -1)
    }

    private var nextEmailId: String? {
        appState.adjacentEmailId(from: emailId, offset: 1)
    }

    var body: some View {
        ZStack {
            AetherTheme.background.ignoresSafeArea()

            if isLoading {
                VStack(spacing: 14) {
                    SkeletonEmailRow()
                    Divider().overlay(AetherTheme.hairline)
                    VStack(alignment: .leading, spacing: 10) {
                        RoundedRectangle(cornerRadius: 6).fill(AetherTheme.elevatedSurface).frame(height: 16)
                        RoundedRectangle(cornerRadius: 6).fill(AetherTheme.elevatedSurface).frame(height: 16).padding(.trailing, 40)
                        RoundedRectangle(cornerRadius: 6).fill(AetherTheme.elevatedSurface).frame(height: 16).padding(.trailing, 80)
                    }
                    Spacer()
                }
                .padding(16)
            } else if let errorMessage {
                ContentUnavailableView {
                    Label("加载失败", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(errorMessage)
                } actions: {
                    Button("重试") {
                        Task { await load() }
                    }
                    .buttonStyle(.borderedProminent)
                }
            } else if let detail = primaryDetail {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(detail.displaySubject)
                            .font(.title3.bold())
                            .textSelection(.enabled)
                            .padding(.horizontal, 16)
                            .padding(.top, 12)
                            .padding(.bottom, 14)

                        if threadMessages.count > 1 {
                            Text("会话共 \(threadMessages.count) 封邮件")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(AetherTheme.cyan)
                                .padding(.horizontal, 16)
                                .padding(.bottom, 10)
                        }

                        if detail.isDraft {
                            Button {
                                Haptics.light()
                                composeMode = .editDraft(detail)
                            } label: {
                                Label("继续编辑草稿", systemImage: "pencil.line")
                                    .font(.subheadline.weight(.semibold))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 10)
                                    .background(Color.orange.opacity(0.18))
                                    .foregroundStyle(.orange)
                                    .clipShape(RoundedRectangle(cornerRadius: 12))
                            }
                            .padding(.horizontal, 16)
                            .padding(.bottom, 12)
                        }

                        if !blockedImageMessageIds.isEmpty && !allowRemoteImages {
                            remoteImageBanner
                                .padding(.horizontal, 16)
                                .padding(.bottom, 12)
                        }

                        if let attachmentError {
                            Text(attachmentError)
                                .font(.caption)
                                .foregroundStyle(.red)
                                .padding(.horizontal, 16)
                                .padding(.bottom, 8)
                        }

                        ForEach(Array(threadMessages.enumerated()), id: \.element.id) { index, msg in
                            let isExpanded = expandedMessageIds.contains(msg.id)
                            Divider().overlay(AetherTheme.hairline)

                            if isExpanded {
                                expandedMessageView(msg, isLast: index == threadMessages.count - 1)
                            } else {
                                collapsedMessageRow(msg)
                            }
                        }
                    }
                    .padding(.bottom, 24)
                }
                .safeAreaInset(edge: .bottom) {
                    actionBar(detail)
                }
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if onNavigateToEmail != nil {
                    Button {
                        if let prev = prevEmailId {
                            Haptics.selection()
                            onNavigateToEmail?(prev)
                        }
                    } label: {
                        Image(systemName: "chevron.up")
                    }
                    .disabled(prevEmailId == nil)

                    Button {
                        if let next = nextEmailId {
                            Haptics.selection()
                            onNavigateToEmail?(next)
                        }
                    } label: {
                        Image(systemName: "chevron.down")
                    }
                    .disabled(nextEmailId == nil)
                }
            }
        }
        .task(id: emailId) {
            await load()
        }
        .sheet(item: $composeMode) { mode in
            ComposeView(mode: mode)
        }
        .sheet(item: $previewItem) { item in
            QuickLookPreviewSheet(url: item.url)
                .ignoresSafeArea()
        }
    }

    private func load() async {
        isLoading = true
        errorMessage = nil
        allowRemoteImages = false
        blockedImageMessageIds = []
        do {
            let primary = try await appState.fetchDetail(emailId: emailId)
            if let threadId = primary.threadId {
                let thread = (try? await appState.fetchThread(threadId: threadId, fallbackEmailId: emailId)) ?? [primary]
                self.threadMessages = thread.isEmpty ? [primary] : thread
            } else {
                self.threadMessages = [primary]
            }
            self.expandedMessageIds = [primary.id]
            isLoading = false
            if primary.isUnread {
                setLocalKeyword("$seen", value: true, emailId: primary.id)
                await appState.markRead(primary.id, isRead: true)
            }
        } catch {
            errorMessage = error.localizedDescription
            isLoading = false
        }
    }

    private func collapsedMessageRow(_ msg: EmailDetail) -> some View {
        Button {
            Haptics.selection()
            withAnimation(.easeInOut(duration: 0.2)) {
                _ = expandedMessageIds.insert(msg.id)
            }
        } label: {
            HStack(spacing: 12) {
                Circle()
                    .fill(AetherTheme.avatarGradient(for: msg.displaySender.email))
                    .frame(width: 34, height: 34)
                    .overlay(
                        Text(msg.displaySender.initials)
                            .font(.caption.bold())
                            .foregroundStyle(.white)
                    )

                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(msg.displaySender.displayName)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Spacer()
                        Text(msg.receivedDate.formatted(date: .abbreviated, time: .shortened))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Text((msg.readableTextBody ?? "点击展开查看此邮件").trimmingCharacters(in: .whitespacesAndNewlines))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(AetherTheme.surface.opacity(0.55))
        }
        .buttonStyle(.plain)
    }

    private func expandedMessageView(_ msg: EmailDetail, isLast: Bool) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Circle()
                    .fill(AetherTheme.avatarGradient(for: msg.displaySender.email))
                    .frame(width: 40, height: 40)
                    .overlay(
                        Text(msg.displaySender.initials)
                            .font(.subheadline.bold())
                            .foregroundStyle(.white)
                    )

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(msg.displaySender.displayName)
                            .font(.subheadline.weight(.semibold))
                        Spacer()
                        Text(msg.receivedDate.formatted(date: .abbreviated, time: .shortened))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Button {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            showFullRecipients.toggle()
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(recipientSummary(for: msg))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            Image(systemName: showFullRecipients ? "chevron.up" : "chevron.down")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .buttonStyle(.plain)
                }

                if threadMessages.count > 1 && !isLast {
                    Button {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            _ = expandedMessageIds.remove(msg.id)
                        }
                    } label: {
                        Image(systemName: "chevron.up.circle")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }

            if showFullRecipients {
                VStack(alignment: .leading, spacing: 4) {
                    Text("发件人：\(msg.displaySender.formatted)")
                    if let to = msg.to, !to.isEmpty {
                        Text("收件人：" + to.map(\.formatted).joined(separator: ", "))
                    }
                    if let cc = msg.cc, !cc.isEmpty {
                        Text("抄送：" + cc.map(\.formatted).joined(separator: ", "))
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(AetherTheme.surface)
                .clipShape(RoundedRectangle(cornerRadius: 10))
            }

            if let attachments = msg.attachments, !attachments.isEmpty {
                attachmentsSection(attachments)
            }

            bodyContentView(for: msg)
        }
        .padding(16)
    }

    private func recipientSummary(for msg: EmailDetail) -> String {
        let names = (msg.to ?? []).map(\.displayName)
        if names.isEmpty { return msg.displaySender.email }
        if names.count == 1 { return "发送至 \(names[0])" }
        return "发送至 \(names[0]) 等 \(names.count) 人"
    }

    @ViewBuilder
    private func bodyContentView(for msg: EmailDetail) -> some View {
        if let html = msg.bestHTMLBody {
            let heightBinding = Binding<CGFloat>(
                get: { messageHeights[msg.id] ?? 220 },
                set: { messageHeights[msg.id] = $0 }
            )
            let blockedBinding = Binding<Bool>(
                get: { blockedImageMessageIds.contains(msg.id) },
                set: { blocked in
                    if blocked {
                        blockedImageMessageIds.insert(msg.id)
                    } else {
                        blockedImageMessageIds.remove(msg.id)
                    }
                }
            )
            SafeHTMLWebView(
                html: html,
                allowRemoteImages: allowRemoteImages,
                contentHeight: heightBinding,
                hasBlockedImages: blockedBinding
            )
            .frame(height: max(140, messageHeights[msg.id] ?? 220))
        } else if let text = msg.bestTextBody {
            Text(text)
                .font(.body)
                .lineSpacing(4)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            Text("(无正文内容)")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }

    private var remoteImageBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "shield.lefthalf.filled")
                .foregroundStyle(AetherTheme.cyan)
            Text("已默认拦截外部追踪图片")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Button("加载图片") {
                Haptics.light()
                allowRemoteImages = true
            }
            .font(.caption.weight(.semibold))
            .buttonStyle(.bordered)
            .tint(AetherTheme.indigo)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(AetherTheme.surface)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(AetherTheme.border, lineWidth: 1)
        )
    }

    private func attachmentsSection(_ attachments: [EmailBodyPart]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(attachments.enumerated()), id: \.offset) { _, part in
                let blobId = part.blobId ?? ""
                let cachedURL = downloadedURLs[blobId]
                let style = AetherTheme.attachmentStyle(for: part.name, mimeType: part.type)

                HStack(spacing: 12) {
                    Button {
                        Task { await openAttachment(part) }
                    } label: {
                        HStack(spacing: 10) {
                            if downloadingBlobId == blobId && !blobId.isEmpty {
                                ProgressView()
                                    .controlSize(.small)
                                    .frame(width: 28, height: 28)
                            } else {
                                Image(systemName: style.icon)
                                    .font(.title3)
                                    .foregroundStyle(style.color)
                                    .frame(width: 28, height: 28)
                            }

                            VStack(alignment: .leading, spacing: 2) {
                                Text(part.name ?? "未命名附件")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                if let size = part.size {
                                    Text(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            Text(cachedURL != nil ? "预览" : "下载")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(AetherTheme.indigo)
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(downloadingBlobId != nil)

                    if let cachedURL {
                        ShareLink(item: cachedURL) {
                            Image(systemName: "square.and.arrow.up")
                                .font(.subheadline)
                                .foregroundStyle(AetherTheme.cyan)
                                .padding(6)
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(AetherTheme.surface)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(AetherTheme.border, lineWidth: 1)
                )
            }
        }
    }

    private func openAttachment(_ part: EmailBodyPart) async {
        guard let blobId = part.blobId else { return }
        Haptics.light()
        attachmentError = nil
        if let existing = downloadedURLs[blobId] {
            previewItem = PreviewItem(url: existing)
            return
        }
        downloadingBlobId = blobId
        do {
            let url = try await appState.downloadAttachment(part: part)
            downloadedURLs[blobId] = url
            previewItem = PreviewItem(url: url)
        } catch {
            attachmentError = error.localizedDescription
        }
        downloadingBlobId = nil
    }

    private func actionBar(_ detail: EmailDetail) -> some View {
        HStack(spacing: 0) {
            actionButton(title: "回复", icon: "arrowshape.turn.up.left") {
                composeMode = .reply(detail)
            }
            actionButton(title: "全部回复", icon: "arrowshape.turn.up.left.2") {
                composeMode = .replyAll(detail)
            }
            actionButton(title: "转发", icon: "arrowshape.turn.up.right") {
                composeMode = .forward(detail)
            }
            actionButton(
                title: detail.isFlagged ? "已标星" : "标星",
                icon: detail.isFlagged ? "star.fill" : "star"
            ) {
                toggleFlag(detail)
            }
            actionButton(title: "删除", icon: "trash", role: .destructive) {
                appState.scheduleDelete(ids: [detail.id])
                dismiss()
            }
        }
        .padding(.vertical, 8)
        .background(.ultraThinMaterial)
        .overlay(Divider().overlay(AetherTheme.hairline), alignment: .top)
    }

    /// Optimistic flag toggle on the open message only; reloading the whole thread would
    /// flash the skeleton and re-render every HTML body.
    private func toggleFlag(_ detail: EmailDetail) {
        let newValue = !detail.isFlagged
        setLocalKeyword("$flagged", value: newValue, emailId: detail.id)
        Task {
            let ok = await appState.batchSetFlag(ids: [detail.id], flagged: newValue)
            if !ok {
                setLocalKeyword("$flagged", value: !newValue, emailId: detail.id)
            }
        }
    }

    private func setLocalKeyword(_ keyword: String, value: Bool, emailId: String) {
        guard let index = threadMessages.firstIndex(where: { $0.id == emailId }) else { return }
        if value {
            threadMessages[index].keywords[keyword] = true
        } else {
            threadMessages[index].keywords.removeValue(forKey: keyword)
        }
    }

    private func actionButton(
        title: String,
        icon: String,
        role: ButtonRole? = nil,
        action: @escaping () -> Void
    ) -> some View {
        Button(role: role) {
            Haptics.light()
            action()
        } label: {
            VStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 16, weight: .medium))
                Text(title)
                    .font(.caption2)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4)
        }
    }
}
