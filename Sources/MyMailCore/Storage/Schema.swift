import Foundation

/// Tables from data-model.md. Constraints mirror the field rules documented there.
enum Schema {
    static let version = 8

    static func create(in db: SQLiteDatabase) throws {
        try db.execute("""
        \(accountTableSQL(name: "account", ifNotExists: true))

        \(folderTableV8SQL(name: "folder", ifNotExists: true))

        CREATE TABLE IF NOT EXISTS message(
            id INTEGER PRIMARY KEY,
            folder_id INTEGER NOT NULL REFERENCES folder(id) ON DELETE CASCADE,
            uid INTEGER NOT NULL,
            message_id TEXT,
            reply_context TEXT,
            date REAL NOT NULL,
            from_name TEXT NOT NULL DEFAULT '',
            from_addr TEXT NOT NULL DEFAULT '',
            to_list TEXT NOT NULL DEFAULT '',
            cc_list TEXT NOT NULL DEFAULT '',
            subject TEXT NOT NULL DEFAULT '',
            snippet TEXT NOT NULL DEFAULT '',
            seen INTEGER NOT NULL DEFAULT 0 CHECK(seen IN (0, 1)),
            size INTEGER NOT NULL DEFAULT 0,
            has_attachments INTEGER NOT NULL DEFAULT 0 CHECK(has_attachments IN (0, 1)),
            body_state INTEGER NOT NULL DEFAULT 0 CHECK(body_state BETWEEN 0 AND 3),
            text_parts TEXT,
            UNIQUE(folder_id, uid));
        CREATE INDEX IF NOT EXISTS message_folder_date ON message(folder_id, date DESC);
        CREATE INDEX IF NOT EXISTS message_date ON message(date DESC);
        CREATE INDEX IF NOT EXISTS message_pending ON message(folder_id, uid DESC) WHERE body_state = 0;

        CREATE TABLE IF NOT EXISTS pending_seen(
            message_id INTEGER PRIMARY KEY REFERENCES message(id) ON DELETE CASCADE,
            seen INTEGER NOT NULL CHECK(seen IN (0, 1)));

        CREATE TABLE IF NOT EXISTS message_body(
            message_id INTEGER PRIMARY KEY REFERENCES message(id) ON DELETE CASCADE,
            text_z BLOB,
            html_z BLOB);

        CREATE TABLE IF NOT EXISTS attachment(
            id INTEGER PRIMARY KEY,
            message_id INTEGER NOT NULL REFERENCES message(id) ON DELETE CASCADE,
            part_id TEXT NOT NULL,
            filename TEXT NOT NULL,
            mime_type TEXT NOT NULL,
            size INTEGER NOT NULL DEFAULT 0,
            encoding TEXT NOT NULL DEFAULT '7bit',
            content_id TEXT,
            is_inline INTEGER NOT NULL DEFAULT 0 CHECK(is_inline IN (0, 1)));
        CREATE INDEX IF NOT EXISTS attachment_message ON attachment(message_id);

        CREATE VIRTUAL TABLE IF NOT EXISTS fts_tri USING fts5(
            subject, people, body, attachments, tokenize='trigram', content='', contentless_delete=1);
        CREATE VIRTUAL TABLE IF NOT EXISTS fts_bi USING fts5(
            tokens, tokenize='unicode61', content='', contentless_delete=1);

        CREATE TRIGGER IF NOT EXISTS message_index_cleanup AFTER DELETE ON message BEGIN
            DELETE FROM fts_tri WHERE rowid = old.id;
            DELETE FROM fts_bi WHERE rowid = old.id;
        END;

        CREATE TABLE IF NOT EXISTS spam_sender(
            address TEXT PRIMARY KEY,
            added_at REAL NOT NULL);

        CREATE TABLE IF NOT EXISTS pending_move(
            message_id INTEGER PRIMARY KEY REFERENCES message(id) ON DELETE CASCADE,
            target TEXT NOT NULL CHECK(target IN ('junk', 'inbox')));
        """)
        try migrateMicrosoftAuth(in: db)
        try migrateFolderRoles(in: db)
        try migrateArchiveSupport(in: db)
        try db.transaction {
            try addAuthColumn(in: db)
            try addComposeStorage(in: db)
            try addAIStorage(in: db)
            try addArchiveStorage(in: db)
            try db.execute("""
                CREATE TABLE IF NOT EXISTS mail_pin(message_id INTEGER PRIMARY KEY REFERENCES message(id) ON DELETE CASCADE,created_at REAL NOT NULL);
                CREATE TABLE IF NOT EXISTS moved_attention(folder_id INTEGER NOT NULL REFERENCES folder(id) ON DELETE CASCADE,validity INTEGER NOT NULL,uid INTEGER NOT NULL,pinned_at REAL,PRIMARY KEY(folder_id,validity,uid));
                CREATE TABLE IF NOT EXISTS arrival_baseline(folder_id INTEGER PRIMARY KEY REFERENCES folder(id) ON DELETE CASCADE,validity INTEGER NOT NULL,max_uid INTEGER NOT NULL);
                CREATE TABLE IF NOT EXISTS arrival_pending(message_id INTEGER PRIMARY KEY REFERENCES message(id) ON DELETE CASCADE);
                CREATE TABLE IF NOT EXISTS arrival_delivery(account_id TEXT PRIMARY KEY REFERENCES account(id) ON DELETE CASCADE,last_at REAL NOT NULL);
                CREATE TABLE IF NOT EXISTS attention_settings(id INTEGER PRIMARY KEY CHECK(id=1),enabled INTEGER NOT NULL DEFAULT 0);
                INSERT OR IGNORE INTO attention_settings(id,enabled) VALUES(1,0);
                CREATE TABLE IF NOT EXISTS compose_preferences(
                    account_id TEXT PRIMARY KEY REFERENCES account(id) ON DELETE CASCADE,
                    signature TEXT NOT NULL DEFAULT '', smtp TEXT);
                CREATE TABLE IF NOT EXISTS address_indexed(message_id INTEGER PRIMARY KEY REFERENCES message(id) ON DELETE CASCADE);
                CREATE TABLE IF NOT EXISTS address_source(
                    message_id INTEGER NOT NULL REFERENCES message(id) ON DELETE CASCADE,
                    address TEXT NOT NULL, name TEXT NOT NULL, sent INTEGER NOT NULL,
                    PRIMARY KEY(message_id,address));
                CREATE INDEX IF NOT EXISTS address_source_email ON address_source(address);
                CREATE TABLE IF NOT EXISTS address_sent(
                    account_id TEXT NOT NULL REFERENCES account(id) ON DELETE CASCADE,
                    message_id TEXT NOT NULL, address TEXT NOT NULL, name TEXT NOT NULL, date REAL NOT NULL,
                    PRIMARY KEY(account_id,message_id,address));
                """)
            try db.execute("PRAGMA user_version = \(version)")
        }
    }

    /// Account CHECK constraints require a rebuild. Foreign keys are disabled only around this transaction.
    private static func migrateMicrosoftAuth(in db: SQLiteDatabase) throws {
        var sql = ""
        try db.query("SELECT sql FROM sqlite_master WHERE name='account'") { sql = $0.text(0) }
        guard sql.contains("'google'"), !sql.contains("'microsoft'") else { return }
        try db.execute("PRAGMA foreign_keys=OFF")
        defer { try? db.execute("PRAGMA foreign_keys=ON") }
        try db.transaction {
            try db.execute("""
                CREATE TABLE account_v5(
                    id TEXT PRIMARY KEY, email TEXT NOT NULL, display_name TEXT NOT NULL,
                    provider TEXT NOT NULL, host TEXT NOT NULL,
                    port INTEGER NOT NULL CHECK(port BETWEEN 1 AND 65535), username TEXT NOT NULL,
                    created_at REAL NOT NULL, auth \(authColumnSQL), UNIQUE(email, host));
                INSERT INTO account_v5 SELECT id,email,display_name,provider,host,port,username,created_at,auth FROM account;
                DROP TABLE account;
                ALTER TABLE account_v5 RENAME TO account;
                """)
        }
    }

    /// v3 → v4. A draft belongs only to its current sender, even if it quotes another account's mail.
    private static func addComposeStorage(in db: SQLiteDatabase) throws {
        if try db.scalar("SELECT COUNT(*) FROM pragma_table_info('message') WHERE name = 'reply_context'") == 0 {
            try db.execute("ALTER TABLE message ADD COLUMN reply_context TEXT")
        }
        try db.execute("""
            CREATE TABLE IF NOT EXISTS compose_draft(
                id TEXT PRIMARY KEY NOT NULL,
                account_id TEXT NOT NULL REFERENCES account(id) ON DELETE CASCADE,
                kind TEXT NOT NULL CHECK(kind IN ('new', 'reply', 'replyAll', 'forward')),
                revision INTEGER NOT NULL CHECK(revision >= 0),
                updated_at REAL NOT NULL,
                payload TEXT NOT NULL,
                submission_state TEXT NOT NULL CHECK(submission_state IN ('editable', 'submitting', 'uncertain')));
            CREATE INDEX IF NOT EXISTS draft_updated ON compose_draft(updated_at DESC, id);
            CREATE INDEX IF NOT EXISTS draft_account ON compose_draft(account_id);
            """)
    }

    /// v6 → v7 (spec 008 data-model.md): AI access settings, the AI activity log, read summaries, AI draft marks.
    private static func addAIStorage(in db: SQLiteDatabase) throws {
        try db.execute("""
            CREATE TABLE IF NOT EXISTS ai_access(
                id INTEGER PRIMARY KEY CHECK(id = 1),
                enabled INTEGER NOT NULL DEFAULT 0 CHECK(enabled IN (0, 1)),
                can_read INTEGER NOT NULL DEFAULT 1 CHECK(can_read IN (0, 1)),
                can_draft INTEGER NOT NULL DEFAULT 0 CHECK(can_draft IN (0, 1)),
                can_move_junk INTEGER NOT NULL DEFAULT 0 CHECK(can_move_junk IN (0, 1)),
                last_viewed_activity_at REAL,
                ever_enabled INTEGER NOT NULL DEFAULT 0 CHECK(ever_enabled IN (0, 1)));
            INSERT OR IGNORE INTO ai_access(id) VALUES(1);
            CREATE TABLE IF NOT EXISTS ai_access_account(
                account_id TEXT PRIMARY KEY REFERENCES account(id) ON DELETE CASCADE);
            CREATE TABLE IF NOT EXISTS ai_batch(
                id INTEGER PRIMARY KEY,
                created_at REAL NOT NULL,
                client_name TEXT NOT NULL,
                kind TEXT NOT NULL CHECK(kind IN ('junk', 'draft')));
            CREATE INDEX IF NOT EXISTS ai_batch_created ON ai_batch(created_at);
            CREATE TABLE IF NOT EXISTS ai_item(
                id INTEGER PRIMARY KEY,
                batch_id INTEGER NOT NULL REFERENCES ai_batch(id) ON DELETE CASCADE,
                account_id TEXT NOT NULL REFERENCES account(id) ON DELETE CASCADE,
                sender TEXT NOT NULL DEFAULT '',
                sender_name TEXT NOT NULL DEFAULT '',
                subject TEXT NOT NULL DEFAULT '',
                category TEXT CHECK(category IN ('spam', 'marketing')),
                reason TEXT,
                source_folder_id INTEGER,
                source_validity INTEGER,
                source_uid INTEGER,
                message_id_header TEXT,
                local_message_id INTEGER,
                dest_validity INTEGER,
                dest_uid INTEGER,
                rule_added INTEGER NOT NULL DEFAULT 0 CHECK(rule_added IN (0, 1)),
                draft_id TEXT,
                state TEXT NOT NULL CHECK(state IN ('pending', 'done', 'undone', 'unrecoverable',
                                                    'created', 'updated', 'user_edited', 'discarded')),
                updated_at REAL NOT NULL);
            CREATE INDEX IF NOT EXISTS ai_item_batch ON ai_item(batch_id);
            CREATE INDEX IF NOT EXISTS ai_item_sender ON ai_item(account_id, sender);
            CREATE INDEX IF NOT EXISTS ai_item_message ON ai_item(local_message_id) WHERE local_message_id IS NOT NULL;
            CREATE INDEX IF NOT EXISTS ai_item_draft ON ai_item(draft_id) WHERE draft_id IS NOT NULL;
            CREATE TABLE IF NOT EXISTS ai_read_day(
                day TEXT NOT NULL,
                client_name TEXT NOT NULL,
                request_kind TEXT NOT NULL CHECK(request_kind IN ('list_accounts', 'search', 'get_message')),
                requests INTEGER NOT NULL DEFAULT 0,
                messages INTEGER NOT NULL DEFAULT 0,
                last_at REAL NOT NULL,
                PRIMARY KEY(day, client_name, request_kind));
            -- A message that disappears without being moved can no longer be found from its AI record.
            CREATE TRIGGER IF NOT EXISTS ai_item_message_gone AFTER DELETE ON message BEGIN
                UPDATE ai_item SET local_message_id = NULL,
                    state = CASE WHEN state = 'pending' THEN 'unrecoverable' ELSE state END
                    WHERE local_message_id = old.id;
            END;
            """)
        if try db.scalar("SELECT COUNT(*) FROM pragma_table_info('compose_draft') WHERE name = 'ai_client'") == 0 {
            try db.execute("""
                ALTER TABLE compose_draft ADD COLUMN ai_client TEXT;
                ALTER TABLE compose_draft ADD COLUMN ai_editable INTEGER NOT NULL DEFAULT 0 CHECK(ai_editable IN (0, 1));
                """)
        }
    }

    /// v8 account table (spec 009 data-model.md Account): `kind` separates IMAP accounts from local archives,
    /// and the IMAP-only rules (port range, one account per address and host) apply only to IMAP accounts.
    static func accountTableSQL(name: String, ifNotExists: Bool = false) -> String {
        """
        CREATE TABLE \(ifNotExists ? "IF NOT EXISTS " : "")\(name)(
            id TEXT PRIMARY KEY,
            email TEXT NOT NULL,
            display_name TEXT NOT NULL,
            provider TEXT NOT NULL,
            host TEXT NOT NULL,
            port INTEGER NOT NULL,
            username TEXT NOT NULL,
            created_at REAL NOT NULL,
            auth \(authColumnSQL),
            kind TEXT NOT NULL DEFAULT 'imap' CHECK(kind IN ('imap', 'archive')),
            CHECK(kind = 'archive' OR port BETWEEN 1 AND 65535));
        """
    }

    /// v8 folder table (spec 009 data-model.md Folder): archive folders form a tree and an account may have many.
    static func folderTableV8SQL(name: String, ifNotExists: Bool = false) -> String {
        """
        CREATE TABLE \(ifNotExists ? "IF NOT EXISTS " : "")\(name)(
            id INTEGER PRIMARY KEY,
            account_id TEXT NOT NULL REFERENCES account(id) ON DELETE CASCADE,
            role TEXT NOT NULL CHECK(role IN ('inbox', 'sent', 'junk', 'archive')),
            path TEXT NOT NULL,
            display_name TEXT NOT NULL,
            uid_validity INTEGER NOT NULL DEFAULT 0,
            uid_next INTEGER NOT NULL DEFAULT 0,
            highest_modseq INTEGER,
            max_uid INTEGER NOT NULL DEFAULT 0,
            oldest_synced_uid INTEGER,
            server_count INTEGER NOT NULL DEFAULT 0,
            phase TEXT NOT NULL DEFAULT 'new' CHECK(phase IN ('new', 'backfilling', 'complete')),
            last_full_reconcile REAL,
            parent_id INTEGER REFERENCES folder(id) ON DELETE CASCADE);
        """
    }

    /// v7 → v8: rebuilds `account` and `folder` with the archive rules. Foreign keys are off only around this.
    private static func migrateArchiveSupport(in db: SQLiteDatabase) throws {
        let needsAccount = try db.scalar("SELECT COUNT(*) FROM pragma_table_info('account') WHERE name = 'kind'") == 0
        let needsFolder = try db.scalar("SELECT COUNT(*) FROM pragma_table_info('folder') WHERE name = 'parent_id'") == 0
        if needsAccount || needsFolder {
            try db.execute("PRAGMA foreign_keys=OFF")
            defer { try? db.execute("PRAGMA foreign_keys=ON") }
            try db.transaction {
                if needsAccount {
                    // A v2 database has no auth column yet: those accounts signed in with a password.
                    let auth = try db.scalar("SELECT COUNT(*) FROM pragma_table_info('account') WHERE name = 'auth'") > 0 ? "auth" : "'password'"
                    try db.execute(accountTableSQL(name: "account_v8"))
                    try db.execute("""
                        INSERT INTO account_v8(id,email,display_name,provider,host,port,username,created_at,auth,kind)
                            SELECT id,email,display_name,provider,host,port,username,created_at,\(auth),'imap' FROM account;
                        DROP TABLE account;
                        ALTER TABLE account_v8 RENAME TO account;
                        """)
                }
                if needsFolder {
                    try db.execute(folderTableV8SQL(name: "folder_v8"))
                    try db.execute("""
                        INSERT INTO folder_v8(id,account_id,role,path,display_name,uid_validity,uid_next,highest_modseq,max_uid,
                                oldest_synced_uid,server_count,phase,last_full_reconcile,parent_id)
                            SELECT id,account_id,role,path,display_name,uid_validity,uid_next,highest_modseq,max_uid,
                                oldest_synced_uid,server_count,phase,last_full_reconcile,NULL FROM folder;
                        DROP TABLE folder;
                        ALTER TABLE folder_v8 RENAME TO folder;
                        """)
                }
                var broken = false
                try db.query("PRAGMA foreign_key_check") { _ in broken = true }
                if broken { throw DatabaseError(code: 19, message: "foreign key check failed after the v8 migration") }
            }
        }
        try db.execute("""
            CREATE UNIQUE INDEX IF NOT EXISTS account_imap_unique ON account(email, host) WHERE kind = 'imap';
            CREATE UNIQUE INDEX IF NOT EXISTS folder_role_unique ON folder(account_id, role) WHERE role != 'archive';
            CREATE UNIQUE INDEX IF NOT EXISTS folder_archive_path ON folder(account_id, path) WHERE role = 'archive';
            CREATE INDEX IF NOT EXISTS folder_parent ON folder(parent_id) WHERE parent_id IS NOT NULL;
            """)
    }

    /// v8 (spec 009 data-model.md): archive sources, dedupe keys and original-file names, import jobs and failures.
    private static func addArchiveStorage(in db: SQLiteDatabase) throws {
        try db.execute("""
            CREATE TABLE IF NOT EXISTS archive(
                account_id TEXT PRIMARY KEY REFERENCES account(id) ON DELETE CASCADE,
                created_at REAL NOT NULL,
                sources TEXT NOT NULL DEFAULT '[]');
            CREATE TABLE IF NOT EXISTS archive_message(
                message_id INTEGER PRIMARY KEY REFERENCES message(id) ON DELETE CASCADE,
                folder_id INTEGER NOT NULL REFERENCES folder(id) ON DELETE CASCADE,
                dedupe_key TEXT NOT NULL CHECK(length(dedupe_key) <= 1000),
                blob TEXT NOT NULL CHECK(length(blob) = 64),
                date_uncertain INTEGER NOT NULL DEFAULT 0 CHECK(date_uncertain IN (0, 1)),
                source TEXT NOT NULL DEFAULT '',
                UNIQUE(folder_id, dedupe_key));
            CREATE INDEX IF NOT EXISTS archive_message_blob ON archive_message(blob);
            CREATE TABLE IF NOT EXISTS archive_import(
                id INTEGER PRIMARY KEY,
                account_id TEXT NOT NULL REFERENCES account(id) ON DELETE CASCADE,
                source_path TEXT NOT NULL,
                format TEXT NOT NULL CHECK(format IN ('olm', 'eml', 'mbox')),
                source_mailbox TEXT NOT NULL DEFAULT '',
                target_folder_id INTEGER REFERENCES folder(id) ON DELETE SET NULL,
                state TEXT NOT NULL CHECK(state IN ('running', 'completed', 'cancelled', 'interrupted', 'paused_disk', 'failed')),
                total INTEGER NOT NULL DEFAULT 0 CHECK(total >= 0),
                processed INTEGER NOT NULL DEFAULT 0 CHECK(processed >= 0),
                imported INTEGER NOT NULL DEFAULT 0 CHECK(imported >= 0),
                duplicates INTEGER NOT NULL DEFAULT 0 CHECK(duplicates >= 0),
                skipped_non_mail INTEGER NOT NULL DEFAULT 0 CHECK(skipped_non_mail >= 0),
                failed INTEGER NOT NULL DEFAULT 0 CHECK(failed >= 0),
                date_uncertain INTEGER NOT NULL DEFAULT 0 CHECK(date_uncertain >= 0),
                resume_after INTEGER NOT NULL DEFAULT 0 CHECK(resume_after >= 0),
                bytes_needed INTEGER NOT NULL DEFAULT 0,
                started_at REAL NOT NULL,
                finished_at REAL,
                error TEXT,
                options TEXT NOT NULL DEFAULT '{}');
            CREATE INDEX IF NOT EXISTS archive_import_account ON archive_import(account_id, started_at);
            CREATE TABLE IF NOT EXISTS archive_import_failure(
                id INTEGER PRIMARY KEY,
                import_id INTEGER NOT NULL REFERENCES archive_import(id) ON DELETE CASCADE,
                location TEXT NOT NULL,
                subject TEXT NOT NULL DEFAULT '' CHECK(length(subject) <= 200),
                reason TEXT NOT NULL CHECK(reason IN ('unreadable', 'not_mail', 'too_large', 'encrypted_entry',
                    'unsupported_compression', 'missing_attachment', 'write_failed')),
                raw_size INTEGER NOT NULL DEFAULT 0);
            CREATE INDEX IF NOT EXISTS archive_import_failure_import ON archive_import_failure(import_id);
            """)
    }

    /// Folder table DDL before v8; `roles` lists the allowed values of `role` (data-model.md Folder.role).
    static func folderTableSQL(name: String, roles: [String], ifNotExists: Bool = false) -> String {
        let allowed = roles.map { "'\($0)'" }.joined(separator: ", ")
        return """
        CREATE TABLE \(ifNotExists ? "IF NOT EXISTS " : "")\(name)(
            id INTEGER PRIMARY KEY,
            account_id TEXT NOT NULL REFERENCES account(id) ON DELETE CASCADE,
            role TEXT NOT NULL CHECK(role IN (\(allowed))),
            path TEXT NOT NULL,
            display_name TEXT NOT NULL,
            uid_validity INTEGER NOT NULL DEFAULT 0,
            uid_next INTEGER NOT NULL DEFAULT 0,
            highest_modseq INTEGER,
            max_uid INTEGER NOT NULL DEFAULT 0,
            oldest_synced_uid INTEGER,
            server_count INTEGER NOT NULL DEFAULT 0,
            phase TEXT NOT NULL DEFAULT 'new' CHECK(phase IN ('new', 'backfilling', 'complete')),
            last_full_reconcile REAL,
            UNIQUE(account_id, role));
        """
    }

    /// data-model.md Account.auth
    static let authColumnSQL = "TEXT NOT NULL DEFAULT 'password' CHECK(auth IN ('password', 'google', 'microsoft'))"

    /// v2 → v3: existing accounts signed in with a password (FR-218).
    private static func addAuthColumn(in db: SQLiteDatabase) throws {
        var hasAuth = false
        try db.query("SELECT 1 FROM pragma_table_info('account') WHERE name = 'auth'") { _ in hasAuth = true }
        guard !hasAuth else { return }
        try db.execute("ALTER TABLE account ADD COLUMN auth \(authColumnSQL)")
    }

    /// v1 → v2: SQLite cannot change a CHECK constraint, so a v1 folder table (inbox/sent only) is rebuilt.
    private static func migrateFolderRoles(in db: SQLiteDatabase) throws {
        var sql = ""
        try db.query("SELECT sql FROM sqlite_master WHERE type = 'table' AND name = 'folder'") { sql = $0.text(0) }
        guard !sql.contains("'junk'") else { return }
        try db.execute("PRAGMA foreign_keys=OFF")
        defer { try? db.execute("PRAGMA foreign_keys=ON") }
        try db.transaction {
            try db.execute(folderTableSQL(name: "folder_v2", roles: ["inbox", "sent", "junk"]))
            try db.execute("INSERT INTO folder_v2 SELECT * FROM folder; DROP TABLE folder; ALTER TABLE folder_v2 RENAME TO folder;")
        }
    }
}
