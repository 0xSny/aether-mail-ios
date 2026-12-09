import Foundation

/// Serialises OAuth token refreshes per account for both the foreground app and background refresh.
///
/// Refresh tokens may rotate, so every refresh starts from the latest account persisted in the
/// Keychain, and concurrent callers for the same account join a single in-flight request instead of
/// spending the same refresh token twice.
actor TokenRefreshCoordinator {
    static let shared = TokenRefreshCoordinator()

    private var inFlight: [UUID: Task<MailAccount, Error>] = [:]

    /// Returns the stored account, refreshing its OAuth token first when it expires within `minValidity` seconds.
    func validAccount(id: UUID, minValidity: TimeInterval = 60) async throws -> MailAccount {
        if let running = inFlight[id] {
            return try await running.value
        }
        let stored = try storedAccount(id: id)
        guard case let .oauth(_, refreshToken, expiresAt, _, _) = stored.auth,
              refreshToken != nil,
              let expiresAt,
              expiresAt.timeIntervalSinceNow < minValidity else {
            return stored
        }
        return try await runRefresh(for: stored)
    }

    /// Refreshes after the server rejected `rejectedAccessToken`. When another caller already replaced
    /// that token, the newer stored account is returned without a network round trip.
    /// Pass `nil` to refresh unconditionally.
    func refreshAfterRejection(id: UUID, rejectedAccessToken: String?) async throws -> MailAccount {
        if let running = inFlight[id] {
            return try await running.value
        }
        let stored = try storedAccount(id: id)
        guard case let .oauth(accessToken, refreshToken, _, _, _) = stored.auth else {
            throw OAuthError.tokenExchangeFailed("该账号未使用 OAuth 登录")
        }
        if let rejectedAccessToken, rejectedAccessToken != accessToken {
            return stored
        }
        guard refreshToken != nil else {
            throw OAuthError.tokenExchangeFailed("缺少 refresh_token，请重新登录")
        }
        return try await runRefresh(for: stored)
    }

    private func storedAccount(id: UUID) throws -> MailAccount {
        guard let account = KeychainStore.loadAccounts().first(where: { $0.id == id }) else {
            throw OAuthError.tokenExchangeFailed("找不到对应账号")
        }
        return account
    }

    private func runRefresh(for account: MailAccount) async throws -> MailAccount {
        guard case let .oauth(_, refreshToken?, _, tokenEndpoint, clientId) = account.auth else {
            return account
        }
        let accountId = account.id
        let task = Task<MailAccount, Error> {
            let result = try await OAuthService.refreshToken(
                tokenEndpoint: tokenEndpoint,
                clientId: clientId,
                refreshToken: refreshToken
            )
            let auth = AuthMethod.oauth(
                accessToken: result.accessToken,
                refreshToken: result.refreshToken,
                expiresAt: result.expiresAt,
                tokenEndpoint: result.tokenEndpoint,
                clientId: result.clientId
            )
            if let persisted = Self.persist(auth: auth, accountId: accountId) {
                return persisted
            }
            var updated = account
            updated.auth = auth
            return updated
        }
        inFlight[accountId] = task
        defer { inFlight[accountId] = nil }
        return try await task.value
    }

    /// Read-modify-write against the Keychain so a refresh never overwrites other accounts' changes.
    private static func persist(auth: AuthMethod, accountId: UUID) -> MailAccount? {
        var accounts = KeychainStore.loadAccounts()
        guard let index = accounts.firstIndex(where: { $0.id == accountId }) else { return nil }
        accounts[index].auth = auth
        KeychainStore.saveAccounts(accounts)
        return accounts[index]
    }
}
