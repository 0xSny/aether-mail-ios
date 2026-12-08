import SwiftUI

struct EmailDetailView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    let emailId: String

    @State private var detail: EmailDetail?
    @State private var isLoading = true
    @State private var errorMessage: String?

    @State private var allowRemoteImages = false
    @State private var hasBlockedImages = false
    @State private var webHeight: CGFloat = 240

    @State private var composeMode: ComposeMode?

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
            } else if let detail {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        headerCard(detail)

                        if hasBlockedImages && !allowRemoteImages {
                            remoteImageBanner
                        }

                        if let attachments = detail.attachments, !attachments.isEmpty {
                            attachmentsSection(attachments)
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
    }

    private func load() async {
        isLoading = true
        errorMessage = nil
        do {
            let loaded = try await appState.fetchDetail(emailId: emailId)
            self.detail = loaded
            isLoading = false
            if loaded.isUnread {
                await appState.markRead(emailId, isRead: true)
            }
        } catch {
            errorMessage = error.localizedDescription
            isLoading = false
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
            Text("附件 (\(attachments.count))")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            ForEach(Array(attachments.enumerated()), id: \.offset) { _, part in
                HStack(spacing: 10) {
                    Image(systemName: "paperclip")
                        .foregroundStyle(AetherTheme.indigo)
                    Text(part.name ?? "未命名附件")
                        .font(.subheadline)
                        .lineLimit(1)
                    Spacer()
                    if let size = part.size {
                        Text(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(10)
                .background(AetherTheme.surface)
                .clipShape(RoundedRectangle(cornerRadius: 10))
            }
        }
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
                    if let refreshed = try? await appState.fetchDetail(emailId: detail.id) {
                        self.detail = refreshed
                    }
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
