import Foundation
import Observation

enum MailFilter: String, CaseIterable, Identifiable {
    case all
    case unread
    case flagged
    case attachments

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "全部"
        case .unread: return "未读"
        case .flagged: return "星标"
        case .attachments: return "附件"
        }
    }

    var systemImage: String {
        switch self {
        case .all: return "tray"
        case .unread: return "envelope.badge"
        case .flagged: return "star.fill"
        case .attachments: return "paperclip"
        }
    }
}

@MainActor
@Observable
final class AppState {
    private static let collapseThreadsKey = "collapse_threads_enabled"
    static let undoDuration: TimeInterval = 4.0

    var session: JMAPSession?
    var mailboxes: [Mailbox] = []
    var selectedMailboxId: String?
    var emails: [EmailSummary] = []
    var totalEmails: Int = 0
    var threadCounts: [String: Int] = [:]
    var identities: [Identity] = []
    var searchQuery: String = ""
    var activeFilter: MailFilter = .all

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

    var activeUndo: UndoBannerState?
    @ObservationIgnored private var pendingUndoTask: Task<Void, Never>?
    @ObservationIgnored private var pendingUndoRollback: (() -> Void)?
    @ObservationIgnored private var pendingUndoCommit: (() async -> Void)?
    /// Messages hidden locally while an undoable delete/archive is pending; sync must not bring them back.
    @ObservationIgnored private var pendingRemovalIds: Set<String> = []

    private weak var authManager: AuthManager?
    private var currentAccountId: UUID?
    private var currentServerURL: String?
    private let eventSource = JMAPEventSource()
    private var client: JMAPClient?

    /// Bumped by every list reset so responses to superseded queries are dropped.
    @ObservationIgnored private var emailLoadGeneration = 0
    /// Incremental syncs are coalesced: SSE can fire many state events in a burst.
    @ObservationIgnored private var syncTask: Task<Void, Never>?
    @ObservationIgnored private var syncRequestedAgain = false

    private let cache = OfflineCacheStore.shared
    private static let pageSize = 35

    var selectedMailbox: Mailbox? {
        guard let selectedMailboxId else { return mailboxes.first }
        return mailboxes.first(where: { $0.id == selectedMailboxId }) ?? mailboxes.first
    }

    var filteredEmails: [EmailSummary] {
        switch activeFilter {
        case .all:
            return emails
        case .unread:
            return emails.filter(\.isUnread)
        case .flagged:
            return emails.filter(\.isFlagged)
        case .attachments:
            return emails.filter { $0.hasAttachment == true }
        }
    }

    var knownContacts: [EmailAddress] {
        var seen = Set<String>()
        var result: [EmailAddress] = []
        for email in emails {
            for addr in (email.from ?? []) + (email.to ?? []) {
                let lower = addr.email.lowercased()
                if !lower.isEmpty, !seen.contains(lower) {
                    seen.insert(lower)
                    result.append(addr)
                }
            }
        }
        return result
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

    func count(for filter: MailFilter) -> Int {
        switch filter {
        case .all: return emails.count
        case .unread: return emails.filter(\.isUnread).count
        case .flagged: return emails.filter(\.isFlagged).count
        case .attachments: return emails.filter { $0.hasAttachment == true }.count
        }
    }

    func adjacentEmailId(from currentId: String, offset: Int) -> String? {
        let list = filteredEmails
        guard let idx = list.firstIndex(where: { $0.id == currentId }) else { return nil }
        let target = idx + offset
        guard list.indices.contains(target) else { return nil }
        return list[target].id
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


    // MARK: - Account & folders

    func loadAccount(_ account: MailAccount) async {
        reset()
        let accountId = account.id
        currentAccountId = accountId
        currentServerURL = account.serverURL

        let cachedBoxes = await cache.loadMailboxes(accountId: accountId)
        guard isCurrentAccount(accountId) else { return }
        if !cachedBoxes.isEmpty {
            mailboxes = cachedBoxes
            selectedMailboxId = defaultMailboxId(in: cachedBoxes)
            if let boxId = selectedMailboxId {
                let cachedEmails = await cache.loadEmailSummaries(accountId: accountId, mailboxId: boxId)
                guard isCurrentAccount(accountId) else { return }
                emails = cachedEmails
                totalEmails = cachedEmails.count
            }
        }

        guard let authManager else { return }
        let newClient = JMAPClient(
            authHeaderProvider: { [weak authManager] in
                await authManager?.authorizationHeader(for: accountId)
            },
            refreshTokenHandler: { [weak authManager] in
                await authManager?.refreshToken(afterRejectionFor: accountId) ?? false
            }
        )
        client = newClient
        isLoadingMailboxes = cachedBoxes.isEmpty
        isLoadingEmails = emails.isEmpty
        errorBanner = nil

        do {
            let discovered = try await newClient.fetchSession(serverURL: account.serverURL)
            guard isCurrentAccount(accountId) else { return }
            session = discovered
            isOfflineMode = false

            async let fetchedMailboxes = newClient.fetchMailboxes(session: discovered)
            async let fetchedIdentities = newClient.fetchIdentities(session: discovered)

            let (boxList, mbState) = try await fetchedMailboxes
            let identityList = (try? await fetchedIdentities) ?? []
            guard isCurrentAccount(accountId) else { return }
            identities = identityList
            await applyMailboxes(boxList, state: mbState, accountId: accountId)
            guard isCurrentAccount(accountId) else { return }
            if selectedMailboxId == nil || !boxList.contains(where: { $0.id == selectedMailboxId }) {
                selectedMailboxId = defaultMailboxId(in: boxList)
            }
            isLoadingMailboxes = false

            await loadEmails(reset: true)
            guard isCurrentAccount(accountId) else { return }
            startLiveSync()
            await cache.prune(accountId: accountId)
        } catch {
            guard isCurrentAccount(accountId) else { return }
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
            guard isCurrentAccount(accountId) else { return }
            isOfflineMode = false
            await applyMailboxes(boxList, state: mbState, accountId: accountId)
            guard isCurrentAccount(accountId) else { return }
            if selectedMailboxId == nil || !boxList.contains(where: { $0.id == selectedMailboxId }) {
                selectedMailboxId = defaultMailboxId(in: boxList)
            }
            await loadEmails(reset: true)
        } catch {
            guard isCurrentAccount(accountId) else { return }
            isOfflineMode = !mailboxes.isEmpty
            errorBanner = error.localizedDescription
        }
    }

    func selectMailbox(_ mailbox: Mailbox) async {
        guard selectedMailboxId != mailbox.id else { return }
        selectedMailboxId = mailbox.id
        activeFilter = .all
        emails = []
        totalEmails = 0
        threadCounts = [:]
        emailLoadGeneration += 1
        if let accountId = currentAccountId {
            let cached = await cache.loadEmailSummaries(
                accountId: accountId,
                mailboxId: mailbox.id,
                searchText: searchQuery
            )
            if selectedMailboxId == mailbox.id, isCurrentAccount(accountId), emails.isEmpty, !cached.isEmpty {
                emails = cached.filter { !pendingRemovalIds.contains($0.id) }
                totalEmails = emails.count
            }
        }
        guard selectedMailboxId == mailbox.id else { return }
        await loadEmails(reset: true)
    }

    // MARK: - Incremental sync

    /// Applies server-side changes since the last stored state. Concurrent calls (SSE bursts,
    /// foregrounding, after sending) are coalesced into one running sync plus at most one follow-up.
    func incrementalSync() async {
        if let running = syncTask {
            syncRequestedAgain = true
            await running.value
            return
        }
        let task = Task { [weak self] in
            guard let self else { return }
            repeat {
                self.syncRequestedAgain = false
                await self.performIncrementalSync()
            } while self.syncRequestedAgain
            self.syncTask = nil
        }
        syncTask = task
        await task.value
    }

    private func performIncrementalSync() async {
        guard let client, let session, let accountId = currentAccountId else { return }
        guard searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            // Search results come from a server query: keep them stable, only refresh folder counts.
            await refreshMailboxesOnly()
            return
        }
        guard let emailState = await cache.loadSyncState(accountId: accountId, entityType: "email") else {
            await refreshAll()
            return
        }
        let mbState = await cache.loadSyncState(accountId: accountId, entityType: "mailbox")

        do {
            var mailboxesChanged = mbState == nil
            if let mbState {
                let mbChanges = try await client.fetchMailboxChanges(session: session, sinceState: mbState)
                guard isCurrentAccount(accountId) else { return }
                if mbChanges.created.isEmpty && mbChanges.updated.isEmpty && mbChanges.destroyed.isEmpty {
                    await cache.saveSyncState(accountId: accountId, entityType: "mailbox", state: mbChanges.newState)
                } else {
                    mailboxesChanged = true
                }
            }

            var sinceState = emailState
            var destroyed = Set<String>()
            var changed: [EmailSummary] = []
            var hasEmailChanges = false
            for _ in 0..<10 {
                let changes = try await client.fetchEmailChanges(session: session, sinceState: sinceState, maxChanges: 200)
                guard isCurrentAccount(accountId) else { return }
                if !changes.destroyed.isEmpty {
                    await cache.deleteEmailSummaries(accountId: accountId, ids: changes.destroyed)
                    destroyed.formUnion(changes.destroyed)
                }
                let fetchIds = Array(Set(changes.created + changes.updated))
                if !fetchIds.isEmpty {
                    let (fetched, _) = try await client.fetchEmailSummaries(session: session, ids: fetchIds)
                    guard isCurrentAccount(accountId) else { return }
                    await cache.upsertEmailSummaries(accountId: accountId, emails: fetched)
                    changed.append(contentsOf: fetched)
                }
                if !changes.created.isEmpty || !changes.updated.isEmpty || !changes.destroyed.isEmpty {
                    hasEmailChanges = true
                }
                // Store Email/changes' newState, never Email/get's state: the latter can already include
                // changes beyond this page, which would then be skipped for good.
                await cache.saveSyncState(accountId: accountId, entityType: "email", state: changes.newState)
                sinceState = changes.newState
                if !changes.hasMoreChanges { break }
            }
            guard isCurrentAccount(accountId) else { return }

            if hasEmailChanges {
                mergeSyncedEmails(changed: changed, destroyed: destroyed)
            }
            if mailboxesChanged || hasEmailChanges {
                let (boxList, newMbState) = try await client.fetchMailboxes(session: session)
                guard isCurrentAccount(accountId) else { return }
                await applyMailboxes(boxList, state: newMbState, accountId: accountId)
                if let selected = selectedMailboxId, !boxList.contains(where: { $0.id == selected }) {
                    selectedMailboxId = defaultMailboxId(in: boxList)
                    await loadEmails(reset: true)
                }
            }
            isOfflineMode = false
        } catch JMAPError.cannotCalculateChanges {
            await refreshAll()
        } catch {
            // Transient failure: keep the current list; the next state event or foregrounding retries.
        }
    }

    /// Folds synced changes into the visible list without a full reload (keeps scroll position).
    private func mergeSyncedEmails(changed: [EmailSummary], destroyed: Set<String>) {
        guard let mailboxId = selectedMailboxId else { return }
        var updates: [String: EmailSummary] = [:]
        for email in changed where !destroyed.contains(email.id) {
            updates[email.id] = email
        }

        var merged: [EmailSummary] = []
        merged.reserveCapacity(emails.count + updates.count)
        var removedCount = 0
        for email in emails {
            if destroyed.contains(email.id) {
                removedCount += 1
                continue
            }
            if let updated = updates.removeValue(forKey: email.id) {
                if updated.mailboxIds[mailboxId] == true {
                    merged.append(updated)
                } else {
                    removedCount += 1
                }
            } else {
                merged.append(email)
            }
        }

        // Whatever is left was not listed yet: new arrivals or messages moved into this folder.
        var insertedCount = 0
        let newcomers = updates.values
            .filter { $0.mailboxIds[mailboxId] == true && !pendingRemovalIds.contains($0.id) }
            .sorted { $0.receivedDate > $1.receivedDate }
        for email in newcomers {
            if collapseThreads, let threadId = email.threadId,
               let existingIndex = merged.firstIndex(where: { $0.threadId == threadId }) {
                // One row per thread: a newer message takes over its thread's row.
                if email.receivedDate > merged[existingIndex].receivedDate {
                    merged[existingIndex] = email
                    threadCounts[threadId] = (threadCounts[threadId] ?? 1) + 1
                }
                continue
            }
            merged.append(email)
            insertedCount += 1
        }

        merged.sort { $0.receivedDate > $1.receivedDate }
        emails = merged
        totalEmails = max(merged.count, totalEmails + insertedCount - removedCount)
    }

    // MARK: - Email list

    func loadEmails(reset: Bool) async {
        guard let mailboxId = selectedMailboxId, let accountId = currentAccountId else {
            isLoadingEmails = false
            return
        }
        let query = searchQuery
        guard let client, let session else {
            let cached = await cache.loadEmailSummaries(accountId: accountId, mailboxId: mailboxId, searchText: query)
            guard selectedMailboxId == mailboxId, isCurrentAccount(accountId) else { return }
            emails = cached.filter { !pendingRemovalIds.contains($0.id) }
            totalEmails = emails.count
            isLoadingEmails = false
            return
        }

        if reset {
            emailLoadGeneration += 1
            isLoadingEmails = emails.isEmpty
            isLoadingMore = false
        } else {
            guard !isLoadingMore && hasMoreEmails else { return }
            isLoadingMore = true
        }
        let generation = emailLoadGeneration
        errorBanner = nil

        let position = reset ? 0 : emails.count
        do {
            let result = try await client.queryEmails(
                session: session,
                mailboxId: mailboxId,
                searchText: query,
                position: position,
                limit: Self.pageSize,
                collapseThreads: collapseThreads
            )
            // A newer reset, another folder or another account superseded this request.
            guard isLoadCurrent(generation, mailboxId: mailboxId, accountId: accountId) else { return }
            isOfflineMode = false

            let visible = result.emails.filter { !pendingRemovalIds.contains($0.id) }
            if reset {
                emails = visible
                threadCounts = result.threadCounts
            } else {
                let existingIds = Set(emails.map(\.id))
                emails.append(contentsOf: visible.filter { !existingIds.contains($0.id) })
                threadCounts.merge(result.threadCounts) { _, new in new }
            }
            totalEmails = result.total

            await cache.upsertEmailSummaries(accountId: accountId, emails: result.emails)
            if reset, query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, let state = result.state {
                await cache.saveSyncState(accountId: accountId, entityType: "email", state: state)
            }
        } catch {
            guard isLoadCurrent(generation, mailboxId: mailboxId, accountId: accountId) else { return }
            if reset {
                let cached = await cache.loadEmailSummaries(accountId: accountId, mailboxId: mailboxId, searchText: query)
                guard isLoadCurrent(generation, mailboxId: mailboxId, accountId: accountId) else { return }
                if !cached.isEmpty {
                    emails = cached.filter { !pendingRemovalIds.contains($0.id) }
                    totalEmails = emails.count
                    isOfflineMode = true
                    errorBanner = "离线模式 · 已加载本地缓存"
                } else {
                    errorBanner = error.localizedDescription
                }
            } else {
                errorBanner = error.localizedDescription
            }
        }

        isLoadingEmails = false
        isLoadingMore = false
    }

    // MARK: - Message content

    func fetchDetail(emailId: String) async throws -> EmailDetail {
        if let client, let session {
            do {
                let detail = try await client.fetchEmailDetail(session: session, id: emailId)
                if let accountId = currentAccountId {
                    await cache.saveEmailDetail(accountId: accountId, detail: detail)
                }
                return detail
            } catch {
                if let accountId = currentAccountId,
                   let cached = await cache.loadEmailDetail(accountId: accountId, emailId: emailId) {
                    isOfflineMode = true
                    return cached
                }
                throw error
            }
        }
        if let accountId = currentAccountId,
           let cached = await cache.loadEmailDetail(accountId: accountId, emailId: emailId) {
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
                        await cache.saveEmailDetail(accountId: accountId, detail: item)
                    }
                }
                if !list.isEmpty {
                    return list
                }
            } catch {
                if let accountId = currentAccountId,
                   let cached = await cache.loadEmailDetail(accountId: accountId, emailId: fallbackEmailId) {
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
        let rawName = (part.name ?? "")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let fileName = rawName.isEmpty ? "attachment" : rawName
        // One folder per blob keeps the original file name for QuickLook and the share sheet.
        let folderName = String(blobId.prefix(40)).replacingOccurrences(of: "/", with: "_")
        let folder = Self.attachmentsDirectory.appendingPathComponent(folderName, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let targetURL = folder.appendingPathComponent(fileName)

        if FileManager.default.fileExists(atPath: targetURL.path) {
            return targetURL
        }

        try await client.downloadBlob(
            session: session,
            blobId: blobId,
            name: fileName,
            type: part.type ?? "application/octet-stream",
            to: targetURL
        )
        return targetURL
    }

    private static var attachmentsDirectory: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("AetherAttachments", isDirectory: true)
    }

    // MARK: - Compose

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

    // MARK: - Keywords (read / flag)

    func markRead(_ emailId: String, isRead: Bool) async {
        await batchMarkRead(ids: [emailId], isRead: isRead)
    }

    @discardableResult
    func batchMarkRead(ids: [String], isRead: Bool) async -> Bool {
        let ok = await setKeyword("$seen", value: isRead, ids: ids)
        if ok {
            await refreshMailboxesOnly()
        }
        return ok
    }

    func toggleFlag(_ emailId: String) async {
        let current = emails.first(where: { $0.id == emailId })?.isFlagged ?? false
        await batchSetFlag(ids: [emailId], flagged: !current)
    }

    @discardableResult
    func batchSetFlag(ids: [String], flagged: Bool) async -> Bool {
        await setKeyword("$flagged", value: flagged, ids: ids)
    }

    /// Optimistic update keyed by message id, so the rollback stays correct even if the list
    /// was re-ordered or re-loaded while the request was in flight.
    private func setKeyword(_ keyword: String, value: Bool, ids: [String]) async -> Bool {
        guard let client, let session, let accountId = currentAccountId, !ids.isEmpty else { return false }
        let idSet = Set(ids)
        var previous: [String: [String: Bool]] = [:]
        for index in emails.indices where idSet.contains(emails[index].id) {
            previous[emails[index].id] = emails[index].keywords
            if value {
                emails[index].keywords[keyword] = true
            } else {
                emails[index].keywords.removeValue(forKey: keyword)
            }
        }
        do {
            try await client.batchSetKeyword(session: session, ids: ids, keyword: keyword, value: value)
            guard isCurrentAccount(accountId) else { return true }
            let touched = emails.filter { idSet.contains($0.id) }
            await cache.upsertEmailSummaries(accountId: accountId, emails: touched)
            return true
        } catch {
            guard isCurrentAccount(accountId) else { return false }
            for index in emails.indices {
                if let keywords = previous[emails[index].id] {
                    emails[index].keywords = keywords
                }
            }
            errorBanner = error.localizedDescription
            return false
        }
    }

    // MARK: - Undoable archive / delete

    func scheduleArchive(ids: [String]) {
        guard !ids.isEmpty else { return }
        guard let archiveId = archiveMailboxId else {
            errorBanner = "未找到归档文件夹"
            return
        }
        guard let client, let session, let accountId = currentAccountId else { return }
        let message = ids.count == 1 ? "已归档 1 封邮件" : "已归档 \(ids.count) 封邮件"
        scheduleRemovalUndo(ids: ids, message: message) { [weak self] in
            do {
                try await client.batchMoveEmails(session: session, ids: ids, toMailboxId: archiveId)
                await self?.finishRemoval(ids: ids, accountId: accountId, error: nil)
            } catch {
                await self?.finishRemoval(ids: ids, accountId: accountId, error: error)
            }
        }
    }

    func scheduleDelete(ids: [String]) {
        guard !ids.isEmpty, let client, let session, let accountId = currentAccountId else { return }
        let trashId = trashMailboxId
        let isAlreadyTrash = selectedMailbox?.role?.lowercased() == "trash"
        let destroyPermanently = isAlreadyTrash || trashId == nil
        let message = destroyPermanently
            ? (ids.count == 1 ? "已永久删除 1 封邮件" : "已永久删除 \(ids.count) 封邮件")
            : (ids.count == 1 ? "已移至废纸篓" : "已将 \(ids.count) 封邮件移至废纸篓")

        scheduleRemovalUndo(ids: ids, message: message) { [weak self] in
            do {
                if destroyPermanently {
                    try await client.batchDestroyEmails(session: session, ids: ids)
                    await OfflineCacheStore.shared.deleteEmailSummaries(accountId: accountId, ids: ids)
                } else if let trashId {
                    try await client.batchMoveEmails(session: session, ids: ids, toMailboxId: trashId)
                }
                await self?.finishRemoval(ids: ids, accountId: accountId, error: nil)
            } catch {
                await self?.finishRemoval(ids: ids, accountId: accountId, error: error)
            }
        }
    }

    func cancelUndo() {
        pendingUndoTask?.cancel()
        pendingUndoTask = nil
        pendingUndoCommit = nil
        pendingUndoRollback?()
        pendingUndoRollback = nil
        activeUndo = nil
        Haptics.success()
    }

    /// Commits a pending undoable action immediately: a new action replaces it, the account is
    /// switched, or the app goes to the background (where a sleeping timer might never fire).
    func flushPendingUndo() {
        guard let commit = pendingUndoCommit else { return }
        pendingUndoTask?.cancel()
        pendingUndoTask = nil
        pendingUndoRollback = nil
        pendingUndoCommit = nil
        activeUndo = nil
        Task {
            await commit()
        }
    }

    private func scheduleRemovalUndo(
        ids: [String],
        message: String,
        commit: @escaping () async -> Void
    ) {
        flushPendingUndo()

        let idSet = Set(ids)
        var snapshot: [(index: Int, email: EmailSummary)] = []
        for (index, email) in emails.enumerated() where idSet.contains(email.id) {
            snapshot.append((index, email))
        }
        // Proceed even when the message is not in the visible list
        // (opened from a thread, a notification or search results).
        emails.removeAll { idSet.contains($0.id) }
        totalEmails = max(0, totalEmails - snapshot.count)
        pendingRemovalIds.formUnion(idSet)
        Haptics.medium()

        activeUndo = UndoBannerState(message: message)

        pendingUndoRollback = { [weak self] in
            guard let self else { return }
            self.pendingRemovalIds.subtract(idSet)
            for item in snapshot.sorted(by: { $0.index < $1.index })
            where !self.emails.contains(where: { $0.id == item.email.id }) {
                self.emails.insert(item.email, at: min(item.index, self.emails.count))
                self.totalEmails += 1
            }
        }
        pendingUndoCommit = commit

        pendingUndoTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.undoDuration))
            guard !Task.isCancelled, let self else { return }
            self.flushPendingUndo()
        }
    }

    private func finishRemoval(ids: [String], accountId: UUID, error: Error?) async {
        pendingRemovalIds.subtract(ids)
        guard isCurrentAccount(accountId) else { return }
        if let error {
            errorBanner = error.localizedDescription
            // Bring back whatever the server did not actually move or delete.
            await loadEmails(reset: true)
        } else {
            await refreshMailboxesOnly()
        }
    }

    // MARK: - Live sync & lifecycle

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
        await cache.clearAll()
        try? FileManager.default.removeItem(at: Self.attachmentsDirectory)
    }

    func localCacheSizeBytes() async -> Int64 {
        await cache.cacheSizeBytes()
    }

    func reset() {
        // Never drop a pending delete/archive silently: commit it with the client it was scheduled on.
        flushPendingUndo()
        stopLiveSync()
        emailLoadGeneration += 1
        session = nil
        mailboxes = []
        selectedMailboxId = nil
        emails = []
        totalEmails = 0
        threadCounts = [:]
        identities = []
        searchQuery = ""
        activeFilter = .all
        isLoadingMailboxes = false
        isLoadingEmails = false
        isLoadingMore = false
        isOfflineMode = false
        errorBanner = nil
        currentAccountId = nil
        currentServerURL = nil
        client = nil
    }

    // MARK: - Helpers

    private func isCurrentAccount(_ accountId: UUID) -> Bool {
        currentAccountId == accountId
    }

    private func isLoadCurrent(_ generation: Int, mailboxId: String, accountId: UUID) -> Bool {
        generation == emailLoadGeneration && selectedMailboxId == mailboxId && currentAccountId == accountId
    }

    private func defaultMailboxId(in boxes: [Mailbox]) -> String? {
        (boxes.first(where: { $0.role?.lowercased() == "inbox" }) ?? boxes.first)?.id
    }

    private func applyMailboxes(_ boxList: [Mailbox], state: String?, accountId: UUID) async {
        mailboxes = boxList
        updateInboxBadge(from: boxList)
        await cache.saveMailboxes(accountId: accountId, mailboxes: boxList)
        if let state {
            await cache.saveSyncState(accountId: accountId, entityType: "mailbox", state: state)
        }
    }

    private func refreshMailboxesOnly() async {
        guard let client, let session, let accountId = currentAccountId else { return }
        if let (updated, mbState) = try? await client.fetchMailboxes(session: session),
           isCurrentAccount(accountId) {
            await applyMailboxes(updated, state: mbState, accountId: accountId)
        }
    }

    private func updateInboxBadge(from boxes: [Mailbox]) {
        if let inbox = boxes.first(where: { $0.role?.lowercased() == "inbox" }) {
            BackgroundSyncManager.shared.updateBadgeCount(inbox.unreadEmails)
        }
    }
}
