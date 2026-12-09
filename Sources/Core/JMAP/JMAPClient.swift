import Foundation

enum JMAPError: LocalizedError, Equatable {
    case invalidURL
    case unauthorized
    case httpError(Int, String)
    case decodingError(String)
    case missingAccountId
    case methodError(String, String)
    case submissionRejected(String)
    case cannotCalculateChanges
    case attachmentTooLarge

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "无效的 JMAP 服务器地址"
        case .unauthorized:
            return "认证已过期或账号密码无效（401）"
        case .httpError(let code, let detail):
            return "服务器返回 HTTP \(code)：\(detail)"
        case .decodingError(let detail):
            return "JMAP 数据解析失败：\(detail)"
        case .missingAccountId:
            return "JMAP Session 缺少主邮件账户 ID"
        case .methodError(let method, let detail):
            return "JMAP 调用 \(method) 失败：\(detail)"
        case .submissionRejected(let detail):
            return "邮件发送被服务器拒绝：\(detail)"
        case .cannotCalculateChanges:
            return "服务器无法计算增量变更，将执行全量同步"
        case .attachmentTooLarge:
            return "单个附件或总附件大小超过 50MB 限制"
        }
    }
}

final class JMAPClient {
    static let maxAttachmentBytes = 50 * 1024 * 1024

    private let redirectDelegate = SameHostAuthRedirectDelegate()
    private let urlSession: URLSession

    private let authHeaderProvider: () async -> String?
    private let refreshTokenHandler: () async -> Bool

    init(
        authHeaderProvider: @escaping () async -> String?,
        refreshTokenHandler: @escaping () async -> Bool
    ) {
        self.authHeaderProvider = authHeaderProvider
        self.refreshTokenHandler = refreshTokenHandler
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 120
        self.urlSession = URLSession(configuration: config, delegate: redirectDelegate, delegateQueue: nil)
    }

    static func discoverSession(serverURL: String, authorizationHeader: String) async throws -> JMAPSession {
        let delegate = SameHostAuthRedirectDelegate()
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 20
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        guard let base = URL(string: serverURL) else {
            throw JMAPError.invalidURL
        }
        let wellKnown = base.appendingPathComponent(".well-known/jmap")
        var request = URLRequest(url: wellKnown)
        request.httpMethod = "GET"
        request.setValue(authorizationHeader, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw JMAPError.httpError(-1, "无效响应")
        }
        if http.statusCode == 401 {
            throw JMAPError.unauthorized
        }
        guard (200...299).contains(http.statusCode) else {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw JMAPError.httpError(http.statusCode, body)
        }
        do {
            return try JSONDecoder().decode(JMAPSession.self, from: data)
        } catch {
            throw JMAPError.decodingError(error.localizedDescription)
        }
    }

    func fetchSession(serverURL: String) async throws -> JMAPSession {
        guard let header = await authHeaderProvider() else {
            throw JMAPError.unauthorized
        }
        do {
            return try await Self.discoverSession(serverURL: serverURL, authorizationHeader: header)
        } catch JMAPError.unauthorized {
            if await refreshTokenHandler(), let newHeader = await authHeaderProvider() {
                return try await Self.discoverSession(serverURL: serverURL, authorizationHeader: newHeader)
            }
            throw JMAPError.unauthorized
        }
    }

    func fetchMailboxes(session: JMAPSession) async throws -> (mailboxes: [Mailbox], state: String?) {
        guard let accountId = session.primaryMailAccountId else {
            throw JMAPError.missingAccountId
        }
        let payload = JMAPRequestPayload(
            using: ["urn:ietf:params:jmap:core", "urn:ietf:params:jmap:mail"],
            methodCalls: [
                [
                    .string("Mailbox/get"),
                    .object(["accountId": .string(accountId)]),
                    .string("mb0")
                ]
            ]
        )
        let response = try await execute(apiUrl: session.apiUrl, payload: payload)
        let args = try extractMethodArgs(from: response, expectedName: "Mailbox/get", callId: "mb0")
        let state = args["state"]?.stringValue
        let listValue = args["list"] ?? .array([])
        let mailboxes: [Mailbox] = try decodeJSONValue(listValue)
        return (sortMailboxes(mailboxes), state)
    }

    func fetchMailboxChanges(session: JMAPSession, sinceState: String) async throws -> JMAPChangesResult {
        guard let accountId = session.primaryMailAccountId else {
            throw JMAPError.missingAccountId
        }
        let payload = JMAPRequestPayload(
            using: ["urn:ietf:params:jmap:core", "urn:ietf:params:jmap:mail"],
            methodCalls: [
                [
                    .string("Mailbox/changes"),
                    .object([
                        "accountId": .string(accountId),
                        "sinceState": .string(sinceState)
                    ]),
                    .string("mbc0")
                ]
            ]
        )
        let response = try await execute(apiUrl: session.apiUrl, payload: payload)
        let args = try extractMethodArgs(from: response, expectedName: "Mailbox/changes", callId: "mbc0")
        return try decodeJSONValue(.object(args))
    }

    func queryEmails(
        session: JMAPSession,
        mailboxId: String,
        searchText: String,
        position: Int,
        limit: Int = 35,
        collapseThreads: Bool = true
    ) async throws -> (emails: [EmailSummary], total: Int, state: String?, threadCounts: [String: Int]) {
        guard let accountId = session.primaryMailAccountId else {
            throw JMAPError.missingAccountId
        }

        var filter: [String: JSONValue] = [
            "inMailbox": .string(mailboxId)
        ]
        let trimmedSearch = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedSearch.isEmpty {
            filter["text"] = .string(trimmedSearch)
        }

        let payload = JMAPRequestPayload(
            using: ["urn:ietf:params:jmap:core", "urn:ietf:params:jmap:mail"],
            methodCalls: [
                [
                    .string("Email/query"),
                    .object([
                        "accountId": .string(accountId),
                        "filter": .object(filter),
                        "sort": .array([
                            .object(["property": .string("receivedAt"), "isAscending": .bool(false)])
                        ]),
                        "collapseThreads": .bool(collapseThreads),
                        "position": .int(position),
                        "limit": .int(limit),
                        "calculateTotal": .bool(true)
                    ]),
                    .string("q0")
                ],
                [
                    .string("Email/get"),
                    .object([
                        "accountId": .string(accountId),
                        "#ids": .object([
                            "resultOf": .string("q0"),
                            "name": .string("Email/query"),
                            "path": .string("/ids")
                        ]),
                        "properties": Self.summaryProperties
                    ]),
                    .string("g0")
                ],
                [
                    .string("Thread/get"),
                    .object([
                        "accountId": .string(accountId),
                        "#ids": .object([
                            "resultOf": .string("g0"),
                            "name": .string("Email/get"),
                            "path": .string("/list/*/threadId")
                        ])
                    ]),
                    .string("t0")
                ]
            ]
        )

        let response = try await execute(apiUrl: session.apiUrl, payload: payload)
        let queryArgs = try extractMethodArgs(from: response, expectedName: "Email/query", callId: "q0")
        let getArgs = try extractMethodArgs(from: response, expectedName: "Email/get", callId: "g0")

        var threadCounts: [String: Int] = [:]
        if let threadArgs = try? extractMethodArgs(from: response, expectedName: "Thread/get", callId: "t0"),
           let threadList = threadArgs["list"],
           let threads: [JMAPThread] = try? decodeJSONValue(threadList) {
            for thread in threads {
                threadCounts[thread.id] = thread.emailIds.count
            }
        }

        let total = queryArgs["total"]?.intValue ?? 0
        let state = getArgs["state"]?.stringValue
        let listValue = getArgs["list"] ?? .array([])
        let emails: [EmailSummary] = try decodeJSONValue(listValue)
        let sorted = emails.sorted { $0.receivedDate > $1.receivedDate }
        return (sorted, total, state, threadCounts)
    }

    func fetchEmailChanges(session: JMAPSession, sinceState: String, maxChanges: Int = 100) async throws -> JMAPChangesResult {
        guard let accountId = session.primaryMailAccountId else {
            throw JMAPError.missingAccountId
        }
        let payload = JMAPRequestPayload(
            using: ["urn:ietf:params:jmap:core", "urn:ietf:params:jmap:mail"],
            methodCalls: [
                [
                    .string("Email/changes"),
                    .object([
                        "accountId": .string(accountId),
                        "sinceState": .string(sinceState),
                        "maxChanges": .int(maxChanges)
                    ]),
                    .string("ec0")
                ]
            ]
        )
        let response = try await execute(apiUrl: session.apiUrl, payload: payload)
        let args = try extractMethodArgs(from: response, expectedName: "Email/changes", callId: "ec0")
        return try decodeJSONValue(.object(args))
    }

    func fetchEmailSummaries(session: JMAPSession, ids: [String]) async throws -> (emails: [EmailSummary], state: String?) {
        guard let accountId = session.primaryMailAccountId else {
            throw JMAPError.missingAccountId
        }
        guard !ids.isEmpty else { return ([], nil) }
        let payload = JMAPRequestPayload(
            using: ["urn:ietf:params:jmap:core", "urn:ietf:params:jmap:mail"],
            methodCalls: [
                [
                    .string("Email/get"),
                    .object([
                        "accountId": .string(accountId),
                        "ids": .array(ids.map(JSONValue.string)),
                        "properties": Self.summaryProperties
                    ]),
                    .string("gs0")
                ]
            ]
        )
        let response = try await execute(apiUrl: session.apiUrl, payload: payload)
        let args = try extractMethodArgs(from: response, expectedName: "Email/get", callId: "gs0")
        let state = args["state"]?.stringValue
        let listValue = args["list"] ?? .array([])
        let emails: [EmailSummary] = try decodeJSONValue(listValue)
        return (emails, state)
    }

    /// Current Email state string, without fetching any messages (Email/get with an empty id list).
    func fetchEmailState(session: JMAPSession) async throws -> String? {
        guard let accountId = session.primaryMailAccountId else {
            throw JMAPError.missingAccountId
        }
        let payload = JMAPRequestPayload(
            using: ["urn:ietf:params:jmap:core", "urn:ietf:params:jmap:mail"],
            methodCalls: [
                [
                    .string("Email/get"),
                    .object([
                        "accountId": .string(accountId),
                        "ids": .array([]),
                        "properties": .array([.string("id")])
                    ]),
                    .string("st0")
                ]
            ]
        )
        let response = try await execute(apiUrl: session.apiUrl, payload: payload)
        let args = try extractMethodArgs(from: response, expectedName: "Email/get", callId: "st0")
        return args["state"]?.stringValue
    }

    func fetchEmailDetail(session: JMAPSession, id: String) async throws -> EmailDetail {
        guard let accountId = session.primaryMailAccountId else {
            throw JMAPError.missingAccountId
        }
        let payload = JMAPRequestPayload(
            using: ["urn:ietf:params:jmap:core", "urn:ietf:params:jmap:mail"],
            methodCalls: [
                [
                    .string("Email/get"),
                    .object([
                        "accountId": .string(accountId),
                        "ids": .array([.string(id)]),
                        "properties": Self.detailProperties,
                        "fetchHTMLBodyValues": .bool(true),
                        "fetchTextBodyValues": .bool(true),
                        "maxBodyValueBytes": .int(2_000_000)
                    ]),
                    .string("d0")
                ]
            ]
        )

        let response = try await execute(apiUrl: session.apiUrl, payload: payload)
        let args = try extractMethodArgs(from: response, expectedName: "Email/get", callId: "d0")
        let listValue = args["list"] ?? .array([])
        let items: [EmailDetail] = try decodeJSONValue(listValue)
        guard let detail = items.first else {
            throw JMAPError.methodError("Email/get", "未找到该邮件")
        }
        return detail
    }

    func fetchThreadEmails(session: JMAPSession, threadId: String) async throws -> [EmailDetail] {
        guard let accountId = session.primaryMailAccountId else {
            throw JMAPError.missingAccountId
        }
        let payload = JMAPRequestPayload(
            using: ["urn:ietf:params:jmap:core", "urn:ietf:params:jmap:mail"],
            methodCalls: [
                [
                    .string("Thread/get"),
                    .object([
                        "accountId": .string(accountId),
                        "ids": .array([.string(threadId)])
                    ]),
                    .string("th0")
                ],
                [
                    .string("Email/get"),
                    .object([
                        "accountId": .string(accountId),
                        "#ids": .object([
                            "resultOf": .string("th0"),
                            "name": .string("Thread/get"),
                            "path": .string("/list/*/emailIds")
                        ]),
                        "properties": Self.detailProperties,
                        "fetchHTMLBodyValues": .bool(true),
                        "fetchTextBodyValues": .bool(true),
                        "maxBodyValueBytes": .int(2_000_000)
                    ]),
                    .string("ed0")
                ]
            ]
        )
        let response = try await execute(apiUrl: session.apiUrl, payload: payload)
        let args = try extractMethodArgs(from: response, expectedName: "Email/get", callId: "ed0")
        let listValue = args["list"] ?? .array([])
        let items: [EmailDetail] = try decodeJSONValue(listValue)
        return items.sorted { $0.receivedDate < $1.receivedDate }
    }

    func setEmailKeyword(session: JMAPSession, id: String, keyword: String, value: Bool) async throws {
        guard let accountId = session.primaryMailAccountId else {
            throw JMAPError.missingAccountId
        }
        let patchValue: JSONValue = value ? .bool(true) : .null
        let payload = JMAPRequestPayload(
            using: ["urn:ietf:params:jmap:core", "urn:ietf:params:jmap:mail"],
            methodCalls: [
                [
                    .string("Email/set"),
                    .object([
                        "accountId": .string(accountId),
                        "update": .object([
                            id: .object([
                                "keywords/\(keyword)": patchValue
                            ])
                        ])
                    ]),
                    .string("kw0")
                ]
            ]
        )
        let response = try await execute(apiUrl: session.apiUrl, payload: payload)
        let args = try extractMethodArgs(from: response, expectedName: "Email/set", callId: "kw0")
        try checkNotUpdated(args: args, method: "Email/set")
    }

    func moveEmail(session: JMAPSession, id: String, toMailboxId: String) async throws {
        guard let accountId = session.primaryMailAccountId else {
            throw JMAPError.missingAccountId
        }
        let payload = JMAPRequestPayload(
            using: ["urn:ietf:params:jmap:core", "urn:ietf:params:jmap:mail"],
            methodCalls: [
                [
                    .string("Email/set"),
                    .object([
                        "accountId": .string(accountId),
                        "update": .object([
                            id: .object([
                                "mailboxIds": .object([toMailboxId: .bool(true)])
                            ])
                        ])
                    ]),
                    .string("mv0")
                ]
            ]
        )
        let response = try await execute(apiUrl: session.apiUrl, payload: payload)
        let args = try extractMethodArgs(from: response, expectedName: "Email/set", callId: "mv0")
        try checkNotUpdated(args: args, method: "Email/set")
    }

    func destroyEmail(session: JMAPSession, id: String) async throws {
        try await batchDestroyEmails(session: session, ids: [id])
    }

    func batchSetKeyword(session: JMAPSession, ids: [String], keyword: String, value: Bool) async throws {
        guard !ids.isEmpty else { return }
        guard let accountId = session.primaryMailAccountId else {
            throw JMAPError.missingAccountId
        }
        let patchValue: JSONValue = value ? .bool(true) : .null
        var updates: [String: JSONValue] = [:]
        for id in ids {
            updates[id] = .object(["keywords/\(keyword)": patchValue])
        }
        let payload = JMAPRequestPayload(
            using: ["urn:ietf:params:jmap:core", "urn:ietf:params:jmap:mail"],
            methodCalls: [
                [
                    .string("Email/set"),
                    .object([
                        "accountId": .string(accountId),
                        "update": .object(updates)
                    ]),
                    .string("bkw0")
                ]
            ]
        )
        let response = try await execute(apiUrl: session.apiUrl, payload: payload)
        let args = try extractMethodArgs(from: response, expectedName: "Email/set", callId: "bkw0")
        try checkNotUpdated(args: args, method: "Email/set")
    }

    func batchMoveEmails(session: JMAPSession, ids: [String], toMailboxId: String) async throws {
        guard !ids.isEmpty else { return }
        guard let accountId = session.primaryMailAccountId else {
            throw JMAPError.missingAccountId
        }
        var updates: [String: JSONValue] = [:]
        for id in ids {
            updates[id] = .object(["mailboxIds": .object([toMailboxId: .bool(true)])])
        }
        let payload = JMAPRequestPayload(
            using: ["urn:ietf:params:jmap:core", "urn:ietf:params:jmap:mail"],
            methodCalls: [
                [
                    .string("Email/set"),
                    .object([
                        "accountId": .string(accountId),
                        "update": .object(updates)
                    ]),
                    .string("bmv0")
                ]
            ]
        )
        let response = try await execute(apiUrl: session.apiUrl, payload: payload)
        let args = try extractMethodArgs(from: response, expectedName: "Email/set", callId: "bmv0")
        try checkNotUpdated(args: args, method: "Email/set")
    }

    func batchDestroyEmails(session: JMAPSession, ids: [String]) async throws {
        guard !ids.isEmpty else { return }
        guard let accountId = session.primaryMailAccountId else {
            throw JMAPError.missingAccountId
        }
        let payload = JMAPRequestPayload(
            using: ["urn:ietf:params:jmap:core", "urn:ietf:params:jmap:mail"],
            methodCalls: [
                [
                    .string("Email/set"),
                    .object([
                        "accountId": .string(accountId),
                        "destroy": .array(ids.map(JSONValue.string))
                    ]),
                    .string("brm0")
                ]
            ]
        )
        let response = try await execute(apiUrl: session.apiUrl, payload: payload)
        let args = try extractMethodArgs(from: response, expectedName: "Email/set", callId: "brm0")
        if let notDestroyed = args["notDestroyed"]?.objectValue, !notDestroyed.isEmpty {
            throw JMAPError.methodError("Email/set", "删除邮件失败")
        }
    }

    func fetchIdentities(session: JMAPSession) async throws -> [Identity] {
        guard let accountId = session.primaryMailAccountId else {
            throw JMAPError.missingAccountId
        }
        let payload = JMAPRequestPayload(
            using: [
                "urn:ietf:params:jmap:core",
                "urn:ietf:params:jmap:mail",
                "urn:ietf:params:jmap:submission"
            ],
            methodCalls: [
                [
                    .string("Identity/get"),
                    .object(["accountId": .string(accountId)]),
                    .string("id0")
                ]
            ]
        )
        let response = try await execute(apiUrl: session.apiUrl, payload: payload)
        let args = try extractMethodArgs(from: response, expectedName: "Identity/get", callId: "id0")
        let listValue = args["list"] ?? .array([])
        return try decodeJSONValue(listValue)
    }

    func uploadBlob(session: JMAPSession, data: Data, mimeType: String, allowRetry: Bool = true) async throws -> BlobUploadResponse {
        guard data.count <= Self.maxAttachmentBytes else {
            throw JMAPError.attachmentTooLarge
        }
        guard let accountId = session.primaryMailAccountId else {
            throw JMAPError.missingAccountId
        }
        let resolvedURLString = session.uploadUrl.replacingOccurrences(of: "{accountId}", with: accountId)
        guard let url = URL(string: resolvedURLString) else {
            throw JMAPError.invalidURL
        }
        guard let authHeader = await authHeaderProvider() else {
            throw JMAPError.unauthorized
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue(mimeType, forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(authHeader, forHTTPHeaderField: "Authorization")
        request.httpBody = data

        let (respData, response) = try await urlSession.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw JMAPError.httpError(-1, "无效上传响应")
        }
        if http.statusCode == 401 {
            if allowRetry, await refreshTokenHandler() {
                return try await uploadBlob(session: session, data: data, mimeType: mimeType, allowRetry: false)
            }
            throw JMAPError.unauthorized
        }
        guard (200...299).contains(http.statusCode) else {
            let text = String(data: respData, encoding: .utf8) ?? ""
            throw JMAPError.httpError(http.statusCode, text)
        }
        do {
            return try JSONDecoder().decode(BlobUploadResponse.self, from: respData)
        } catch {
            throw JMAPError.decodingError(error.localizedDescription)
        }
    }

    /// Streams a blob to `destination` instead of buffering it in memory (attachments can reach 50 MB).
    func downloadBlob(
        session: JMAPSession,
        blobId: String,
        name: String,
        type: String,
        to destination: URL,
        allowRetry: Bool = true
    ) async throws {
        guard let accountId = session.primaryMailAccountId else {
            throw JMAPError.missingAccountId
        }
        // RFC 6570 simple expansion: every reserved character must be percent-encoded in each value.
        let unreserved = CharacterSet(
            charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
        )
        let encodedName = name.addingPercentEncoding(withAllowedCharacters: unreserved) ?? "attachment"
        let encodedType = type.addingPercentEncoding(withAllowedCharacters: unreserved) ?? "application%2Foctet-stream"
        let resolvedURLString = session.downloadUrl
            .replacingOccurrences(of: "{accountId}", with: accountId)
            .replacingOccurrences(of: "{blobId}", with: blobId)
            .replacingOccurrences(of: "{name}", with: encodedName)
            .replacingOccurrences(of: "{type}", with: encodedType)

        guard let url = URL(string: resolvedURLString) else {
            throw JMAPError.invalidURL
        }
        guard let authHeader = await authHeaderProvider() else {
            throw JMAPError.unauthorized
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue(authHeader, forHTTPHeaderField: "Authorization")

        let (tempURL, response) = try await urlSession.download(for: request)
        defer { try? FileManager.default.removeItem(at: tempURL) }
        guard let http = response as? HTTPURLResponse else {
            throw JMAPError.httpError(-1, "无效下载响应")
        }
        if http.statusCode == 401 {
            if allowRetry, await refreshTokenHandler() {
                try await downloadBlob(
                    session: session,
                    blobId: blobId,
                    name: name,
                    type: type,
                    to: destination,
                    allowRetry: false
                )
                return
            }
            throw JMAPError.unauthorized
        }
        guard (200...299).contains(http.statusCode) else {
            throw JMAPError.httpError(http.statusCode, "附件下载失败")
        }
        let fm = FileManager.default
        if fm.fileExists(atPath: destination.path) {
            try fm.removeItem(at: destination)
        }
        try fm.moveItem(at: tempURL, to: destination)
    }

    func saveDraft(
        session: JMAPSession,
        existingDraftId: String?,
        identity: Identity,
        to: [EmailAddress],
        cc: [EmailAddress],
        bcc: [EmailAddress],
        subject: String,
        textBody: String,
        attachments: [UploadedAttachment],
        inReplyTo: [String]?,
        references: [String]?,
        draftsMailboxId: String
    ) async throws -> String {
        guard let accountId = session.primaryMailAccountId else {
            throw JMAPError.missingAccountId
        }

        let emailObject = buildEmailObject(
            mailboxId: draftsMailboxId,
            fromEmail: identity.email,
            fromName: identity.name,
            to: to,
            cc: cc,
            bcc: bcc,
            subject: subject,
            textBody: textBody,
            attachments: attachments,
            inReplyTo: inReplyTo,
            references: references
        )

        var setArgs: [String: JSONValue] = [
            "accountId": .string(accountId),
            "create": .object(["draft1": .object(emailObject)])
        ]
        if let existingDraftId {
            setArgs["destroy"] = .array([.string(existingDraftId)])
        }

        let payload = JMAPRequestPayload(
            using: ["urn:ietf:params:jmap:core", "urn:ietf:params:jmap:mail"],
            methodCalls: [
                [.string("Email/set"), .object(setArgs), .string("dr0")]
            ]
        )

        let response = try await execute(apiUrl: session.apiUrl, payload: payload)
        let args = try extractMethodArgs(from: response, expectedName: "Email/set", callId: "dr0")
        if let notCreated = args["notCreated"]?.objectValue, !notCreated.isEmpty {
            throw JMAPError.methodError("Email/set", "保存草稿失败")
        }
        if let createdId = args["created"]?.objectValue?["draft1"]?.objectValue?["id"]?.stringValue {
            return createdId
        }
        throw JMAPError.methodError("Email/set", "未返回草稿 ID")
    }

    func sendEmail(
        session: JMAPSession,
        identityId: String,
        fromEmail: String,
        fromName: String,
        to: [EmailAddress],
        cc: [EmailAddress],
        bcc: [EmailAddress],
        subject: String,
        textBody: String,
        attachments: [UploadedAttachment] = [],
        existingDraftId: String? = nil,
        inReplyTo: [String]?,
        references: [String]?,
        draftsMailboxId: String,
        sentMailboxId: String
    ) async throws {
        guard let accountId = session.primaryMailAccountId else {
            throw JMAPError.missingAccountId
        }

        let emailObject = buildEmailObject(
            mailboxId: draftsMailboxId,
            fromEmail: fromEmail,
            fromName: fromName,
            to: to,
            cc: cc,
            bcc: bcc,
            subject: subject,
            textBody: textBody,
            attachments: attachments,
            inReplyTo: inReplyTo,
            references: references
        )

        var emailSetArgs: [String: JSONValue] = [
            "accountId": .string(accountId),
            "create": .object([
                "draft1": .object(emailObject)
            ])
        ]
        if let existingDraftId {
            emailSetArgs["destroy"] = .array([.string(existingDraftId)])
        }

        let payload = JMAPRequestPayload(
            using: [
                "urn:ietf:params:jmap:core",
                "urn:ietf:params:jmap:mail",
                "urn:ietf:params:jmap:submission"
            ],
            methodCalls: [
                [
                    .string("Email/set"),
                    .object(emailSetArgs),
                    .string("e0")
                ],
                [
                    .string("EmailSubmission/set"),
                    .object([
                        "accountId": .string(accountId),
                        "create": .object([
                            "sub1": .object([
                                "identityId": .string(identityId),
                                "emailId": .string("#draft1")
                            ])
                        ]),
                        "onSuccessUpdateEmail": .object([
                            "#sub1": .object([
                                "mailboxIds/\(draftsMailboxId)": .null,
                                "mailboxIds/\(sentMailboxId)": .bool(true),
                                "keywords/$draft": .null
                            ])
                        ])
                    ]),
                    .string("s0")
                ]
            ]
        )

        let response = try await execute(apiUrl: session.apiUrl, payload: payload)
        let emailArgs = try extractMethodArgs(from: response, expectedName: "Email/set", callId: "e0")
        if let notCreated = emailArgs["notCreated"]?.objectValue, !notCreated.isEmpty {
            throw JMAPError.submissionRejected("创建邮件失败：\(notCreated)")
        }

        let subArgs = try extractMethodArgs(from: response, expectedName: "EmailSubmission/set", callId: "s0")
        if let notCreated = subArgs["notCreated"]?.objectValue, !notCreated.isEmpty {
            throw JMAPError.submissionRejected("投递队列拒绝：\(notCreated)")
        }
    }

    private func buildEmailObject(
        mailboxId: String,
        fromEmail: String,
        fromName: String,
        to: [EmailAddress],
        cc: [EmailAddress],
        bcc: [EmailAddress],
        subject: String,
        textBody: String,
        attachments: [UploadedAttachment],
        inReplyTo: [String]?,
        references: [String]?
    ) -> [String: JSONValue] {
        var emailObject: [String: JSONValue] = [
            "mailboxIds": .object([mailboxId: .bool(true)]),
            "keywords": .object(["$draft": .bool(true), "$seen": .bool(true)]),
            "from": .array([addressJSON(EmailAddress(name: fromName.isEmpty ? nil : fromName, email: fromEmail))]),
            "to": .array(to.map(addressJSON)),
            "subject": .string(subject),
            "sentAt": .string(JMAPDateParser.currentISO8601String()),
            "bodyValues": .object([
                "body": .object([
                    "value": .string(textBody),
                    "charset": .string("utf-8")
                ])
            ]),
            "textBody": .array([
                .object([
                    "partId": .string("body"),
                    "type": .string("text/plain")
                ])
            ])
        ]

        if !cc.isEmpty {
            emailObject["cc"] = .array(cc.map(addressJSON))
        }
        if !bcc.isEmpty {
            emailObject["bcc"] = .array(bcc.map(addressJSON))
        }
        if let inReplyTo, !inReplyTo.isEmpty {
            emailObject["inReplyTo"] = .array(inReplyTo.map(JSONValue.string))
        }
        if let references, !references.isEmpty {
            emailObject["references"] = .array(references.map(JSONValue.string))
        }
        if !attachments.isEmpty {
            emailObject["attachments"] = .array(attachments.map { att in
                .object([
                    "blobId": .string(att.blobId),
                    "type": .string(att.mimeType),
                    "name": .string(att.name),
                    "size": .int(att.size),
                    "disposition": .string("attachment")
                ])
            })
        }
        return emailObject
    }

    private func execute(apiUrl: String, payload: JMAPRequestPayload, allowRetry: Bool = true) async throws -> JMAPResponsePayload {
        guard let url = URL(string: apiUrl) else {
            throw JMAPError.invalidURL
        }
        guard let authHeader = await authHeaderProvider() else {
            throw JMAPError.unauthorized
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(authHeader, forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONEncoder().encode(payload)

        let (data, response) = try await urlSession.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw JMAPError.httpError(-1, "无效 HTTP 响应")
        }

        if http.statusCode == 401 {
            if allowRetry, await refreshTokenHandler() {
                return try await execute(apiUrl: apiUrl, payload: payload, allowRetry: false)
            }
            throw JMAPError.unauthorized
        }

        guard (200...299).contains(http.statusCode) else {
            let text = String(data: data, encoding: .utf8) ?? ""
            throw JMAPError.httpError(http.statusCode, text)
        }

        do {
            return try JSONDecoder().decode(JMAPResponsePayload.self, from: data)
        } catch {
            throw JMAPError.decodingError(error.localizedDescription)
        }
    }

    private func extractMethodArgs(
        from response: JMAPResponsePayload,
        expectedName: String,
        callId: String
    ) throws -> [String: JSONValue] {
        for item in response.methodResponses {
            guard item.count >= 3,
                  let name = item[0].stringValue,
                  let args = item[1].objectValue,
                  let id = item[2].stringValue,
                  id == callId else {
                continue
            }
            if name == "error" {
                let errType = args["type"]?.stringValue ?? "unknown"
                if errType == "cannotCalculateChanges" {
                    throw JMAPError.cannotCalculateChanges
                }
                let errDesc = args["description"]?.stringValue ?? errType
                throw JMAPError.methodError(expectedName, errDesc)
            }
            if name == expectedName {
                return args
            }
        }
        throw JMAPError.methodError(expectedName, "响应中缺少 \(expectedName) (\(callId))")
    }

    private func checkNotUpdated(args: [String: JSONValue], method: String) throws {
        if let notUpdated = args["notUpdated"]?.objectValue, !notUpdated.isEmpty {
            throw JMAPError.methodError(method, "部分更新未成功")
        }
    }

    private func decodeJSONValue<T: Decodable>(_ value: JSONValue) throws -> T {
        let data = try JSONEncoder().encode(value)
        return try JSONDecoder().decode(T.self, from: data)
    }

    private func addressJSON(_ address: EmailAddress) -> JSONValue {
        var obj: [String: JSONValue] = ["email": .string(address.email)]
        if let name = address.name, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            obj["name"] = .string(name)
        }
        return .object(obj)
    }

    private func sortMailboxes(_ mailboxes: [Mailbox]) -> [Mailbox] {
        mailboxes.sorted { lhs, rhs in
            if lhs.rolePriority != rhs.rolePriority {
                return lhs.rolePriority < rhs.rolePriority
            }
            let lOrder = lhs.sortOrder ?? 999
            let rOrder = rhs.sortOrder ?? 999
            if lOrder != rOrder {
                return lOrder < rOrder
            }
            return lhs.displayName.localizedCompare(rhs.displayName) == .orderedAscending
        }
    }

    private static let summaryProperties: JSONValue = .array([
        .string("id"),
        .string("threadId"),
        .string("mailboxIds"),
        .string("keywords"),
        .string("size"),
        .string("receivedAt"),
        .string("from"),
        .string("to"),
        .string("subject"),
        .string("preview"),
        .string("hasAttachment")
    ])

    private static let detailProperties: JSONValue = .array([
        .string("id"),
        .string("threadId"),
        .string("mailboxIds"),
        .string("keywords"),
        .string("size"),
        .string("receivedAt"),
        .string("sentAt"),
        .string("from"),
        .string("to"),
        .string("cc"),
        .string("bcc"),
        .string("replyTo"),
        .string("subject"),
        .string("messageId"),
        .string("inReplyTo"),
        .string("references"),
        .string("htmlBody"),
        .string("textBody"),
        .string("bodyValues"),
        .string("attachments")
    ])
}
