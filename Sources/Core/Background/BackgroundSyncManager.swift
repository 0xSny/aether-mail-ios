import BackgroundTasks
import Foundation
import UserNotifications

final class BackgroundSyncManager: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    static let shared = BackgroundSyncManager()
    static let taskIdentifier = "com.sny.aethermail.refresh"
    static let backgroundRefreshEnabledKey = "background_refresh_enabled"

    private let oauthService = OAuthService()
    var onNotificationEmailTapped: (@MainActor (String) -> Void)?

    func registerTasks() {
        UNUserNotificationCenter.current().delegate = self
        BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.taskIdentifier, using: nil) { task in
            guard let refreshTask = task as? BGAppRefreshTask else {
                task.setTaskCompleted(success: false)
                return
            }
            self.handleAppRefresh(task: refreshTask)
        }
    }

    func scheduleNextRefresh() {
        guard UserDefaults.standard.object(forKey: Self.backgroundRefreshEnabledKey) as? Bool ?? true else {
            return
        }
        let request = BGAppRefreshTaskRequest(identifier: Self.taskIdentifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }

    func requestNotificationPermission() async -> Bool {
        do {
            let granted = try await UNUserNotificationCenter.current().requestAuthorization(
                options: [.alert, .badge, .sound]
            )
            return granted
        } catch {
            return false
        }
    }

    func updateBadgeCount(_ count: Int) {
        Task {
            try? await UNUserNotificationCenter.current().setBadgeCount(max(0, count))
        }
    }

    func sendTestNotification() async {
        let content = UNMutableNotificationContent()
        content.title = "Aether Mail 通知测试"
        content.body = "后台新邮件本地通知与角标已就绪。"
        content.sound = .default

        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 2, repeats: false)
        let request = UNNotificationRequest(
            identifier: "aether-test-\(UUID().uuidString)",
            content: content,
            trigger: trigger
        )
        try? await UNUserNotificationCenter.current().add(request)
    }

    private func handleAppRefresh(task: BGAppRefreshTask) {
        scheduleNextRefresh()

        let syncTask = Task {
            let ok = await performBackgroundSync()
            task.setTaskCompleted(success: ok)
        }

        task.expirationHandler = {
            syncTask.cancel()
        }
    }

    func performBackgroundSync() async -> Bool {
        let accounts = KeychainStore.loadAccounts()
        let activeId = KeychainStore.loadActiveAccountId()
        guard let account = accounts.first(where: { $0.id == activeId }) ?? accounts.first else {
            return true
        }

        let authHeader: String
        switch account.auth {
        case .basic:
            authHeader = AuthManager.headerValue(for: account.auth)
        case .oauth(let accessToken, let refreshToken, let expiresAt, let tokenEndpoint, let clientId):
            if let expiresAt, expiresAt.timeIntervalSinceNow < 120, let refreshToken {
                if let refreshed = try? await oauthService.refreshToken(
                    tokenEndpoint: tokenEndpoint,
                    clientId: clientId,
                    refreshToken: refreshToken
                ) {
                    var updatedAccounts = accounts
                    if let idx = updatedAccounts.firstIndex(where: { $0.id == account.id }) {
                        updatedAccounts[idx].auth = .oauth(
                            accessToken: refreshed.accessToken,
                            refreshToken: refreshed.refreshToken,
                            expiresAt: refreshed.expiresAt,
                            tokenEndpoint: refreshed.tokenEndpoint,
                            clientId: refreshed.clientId
                        )
                        KeychainStore.saveAccounts(updatedAccounts)
                    }
                    authHeader = "Bearer \(refreshed.accessToken)"
                } else {
                    authHeader = "Bearer \(accessToken)"
                }
            } else {
                authHeader = "Bearer \(accessToken)"
            }
        }

        let client = JMAPClient(
            authHeaderProvider: { authHeader },
            refreshTokenHandler: { false }
        )

        do {
            let session = try await client.fetchSession(serverURL: account.serverURL)
            let (mailboxes, mbState) = try await client.fetchMailboxes(session: session)
            await OfflineCacheStore.shared.saveMailboxes(accountId: account.id, mailboxes: mailboxes)
            if let mbState {
                await OfflineCacheStore.shared.saveSyncState(accountId: account.id, entityType: "mailbox", state: mbState)
            }

            let inbox = mailboxes.first(where: { $0.role?.lowercased() == "inbox" })
            if let inbox {
                updateBadgeCount(inbox.unreadEmails)
            }

            let previousState = await OfflineCacheStore.shared.loadSyncState(accountId: account.id, entityType: "email")
            var newlyArrived: [EmailSummary] = []

            if let previousState {
                do {
                    let changes = try await client.fetchEmailChanges(session: session, sinceState: previousState)
                    if !changes.destroyed.isEmpty {
                        await OfflineCacheStore.shared.deleteEmailSummaries(accountId: account.id, ids: changes.destroyed)
                    }
                    let fetchIds = Array(Set(changes.created + changes.updated))
                    if !fetchIds.isEmpty {
                        let (summaries, newState) = try await client.fetchEmailSummaries(session: session, ids: fetchIds)
                        await OfflineCacheStore.shared.upsertEmailSummaries(accountId: account.id, emails: summaries)
                        if let newState {
                            await OfflineCacheStore.shared.saveSyncState(accountId: account.id, entityType: "email", state: newState)
                        }
                        let createdSet = Set(changes.created)
                        newlyArrived = summaries.filter {
                            createdSet.contains($0.id)
                            && $0.isUnread
                            && (inbox == nil || $0.mailboxIds[inbox!.id] == true)
                        }
                    } else {
                        await OfflineCacheStore.shared.saveSyncState(accountId: account.id, entityType: "email", state: changes.newState)
                    }
                } catch JMAPError.cannotCalculateChanges {
                    if let inbox {
                        let result = try await client.queryEmails(session: session, mailboxId: inbox.id, searchText: "", position: 0, limit: 25)
                        await OfflineCacheStore.shared.upsertEmailSummaries(accountId: account.id, emails: result.emails)
                        if let st = result.state {
                            await OfflineCacheStore.shared.saveSyncState(accountId: account.id, entityType: "email", state: st)
                        }
                    }
                }
            } else if let inbox {
                let result = try await client.queryEmails(session: session, mailboxId: inbox.id, searchText: "", position: 0, limit: 25)
                await OfflineCacheStore.shared.upsertEmailSummaries(accountId: account.id, emails: result.emails)
                if let st = result.state {
                    await OfflineCacheStore.shared.saveSyncState(accountId: account.id, entityType: "email", state: st)
                }
            }

            for email in newlyArrived.prefix(5) {
                await postNewEmailNotification(email)
            }
            return true
        } catch {
            return false
        }
    }

    private func postNewEmailNotification(_ email: EmailSummary) async {
        let content = UNMutableNotificationContent()
        content.title = email.displaySender
        content.subtitle = email.displaySubject
        content.body = email.preview?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "收到新邮件"
        content.sound = .default
        content.userInfo = ["emailId": email.id]

        let request = UNNotificationRequest(
            identifier: "email-\(email.id)",
            content: content,
            trigger: nil
        )
        try? await UNUserNotificationCenter.current().add(request)
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound, .badge]
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        let userInfo = response.notification.request.content.userInfo
        if let emailId = userInfo["emailId"] as? String {
            await MainActor.run {
                BackgroundSyncManager.shared.onNotificationEmailTapped?(emailId)
            }
        }
    }
}
