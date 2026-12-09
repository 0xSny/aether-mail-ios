import AuthenticationServices
import CryptoKit
import Foundation
import Security
import UIKit

struct OAuthServerMetadata: Decodable {
    let issuer: String?
    let authorizationEndpoint: String
    let tokenEndpoint: String
    let registrationEndpoint: String?
    let clientIdMetadataDocumentSupported: Bool?

    enum CodingKeys: String, CodingKey {
        case issuer
        case authorizationEndpoint = "authorization_endpoint"
        case tokenEndpoint = "token_endpoint"
        case registrationEndpoint = "registration_endpoint"
        case clientIdMetadataDocumentSupported = "client_id_metadata_document_supported"
    }
}

struct OAuthTokenResult {
    let accessToken: String
    let refreshToken: String?
    let expiresAt: Date?
    let tokenEndpoint: String
    let clientId: String
}

enum OAuthError: LocalizedError {
    case invalidServerURL
    case metadataFetchFailed(String)
    case clientRegistrationFailed(String)
    case authorizationCancelled
    case invalidCallback(String)
    case stateMismatch
    case tokenExchangeFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidServerURL:
            return "无效的服务器地址"
        case .metadataFetchFailed(let detail):
            return "无法获取 OAuth 发现配置：\(detail)"
        case .clientRegistrationFailed(let detail):
            return "OAuth 客户端注册失败：\(detail)"
        case .authorizationCancelled:
            return "已取消 OAuth 登录"
        case .invalidCallback(let detail):
            return "OAuth 回调无效：\(detail)"
        case .stateMismatch:
            return "OAuth 状态校验失败（state 不匹配）"
        case .tokenExchangeFailed(let detail):
            return "换取访问令牌失败：\(detail)"
        }
    }
}

@MainActor
final class OAuthService: NSObject, ASWebAuthenticationPresentationContextProviding {
    static let defaultClientMetadataURL = "https://0xSny.github.io/aether-mail-ios/oauth-client.json"
    static let callbackScheme = "com.sny.aethermail"
    static let redirectURI = "com.sny.aethermail://oauth/callback"
    static let requestedScope = "openid offline_access urn:ietf:params:oauth:scope:mail"

    private var activeSession: ASWebAuthenticationSession?

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        if let keyWindow = scenes.flatMap(\.windows).first(where: \.isKeyWindow) {
            return keyWindow
        }
        if let firstWindow = scenes.flatMap(\.windows).first {
            return firstWindow
        }
        return ASPresentationAnchor()
    }

    func authenticate(serverBaseURL: String) async throws -> OAuthTokenResult {
        guard let baseURL = URL(string: serverBaseURL) else {
            throw OAuthError.invalidServerURL
        }
        let metadata = try await fetchMetadata(baseURL: baseURL)
        let clientId = try await resolveClientId(serverBaseURL: serverBaseURL, metadata: metadata)

        let codeVerifier = Self.generateCodeVerifier()
        let codeChallenge = Self.codeChallenge(for: codeVerifier)
        let state = Self.generateRandomURLSafeString(byteCount: 24)

        guard var authComponents = URLComponents(string: metadata.authorizationEndpoint) else {
            throw OAuthError.metadataFetchFailed("无效的 authorization_endpoint")
        }
        var items = authComponents.queryItems ?? []
        items.append(contentsOf: [
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "client_id", value: clientId),
            URLQueryItem(name: "redirect_uri", value: Self.redirectURI),
            URLQueryItem(name: "scope", value: Self.requestedScope),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "code_challenge", value: codeChallenge),
            URLQueryItem(name: "code_challenge_method", value: "S256")
        ])
        authComponents.queryItems = items

        guard let authURL = authComponents.url else {
            throw OAuthError.metadataFetchFailed("无法构造授权 URL")
        }

        let callbackURL = try await startWebAuthSession(url: authURL)
        guard let callbackComponents = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false) else {
            throw OAuthError.invalidCallback("无法解析回调 URL")
        }

        let queryMap = Dictionary(
            (callbackComponents.queryItems ?? []).compactMap { item -> (String, String)? in
                guard let value = item.value else { return nil }
                return (item.name, value)
            },
            uniquingKeysWith: { _, latest in latest }
        )

        if let error = queryMap["error"] {
            let rawDesc = queryMap["error_description"] ?? error
            var readable = rawDesc.replacingOccurrences(of: "+", with: " ")
            if Self.isClientRejection(error) {
                Self.forgetRegisteredClient(serverBaseURL: serverBaseURL)
                readable += "（已重置客户端注册，请重新登录）"
            }
            throw OAuthError.invalidCallback(readable)
        }
        guard queryMap["state"] == state else {
            throw OAuthError.stateMismatch
        }
        guard let code = queryMap["code"], !code.isEmpty else {
            throw OAuthError.invalidCallback("回调缺少 authorization code")
        }

        do {
            return try await exchangeCode(
                tokenEndpoint: metadata.tokenEndpoint,
                clientId: clientId,
                code: code,
                codeVerifier: codeVerifier
            )
        } catch OAuthError.tokenExchangeFailed(let detail) where Self.isClientRejection(detail) {
            // The server no longer knows the cached dynamically registered client: register again next time.
            Self.forgetRegisteredClient(serverBaseURL: serverBaseURL)
            throw OAuthError.tokenExchangeFailed(detail + "（已重置客户端注册，请重新登录）")
        }
    }

    nonisolated static func refreshToken(
        tokenEndpoint: String,
        clientId: String,
        refreshToken: String
    ) async throws -> OAuthTokenResult {
        try await postTokenRequest(
            tokenEndpoint: tokenEndpoint,
            clientId: clientId,
            parameters: [
                "grant_type": "refresh_token",
                "refresh_token": refreshToken,
                "client_id": clientId
            ],
            fallbackRefreshToken: refreshToken
        )
    }

    private func fetchMetadata(baseURL: URL) async throws -> OAuthServerMetadata {
        let wellKnownURL = baseURL.appendingPathComponent(".well-known/oauth-authorization-server")
        let (data, response) = try await URLSession.shared.data(from: wellKnownURL)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            let status = (response as? HTTPURLResponse)?.statusCode ?? -1
            throw OAuthError.metadataFetchFailed("HTTP \(status)")
        }
        do {
            return try JSONDecoder().decode(OAuthServerMetadata.self, from: data)
        } catch {
            throw OAuthError.metadataFetchFailed(error.localizedDescription)
        }
    }

    private nonisolated static func clientCacheKey(serverBaseURL: String) -> String {
        "oauth_registered_client_id_v3_\(serverBaseURL.lowercased())"
    }

    private nonisolated static func forgetRegisteredClient(serverBaseURL: String) {
        UserDefaults.standard.removeObject(forKey: clientCacheKey(serverBaseURL: serverBaseURL))
    }

    private nonisolated static func isClientRejection(_ text: String) -> Bool {
        text.contains("invalid_client") || text.contains("unauthorized_client")
    }

    private func resolveClientId(serverBaseURL: String, metadata: OAuthServerMetadata) async throws -> String {
        let cacheKey = Self.clientCacheKey(serverBaseURL: serverBaseURL)
        if let cached = UserDefaults.standard.string(forKey: cacheKey), !cached.isEmpty {
            return cached
        }

        if let regEndpoint = metadata.registrationEndpoint,
           let regURL = URL(string: regEndpoint) {
            var request = URLRequest(url: regURL)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            let body: [String: Any] = [
                "client_name": "Aether Mail iOS",
                "redirect_uris": [Self.redirectURI],
                "grant_types": ["authorization_code", "refresh_token"],
                "response_types": ["code"],
                "token_endpoint_auth_method": "none",
                "scope": Self.requestedScope
            ]
            request.httpBody = try JSONSerialization.data(withJSONObject: body)

            let (data, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let clientId = json["client_id"] as? String, !clientId.isEmpty {
                UserDefaults.standard.set(clientId, forKey: cacheKey)
                return clientId
            }

            if metadata.clientIdMetadataDocumentSupported != true {
                let status = (response as? HTTPURLResponse)?.statusCode ?? -1
                let detail = String(data: data, encoding: .utf8) ?? "HTTP \(status)"
                throw OAuthError.clientRegistrationFailed(detail)
            }
        }

        if metadata.clientIdMetadataDocumentSupported == true {
            return Self.defaultClientMetadataURL
        }
        throw OAuthError.clientRegistrationFailed("服务器未提供可用的 OAuth 客户端注册方式")
    }

    private func startWebAuthSession(url: URL) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            let session = ASWebAuthenticationSession(
                url: url,
                callbackURLScheme: Self.callbackScheme
            ) { [weak self] callbackURL, error in
                Task { @MainActor in
                    self?.activeSession = nil
                    if let callbackURL {
                        continuation.resume(returning: callbackURL)
                        return
                    }
                    if let asError = error as? ASWebAuthenticationSessionError,
                       asError.code == .canceledLogin {
                        continuation.resume(throwing: OAuthError.authorizationCancelled)
                        return
                    }
                    continuation.resume(
                        throwing: error ?? OAuthError.invalidCallback("未知授权错误")
                    )
                }
            }
            session.presentationContextProvider = self
            session.prefersEphemeralWebBrowserSession = false
            self.activeSession = session
            if !session.start() {
                self.activeSession = nil
                continuation.resume(throwing: OAuthError.invalidCallback("无法启动认证会话"))
            }
        }
    }

    private func exchangeCode(
        tokenEndpoint: String,
        clientId: String,
        code: String,
        codeVerifier: String
    ) async throws -> OAuthTokenResult {
        try await Self.postTokenRequest(
            tokenEndpoint: tokenEndpoint,
            clientId: clientId,
            parameters: [
                "grant_type": "authorization_code",
                "code": code,
                "redirect_uri": Self.redirectURI,
                "client_id": clientId,
                "code_verifier": codeVerifier
            ],
            fallbackRefreshToken: nil
        )
    }

    private nonisolated static func postTokenRequest(
        tokenEndpoint: String,
        clientId: String,
        parameters: [String: String],
        fallbackRefreshToken: String?
    ) async throws -> OAuthTokenResult {
        guard let url = URL(string: tokenEndpoint) else {
            throw OAuthError.tokenExchangeFailed("无效的 token_endpoint")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = FormURLEncoding.encode(parameters)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw OAuthError.tokenExchangeFailed("无效响应")
        }
        guard (200...299).contains(http.statusCode) else {
            let text = String(data: data, encoding: .utf8) ?? "HTTP \(http.statusCode)"
            throw OAuthError.tokenExchangeFailed(text)
        }

        struct TokenPayload: Decodable {
            let accessToken: String
            let refreshToken: String?
            let expiresIn: Double?

            enum CodingKeys: String, CodingKey {
                case accessToken = "access_token"
                case refreshToken = "refresh_token"
                case expiresIn = "expires_in"
            }
        }

        let payload = try JSONDecoder().decode(TokenPayload.self, from: data)
        let expiresAt = payload.expiresIn.map { Date().addingTimeInterval($0) }
        return OAuthTokenResult(
            accessToken: payload.accessToken,
            refreshToken: payload.refreshToken ?? fallbackRefreshToken,
            expiresAt: expiresAt,
            tokenEndpoint: tokenEndpoint,
            clientId: clientId
        )
    }

    private static func generateCodeVerifier() -> String {
        generateRandomURLSafeString(byteCount: 32)
    }

    private static func codeChallenge(for verifier: String) -> String {
        let digest = SHA256.hash(data: Data(verifier.utf8))
        return Data(digest).base64URLEncodedString()
    }

    private static func generateRandomURLSafeString(byteCount: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        _ = SecRandomCopyBytes(kSecRandomDefault, byteCount, &bytes)
        return Data(bytes).base64URLEncodedString()
    }
}

/// application/x-www-form-urlencoded needs "+", "/", "=" and "&" escaped inside values;
/// URLComponents leaves "+" alone, which servers decode as a space and corrupts tokens.
private enum FormURLEncoding {
    static let allowed = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
    )

    static func encode(_ parameters: [String: String]) -> Data? {
        parameters
            .sorted { $0.key < $1.key }
            .map { key, value in
                let k = key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key
                let v = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
                return "\(k)=\(v)"
            }
            .joined(separator: "&")
            .data(using: .utf8)
    }
}

private extension Data {
    func base64URLEncodedString() -> String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
