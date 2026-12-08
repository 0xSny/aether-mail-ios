import Foundation
import Observation

@MainActor
@Observable
final class AppState {
    private static let collapseThreadsKey = "collapse_threads_enabled"

    var session: JMAPSession?
    var mailboxes: [Mailbox] = []
    var selectedMailboxId: String?
    var emails: [EmailSummary] = []
    var totalEmails: Int = 0
    var threadCounts: [String: Int] = [:]
    var identities: [Identity] = []
    var searchQuery: String = ""

    var collapseThreads: Bool = UserDefaults.standard.object(forKey: collapseThreadsKey) as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(collapseThreads, forKey: Self.collapseThreadsKey)
        }
    }

    var isLoadingMailboxes = false
    var isLoadingEmails = false
    var isLoadingMore = false
    var isSSEConnected = false
    var isOfflineMode = false
    var errorBanner: String?

    private weak var authManager: AuthManager?
    private var currentAccountId: UUID?
    private var currentServerURL: String?
    private let eventSource = JMAPEventSource()
    private var client: JMAPClient?

    var selectedMailbox: Mailbox? {
        guard let selectedMailboxId else { return mailboxes.first }
        return mailboxes.first(where: { $0.id == selectedMailboxId }) ?? mailboxes.first
    }

    var hasMoreEmails: Bool {
        !isOfflineMode && emails.count < totalEmails
    }

    var draftsMailboxId: String {
        mailboxes.first(where: { $0.role?.lowercased() == "drafts" })?.id
            ?? selectedMailboxId
            ?? mailboxes.first?.id
            ?? ""
    }

    var sentMailboxId: String {
        mailboxes.first(where: { $0.role?.lowercased() == "sent" })?.id
            ?? mailboxes.first(where: { $0.role?.lowercased() == "archive" })?.id
            ?? selectedMailboxId
            ?? mailboxes.first?.id
            ?? ""
    }

    var archiveMailboxId: String? {
        mailboxes.first(where: { $0.role?.lowercased() == "archive" })?.id
    }

    var trashMailboxId: String? {
        mailboxes.first(where: { $0.role?.lowercased() == "trash" })?.id
    }

    func bind(authManager: AuthManager) {
        self.authManager = authManager
    }

    func bootstrapIfNeeded(for account: MailAccount?) async {
        guard let account else {
            reset()
            return
        }
        if currentAccountId == account.id && session != nil {
            return
        }
        await loadAccount(account)
    }

    func loadAccount(_ account: MailAccount) async {
        reset()
        currentAccountId = account.id
        currentServerURL = account.serverURL

        // Hydrate from local SQLite cache immediately
        let cachedBoxes = await OfflineCacheStore.shared.loadMailboxes(accountId: account.id)
        if !cachedBoxes.isEmpty {
            self.mailboxes = cachedBoxes
            let defaultBox = cachedBoxes.first(where: { $0.role?.lowercased() == "inbox" }) ?? cachedBoxes.first
            self.selectedMailboxId = defaultBox?.id
            if let boxId = defaultBox?.id {
                let cachedEmails = await OfflineCacheStore.shared.loadEmailSummaries(accountId: account.id, mailboxId: boxId)
                self.emails = cachedEmails
                self.totalEmails = cachedEmails.count
            }
        }

        guard let authManager else { return }
        let accountId = account.id
        let newClient = JMAPClient(
            authHeaderProvider: { [weak authManager] in
                await authManager?.authorizationHeader(for: accountId)
            },
            refreshTokenHandler: { [weak authManager] in
                await authManager?.refreshActiveTokenIfNeeded() ?? false
            }
        )
        self.client = newClient
        isLoadingMailboxes = cachedBoxes.isEmpty
        isLoadingEmails = emails.isEmpty
        errorBanner = nil

        do {
            let discovered = try await newClient.fetchSession(serverURL: account.serverURL)
            self.session = discovered
            self.isOfflineMode = false

            async let fetchedMailboxes = newClient.fetchMailboxes(session: discovered)
            async let fetchedIdentities = newClient.fetchIdentities(session: discovered)

            let (boxList, mbState) = try await fetchedMailboxes
            self.mailboxes = boxList
            self.identities = (try? await fetchedIdentities) ?? []

            await OfflineCacheStore.shared.saveMailboxes(accountId: accountId, mailboxes: boxList)
            if let mbState {
                await OfflineCacheStore.shared.saveSyncState(accountId: accountId, entityType: "mailbox", state: mbState)
            }
            updateInboxBadge(from: boxList)

            if selectedMailboxId == nil || !boxList.contains(where: { $0.id == selectedMailboxId }) {
                selectedMailboxId = (boxList.first(where: { $0.role?.lowercased() == "inbox" }) ?? boxList.first)?.id
            }
            isLoadingMailboxes = false

            await loadEmails(reset: true)
            startLiveSync()
        } catch {
            isLoadingMailboxes = false
            isLoadingEmails = false
            isOfflineMode = !mailboxes.isEmpty
            errorBanner = mailboxes.isEmpty ? error.localizedDescription : "离线模式 · 已加载本地缓存"
        }
    }

    func refreshAll() async {
        guard let client, let session, let accountId = currentAccountId else { return }
        errorBanner = nil
        do {
            let (boxList, mbState) = try await client.fetchMailboxes(session: session)
            self.mailboxes = boxList
            self.isOfflineMode = false
            await OfflineCacheStore.shared.saveMailboxes(accountId: accountId, mailboxes: boxList)
            if let mbState {
                await OfflineCacheStore.shared.saveSyncState(accountId: accountId, entityType: "mailbox", state: mbState)
            }
            updateInboxBadge(from: boxList)

            if selectedMailboxId == nil || !boxList.contains(where: { $0.id == selectedMailboxId }) {
                selectedMailboxId = (boxList.first(where: { $0.role?.lowercased() == "inbox" }) ?? boxList.first)?.id
            }
            await loadEmails(reset: true)
        } catch {
            isOfflineMode = !mailboxes.isEmpty
            errorBanner = error.localizedDescription
        }
    }

    func incrementalSync() async {
        guard let client, let session, let accountId = currentAccountId else { return }
        guard searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            await refreshAll()
            return
        }

        let mbState = await OfflineCacheStore.shared.loadSyncState(accountId: accountId, entityType: "mailbox")
        let emailState = await OfflineCacheStore.shared.loadSyncState(accountId: accountId, entityType: "email")

        guard let emailState else {
            await refreshAll()
            return
        }

        do {
            if let mbState {
                let mbChanges = try await client.fetchMailboxChanges(session: session, sinceState: mbState)
                if !mbChanges.created.isEmpty || !mbChanges.updated.isEmpty || !mbChanges.destroyed.isEmpty {
                    let (boxList, newMbState) = try await client.fetchMailboxes(session: session)
                    self.mailboxes = boxList
                    await OfflineCacheStore.shared.saveMailboxes(accountId: accountId, mailboxes: boxList)
                    if let newMbState {
                        await OfflineCacheStore.shared.saveSyncState(accountId: accountId, entityType: "mailbox", state: newMbState)
                    }
                    updateInboxBadge(from: boxList)
                } else {
                    await OfflineCacheStore.shared.saveSyncState(accountId: accountId, entityType: "mailbox", state: mbChanges.newState)
                }
            }

            let changes = try await client.fetchEmailChanges(session: session, sinceState: emailState)
            if !changes.destroyed.isEmpty {
                await OfflineCacheStore.shared.deleteEmailSummaries(accountId: accountId, ids: changes.destroyed)
                let destroyedSet = Set(changes.destroyed)
                emails.removeAll { destroyedSet.contains($0.id) }
            }

            let fetchIds = Array(Set(changes.created + changes.updated))
            if !fetchIds.isEmpty {
                let (fetched, newState) = try await client.fetchEmailSummaries(session: session, ids: fetchIds)
                await OfflineCacheStore.shared.upsertEmailSummaries(accountId: accountId, emails: fetched)
                if let newState {
                    await OfflineCacheStore.shared.saveSyncState(accountId: accountId, entityType: "email", state: newState)
                }

                if let activeMailboxId = selectedMailboxId {
                    for email in fetched {
                        if email.mailboxIds[activeMailboxId] == true {
                            if let idx = emails.firstIndex(where: { $0.id == email.id }) {
                                emails[idx] = email
                            } else {
                                emails.append(email)
                            }
                        } else {
                            emails.removeAll { $0.id == email.id }
                        }
                    }
                    emails.sort { $0.receivedDate > $1.receivedDate }
                }
            } else {
                await OfflineCacheStore.shared.saveSyncState(accountId: accountId, entityType: "email", state: changes.newState)
            }

            if !changes.created.isEmpty || !changes.updated.isEmpty || !changes.destroyed.isEmpty {
                let (boxList, newMbState) = try await client.fetchMailboxes(session: session)
                self.mailboxes = boxList
                await OfflineCacheStore.shared.saveMailboxes(accountId: accountId, mailboxes: boxList)
                if let newMbState {
                    await OfflineCacheStore.shared.saveSyncState(accountId: accountId, entityType: "mailbox", state: newMbState)
                }
                updateInboxBadge(from: boxList)
            }
            self.isOfflineMode = false
        } catch JMAPError.cannotCalculateChanges {
            await refreshAll()
        } catch {
            // Fall back silently on transient sync errors
        }
    }

    func selectMailbox(_ mailbox: Mailbox) async {
        guard selectedMailboxId != mailbox.id else { return }
        selectedMailboxId = mailbox.id
        emails = []
        totalEmails = 0
        if let accountId = currentAccountId {
            let cached = await OfflineCacheStore.shared.loadEmailSummaries(
                accountId: accountId,
                mailboxId: mailbox.id,
                searchText: searchQuery
            )
            if !cached.isEmpty {
                emails = cached
                totalEmails = cached.count
            }
        }
        await loadEmails(reset: true)
    }

    func loadEmails(reset: Bool) async {
        guard let mailboxId = selectedMailboxId, let accountId = currentAccountId else {
            isLoadingEmails = false
            return
        }
        guard let client, let session else {
            let cached = await OfflineCacheStore.shared.loadEmailSummaries(
                accountId: accountId,
                mailboxId: mailboxId,
                searchText: searchQuery
            )
            self.emails = cached
            self.totalEmails = cached.count
            self.isLoadingEmails = false
            return
        }

        if reset {
            isLoadingEmails = emails.isEmpty
        } else {
            guard !isLoadingMore && hasMoreEmails else { return }
            isLoadingMore = true
        }
        errorBanner = nil

        let position = reset ? 0 : emails.count
        do {
            let result = try await client.queryEmails(
                session: session,
                mailboxId: mailboxId,
                searchText: searchQuery,
                position: position,
                limit: 35,
                collapseThreads: collapseThreads
            )
            self.isOfflineMode = false

            if reset {
                emails = result.emails
                threadCounts = result.threadCounts
            } else {
                let existingIds = Set(emails.map(\.id))
                let appended = result.emails.filter { !existingIds.contains($0.id) }
                emails.append(contentsOf: appended)
                for (k, v) in result.threadCounts {
                    threadCounts[k] = v
                }
            }
            totalEmails = result.total

            await OfflineCacheStore.shared.upsertEmailSummaries(accountId: accountId, emails: result.emails)
            if searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, let state = result.state {
                await OfflineCacheStore.shared.saveSyncState(accountId: accountId, entityType: "email", state: state)
            }
        } catch {
            let cached = await OfflineCacheStore.shared.loadEmailSummaries(
                accountId: accountId,
                mailboxId: mailboxId,
                searchText: searchQuery
            )
            if !cached.isEmpty {
                self.emails = cached
                self.totalEmails = cached.count
                self.isOfflineMode = true
                errorBanner = "离线模式 · 已加载本地缓存"
            } else {
                errorBanner = error.localizedDescription
            }
        }

        isLoadingEmails = false
        isLoadingMore = false
    }

    func fetchDetail(emailId: String) async throws -> EmailDetail {
        if let client, let session {
            do {
                let detail = try await client.fetchEmailDetail(session: session, id: emailId)
                if let accountId = currentAccountId {
                    await OfflineCacheStore.shared.saveEmailDetail(accountId: accountId, detail: detail)
                }
                return detail
            } catch {
                if let accountId = currentAccountId,
                   let cached = await OfflineCacheStore.shared.loadEmailDetail(accountId: accountId, emailId: emailId) {
                    isOfflineMode = true
                    return cached
                }
                throw error
            }
        }
        if let accountId = currentAccountId,
           let cached = await OfflineCacheStore.shared.loadEmailDetail(accountId: accountId, emailId: emailId) {
            return cached
        }
        throw JMAPError.missingAccountId
    }

    func fetchThread(threadId: String, fallbackEmailId: String) async throws -> [EmailDetail] {
        if let client, let session {
            do {
                let list = try await client.fetchThreadEmails(session: session, threadId: threadId)
                if let accountId = currentAccountId {
                    for item in list {
                        await OfflineCacheStore.shared.saveEmailDetail(accountId: accountId, detail: item)
                    }
                }
                if !list.isEmpty {
                    return list
                }
            } catch {
                if let accountId = currentAccountId,
                   let cached = await OfflineCacheStore.shared.loadEmailDetail(accountId: accountId, emailId: fallbackEmailId) {
                    isOfflineMode = true
                    return [cached]
                }
                throw error
            }
        }
        let detail = try await fetchDetail(emailId: fallbackEmailId)
        return [detail]
    }

    func downloadAttachment(part: EmailBodyPart) async throws -> URL {
        guard let client, let session, let blobId = part.blobId else {
            throw JMAPError.methodError("Blob/download", "缺少附件数据")
        }
        let rawName = part.name ?? "attachment"
        let safeName = rawName.replacingOccurrences(of: "/", with: "_")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("AetherAttachments", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let targetURL = dir.appendingPathComponent("\(blobId.prefix(12))_\(safeName)")

        if FileManager.default.fileExists(atPath: targetURL.path) {
            return targetURL
        }

        let data = try await client.downloadBlob(
            session: session,
            blobId: blobId,
            name: safeName,
            type: part.type ?? "application/octet-stream"
        )
        try data.write(to: targetURL, options: .atomic)
        return targetURL
    }

    func uploadAttachment(data: Data, filename: String, mimeType: String) async throws -> UploadedAttachment {
        guard let client, let session else {
            throw JMAPError.missingAccountId
        }
        let uploaded = try await client.uploadBlob(session: session, data: data, mimeType: mimeType)
        return UploadedAttachment(
            blobId: uploaded.blobId,
            name: filename,
            mimeType: mimeType,
            size: uploaded.size
        )
    }

    func saveDraft(
        existingDraftId: String?,
        identity: Identity,
        to: [EmailAddress],
        cc: [EmailAddress],
        bcc: [EmailAddress],
        subject: String,
        textBody: String,
        attachments: [UploadedAttachment],
        inReplyTo: [String]?,
        references: [String]?
    ) async throws -> String {
        guard let client, let session else {
            throw JMAPError.missingAccountId
        }
        let newId = try await client.saveDraft(
            session: session,
            existingDraftId: existingDraftId,
            identity: identity,
            to: to,
            cc: cc,
            bcc: bcc,
            subject: subject,
            textBody: textBody,
            attachments: attachments,
            inReplyTo: inReplyTo,
            references: references,
            draftsMailboxId: draftsMailboxId
        )
        await incrementalSync()
        return newId
    }

    func markRead(_ emailId: String, isRead: Bool) async {
        guard let client, let session else { return }
        let idx = emails.firstIndex(where: { $0.id == emailId })
        let previous = idx.map { emails[$0].keywords }

        if let idx {
            emails[idx].keywords["$seen"] = isRead
        }
        do {
            try await client.setEmailKeyword(session: session, id: emailId, keyword: "$seen", value: isRead)
            await refreshMailboxesOnly()
        } catch {
            if let idx, let previous {
                emails[idx].keywords = previous
            }
            errorBanner = error.localizedDescription
        }
    }

    func toggleFlag(_ emailId: String) async {
        guard let client, let session else { return }
        let idx = emails.firstIndex(where: { $0.id == emailId })
        let current = idx.map { emails[$0].isFlagged } ?? false
        let next = !current
        let previous = idx.map { emails[$0].keywords }

        if let idx {
            emails[idx].keywords["$flagged"] = next
        }
        do {
            try await client.setEmailKeyword(session: session, id: emailId, keyword: "$flagged", value: next)
        } catch {
            if let idx, let previous {
                emails[idx].keywords = previous
            }
            errorBanner = error.localizedDescription
        }
    }

    func archiveEmail(_ emailId: String) async {
        guard let client, let session, let archiveId = archiveMailboxId else {
            errorBanner = "未找到归档文件夹"
            return
        }
        await moveEmailOptimistically(emailId: emailId, toMailboxId: archiveId, client: client, session: session)
    }

    func deleteEmail(_ emailId: String) async {
        guard let client, let session else { return }
        let isAlreadyTrash = selectedMailbox?.role?.lowercased() == "trash"
        let removedIndex = emails.firstIndex(where: { $0.id == emailId })
        let removedEmail = removedIndex.map { emails.remove(at: $0) }
        if totalEmails > 0 { totalEmails -= 1 }

        do {
            if isAlreadyTrash || trashMailboxId == nil {
                try await client.destroyEmail(session: session, id: emailId)
                if let accountId = currentAccountId {
                    await OfflineCacheStore.shared.deleteEmailSummaries(accountId: accountId, ids: [emailId])
                }
            } else if let trashId = trashMailboxId {
                try await client.moveEmail(session: session, id: emailId, toMailboxId: trashId)
            }
            await refreshMailboxesOnly()
        } catch {
            if let removedEmail, let removedIndex {
                emails.insert(removedEmail, at: min(removedIndex, emails.count))
                totalEmails += 1
            }
            errorBanner = error.localizedDescription
        }
    }

    func sendEmail(
        identity: Identity,
        to: [EmailAddress],
        cc: [EmailAddress],
        bcc: [EmailAddress],
        subject: String,
        textBody: String,
        attachments: [UploadedAttachment] = [],
        existingDraftId: String? = nil,
        inReplyTo: [String]?,
        references: [String]?
    ) async throws {
        guard let client, let session else {
            throw JMAPError.missingAccountId
        }
        try await client.sendEmail(
            session: session,
            identityId: identity.id,
            fromEmail: identity.email,
            fromName: identity.name,
            to: to,
            cc: cc,
            bcc: bcc,
            subject: subject,
            textBody: textBody,
            attachments: attachments,
            existingDraftId: existingDraftId,
            inReplyTo: inReplyTo,
            references: references,
            draftsMailboxId: draftsMailboxId,
            sentMailboxId: sentMailboxId
        )
        await incrementalSync()
    }

    func startLiveSync() {
        guard let session, let authManager, let accountId = currentAccountId else { return }
        eventSource.start(
            eventSourceTemplate: session.eventSourceUrl,
            authHeaderProvider: { [weak authManager] in
                await authManager?.authorizationHeader(for: accountId)
            },
            onStateChange: { [weak self] in
                Task { @MainActor in
                    await self?.incrementalSync()
                }
            },
            onConnectionChanged: { [weak self] connected in
                self?.isSSEConnected = connected
            }
        )
    }

    func stopLiveSync() {
        eventSource.stop()
        isSSEConnected = false
    }

    func clearLocalCache() async {
        await OfflineCacheStore.shared.clearAll()
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("AetherAttachments", isDirectory: true)
        try? FileManager.default.removeItem(at: tempDir)
    }

    func localCacheSizeBytes() async -> Int64 {
        await OfflineCacheStore.shared.cacheSizeBytes()
    }

    func reset() {
        stopLiveSync()
        session = nil
        mailboxes = []
        selectedMailboxId = nil
        emails = []
        totalEmails = 0
        threadCounts = [:]
        identities = []
        searchQuery = ""
        isLoadingMailboxes = false
        isLoadingEmails = false
        isLoadingMore = false
        isOfflineMode = false
        errorBanner = nil
        currentAccountId = nil
        currentServerURL = nil
        client = nil
    }

    private func refreshMailboxesOnly() async {
        guard let client, let session, let accountId = currentAccountId else { return }
        if let (updated, mbState) = try? await client.fetchMailboxes(session: session) {
            self.mailboxes = updated
            await OfflineCacheStore.shared.saveMailboxes(accountId: accountId, mailboxes: updated)
            if let mbState {
                await OfflineCacheStore.shared.saveSyncState(accountId: accountId, entityType: "mailbox", state: mbState)
            }
            updateInboxBadge(from: updated)
        }
    }

    private func updateInboxBadge(from boxes: [Mailbox]) {
        if let inbox = boxes.first(where: { $0.role?.lowercased() == "inbox" }) {
            BackgroundSyncManager.shared.updateBadgeCount(inbox.unreadEmails)
        }
    }

    private func moveEmailOptimistically(
        emailId: String,
        toMailboxId: String,
        client: JMAPClient,
        session: JMAPSession
    ) async {
        let removedIndex = emails.firstIndex(where: { $0.id == emailId })
        let removedEmail = removedIndex.map { emails.remove(at: $0) }
        if totalEmails > 0 { totalEmails -= 1 }

        do {
            try await client.moveEmail(session: session, id: emailId, toMailboxId: toMailboxId)
            await refreshMailboxesOnly()
        } catch {
            if let removedEmail, let removedIndex {
                emails.insert(removedEmail, at: min(removedIndex, emails.count))
                totalEmails += 1
            }
            errorBanner = error.localizedDescription
        }
    }
}
