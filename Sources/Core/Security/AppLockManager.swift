import Foundation
import LocalAuthentication
import Observation

@MainActor
@Observable
final class AppLockManager {
    private static let enabledKey = "app_lock_enabled"

    var isLockEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isLockEnabled, forKey: Self.enabledKey)
        }
    }
    var isLocked: Bool = false
    var isAuthenticating: Bool = false
    var errorMessage: String?

    init() {
        let enabled = UserDefaults.standard.bool(forKey: Self.enabledKey)
        self.isLockEnabled = enabled
        self.isLocked = enabled
    }

    func lockIfEnabled() {
        if isLockEnabled {
            isLocked = true
            errorMessage = nil
        }
    }

    func authenticate() async {
        guard isLocked, !isAuthenticating else { return }
        isAuthenticating = true
        errorMessage = nil

        let context = LAContext()
        var authError: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &authError) else {
            isAuthenticating = false
            isLocked = false
            return
        }

        do {
            let success = try await context.evaluatePolicy(
                .deviceOwnerAuthentication,
                localizedReason: "解锁 Aether Mail 查看邮件"
            )
            if success {
                isLocked = false
            }
        } catch {
            errorMessage = error.localizedDescription
        }
        isAuthenticating = false
    }

    func verifyBeforeEnabling() async -> Bool {
        let context = LAContext()
        var authError: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &authError) else {
            errorMessage = authError?.localizedDescription ?? "当前设备未启用面容 ID 或锁屏密码"
            return false
        }
        do {
            return try await context.evaluatePolicy(
                .deviceOwnerAuthentication,
                localizedReason: "验证身份以开启 Aether Mail 应用锁"
            )
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }
}
