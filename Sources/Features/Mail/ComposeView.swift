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
    @State private var toText: String = ""
    @State private var ccText: String = ""
    @State private var bccText: String = ""
    @State private var showCcBcc: Bool = false
    @State private var subject: String = ""
    @State private var bodyText: String = ""

    @State private var existingDraftId: String?
    @State private var inReplyTo: [String]?
    @State private var references: [String]?

    @State private var pendingAttachments: [PendingAttachment] = []
    @State private var selectedPhotoItems: [PhotosPickerItem] = []
    @State private var showFileImporter = false
    @State private var showDiscardDialog = false

    @State private var isSending = false
    @State private var statusText: String?
    @State private var errorMessage: String?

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
    }

    private var hasUnsavedChanges: Bool {
        !toText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !subject.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !bodyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !pendingAttachments.isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                if availableIdentities.count > 1 {
                    Picker("发件人", selection: $selectedIdentityId) {
                        ForEach(availableIdentities) { identity in
                            Text(identity.displayTitle).tag(identity.id)
                        }
                    }
                } else if let identity = activeIdentity {
                    HStack {
                        Text("发件人")
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(identity.displayTitle)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                    }
                }

                Section {
                    HStack {
                        Text("收件人")
                            .foregroundStyle(.secondary)
                            .frame(width: 56, alignment: .leading)
                        TextField("多个邮箱用逗号分隔", text: $toText)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.emailAddress)
                        Button {
                            showCcBcc.toggle()
                        } label: {
                            Text(showCcBcc ? "隐藏抄送" : "抄送/密送")
                                .font(.caption)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(AetherTheme.indigo)
                    }

                    if showCcBcc {
                        HStack {
                            Text("抄送")
                                .foregroundStyle(.secondary)
                                .frame(width: 56, alignment: .leading)
                            TextField("可选", text: $ccText)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .keyboardType(.emailAddress)
                        }
                        HStack {
                            Text("密送")
                                .foregroundStyle(.secondary)
                                .frame(width: 56, alignment: .leading)
                            TextField("可选", text: $bccText)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .keyboardType(.emailAddress)
                        }
                    }

                    HStack {
                        Text("主题")
                            .foregroundStyle(.secondary)
                            .frame(width: 56, alignment: .leading)
                        TextField("邮件主题", text: $subject)
                    }
                }

                Section {
                    HStack(spacing: 16) {
                        PhotosPicker(
                            selection: $selectedPhotoItems,
                            maxSelectionCount: 10,
                            matching: .any(of: [.images, .videos])
                        ) {
                            Label("相册", systemImage: "photo.on.rectangle")
                                .font(.subheadline)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(AetherTheme.indigo)

                        Button {
                            showFileImporter = true
                        } label: {
                            Label("文件", systemImage: "folder.badge.plus")
                                .font(.subheadline)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(AetherTheme.cyan)

                        Spacer()

                        if !pendingAttachments.isEmpty {
                            Text("\(ByteCountFormatter.string(fromByteCount: Int64(totalAttachmentBytes), countStyle: .file)) / 50 MB")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    ForEach(pendingAttachments) { item in
                        HStack {
                            Image(systemName: "paperclip")
                                .foregroundStyle(AetherTheme.indigo)
                            Text(item.name)
                                .font(.subheadline)
                                .lineLimit(1)
                            Spacer()
                            Text(ByteCountFormatter.string(fromByteCount: Int64(item.data.count), countStyle: .file))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Button {
                                pendingAttachments.removeAll { $0.id == item.id }
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                } header: {
                    Text("附件（上限 50MB）")
                }

                Section("正文") {
                    TextEditor(text: $bodyText)
                        .frame(minHeight: 220)
                }

                if let statusText {
                    Section {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text(statusText)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.red)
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
                ToolbarItemGroup(placement: .confirmationAction) {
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
                            Text("发送")
                                .fontWeight(.semibold)
                        }
                    }
                    .disabled(isSending || toText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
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

    private func prefill() {
        if selectedIdentityId.isEmpty {
            selectedIdentityId = availableIdentities.first?.id ?? ""
        }
        switch mode {
        case .new:
            break
        case .reply(let detail):
            let target = detail.replyTo?.first ?? detail.from?.first
            toText = target?.email ?? ""
            subject = prefixedSubject(detail.displaySubject, prefix: "Re:")
            inReplyTo = detail.messageId
            references = (detail.references ?? []) + (detail.messageId ?? [])
            bodyText = quotedBlock(from: detail)
        case .replyAll(let detail):
            let myEmail = activeIdentity?.email.lowercased()
            let allTargets = (detail.replyTo ?? detail.from ?? []) + (detail.to ?? [])
            let uniqueTo = deduplicatedEmails(allTargets, excluding: myEmail)
            toText = uniqueTo.joined(separator: ", ")
            let uniqueCc = deduplicatedEmails(detail.cc ?? [], excluding: myEmail)
            if !uniqueCc.isEmpty {
                ccText = uniqueCc.joined(separator: ", ")
                showCcBcc = true
            }
            subject = prefixedSubject(detail.displaySubject, prefix: "Re:")
            inReplyTo = detail.messageId
            references = (detail.references ?? []) + (detail.messageId ?? [])
            bodyText = quotedBlock(from: detail)
        case .forward(let detail):
            subject = prefixedSubject(detail.displaySubject, prefix: "Fwd:")
            bodyText = "\n\n---------- 转发邮件 ----------\n发件人：\(detail.displaySender.formatted)\n时间：\(detail.receivedDate.formatted())\n主题：\(detail.displaySubject)\n\n" + (detail.bestTextBody ?? "")
        case .editDraft(let detail):
            existingDraftId = detail.id
            toText = (detail.to ?? []).map(\.email).joined(separator: ", ")
            let cc = (detail.cc ?? []).map(\.email)
            let bcc = (detail.bcc ?? []).map(\.email)
            if !cc.isEmpty || !bcc.isEmpty {
                ccText = cc.joined(separator: ", ")
                bccText = bcc.joined(separator: ", ")
                showCcBcc = true
            }
            subject = detail.subject ?? ""
            bodyText = detail.bestTextBody ?? ""
            inReplyTo = detail.inReplyTo
            references = detail.references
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
            errorMessage = JMAPError.attachmentTooLarge.localizedDescription
            return
        }
        pendingAttachments.append(PendingAttachment(name: name, mimeType: mimeType, data: data))
    }

    private func uploadAllAttachments() async throws -> [UploadedAttachment] {
        guard !pendingAttachments.isEmpty else { return [] }
        var uploaded: [UploadedAttachment] = []
        for (index, item) in pendingAttachments.enumerated() {
            statusText = "正在上传附件 (\(index + 1)/\(pendingAttachments.count))..."
            let blob = try await appState.uploadAttachment(
                data: item.data,
                filename: item.name,
                mimeType: item.mimeType
            )
            uploaded.append(blob)
        }
        return uploaded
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
                to: Self.parseAddresses(toText),
                cc: Self.parseAddresses(ccText),
                bcc: Self.parseAddresses(bccText),
                subject: subject.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "(无主题)" : subject,
                textBody: bodyText,
                attachments: uploaded,
                inReplyTo: inReplyTo,
                references: references
            )
            dismiss()
        } catch {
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
        let toList = Self.parseAddresses(toText)
        guard !toList.isEmpty else {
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
                cc: Self.parseAddresses(ccText),
                bcc: Self.parseAddresses(bccText),
                subject: subject.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "(无主题)" : subject,
                textBody: bodyText,
                attachments: uploaded,
                existingDraftId: existingDraftId,
                inReplyTo: inReplyTo,
                references: references
            )
            dismiss()
        } catch {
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
        let content = detail.bestTextBody ?? ""
        let quoted = content
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { "> \($0)" }
            .joined(separator: "\n")
        return "\n\n在 \(detail.receivedDate.formatted())，\(detail.displaySender.formatted) 写道：\n\(quoted)"
    }

    private func deduplicatedEmails(_ list: [EmailAddress], excluding excluded: String?) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for item in list {
            let lower = item.email.lowercased()
            if lower == excluded || seen.contains(lower) { continue }
            seen.insert(lower)
            result.append(item.email)
        }
        return result
    }

    private static func parseAddresses(_ raw: String) -> [EmailAddress] {
        raw
            .split(whereSeparator: { $0 == "," || $0 == ";" || $0 == "，" })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.contains("@") }
            .map { EmailAddress(name: nil, email: $0) }
    }
}
