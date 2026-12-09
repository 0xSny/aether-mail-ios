import Foundation
import SQLite3

actor OfflineCacheStore {
    static let shared = OfflineCacheStore()

    private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    private var db: OpaquePointer?
    private let dbURL: URL

    private let encoder: JSONEncoder = {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        return enc
    }()

    private let decoder: JSONDecoder = {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return dec
    }()

    init() {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        self.dbURL = caches.appendingPathComponent("aether_mail_cache.sqlite")
        self.db = Self.openAndMigrate(url: dbURL)
    }

    deinit {
        if let db {
            sqlite3_close(db)
        }
    }

    private static func openAndMigrate(url: URL) -> OpaquePointer? {
        var handle: OpaquePointer?
        guard sqlite3_open(url.path, &handle) == SQLITE_OK, let handle else {
            return nil
        }
        sqlite3_busy_timeout(handle, 3000)

        let statements = [
            "PRAGMA journal_mode=WAL;",
            "PRAGMA synchronous=NORMAL;",
            """
            CREATE TABLE IF NOT EXISTS sync_states (
                account_id TEXT NOT NULL,
                entity_type TEXT NOT NULL,
                state TEXT NOT NULL,
                updated_at REAL NOT NULL,
                PRIMARY KEY (account_id, entity_type)
            );
            """,
            """
            CREATE TABLE IF NOT EXISTS mailboxes (
                account_id TEXT NOT NULL,
                mailbox_id TEXT NOT NULL,
                payload TEXT NOT NULL,
                PRIMARY KEY (account_id, mailbox_id)
            );
            """,
            """
            CREATE TABLE IF NOT EXISTS email_summaries (
                account_id TEXT NOT NULL,
                email_id TEXT NOT NULL,
                thread_id TEXT,
                received_at REAL NOT NULL,
                payload TEXT NOT NULL,
                PRIMARY KEY (account_id, email_id)
            );
            """,
            """
            CREATE INDEX IF NOT EXISTS idx_emails_account_date
            ON email_summaries(account_id, received_at DESC);
            """,
            """
            CREATE TABLE IF NOT EXISTS email_details (
                account_id TEXT NOT NULL,
                email_id TEXT NOT NULL,
                payload TEXT NOT NULL,
                cached_at REAL NOT NULL,
                PRIMARY KEY (account_id, email_id)
            );
            """
        ]

        for sql in statements {
            sqlite3_exec(handle, sql, nil, nil, nil)
        }
        return handle
    }

    func saveSyncState(accountId: UUID, entityType: String, state: String) {
        guard let db else { return }
        let sql = """
        INSERT INTO sync_states (account_id, entity_type, state, updated_at)
        VALUES (?, ?, ?, ?)
        ON CONFLICT(account_id, entity_type) DO UPDATE SET
            state = excluded.state,
            updated_at = excluded.updated_at;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_text(stmt, 1, accountId.uuidString, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 2, entityType, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 3, state, -1, SQLITE_TRANSIENT)
        sqlite3_bind_double(stmt, 4, Date().timeIntervalSince1970)
        sqlite3_step(stmt)
    }

    func loadSyncState(accountId: UUID, entityType: String) -> String? {
        guard let db else { return nil }
        let sql = "SELECT state FROM sync_states WHERE account_id = ? AND entity_type = ? LIMIT 1;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_text(stmt, 1, accountId.uuidString, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 2, entityType, -1, SQLITE_TRANSIENT)
        guard sqlite3_step(stmt) == SQLITE_ROW, let cStr = sqlite3_column_text(stmt, 0) else {
            return nil
        }
        return String(cString: cStr)
    }

    func saveMailboxes(accountId: UUID, mailboxes: [Mailbox]) {
        guard let db else { return }
        sqlite3_exec(db, "BEGIN IMMEDIATE TRANSACTION;", nil, nil, nil)
        defer { sqlite3_exec(db, "COMMIT;", nil, nil, nil) }

        let deleteSQL = "DELETE FROM mailboxes WHERE account_id = ?;"
        var delStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, deleteSQL, -1, &delStmt, nil) == SQLITE_OK {
            sqlite3_bind_text(delStmt, 1, accountId.uuidString, -1, SQLITE_TRANSIENT)
            sqlite3_step(delStmt)
            sqlite3_finalize(delStmt)
        }

        let insertSQL = "INSERT INTO mailboxes (account_id, mailbox_id, payload) VALUES (?, ?, ?);"
        var insStmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, insertSQL, -1, &insStmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(insStmt) }

        for box in mailboxes {
            guard let data = try? encoder.encode(box),
                  let json = String(data: data, encoding: .utf8) else { continue }
            sqlite3_reset(insStmt)
            sqlite3_clear_bindings(insStmt)
            sqlite3_bind_text(insStmt, 1, accountId.uuidString, -1, SQLITE_TRANSIENT)
            sqlite3_bind_text(insStmt, 2, box.id, -1, SQLITE_TRANSIENT)
            sqlite3_bind_text(insStmt, 3, json, -1, SQLITE_TRANSIENT)
            sqlite3_step(insStmt)
        }
    }

    func loadMailboxes(accountId: UUID) -> [Mailbox] {
        guard let db else { return [] }
        let sql = "SELECT payload FROM mailboxes WHERE account_id = ?;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_text(stmt, 1, accountId.uuidString, -1, SQLITE_TRANSIENT)
        var result: [Mailbox] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let cStr = sqlite3_column_text(stmt, 0) else { continue }
            let json = String(cString: cStr)
            if let data = json.data(using: .utf8),
               let box = try? decoder.decode(Mailbox.self, from: data) {
                result.append(box)
            }
        }
        return result.sorted { lhs, rhs in
            if lhs.rolePriority != rhs.rolePriority {
                return lhs.rolePriority < rhs.rolePriority
            }
            let lOrder = lhs.sortOrder ?? 999
            let rOrder = rhs.sortOrder ?? 999
            if lOrder != rOrder {
                return lOrder < rOrder
            }
            return lhs.displayName.localizedCompare(rhs.displayName) == .orderedAscending
        }
    }

    func upsertEmailSummaries(accountId: UUID, emails: [EmailSummary]) {
        guard let db, !emails.isEmpty else { return }
        sqlite3_exec(db, "BEGIN IMMEDIATE TRANSACTION;", nil, nil, nil)
        defer { sqlite3_exec(db, "COMMIT;", nil, nil, nil) }

        let sql = """
        INSERT INTO email_summaries (account_id, email_id, thread_id, received_at, payload)
        VALUES (?, ?, ?, ?, ?)
        ON CONFLICT(account_id, email_id) DO UPDATE SET
            thread_id = excluded.thread_id,
            received_at = excluded.received_at,
            payload = excluded.payload;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }

        for email in emails {
            guard let data = try? encoder.encode(email),
                  let json = String(data: data, encoding: .utf8) else { continue }
            sqlite3_reset(stmt)
            sqlite3_clear_bindings(stmt)
            sqlite3_bind_text(stmt, 1, accountId.uuidString, -1, SQLITE_TRANSIENT)
            sqlite3_bind_text(stmt, 2, email.id, -1, SQLITE_TRANSIENT)
            if let threadId = email.threadId {
                sqlite3_bind_text(stmt, 3, threadId, -1, SQLITE_TRANSIENT)
            } else {
                sqlite3_bind_null(stmt, 3)
            }
            sqlite3_bind_double(stmt, 4, email.receivedDate.timeIntervalSince1970)
            sqlite3_bind_text(stmt, 5, json, -1, SQLITE_TRANSIENT)
            sqlite3_step(stmt)
        }
    }

    func deleteEmailSummaries(accountId: UUID, ids: [String]) {
        guard let db, !ids.isEmpty else { return }
        sqlite3_exec(db, "BEGIN IMMEDIATE TRANSACTION;", nil, nil, nil)
        defer { sqlite3_exec(db, "COMMIT;", nil, nil, nil) }

        let sql1 = "DELETE FROM email_summaries WHERE account_id = ? AND email_id = ?;"
        let sql2 = "DELETE FROM email_details WHERE account_id = ? AND email_id = ?;"
        var stmt1: OpaquePointer?
        var stmt2: OpaquePointer?
        let has1 = sqlite3_prepare_v2(db, sql1, -1, &stmt1, nil) == SQLITE_OK
        let has2 = sqlite3_prepare_v2(db, sql2, -1, &stmt2, nil) == SQLITE_OK
        defer {
            if has1 { sqlite3_finalize(stmt1) }
            if has2 { sqlite3_finalize(stmt2) }
        }

        for id in ids {
            if has1 {
                sqlite3_reset(stmt1)
                sqlite3_bind_text(stmt1, 1, accountId.uuidString, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(stmt1, 2, id, -1, SQLITE_TRANSIENT)
                sqlite3_step(stmt1)
            }
            if has2 {
                sqlite3_reset(stmt2)
                sqlite3_bind_text(stmt2, 1, accountId.uuidString, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(stmt2, 2, id, -1, SQLITE_TRANSIENT)
                sqlite3_step(stmt2)
            }
        }
    }

    func loadEmailSummaries(
        accountId: UUID,
        mailboxId: String,
        searchText: String = "",
        limit: Int = 200
    ) -> [EmailSummary] {
        guard let db else { return [] }
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        // Filter mailbox membership inside SQLite (JSON1 is built into iOS 17's SQLite), so folders whose
        // mail is older than the newest few hundred messages of the account still load from cache.
        let filteredSQL = """
        SELECT payload FROM email_summaries
        WHERE account_id = ?1
          AND EXISTS (
            SELECT 1 FROM json_each(email_summaries.payload, '$.mailboxIds')
            WHERE json_each.key = ?2 AND json_each.value = 1
          )
        ORDER BY received_at DESC
        LIMIT ?3;
        """
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, filteredSQL, -1, &stmt, nil) == SQLITE_OK {
            sqlite3_bind_text(stmt, 1, accountId.uuidString, -1, SQLITE_TRANSIENT)
            sqlite3_bind_text(stmt, 2, mailboxId, -1, SQLITE_TRANSIENT)
            sqlite3_bind_int(stmt, 3, Int32(query.isEmpty ? limit : max(limit * 10, 2000)))
        } else {
            sqlite3_finalize(stmt)
            stmt = nil
            let legacySQL = """
            SELECT payload FROM email_summaries
            WHERE account_id = ?
            ORDER BY received_at DESC
            LIMIT ?;
            """
            guard sqlite3_prepare_v2(db, legacySQL, -1, &stmt, nil) == SQLITE_OK else { return [] }
            sqlite3_bind_text(stmt, 1, accountId.uuidString, -1, SQLITE_TRANSIENT)
            sqlite3_bind_int(stmt, 2, Int32(max(limit * 10, 2000)))
        }
        defer { sqlite3_finalize(stmt) }

        var result: [EmailSummary] = []

        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let cStr = sqlite3_column_text(stmt, 0) else { continue }
            let json = String(cString: cStr)
            guard let data = json.data(using: .utf8),
                  let email = try? decoder.decode(EmailSummary.self, from: data),
                  email.mailboxIds[mailboxId] == true else {
                continue
            }

            if !query.isEmpty {
                let haystack = [
                    email.displaySubject,
                    email.displaySender,
                    email.from?.first?.email ?? "",
                    email.preview ?? ""
                ].joined(separator: " ").lowercased()
                guard haystack.contains(query) else { continue }
            }

            result.append(email)
            if result.count >= limit { break }
        }
        return result
    }

    func saveEmailDetail(accountId: UUID, detail: EmailDetail) {
        guard let db,
              let data = try? encoder.encode(detail),
              let json = String(data: data, encoding: .utf8) else { return }

        let sql = """
        INSERT INTO email_details (account_id, email_id, payload, cached_at)
        VALUES (?, ?, ?, ?)
        ON CONFLICT(account_id, email_id) DO UPDATE SET
            payload = excluded.payload,
            cached_at = excluded.cached_at;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_text(stmt, 1, accountId.uuidString, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 2, detail.id, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 3, json, -1, SQLITE_TRANSIENT)
        sqlite3_bind_double(stmt, 4, Date().timeIntervalSince1970)
        sqlite3_step(stmt)
    }

    func loadEmailDetail(accountId: UUID, emailId: String) -> EmailDetail? {
        guard let db else { return nil }
        let sql = "SELECT payload FROM email_details WHERE account_id = ? AND email_id = ? LIMIT 1;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_text(stmt, 1, accountId.uuidString, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 2, emailId, -1, SQLITE_TRANSIENT)
        guard sqlite3_step(stmt) == SQLITE_ROW,
              let cStr = sqlite3_column_text(stmt, 0),
              let data = String(cString: cStr).data(using: .utf8) else {
            return nil
        }
        return try? decoder.decode(EmailDetail.self, from: data)
    }

    /// Keeps the cache bounded: newest `keepSummaries` list rows and `keepDetails` most recently opened bodies.
    func prune(accountId: UUID, keepSummaries: Int = 5000, keepDetails: Int = 300) {
        guard let db else { return }
        let statements: [(String, Int)] = [
            (
                """
                DELETE FROM email_summaries WHERE account_id = ?1 AND email_id NOT IN (
                    SELECT email_id FROM email_summaries WHERE account_id = ?1
                    ORDER BY received_at DESC LIMIT ?2
                );
                """,
                keepSummaries
            ),
            (
                """
                DELETE FROM email_details WHERE account_id = ?1 AND email_id NOT IN (
                    SELECT email_id FROM email_details WHERE account_id = ?1
                    ORDER BY cached_at DESC LIMIT ?2
                );
                """,
                keepDetails
            )
        ]
        for (sql, keep) in statements {
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                sqlite3_finalize(stmt)
                continue
            }
            sqlite3_bind_text(stmt, 1, accountId.uuidString, -1, SQLITE_TRANSIENT)
            sqlite3_bind_int(stmt, 2, Int32(keep))
            sqlite3_step(stmt)
            sqlite3_finalize(stmt)
        }
    }

    func clearAccount(accountId: UUID) {
        guard let db else { return }
        let tables = ["sync_states", "mailboxes", "email_summaries", "email_details"]
        for table in tables {
            let sql = "DELETE FROM \(table) WHERE account_id = ?;"
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                sqlite3_bind_text(stmt, 1, accountId.uuidString, -1, SQLITE_TRANSIENT)
                sqlite3_step(stmt)
                sqlite3_finalize(stmt)
            }
        }
    }

    func clearAll() {
        guard let db else { return }
        for table in ["sync_states", "mailboxes", "email_summaries", "email_details"] {
            sqlite3_exec(db, "DELETE FROM \(table);", nil, nil, nil)
        }
        sqlite3_exec(db, "VACUUM;", nil, nil, nil)
    }

    func cacheSizeBytes() -> Int64 {
        let fm = FileManager.default
        let paths = [dbURL.path, dbURL.path + "-wal", dbURL.path + "-shm"]
        var total: Int64 = 0
        for path in paths {
            if let attrs = try? fm.attributesOfItem(atPath: path),
               let size = attrs[.size] as? NSNumber {
                total += size.int64Value
            }
        }
        return total
    }
}
