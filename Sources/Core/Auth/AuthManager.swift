import Foundation
import Observation

@MainActor
@Observable
final class AuthManager {
    var accounts: [MailAccount] = []
    var activeAccountId: UUID?
    var isAuthenticating = false
    var errorMessage: String?
    var pendingDeepLinkEmailId: String?

    private let oauthService = OAuthService()

    var activeAccount: MailAccount? {
        if let activeAccountId, let match = accounts.first(where: { $0.id == activeAccountId }) {
            return match
        }
        return accounts.first
    }

    init() {
        let stored = KeychainStore.loadAccounts()
        self.accounts = stored
        let storedId = KeychainStore.loadActiveAccountId()
        if let storedId, stored.contains(where: { $0.id == storedId }) {
            self.activeAccountId = storedId
        } else {
            self.activeAccountId = stored.first?.id
        }
    }

    static func normalizeServerURL(_ raw: String) -> String {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return "https://mail.zzao.de"
        }
        if !trimmed.lowercased().hasPrefix("http://") && !trimmed.lowercased().hasPrefix("https://") {
            trimmed = "https://" + trimmed
        }
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        return trimmed
    }

    func signInWithOAuth(serverURL rawServerURL: String) async -> Bool {
        let serverURL = Self.normalizeServerURL(rawServerURL)
        isAuthenticating = true
        errorMessage = nil
        defer { isAuthenticating = false }

        do {
            let tokenResult = try await oauthService.authenticate(serverBaseURL: serverURL)
            let authMethod = AuthMethod.oauth(
                accessToken: tokenResult.accessToken,
                refreshToken: tokenResult.refreshToken,
                expiresAt: tokenResult.expiresAt,
                tokenEndpoint: tokenResult.tokenEndpoint,
                clientId: tokenResult.clientId
            )
            let session = try await JMAPClient.discoverSession(
                serverURL: serverURL,
                authorizationHeader: Self.headerValue(for: authMethod)
            )

            let email = session.username
            let displayName = session.primaryAccount?.name ?? email
            let account = MailAccount(
                displayName: displayName,
                email: email,
                serverURL: serverURL,
                auth: authMethod
            )
            upsertAndActivate(account)
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    func signInWithBasic(serverURL rawServerURL: String, username rawUsername: String, password: String) async -> Bool {
        let serverURL = Self.normalizeServerURL(rawServerURL)
        let username = rawUsername.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !username.isEmpty, !password.isEmpty else {
            errorMessage = "请输入邮箱账号和密码"
            return false
        }

        isAuthenticating = true
        errorMessage = nil
        defer { isAuthenticating = false }

        do {
            let authMethod = AuthMethod.basic(username: username, password: password)
            let session = try await JMAPClient.discoverSession(
                serverURL: serverURL,
                authorizationHeader: Self.headerValue(for: authMethod)
            )
            let resolvedEmail = session.username.isEmpty ? username : session.username
            let displayName = session.primaryAccount?.name ?? resolvedEmail
            let account = MailAccount(
                displayName: displayName,
                email: resolvedEmail,
                serverURL: serverURL,
                auth: authMethod
            )
            upsertAndActivate(account)
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    func authorizationHeader(for accountId: UUID) async -> String? {
        guard let account = accounts.first(where: { $0.id == accountId }) else { return nil }
        if case let .oauth(_, refreshToken, expiresAt, tokenEndpoint, clientId) = account.auth,
           let expiresAt,
           expiresAt.timeIntervalSinceNow < 60,
           let refreshToken {
            if let refreshed = try? await refreshOAuthAccount(
                accountId: accountId,
                tokenEndpoint: tokenEndpoint,
                clientId: clientId,
                refreshToken: refreshToken
            ) {
                return Self.headerValue(for: refreshed.auth)
            }
        }
        return Self.headerValue(for: account.auth)
    }

    func refreshActiveTokenIfNeeded() async -> Bool {
        guard let account = activeAccount else { return false }
        guard case let .oauth(_, refreshToken, _, tokenEndpoint, clientId) = account.auth,
              let refreshToken else {
            return false
        }
        do {
            _ = try await refreshOAuthAccount(
                accountId: account.id,
                tokenEndpoint: tokenEndpoint,
                clientId: clientId,
                refreshToken: refreshToken
            )
            return true
        } catch {
            return false
        }
    }

    func switchAccount(to account: MailAccount) {
        activeAccountId = account.id
        KeychainStore.saveActiveAccountId(account.id)
    }

    func removeAccount(_ account: MailAccount) {
        accounts.removeAll { $0.id == account.id }
        KeychainStore.saveAccounts(accounts)
        if activeAccountId == account.id {
            activeAccountId = accounts.first?.id
            KeychainStore.saveActiveAccountId(activeAccountId)
        }
    }

    func signOutActive() {
        guard let activeAccount else { return }
        removeAccount(activeAccount)
    }

    func handleIncomingURL(_ url: URL) {
        guard let scheme = url.scheme?.lowercased(),
              scheme == "com.sny.aethermail" || scheme == "aethermail" || scheme == "zzaomail" else {
            return
        }
        if url.host?.lowercased() == "email" {
            let id = url.pathComponents.dropFirst().first
            if let id, !id.isEmpty {
                pendingDeepLinkEmailId = id
            }
        }
    }

    private func refreshOAuthAccount(
        accountId: UUID,
        tokenEndpoint: String,
        clientId: String,
        refreshToken: String
    ) async throws -> MailAccount {
        let result = try await oauthService.refreshToken(
            tokenEndpoint: tokenEndpoint,
            clientId: clientId,
            refreshToken: refreshToken
        )
        guard let index = accounts.firstIndex(where: { $0.id == accountId }) else {
            throw OAuthError.tokenExchangeFailed("找不到对应账号")
        }
        var updated = accounts[index]
        updated.auth = .oauth(
            accessToken: result.accessToken,
            refreshToken: result.refreshToken,
            expiresAt: result.expiresAt,
            tokenEndpoint: result.tokenEndpoint,
            clientId: result.clientId
        )
        accounts[index] = updated
        KeychainStore.saveAccounts(accounts)
        return updated
    }

    private func upsertAndActivate(_ account: MailAccount) {
        if let existingIndex = accounts.firstIndex(where: {
            $0.email.lowercased() == account.email.lowercased() &&
            $0.serverURL.lowercased() == account.serverURL.lowercased()
        }) {
            let preservedId = accounts[existingIndex].id
            let merged = MailAccount(
                id: preservedId,
                displayName: account.displayName,
                email: account.email,
                serverURL: account.serverURL,
                auth: account.auth,
                createdAt: accounts[existingIndex].createdAt
            )
            accounts[existingIndex] = merged
            activeAccountId = preservedId
        } else {
            accounts.append(account)
            activeAccountId = account.id
        }
        KeychainStore.saveAccounts(accounts)
        KeychainStore.saveActiveAccountId(activeAccountId)
    }

    nonisolated static func headerValue(for auth: AuthMethod) -> String {
        switch auth {
        case .oauth(let accessToken, _, _, _, _):
            return "Bearer \(accessToken)"
        case .basic(let username, let password):
            let raw = "\(username):\(password)"
            let encoded = Data(raw.utf8).base64EncodedString()
            return "Basic \(encoded)"
        }
    }
}
