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
        if case let .oauth(_, refreshToken, expiresAt, _, _) = account.auth,
           refreshToken != nil,
           let expiresAt,
           expiresAt.timeIntervalSinceNow < 60 {
            if let refreshed = try? await TokenRefreshCoordinator.shared.validAccount(id: accountId) {
                applyRefreshedAuth(refreshed)
                return Self.headerValue(for: refreshed.auth)
            }
        }
        return Self.headerValue(for: account.auth)
    }

    /// Called after the server answered 401. Returns true when a newer token is available to retry with.
    func refreshToken(afterRejectionFor accountId: UUID) async -> Bool {
        guard let account = accounts.first(where: { $0.id == accountId }),
              case let .oauth(accessToken, _, _, _, _) = account.auth else {
            return false
        }
        do {
            let refreshed = try await TokenRefreshCoordinator.shared.refreshAfterRejection(
                id: accountId,
                rejectedAccessToken: accessToken
            )
            applyRefreshedAuth(refreshed)
            return true
        } catch {
            return false
        }
    }

    /// Picks up tokens refreshed by background sync while the app was suspended.
    func reloadFromKeychain() {
        let stored = KeychainStore.loadAccounts()
        // An empty read can mean the Keychain is temporarily unavailable; never log the user out for it.
        guard !stored.isEmpty, stored != accounts else { return }
        accounts = stored
        if let activeAccountId, !stored.contains(where: { $0.id == activeAccountId }) {
            self.activeAccountId = stored.first?.id
        }
    }

    func switchAccount(to account: MailAccount) {
        activeAccountId = account.id
        KeychainStore.saveActiveAccountId(account.id)
    }

    func removeAccount(_ account: MailAccount) {
        var list = persistedAccounts()
        list.removeAll { $0.id == account.id }
        KeychainStore.saveAccounts(list)
        accounts = list
        if activeAccountId == account.id || !list.contains(where: { $0.id == activeAccountId }) {
            activeAccountId = list.first?.id
            KeychainStore.saveActiveAccountId(activeAccountId)
        }
        let removedId = account.id
        Task {
            await OfflineCacheStore.shared.clearAccount(accountId: removedId)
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

    /// The token refresher persists straight to the Keychain, so start every write from what is stored there.
    private func persistedAccounts() -> [MailAccount] {
        let stored = KeychainStore.loadAccounts()
        return stored.isEmpty ? accounts : stored
    }

    private func applyRefreshedAuth(_ refreshed: MailAccount) {
        guard let index = accounts.firstIndex(where: { $0.id == refreshed.id }),
              accounts[index].auth != refreshed.auth else { return }
        accounts[index].auth = refreshed.auth
    }

    private func upsertAndActivate(_ account: MailAccount) {
        var list = persistedAccounts()
        let newActiveId: UUID
        if let existingIndex = list.firstIndex(where: {
            $0.email.lowercased() == account.email.lowercased() &&
            $0.serverURL.lowercased() == account.serverURL.lowercased()
        }) {
            let preservedId = list[existingIndex].id
            list[existingIndex] = MailAccount(
                id: preservedId,
                displayName: account.displayName,
                email: account.email,
                serverURL: account.serverURL,
                auth: account.auth,
                createdAt: list[existingIndex].createdAt
            )
            newActiveId = preservedId
        } else {
            list.append(account)
            newActiveId = account.id
        }
        KeychainStore.saveAccounts(list)
        KeychainStore.saveActiveAccountId(newActiveId)
        accounts = list
        activeAccountId = newActiveId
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
