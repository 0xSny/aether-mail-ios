import Foundation

struct JMAPSession: Codable, Sendable {
    let capabilities: [String: JSONValue]
    let accounts: [String: JMAPAccountInfo]
    let primaryAccounts: [String: String]
    let username: String
    let apiUrl: String
    let downloadUrl: String
    let uploadUrl: String
    let eventSourceUrl: String
    let state: String

    var primaryMailAccountId: String? {
        primaryAccounts["urn:ietf:params:jmap:mail"] ?? accounts.keys.first
    }

    var primaryAccount: JMAPAccountInfo? {
        guard let id = primaryMailAccountId else { return nil }
        return accounts[id]
    }
}

struct JMAPAccountInfo: Codable, Sendable {
    let name: String
    let isPersonal: Bool?
    let isReadOnly: Bool?
}

struct JMAPRequestPayload: Encodable, Sendable {
    let using: [String]
    let methodCalls: [[JSONValue]]
}

struct JMAPResponsePayload: Decodable, Sendable {
    let methodResponses: [[JSONValue]]
    let sessionState: String?
}

struct Mailbox: Identifiable, Hashable, Codable, Sendable {
    let id: String
    let name: String
    let parentId: String?
    let role: String?
    let sortOrder: Int?
    let totalEmails: Int
    let unreadEmails: Int
    let totalThreads: Int?
    let unreadThreads: Int?

    var displayName: String {
        switch role?.lowercased() {
        case "inbox": return "收件箱"
        case "sent": return "已发送"
        case "drafts": return "草稿箱"
        case "archive": return "归档"
        case "junk": return "垃圾邮件"
        case "trash": return "废纸篓"
        case "important": return "重要邮件"
        default: return name
        }
    }

    var systemImage: String {
        switch role?.lowercased() {
        case "inbox": return "tray.fill"
        case "sent": return "paperplane.fill"
        case "drafts": return "doc.text.fill"
        case "archive": return "archivebox.fill"
        case "junk": return "exclamationmark.shield.fill"
        case "trash": return "trash.fill"
        case "important": return "bookmark.fill"
        default: return "folder.fill"
        }
    }

    var rolePriority: Int {
        switch role?.lowercased() {
        case "inbox": return 0
        case "important": return 1
        case "sent": return 2
        case "drafts": return 3
        case "archive": return 4
        case "junk": return 5
        case "trash": return 6
        default: return 10
        }
    }
}

struct EmailAddress: Hashable, Codable, Sendable {
    let name: String?
    let email: String

    var displayName: String {
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? email : trimmed
    }

    var formatted: String {
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? email : "\(trimmed) <\(email)>"
    }

    var initials: String {
        let source = displayName
        guard let first = source.first else { return "?" }
        return String(first).uppercased()
    }
}

struct EmailBodyPart: Hashable, Codable, Sendable {
    let partId: String?
    let blobId: String?
    let size: Int?
    let name: String?
    let type: String?
    let charset: String?
    let disposition: String?
}

struct EmailBodyValue: Hashable, Codable, Sendable {
    let value: String
    let isEncodingProblem: Bool?
    let isTruncated: Bool?
}

struct EmailSummary: Identifiable, Hashable, Codable, Sendable {
    let id: String
    let threadId: String?
    let mailboxIds: [String: Bool]
    var keywords: [String: Bool]
    let size: Int?
    let receivedAt: String
    let from: [EmailAddress]?
    let to: [EmailAddress]?
    let subject: String?
    let preview: String?
    let hasAttachment: Bool?
    /// Parsed once at decode time: ISO 8601 parsing is slow and this value is read on every sort and row render.
    let receivedDate: Date

    private enum CodingKeys: String, CodingKey {
        case id, threadId, mailboxIds, keywords, size, receivedAt, from, to, subject, preview, hasAttachment
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        threadId = try container.decodeIfPresent(String.self, forKey: .threadId)
        mailboxIds = try container.decodeIfPresent([String: Bool].self, forKey: .mailboxIds) ?? [:]
        keywords = try container.decodeIfPresent([String: Bool].self, forKey: .keywords) ?? [:]
        size = try container.decodeIfPresent(Int.self, forKey: .size)
        receivedAt = try container.decode(String.self, forKey: .receivedAt)
        from = try container.decodeIfPresent([EmailAddress].self, forKey: .from)
        to = try container.decodeIfPresent([EmailAddress].self, forKey: .to)
        subject = try container.decodeIfPresent(String.self, forKey: .subject)
        preview = try container.decodeIfPresent(String.self, forKey: .preview)
        hasAttachment = try container.decodeIfPresent(Bool.self, forKey: .hasAttachment)
        receivedDate = JMAPDateParser.parse(receivedAt) ?? .distantPast
    }

    var isUnread: Bool {
        keywords["$seen"] != true
    }

    var isFlagged: Bool {
        keywords["$flagged"] == true
    }

    var isDraft: Bool {
        keywords["$draft"] == true
    }

    var displaySender: String {
        from?.first?.displayName ?? "未知发件人"
    }

    var senderInitials: String {
        from?.first?.initials ?? "?"
    }

    var displaySubject: String {
        let trimmed = subject?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? "(无主题)" : trimmed
    }
}

struct EmailDetail: Identifiable, Codable, Sendable {
    let id: String
    let threadId: String?
    let mailboxIds: [String: Bool]
    var keywords: [String: Bool]
    let size: Int?
    let receivedAt: String
    let sentAt: String?
    let from: [EmailAddress]?
    let to: [EmailAddress]?
    let cc: [EmailAddress]?
    let bcc: [EmailAddress]?
    let replyTo: [EmailAddress]?
    let subject: String?
    let messageId: [String]?
    let inReplyTo: [String]?
    let references: [String]?
    let htmlBody: [EmailBodyPart]?
    let textBody: [EmailBodyPart]?
    let bodyValues: [String: EmailBodyValue]?
    let attachments: [EmailBodyPart]?

    var isUnread: Bool {
        keywords["$seen"] != true
    }

    var isFlagged: Bool {
        keywords["$flagged"] == true
    }

    var isDraft: Bool {
        keywords["$draft"] == true
    }

    var displaySubject: String {
        let trimmed = subject?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? "(无主题)" : trimmed
    }

    var displaySender: EmailAddress {
        from?.first ?? EmailAddress(name: "未知发件人", email: "")
    }

    var receivedDate: Date {
        JMAPDateParser.parse(receivedAt) ?? .distantPast
    }

    var bestHTMLBody: String? {
        guard let htmlBody, let bodyValues else { return nil }
        for part in htmlBody {
            if let partId = part.partId, let value = bodyValues[partId]?.value, !value.isEmpty {
                return value
            }
        }
        return nil
    }

    var bestTextBody: String? {
        guard let textBody, let bodyValues else { return nil }
        for part in textBody {
            if let partId = part.partId, let value = bodyValues[partId]?.value, !value.isEmpty {
                return value
            }
        }
        return nil
    }

    /// Plain-text body for quoting and previews; falls back to a tag-stripped HTML body for HTML-only mail.
    var readableTextBody: String? {
        if let text = bestTextBody {
            return text
        }
        if let html = bestHTMLBody {
            let text = HTMLText.plainText(fromHTML: html)
            return text.isEmpty ? nil : text
        }
        return nil
    }

    /// Attachments that already live on the server and can be re-attached by blobId (forward / edit draft).
    var reusableAttachments: [UploadedAttachment] {
        (attachments ?? []).compactMap { part in
            guard let blobId = part.blobId else { return nil }
            return UploadedAttachment(
                blobId: blobId,
                name: part.name ?? "attachment",
                mimeType: part.type ?? "application/octet-stream",
                size: part.size ?? 0
            )
        }
    }
}

enum HTMLText {
    private static let entities: [(String, String)] = [
        ("&nbsp;", " "),
        ("&lt;", "<"),
        ("&gt;", ">"),
        ("&quot;", "\""),
        ("&#39;", "'"),
        ("&apos;", "'"),
        ("&amp;", "&") // must stay last so "&amp;lt;" is not decoded twice
    ]

    static func plainText(fromHTML html: String) -> String {
        var text = html
        text = text.replacingOccurrences(
            of: #"(?is)<(style|script|head|title)\b[^>]*>.*?</\1\s*>"#,
            with: "",
            options: .regularExpression
        )
        text = text.replacingOccurrences(of: #"(?i)<br\s*/?>"#, with: "\n", options: .regularExpression)
        text = text.replacingOccurrences(
            of: #"(?i)</(p|div|tr|li|h[1-6]|blockquote|table)\s*>"#,
            with: "\n",
            options: .regularExpression
        )
        text = text.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
        for (entity, replacement) in entities {
            text = text.replacingOccurrences(of: entity, with: replacement, options: .caseInsensitive)
        }
        text = text.replacingOccurrences(of: #"[ \t]+\n"#, with: "\n", options: .regularExpression)
        text = text.replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

struct Identity: Identifiable, Hashable, Codable, Sendable {
    let id: String
    let name: String
    let email: String
    let mayDelete: Bool?

    var displayTitle: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? email : "\(trimmed) <\(email)>"
    }
}

struct JMAPThread: Identifiable, Hashable, Codable, Sendable {
    let id: String
    let emailIds: [String]
}

struct JMAPChangesResult: Codable, Sendable {
    let oldState: String
    let newState: String
    let hasMoreChanges: Bool
    let created: [String]
    let updated: [String]
    let destroyed: [String]
}

struct BlobUploadResponse: Decodable, Sendable {
    let accountId: String
    let blobId: String
    let type: String
    let size: Int
}

struct UploadedAttachment: Identifiable, Hashable, Codable, Sendable {
    let id: UUID
    let blobId: String
    let name: String
    let mimeType: String
    let size: Int

    init(id: UUID = UUID(), blobId: String, name: String, mimeType: String, size: Int) {
        self.id = id
        self.blobId = blobId
        self.name = name
        self.mimeType = mimeType
        self.size = size
    }
}

enum JMAPDateParser {
    private static let withFraction: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private static let standard: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    static func parse(_ raw: String) -> Date? {
        withFraction.date(from: raw) ?? standard.date(from: raw)
    }

    static func currentISO8601String() -> String {
        standard.string(from: Date())
    }
}
