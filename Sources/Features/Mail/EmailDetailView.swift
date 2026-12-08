import SwiftUI

struct EmailDetailView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    let emailId: String

    @State private var threadMessages: [EmailDetail] = []
    @State private var activeMessageId: String?
    @State private var isLoading = true
    @State private var errorMessage: String?

    @State private var allowRemoteImages = false
    @State private var hasBlockedImages = false
    @State private var webHeight: CGFloat = 240

    @State private var downloadingBlobId: String?
    @State private var downloadedURLs: [String: URL] = [:]
    @State private var previewItem: PreviewItem?
    @State private var attachmentError: String?

    @State private var composeMode: ComposeMode?

    private var activeDetail: EmailDetail? {
        if let activeMessageId, let match = threadMessages.first(where: { $0.id == activeMessageId }) {
            return match
        }
        return threadMessages.last
    }

    var body: some View {
        ZStack {
            AetherTheme.background.ignoresSafeArea()

            if isLoading {
                VStack(spacing: 12) {
                    ProgressView()
                    Text("正在加载邮件正文...")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            } else if let errorMessage {
                ContentUnavailableView {
                    Label("加载失败", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(errorMessage)
                } actions: {
                    Button("重试") {
                        Task { await load() }
                    }
                }
            } else if let detail = activeDetail {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if threadMessages.count > 1 {
                            threadSwitcher
                        }

                        if detail.isDraft {
                            Button {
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
                        }

                        headerCard(detail)

                        if hasBlockedImages && !allowRemoteImages {
                            remoteImageBanner
                        }

                        if let attachments = detail.attachments, !attachments.isEmpty {
                            attachmentsSection(attachments)
                        }

                        if let attachmentError {
                            Text(attachmentError)
                                .font(.caption)
                                .foregroundStyle(.red)
                        }

                        bodySection(detail)
                    }
                    .padding(16)
                }
                .safeAreaInset(edge: .bottom) {
                    actionBar(detail)
                }
            }
        }
        .navigationBarTitleDisplayMode(.inline)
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
        do {
            let primary = try await appState.fetchDetail(emailId: emailId)
            if let threadId = primary.threadId {
                let thread = (try? await appState.fetchThread(threadId: threadId, fallbackEmailId: emailId)) ?? [primary]
                self.threadMessages = thread.isEmpty ? [primary] : thread
            } else {
                self.threadMessages = [primary]
            }
            self.activeMessageId = primary.id
            isLoading = false
            if primary.isUnread {
                await appState.markRead(primary.id, isRead: true)
            }
        } catch {
            errorMessage = error.localizedDescription
            isLoading = false
        }
    }

    private var threadSwitcher: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("会话线程 · 共 \(threadMessages.count) 封")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(Array(threadMessages.enumerated()), id: \.element.id) { index, msg in
                        let isSelected = msg.id == activeDetail?.id
                        Button {
                            activeMessageId = msg.id
                            webHeight = 240
                            allowRemoteImages = false
                            hasBlockedImages = false
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("#\(index + 1) \(msg.displaySender.displayName)")
                                    .font(.caption.weight(.semibold))
                                    .lineLimit(1)
                                Text(msg.receivedDate.formatted(date: .abbreviated, time: .shortened))
                                    .font(.caption2)
                                    .opacity(0.8)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(isSelected ? AnyShapeStyle(AetherTheme.brandGradient) : AnyShapeStyle(AetherTheme.surface))
                            .foregroundStyle(isSelected ? Color.white : Color.primary)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                            .overlay(
                                RoundedRectangle(cornerRadius: 12)
                                    .stroke(AetherTheme.border, lineWidth: isSelected ? 0 : 1)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func headerCard(_ detail: EmailDetail) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(detail.displaySubject)
                .font(.title3.bold())
                .textSelection(.enabled)

            HStack(spacing: 12) {
                Circle()
                    .fill(AetherTheme.brandGradient)
                    .frame(width: 40, height: 40)
                    .overlay(
                        Text(detail.displaySender.initials)
                            .font(.subheadline.bold())
                            .foregroundStyle(.white)
                    )

                VStack(alignment: .leading, spacing: 2) {
                    Text(detail.displaySender.displayName)
                        .font(.subheadline.weight(.semibold))
                    Text(detail.displaySender.email)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Text(detail.receivedDate.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if let to = detail.to, !to.isEmpty {
                Text("收件人：" + to.map(\.formatted).joined(separator: ", "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }

            if let cc = detail.cc, !cc.isEmpty {
                Text("抄送：" + cc.map(\.formatted).joined(separator: ", "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        }
        .padding(16)
        .background(AetherTheme.surface)
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .overlay(
            RoundedRectangle(cornerRadius: 16)
                .stroke(AetherTheme.border, lineWidth: 1)
        )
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
            Text("附件 (\(attachments.count)) · 点击预览")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            ForEach(Array(attachments.enumerated()), id: \.offset) { _, part in
                let blobId = part.blobId ?? ""
                let cachedURL = downloadedURLs[blobId]
                HStack(spacing: 10) {
                    Button {
                        Task { await openAttachment(part) }
                    } label: {
                        HStack(spacing: 10) {
                            if downloadingBlobId == blobId && !blobId.isEmpty {
                                ProgressView()
                                    .controlSize(.small)
                            } else {
                                Image(systemName: cachedURL != nil ? "doc.fill.badge.plus" : "arrow.down.circle.fill")
                                    .foregroundStyle(AetherTheme.indigo)
                            }
                            Text(part.name ?? "未命名附件")
                                .font(.subheadline)
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Spacer()
                            if let size = part.size {
                                Text(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(downloadingBlobId != nil)

                    if let cachedURL {
                        ShareLink(item: cachedURL) {
                            Image(systemName: "square.and.arrow.up")
                                .font(.subheadline)
                                .foregroundStyle(AetherTheme.cyan)
                        }
                    }
                }
                .padding(10)
                .background(AetherTheme.surface)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .stroke(AetherTheme.border, lineWidth: 1)
                )
            }
        }
    }

    private func openAttachment(_ part: EmailBodyPart) async {
        guard let blobId = part.blobId else { return }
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

    @ViewBuilder
    private func bodySection(_ detail: EmailDetail) -> some View {
        if let html = detail.bestHTMLBody {
            SafeHTMLWebView(
                html: html,
                allowRemoteImages: allowRemoteImages,
                contentHeight: $webHeight,
                hasBlockedImages: $hasBlockedImages
            )
            .frame(height: max(180, webHeight))
            .padding(12)
            .background(AetherTheme.surface)
            .clipShape(RoundedRectangle(cornerRadius: 16))
            .overlay(
                RoundedRectangle(cornerRadius: 16)
                    .stroke(AetherTheme.border, lineWidth: 1)
            )
        } else if let text = detail.bestTextBody {
            Text(text)
                .font(.body)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
                .background(AetherTheme.surface)
                .clipShape(RoundedRectangle(cornerRadius: 16))
                .overlay(
                    RoundedRectangle(cornerRadius: 16)
                        .stroke(AetherTheme.border, lineWidth: 1)
                )
        } else {
            Text("(无正文内容)")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .padding(16)
        }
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
                Task {
                    await appState.toggleFlag(detail.id)
                    await load()
                }
            }
            actionButton(title: "删除", icon: "trash", role: .destructive) {
                Task {
                    await appState.deleteEmail(detail.id)
                    dismiss()
                }
            }
        }
        .padding(.vertical, 8)
        .background(.ultraThinMaterial)
        .overlay(Divider(), alignment: .top)
    }

    private func actionButton(
        title: String,
        icon: String,
        role: ButtonRole? = nil,
        action: @escaping () -> Void
    ) -> some View {
        Button(role: role, action: action) {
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
