import Foundation

enum AuthMethod: Codable, Equatable, Sendable {
    case oauth(
        accessToken: String,
        refreshToken: String?,
        expiresAt: Date?,
        tokenEndpoint: String,
        clientId: String
    )
    case basic(username: String, password: String)

    var label: String {
        switch self {
        case .oauth:
            return "OAuth 2.0 + PKCE"
        case .basic:
            return "HTTP Basic Auth"
        }
    }
}

struct MailAccount: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    var displayName: String
    var email: String
    var serverURL: String
    var auth: AuthMethod
    let createdAt: Date

    init(
        id: UUID = UUID(),
        displayName: String,
        email: String,
        serverURL: String,
        auth: AuthMethod,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.displayName = displayName
        self.email = email
        self.serverURL = serverURL
        self.auth = auth
        self.createdAt = createdAt
    }

    var initials: String {
        let source = displayName.isEmpty ? email : displayName
        let trimmed = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first else { return "A" }
        return String(first).uppercased()
    }
}
