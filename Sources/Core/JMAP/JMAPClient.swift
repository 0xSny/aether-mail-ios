import Foundation

enum JMAPError: LocalizedError {
    case invalidURL
    case unauthorized
    case httpError(Int, String)
    case decodingError(String)
    case missingAccountId
    case methodError(String, String)
    case submissionRejected(String)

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
        }
    }
}

final class JMAPClient {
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
        config.timeoutIntervalForResource = 60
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

    func fetchMailboxes(session: JMAPSession) async throws -> [Mailbox] {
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
        let listValue = args["list"] ?? .array([])
        let mailboxes: [Mailbox] = try decodeJSONValue(listValue)
        return mailboxes.sorted { lhs, rhs in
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

    func queryEmails(
        session: JMAPSession,
        mailboxId: String,
        searchText: String,
        position: Int,
        limit: Int = 35
    ) async throws -> (emails: [EmailSummary], total: Int) {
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
                        "properties": .array([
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
                    ]),
                    .string("g0")
                ]
            ]
        )

        let response = try await execute(apiUrl: session.apiUrl, payload: payload)
        let queryArgs = try extractMethodArgs(from: response, expectedName: "Email/query", callId: "q0")
        let getArgs = try extractMethodArgs(from: response, expectedName: "Email/get", callId: "g0")

        let total = queryArgs["total"]?.intValue ?? 0
        let listValue = getArgs["list"] ?? .array([])
        let emails: [EmailSummary] = try decodeJSONValue(listValue)
        let sorted = emails.sorted { $0.receivedDate > $1.receivedDate }
        return (sorted, total)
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
                        "properties": .array([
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
                        ]),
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
                        "destroy": .array([.string(id)])
                    ]),
                    .string("rm0")
                ]
            ]
        )
        let response = try await execute(apiUrl: session.apiUrl, payload: payload)
        let args = try extractMethodArgs(from: response, expectedName: "Email/set", callId: "rm0")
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
        inReplyTo: [String]?,
        references: [String]?,
        draftsMailboxId: String,
        sentMailboxId: String
    ) async throws {
        guard let accountId = session.primaryMailAccountId else {
            throw JMAPError.missingAccountId
        }

        var emailObject: [String: JSONValue] = [
            "mailboxIds": .object([draftsMailboxId: .bool(true)]),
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

        let payload = JMAPRequestPayload(
            using: [
                "urn:ietf:params:jmap:core",
                "urn:ietf:params:jmap:mail",
                "urn:ietf:params:jmap:submission"
            ],
            methodCalls: [
                [
                    .string("Email/set"),
                    .object([
                        "accountId": .string(accountId),
                        "create": .object([
                            "draft1": .object(emailObject)
                        ])
                    ]),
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
            throw JMAPError.submissionRejected("创建草稿失败：\(notCreated)")
        }

        let subArgs = try extractMethodArgs(from: response, expectedName: "EmailSubmission/set", callId: "s0")
        if let notCreated = subArgs["notCreated"]?.objectValue, !notCreated.isEmpty {
            throw JMAPError.submissionRejected("投递队列拒绝：\(notCreated)")
        }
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
}
