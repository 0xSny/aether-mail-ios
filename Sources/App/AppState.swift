import Foundation
import Observation

@MainActor
@Observable
final class AppState {
    var session: JMAPSession?
    var mailboxes: [Mailbox] = []
    var selectedMailboxId: String?
    var emails: [EmailSummary] = []
    var totalEmails: Int = 0
    var identities: [Identity] = []
    var searchQuery: String = ""

    var isLoadingMailboxes = false
    var isLoadingEmails = false
    var isLoadingMore = false
    var isSSEConnected = false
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
        emails.count < totalEmails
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
        isLoadingMailboxes = true
        isLoadingEmails = true
        errorBanner = nil

        do {
            let discovered = try await newClient.fetchSession(serverURL: account.serverURL)
            self.session = discovered
            async let fetchedMailboxes = newClient.fetchMailboxes(session: discovered)
            async let fetchedIdentities = newClient.fetchIdentities(session: discovered)

            let boxList = try await fetchedMailboxes
            self.mailboxes = boxList
            self.identities = (try? await fetchedIdentities) ?? []

            let defaultBox = boxList.first(where: { $0.role?.lowercased() == "inbox" }) ?? boxList.first
            self.selectedMailboxId = defaultBox?.id
            isLoadingMailboxes = false

            await loadEmails(reset: true)
            startLiveSync()
        } catch {
            isLoadingMailboxes = false
            isLoadingEmails = false
            errorBanner = error.localizedDescription
        }
    }

    func refreshAll() async {
        guard let client, let session else { return }
        errorBanner = nil
        do {
            let boxList = try await client.fetchMailboxes(session: session)
            self.mailboxes = boxList
            if selectedMailboxId == nil || !boxList.contains(where: { $0.id == selectedMailboxId }) {
                selectedMailboxId = (boxList.first(where: { $0.role?.lowercased() == "inbox" }) ?? boxList.first)?.id
            }
            await loadEmails(reset: true)
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    func selectMailbox(_ mailbox: Mailbox) async {
        guard selectedMailboxId != mailbox.id else { return }
        selectedMailboxId = mailbox.id
        emails = []
        totalEmails = 0
        await loadEmails(reset: true)
    }

    func loadEmails(reset: Bool) async {
        guard let client, let session, let mailboxId = selectedMailboxId else {
            isLoadingEmails = false
            return
        }
        if reset {
            isLoadingEmails = true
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
                limit: 35
            )
            if reset {
                emails = result.emails
            } else {
                let existingIds = Set(emails.map(\.id))
                let appended = result.emails.filter { !existingIds.contains($0.id) }
                emails.append(contentsOf: appended)
            }
            totalEmails = result.total
        } catch {
            errorBanner = error.localizedDescription
        }

        isLoadingEmails = false
        isLoadingMore = false
    }

    func fetchDetail(emailId: String) async throws -> EmailDetail {
        guard let client, let session else {
            throw JMAPError.missingAccountId
        }
        return try await client.fetchEmailDetail(session: session, id: emailId)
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
            inReplyTo: inReplyTo,
            references: references,
            draftsMailboxId: draftsMailboxId,
            sentMailboxId: sentMailboxId
        )
        await refreshAll()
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
                    await self?.refreshAll()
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

    func reset() {
        stopLiveSync()
        session = nil
        mailboxes = []
        selectedMailboxId = nil
        emails = []
        totalEmails = 0
        identities = []
        searchQuery = ""
        isLoadingMailboxes = false
        isLoadingEmails = false
        isLoadingMore = false
        errorBanner = nil
        currentAccountId = nil
        currentServerURL = nil
        client = nil
    }

    private func refreshMailboxesOnly() async {
        guard let client, let session else { return }
        if let updated = try? await client.fetchMailboxes(session: session) {
            self.mailboxes = updated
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
