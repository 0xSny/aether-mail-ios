import SwiftUI

enum ComposeMode: Identifiable {
    case new
    case reply(EmailDetail)
    case replyAll(EmailDetail)
    case forward(EmailDetail)

    var id: String {
        switch self {
        case .new: return "new"
        case .reply(let d): return "reply-\(d.id)"
        case .replyAll(let d): return "replyAll-\(d.id)"
        case .forward(let d): return "forward-\(d.id)"
        }
    }

    var navigationTitle: String {
        switch self {
        case .new: return "新邮件"
        case .reply: return "回复"
        case .replyAll: return "全部回复"
        case .forward: return "转发"
        }
    }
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

    @State private var inReplyTo: [String]?
    @State private var references: [String]?
    @State private var isSending = false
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

                Section("正文") {
                    TextEditor(text: $bodyText)
                        .frame(minHeight: 240)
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
                    Button("取消") { dismiss() }
                        .disabled(isSending)
                }
                ToolbarItem(placement: .confirmationAction) {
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
        }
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
            try await appState.sendEmail(
                identity: identity,
                to: toList,
                cc: Self.parseAddresses(ccText),
                bcc: Self.parseAddresses(bccText),
                subject: subject.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "(无主题)" : subject,
                textBody: bodyText,
                inReplyTo: inReplyTo,
                references: references
            )
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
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
