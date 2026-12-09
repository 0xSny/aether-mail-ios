import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

enum ComposeMode: Identifiable {
    case new
    case reply(EmailDetail)
    case replyAll(EmailDetail)
    case forward(EmailDetail)
    case editDraft(EmailDetail)

    var id: String {
        switch self {
        case .new: return "new"
        case .reply(let d): return "reply-\(d.id)"
        case .replyAll(let d): return "replyAll-\(d.id)"
        case .forward(let d): return "forward-\(d.id)"
        case .editDraft(let d): return "draft-\(d.id)"
        }
    }

    var navigationTitle: String {
        switch self {
        case .new: return "新邮件"
        case .reply: return "回复"
        case .replyAll: return "全部回复"
        case .forward: return "转发"
        case .editDraft: return "编辑草稿"
        }
    }
}

struct PendingAttachment: Identifiable {
    let id = UUID()
    let name: String
    let mimeType: String
    let data: Data
}

struct ComposeView: View {
    @Environment(AuthManager.self) private var authManager
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    let mode: ComposeMode

    @State private var selectedIdentityId: String = ""
    @State private var toRecipients: [String] = []
    @State private var toDraft: String = ""
    @State private var ccRecipients: [String] = []
    @State private var ccDraft: String = ""
    @State private var bccRecipients: [String] = []
    @State private var bccDraft: String = ""
    @State private var showCcBcc: Bool = false
    @State private var subject: String = ""
    @State private var bodyText: String = ""

    @State private var existingDraftId: String?
    @State private var inReplyTo: [String]?
    @State private var references: [String]?

    @State private var pendingAttachments: [PendingAttachment] = []
    /// Attachments already on the server (editing a draft, forwarding): re-attached by blobId.
    @State private var carriedAttachments: [UploadedAttachment] = []
    /// Uploads that already succeeded, so a failed send/save retry does not upload them again.
    @State private var uploadedByPendingId: [UUID: UploadedAttachment] = [:]
    @State private var contactSuggestions: [EmailAddress] = []
    @State private var didPrefill = false
    @State private var selectedPhotoItems: [PhotosPickerItem] = []
    @State private var showFileImporter = false
    @State private var showDiscardDialog = false

    @State private var isSending = false
    @State private var statusText: String?
    @State private var errorMessage: String?

    @FocusState private var isBodyFocused: Bool

    private var availableIdentities: [Identity] {
        if !appState.identities.isEmpty {
            return appState.identities
        }
        if let account = authManager.activeAccount {
            return [Identity(id: "default", name: account.displayName, email: account.email, mayDelete: false)]
        }
        return []
    }

    private var activeIdentity: Identity? {
        availableIdentities.first(where: { $0.id == selectedIdentityId }) ?? availableIdentities.first
    }

    private var totalAttachmentBytes: Int {
        pendingAttachments.reduce(0) { $0 + $1.data.count }
            + carriedAttachments.reduce(0) { $0 + $1.size }
    }

    private var hasAnyToInput: Bool {
        !toRecipients.isEmpty || !toDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var hasUnsavedChanges: Bool {
        hasAnyToInput
            || !subject.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !bodyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !pendingAttachments.isEmpty
            || !carriedAttachments.isEmpty
    }

    var body: some View {
        NavigationStack {
            ZStack {
                AetherTheme.background.ignoresSafeArea()

                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        RecipientTokenField(
                            label: "收件人",
                            recipients: $toRecipients,
                            draftInput: $toDraft,
                            suggestions: contactSuggestions,
                            trailingAccessory: AnyView(
                                Button {
                                    withAnimation(.easeInOut(duration: 0.18)) {
                                        showCcBcc.toggle()
                                    }
                                } label: {
                                    Text(showCcBcc ? "收起" : "抄送/密送")
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(AetherTheme.indigo)
                                }
                                .buttonStyle(.plain)
                            )
                        )
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)

                        Divider().overlay(AetherTheme.hairline)

                        if showCcBcc {
                            RecipientTokenField(
                                label: "抄送",
                                recipients: $ccRecipients,
                                draftInput: $ccDraft,
                                suggestions: contactSuggestions
                            )
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)

                            Divider().overlay(AetherTheme.hairline)

                            RecipientTokenField(
                                label: "密送",
                                recipients: $bccRecipients,
                                draftInput: $bccDraft,
                                suggestions: contactSuggestions
                            )
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)

                            Divider().overlay(AetherTheme.hairline)
                        }

                        if availableIdentities.count > 1 {
                            HStack {
                                Text("发件人")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                    .frame(width: 52, alignment: .leading)
                                Picker("发件人", selection: $selectedIdentityId) {
                                    ForEach(availableIdentities) { identity in
                                        Text(identity.displayTitle).tag(identity.id)
                                    }
                                }
                                .labelsHidden()
                                Spacer()
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 8)

                            Divider().overlay(AetherTheme.hairline)
                        }

                        HStack(spacing: 8) {
                            Text("主题")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .frame(width: 52, alignment: .leading)
                            TextField("邮件主题", text: $subject)
                                .font(.subheadline.weight(.medium))
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)

                        Divider().overlay(AetherTheme.hairline)

                        if !pendingAttachments.isEmpty || !carriedAttachments.isEmpty {
                            attachmentStrip
                            Divider().overlay(AetherTheme.hairline)
                        }

                        if let statusText {
                            HStack(spacing: 8) {
                                ProgressView()
                                    .controlSize(.small)
                                Text(statusText)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 8)
                        }

                        if let errorMessage {
                            Text(errorMessage)
                                .font(.caption)
                                .foregroundStyle(.red)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 8)
                        }

                        TextEditor(text: $bodyText)
                            .font(.body)
                            .scrollContentBackground(.hidden)
                            .focused($isBodyFocused)
                            .frame(minHeight: 340)
                            .padding(.horizontal, 12)
                            .padding(.top, 8)
                    }
                }
            }
            .navigationTitle(mode.navigationTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        if hasUnsavedChanges && !isSending {
                            showDiscardDialog = true
                        } else {
                            dismiss()
                        }
                    }
                    .disabled(isSending)
                }

                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button("存草稿") {
                        Task { await saveDraftAndClose() }
                    }
                    .disabled(isSending || !hasUnsavedChanges)

                    Button {
                        Task { await send() }
                    } label: {
                        if isSending {
                            ProgressView()
                        } else {
                            Image(systemName: "arrow.up.circle.fill")
                                .font(.title3)
                        }
                    }
                    .disabled(isSending || !hasAnyToInput)
                }

                ToolbarItemGroup(placement: .keyboard) {
                    PhotosPicker(
                        selection: $selectedPhotoItems,
                        maxSelectionCount: 10,
                        matching: .any(of: [.images, .videos])
                    ) {
                        Label("相册", systemImage: "photo")
                    }

                    Button {
                        showFileImporter = true
                    } label: {
                        Label("文件", systemImage: "paperclip")
                    }

                    if !pendingAttachments.isEmpty || !carriedAttachments.isEmpty {
                        Text("\(ByteCountFormatter.string(fromByteCount: Int64(totalAttachmentBytes), countStyle: .file)) / 50MB")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    Button {
                        isBodyFocused = false
                        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                    } label: {
                        Image(systemName: "keyboard.chevron.compact.down")
                    }
                }
            }
            .confirmationDialog("是否保存草稿？", isPresented: $showDiscardDialog, titleVisibility: .visible) {
                Button("保存草稿") {
                    Task { await saveDraftAndClose() }
                }
                Button("放弃更改", role: .destructive) {
                    dismiss()
                }
                Button("继续编辑", role: .cancel) {}
            }
            .fileImporter(
                isPresented: $showFileImporter,
                allowedContentTypes: [.item],
                allowsMultipleSelection: true
            ) { result in
                handleImportedFiles(result)
            }
            .onChange(of: selectedPhotoItems) { _, items in
                guard !items.isEmpty else { return }
                Task { await loadPhotos(items) }
            }
            .onAppear {
                prefill()
            }
        }
    }

    private var attachmentStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(carriedAttachments) { item in
                    attachmentChip(name: item.name, mimeType: item.mimeType, size: item.size) {
                        carriedAttachments.removeAll { $0.id == item.id }
                    }
                }
                ForEach(pendingAttachments) { item in
                    attachmentChip(name: item.name, mimeType: item.mimeType, size: item.data.count) {
                        pendingAttachments.removeAll { $0.id == item.id }
                        uploadedByPendingId[item.id] = nil
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
    }

    private func attachmentChip(
        name: String,
        mimeType: String,
        size: Int,
        onRemove: @escaping () -> Void
    ) -> some View {
        let style = AetherTheme.attachmentStyle(for: name, mimeType: mimeType)
        return HStack(spacing: 6) {
            Image(systemName: style.icon)
                .foregroundStyle(style.color)
            Text(name)
                .font(.caption.weight(.medium))
                .lineLimit(1)
                .frame(maxWidth: 140)
            if size > 0 {
                Text(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Button {
                Haptics.light()
                onRemove()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(AetherTheme.surface)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(AetherTheme.border, lineWidth: 1)
        )
    }

    private func prefill() {
        // onAppear can fire again (e.g. after the file importer closes); never overwrite edits.
        guard !didPrefill else { return }
        didPrefill = true
        contactSuggestions = appState.knownContacts

        if selectedIdentityId.isEmpty {
            selectedIdentityId = availableIdentities.first?.id ?? ""
        }
        let myEmails = Set(availableIdentities.map { $0.email.lowercased() })

        switch mode {
        case .new:
            break
        case .reply(let detail):
            selectIdentity(matching: detail)
            if let target = detail.replyTo?.first ?? detail.from?.first {
                toRecipients = [target.email]
            }
            subject = prefixedSubject(detail.displaySubject, prefix: "Re:")
            inReplyTo = detail.messageId
            references = (detail.references ?? []) + (detail.messageId ?? [])
            bodyText = quotedBlock(from: detail)
        case .replyAll(let detail):
            selectIdentity(matching: detail)
            let allTargets = (detail.replyTo ?? detail.from ?? []) + (detail.to ?? [])
            toRecipients = deduplicatedEmails(allTargets, excluding: myEmails)
            if toRecipients.isEmpty, let sender = detail.from?.first {
                // Replying to a message we sent ourselves: keep the original sender.
                toRecipients = [sender.email]
            }
            let uniqueCc = deduplicatedEmails(detail.cc ?? [], excluding: myEmails.union(toRecipients.map { $0.lowercased() }))
            if !uniqueCc.isEmpty {
                ccRecipients = uniqueCc
                showCcBcc = true
            }
            subject = prefixedSubject(detail.displaySubject, prefix: "Re:")
            inReplyTo = detail.messageId
            references = (detail.references ?? []) + (detail.messageId ?? [])
            bodyText = quotedBlock(from: detail)
        case .forward(let detail):
            selectIdentity(matching: detail)
            subject = prefixedSubject(detail.displaySubject, prefix: "Fwd:")
            bodyText = "\n\n---------- 转发邮件 ----------\n发件人：\(detail.displaySender.formatted)\n时间：\(detail.receivedDate.formatted())\n主题：\(detail.displaySubject)\n\n" + (detail.readableTextBody ?? "")
            carriedAttachments = detail.reusableAttachments
        case .editDraft(let detail):
            existingDraftId = detail.id
            if let fromEmail = detail.from?.first?.email.lowercased(),
               let identity = availableIdentities.first(where: { $0.email.lowercased() == fromEmail }) {
                selectedIdentityId = identity.id
            }
            toRecipients = (detail.to ?? []).map(\.email)
            ccRecipients = (detail.cc ?? []).map(\.email)
            bccRecipients = (detail.bcc ?? []).map(\.email)
            if !ccRecipients.isEmpty || !bccRecipients.isEmpty {
                showCcBcc = true
            }
            subject = detail.subject ?? ""
            bodyText = detail.readableTextBody ?? ""
            inReplyTo = detail.inReplyTo
            references = detail.references
            // Saving or sending destroys the old draft, so its attachments must be carried over.
            carriedAttachments = detail.reusableAttachments
        }
    }

    /// Answer from the address the original message was sent to, when it is one of our identities.
    private func selectIdentity(matching detail: EmailDetail) {
        let recipients = ((detail.to ?? []) + (detail.cc ?? []) + (detail.bcc ?? [])).map { $0.email.lowercased() }
        for address in recipients {
            if let identity = availableIdentities.first(where: { $0.email.lowercased() == address }) {
                selectedIdentityId = identity.id
                return
            }
        }
    }

    private func loadPhotos(_ items: [PhotosPickerItem]) async {
        errorMessage = nil
        for item in items {
            if let data = try? await item.loadTransferable(type: Data.self) {
                let type = item.supportedContentTypes.first
                let ext = type?.preferredFilenameExtension ?? "jpg"
                let mime = type?.preferredMIMEType ?? "image/jpeg"
                let name = "photo_\(Int(Date().timeIntervalSince1970))_\(pendingAttachments.count + 1).\(ext)"
                appendAttachment(name: name, mimeType: mime, data: data)
            }
        }
        selectedPhotoItems = []
    }

    private func handleImportedFiles(_ result: Result<[URL], Error>) {
        errorMessage = nil
        switch result {
        case .failure(let error):
            errorMessage = error.localizedDescription
        case .success(let urls):
            for url in urls {
                let granted = url.startAccessingSecurityScopedResource()
                defer {
                    if granted { url.stopAccessingSecurityScopedResource() }
                }
                if let data = try? Data(contentsOf: url) {
                    let mime = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
                    appendAttachment(name: url.lastPathComponent, mimeType: mime, data: data)
                }
            }
        }
    }

    private func appendAttachment(name: String, mimeType: String, data: Data) {
        if totalAttachmentBytes + data.count > JMAPClient.maxAttachmentBytes {
            Haptics.error()
            errorMessage = JMAPError.attachmentTooLarge.localizedDescription
            return
        }
        Haptics.light()
        pendingAttachments.append(PendingAttachment(name: name, mimeType: mimeType, data: data))
    }

    private func uploadAllAttachments() async throws -> [UploadedAttachment] {
        var uploaded = carriedAttachments
        for (index, item) in pendingAttachments.enumerated() {
            if let done = uploadedByPendingId[item.id] {
                uploaded.append(done)
                continue
            }
            statusText = "正在上传附件 (\(index + 1)/\(pendingAttachments.count))..."
            let blob = try await appState.uploadAttachment(
                data: item.data,
                filename: item.name,
                mimeType: item.mimeType
            )
            uploadedByPendingId[item.id] = blob
            uploaded.append(blob)
        }
        return uploaded
    }

    /// Recipient tokens and typed text that are not valid addresses (shown in red in the field).
    private func invalidAddresses() -> [String] {
        let tokens = toRecipients + ccRecipients + bccRecipients
        let typed = [toDraft, ccDraft, bccDraft].flatMap { draft in
            draft
                .split(whereSeparator: { $0 == "," || $0 == ";" || $0 == "，" || $0 == " " })
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        }
        return (tokens + typed).filter { !RecipientTokenField.isValidEmail($0) }
    }

    private func collectAddresses(tokens: [String], draft: String) -> [EmailAddress] {
        let extra = draft
            .split(whereSeparator: { $0 == "," || $0 == ";" || $0 == "，" || $0 == " " })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return (tokens + extra)
            .filter { RecipientTokenField.isValidEmail($0) }
            .map { EmailAddress(name: nil, email: $0) }
    }

    private func saveDraftAndClose() async {
        guard let identity = activeIdentity else {
            errorMessage = "未找到可用的发件身份"
            return
        }
        isSending = true
        errorMessage = nil
        do {
            let uploaded = try await uploadAllAttachments()
            statusText = "正在保存草稿..."
            existingDraftId = try await appState.saveDraft(
                existingDraftId: existingDraftId,
                identity: identity,
                to: collectAddresses(tokens: toRecipients, draft: toDraft),
                cc: collectAddresses(tokens: ccRecipients, draft: ccDraft),
                bcc: collectAddresses(tokens: bccRecipients, draft: bccDraft),
                subject: subject.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "(无主题)" : subject,
                textBody: bodyText,
                attachments: uploaded,
                inReplyTo: inReplyTo,
                references: references
            )
            Haptics.success()
            dismiss()
        } catch {
            Haptics.error()
            errorMessage = error.localizedDescription
        }
        statusText = nil
        isSending = false
    }

    private func send() async {
        guard let identity = activeIdentity else {
            errorMessage = "未找到可用的发件身份"
            return
        }
        let invalid = invalidAddresses()
        guard invalid.isEmpty else {
            Haptics.error()
            errorMessage = "以下地址无效，请修改后再发送：" + invalid.joined(separator: "、")
            return
        }
        let toList = collectAddresses(tokens: toRecipients, draft: toDraft)
        guard !toList.isEmpty else {
            Haptics.error()
            errorMessage = "请输入至少一个有效的收件人邮箱"
            return
        }

        isSending = true
        errorMessage = nil
        do {
            let uploaded = try await uploadAllAttachments()
            statusText = "正在发送邮件..."
            try await appState.sendEmail(
                identity: identity,
                to: toList,
                cc: collectAddresses(tokens: ccRecipients, draft: ccDraft),
                bcc: collectAddresses(tokens: bccRecipients, draft: bccDraft),
                subject: subject.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "(无主题)" : subject,
                textBody: bodyText,
                attachments: uploaded,
                existingDraftId: existingDraftId,
                inReplyTo: inReplyTo,
                references: references
            )
            Haptics.success()
            dismiss()
        } catch {
            Haptics.error()
            errorMessage = error.localizedDescription
        }
        statusText = nil
        isSending = false
    }

    private func prefixedSubject(_ raw: String, prefix: String) -> String {
        if raw.lowercased().hasPrefix(prefix.lowercased()) {
            return raw
        }
        return "\(prefix) \(raw)"
    }

    private func quotedBlock(from detail: EmailDetail) -> String {
        let content = detail.readableTextBody ?? ""
        let quoted = content
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { "> \($0)" }
            .joined(separator: "\n")
        return "\n\n在 \(detail.receivedDate.formatted())，\(detail.displaySender.formatted) 写道：\n\(quoted)"
    }

    private func deduplicatedEmails(_ list: [EmailAddress], excluding excluded: Set<String>) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for item in list {
            let lower = item.email.lowercased()
            if excluded.contains(lower) || seen.contains(lower) { continue }
            seen.insert(lower)
            result.append(item.email)
        }
        return result
    }
}
