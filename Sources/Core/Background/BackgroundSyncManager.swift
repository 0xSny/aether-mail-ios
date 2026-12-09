import BackgroundTasks
import Foundation
import UserNotifications

final class BackgroundSyncManager: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    static let shared = BackgroundSyncManager()
    static let taskIdentifier = "com.sny.aethermail.refresh"
    static let backgroundRefreshEnabledKey = "background_refresh_enabled"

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

    /// Background refresh keeps its own Email state ("email_bg"), only used to detect new arrivals for
    /// notifications. Advancing the foreground "email" state here would make the in-app list skip the
    /// very messages that arrived while the app was suspended.
    private static let backgroundEmailStateKey = "email_bg"
    private static let maxNotificationsPerRun = 5

    func performBackgroundSync() async -> Bool {
        let accounts = KeychainStore.loadAccounts()
        let activeId = KeychainStore.loadActiveAccountId()
        guard let account = accounts.first(where: { $0.id == activeId }) ?? accounts.first else {
            return true
        }
        let accountId = account.id
        let cache = OfflineCacheStore.shared

        let client = JMAPClient(
            authHeaderProvider: {
                let current = (try? await TokenRefreshCoordinator.shared.validAccount(id: accountId, minValidity: 120)) ?? account
                return AuthManager.headerValue(for: current.auth)
            },
            refreshTokenHandler: {
                (try? await TokenRefreshCoordinator.shared.refreshAfterRejection(id: accountId, rejectedAccessToken: nil)) != nil
            }
        )

        do {
            let session = try await client.fetchSession(serverURL: account.serverURL)
            let (mailboxes, _) = try await client.fetchMailboxes(session: session)
            await cache.saveMailboxes(accountId: accountId, mailboxes: mailboxes)

            let inbox = mailboxes.first(where: { $0.role?.lowercased() == "inbox" })
            if let inbox {
                updateBadgeCount(inbox.unreadEmails)
            }

            guard let previousState = await cache.loadSyncState(accountId: accountId, entityType: Self.backgroundEmailStateKey) else {
                // First run: remember where we are without notifying about the existing mailbox.
                if let state = try await client.fetchEmailState(session: session) {
                    await cache.saveSyncState(accountId: accountId, entityType: Self.backgroundEmailStateKey, state: state)
                }
                return true
            }

            var sinceState = previousState
            var createdIds: [String] = []
            do {
                for _ in 0..<5 {
                    let changes = try await client.fetchEmailChanges(session: session, sinceState: sinceState, maxChanges: 200)
                    createdIds.append(contentsOf: changes.created)
                    sinceState = changes.newState
                    if !changes.hasMoreChanges { break }
                }
            } catch JMAPError.cannotCalculateChanges {
                if let state = try await client.fetchEmailState(session: session) {
                    await cache.saveSyncState(accountId: accountId, entityType: Self.backgroundEmailStateKey, state: state)
                }
                return true
            }

            var newlyArrived: [EmailSummary] = []
            let recentIds = Array(createdIds.suffix(50))
            if !recentIds.isEmpty {
                let (summaries, _) = try await client.fetchEmailSummaries(session: session, ids: recentIds)
                await cache.upsertEmailSummaries(accountId: accountId, emails: summaries)
                newlyArrived = summaries
                    .filter { summary in
                        summary.isUnread && (inbox.map { summary.mailboxIds[$0.id] == true } ?? true)
                    }
                    .sorted { $0.receivedDate > $1.receivedDate }
            }
            await cache.saveSyncState(accountId: accountId, entityType: Self.backgroundEmailStateKey, state: sinceState)

            for email in newlyArrived.prefix(Self.maxNotificationsPerRun) {
                await postNewEmailNotification(email)
            }
            if newlyArrived.count > Self.maxNotificationsPerRun {
                await postOverflowNotification(extraCount: newlyArrived.count - Self.maxNotificationsPerRun)
            }
            return true
        } catch {
            return false
        }
    }

    private func postOverflowNotification(extraCount: Int) async {
        let content = UNMutableNotificationContent()
        content.title = "Aether Mail"
        content.body = "另有 \(extraCount) 封新邮件"
        content.sound = nil
        let request = UNNotificationRequest(
            identifier: "email-overflow",
            content: content,
            trigger: nil
        )
        try? await UNUserNotificationCenter.current().add(request)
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
