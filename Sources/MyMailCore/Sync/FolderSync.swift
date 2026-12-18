import Foundation

/// Formats UIDs as a compact IMAP set: `1:5,7,9:12`.
enum UIDSet {
    static func format(_ uids: [UInt32]) -> String {
        let sorted = Array(Set(uids)).sorted()
        guard var lo = sorted.first else { return "" }
        var hi = lo
        var parts: [String] = []
        for u in sorted.dropFirst() {
            if u == hi + 1 { hi = u; continue }
            parts.append(lo == hi ? "\(lo)" : "\(lo):\(hi)")
            lo = u
            hi = u
        }
        parts.append(lo == hi ? "\(lo)" : "\(lo):\(hi)")
        return parts.joined(separator: ",")
    }
}

/// Synchronization steps for one folder (research.md R5–R7). The caller holds the account's sync connection.
struct FolderSync: Sendable {
    let account: Account
    let session: AccountSession
    let store: MailStore
    let env: MailEnvironment
    let directory: URL
    let emit: @Sendable (MailEvent) -> Void

    static let headerItems = "(UID FLAGS INTERNALDATE RFC822.SIZE BODYSTRUCTURE BODY.PEEK[HEADER.FIELDS (FROM REPLY-TO TO CC SUBJECT DATE MESSAGE-ID REFERENCES IN-REPLY-TO CONTENT-TYPE)])"
    static let headCount = 200
    static let textBatch = 50
    static let partialLimit = 524_288
    static let wholeMessageLimit = 2_000_000

    // MARK: Header records

    static func newMessage(_ f: FetchItem) -> NewMessage? {
        guard let uid = f.uid, uid > 0, f.headerFields != nil || f.bodyStructure != nil else { return nil }
        let h = MIMEParser.parseHeaders(f.headerFields ?? [])
        let layout = f.bodyStructure.flatMap(BodyStructure.parse)
        return NewMessage(uid: uid, messageID: h.messageID,
                          date: DateParsing.internalDate(f.internalDate) ?? h.date ?? Date(),
                          fromName: h.fromName, fromAddress: h.fromAddress, to: h.to, cc: h.cc, subject: h.subject,
                          seen: f.isSeen, size: f.size ?? 0, layout: layout, contentType: h.contentType,
                          replyContext: f.headerFields?.isEmpty == false ? h.replyContext : nil)
    }

    /// Refuses to write when the disk is nearly full (FR-035).
    func checkDisk() throws {
        try DiskGuard(directory: directory, availableBytes: env.availableDiskBytes).check()
    }

    // MARK: Open

    /// SELECTs the folder; when UIDVALIDITY changed, local data for it is discarded (data-model.md Folder.uid_validity).
    func open(_ folder: FolderState, _ conn: IMAPConnection) async throws -> (FolderState, SelectedMailbox) {
        let condstore = await conn.capabilities.contains("CONDSTORE")
        let box = try await session.select(conn, folder.path, condstore: condstore)
        var f = folder
        if f.uidValidity != 0 && box.uidValidity != f.uidValidity {
            await session.invalidateInteractive()
            try await store.resetFolder(id: f.id, uidValidity: box.uidValidity)
            f = try await store.folder(id: f.id) ?? f
            emit(.messagesChanged(account.id))
        }
        f.uidValidity = box.uidValidity
        if let next = box.uidNext { f.uidNext = next }
        f.serverCount = box.exists
        try await store.saveFolderState(f)
        return (f, box)
    }

    // MARK: Head (phase new)

    /// Newest 200 headers by sequence number so the list is usable at once (FR-009).
    func syncHead(_ folder: inout FolderState, _ box: SelectedMailbox, _ conn: IMAPConnection) async throws {
        try checkDisk()
        guard box.exists > 0 else {
            folder.phase = .complete
            try await store.saveFolderState(folder)
            try await store.establishArrivalBaseline(folder)
            return
        }
        let first = max(1, box.exists - Self.headCount + 1)
        let items = try await conn.fetch("\(first):\(box.exists)", Self.headerItems, byUID: false, timeout: .seconds(300))
        let messages = items.compactMap(Self.newMessage)
        guard Set(messages.map(\.uid)).count == box.exists - first + 1 else {
            throw IMAPError.protocolError(L10n.tr("服务器返回的邮件头不完整，将重试"))
        }
        try await store.insertMessages(folderID: folder.id, messages)
        let uids = messages.map(\.uid)
        folder.maxUID = max(folder.maxUID, uids.max() ?? 0)
        folder.oldestSyncedUID = uids.min() ?? folder.oldestSyncedUID
        folder.phase = first == 1 ? .complete : .backfilling
        // Everything just fetched is current, so this counts as a full check (data-model.md Folder.last_full_reconcile).
        folder.lastFullReconcile = env.now()
        folder.highestModSeq = box.highestModSeq
        try await store.saveFolderState(folder)
        try await store.establishArrivalBaseline(folder)
        emit(.messagesChanged(account.id))
    }

    // MARK: Text

    /// Downloads the readable text of up to `maxMessages` pending messages, newest first, in batches of 50.
    /// Only text parts are fetched (≤ 512 KB each); attachments never are (FR-033).
    @discardableResult
    func downloadText(_ folder: FolderState, _ conn: IMAPConnection, maxMessages: Int,
                      progress: (@Sendable (Int) async -> Void)? = nil) async throws -> Int {
        try await session.ensureSelected(conn, folder.path)
        var done = 0
        while done < maxMessages {
            try Task.checkCancellation()
            try checkDisk()
            let pending = try await store.messagesNeedingText(folderID: folder.id, limit: min(Self.textBatch, maxMessages - done))
            if pending.isEmpty { break }
            var groups: [String: [PendingText]] = [:]
            var whole: [PendingText] = []
            for p in pending {
                if let parts = p.textParts {
                    groups[parts.map(\.partID).joined(separator: " "), default: []].append(p)
                } else if p.size <= Self.wholeMessageLimit {
                    whole.append(p)
                } else {
                    try await store.saveText(messageID: p.messageID, text: nil, html: nil, state: .truncated)
                }
            }
            for group in groups.values {
                let parts = group[0].textParts ?? []
                let items = "(UID " + parts.map { "BODY.PEEK[\($0.partID)]<0.\(Self.partialLimit)>" }.joined(separator: " ") + ")"
                let results = try await conn.fetch(UIDSet.format(group.map(\.uid)), items, byUID: true, timeout: .seconds(300))
                let byUID = Dictionary(results.compactMap { r in r.uid.map { ($0, r) } }, uniquingKeysWith: { a, _ in a })
                var updates: [MailStore.TextUpdate] = []
                for p in group {
                    guard let r = byUID[p.uid] else {
                        try await store.markBodyState(messageID: p.messageID, .failed)
                        continue
                    }
                    let decoded = Self.decodeTextParts(parts, from: r, partial: true)
                    updates.append((p.messageID, decoded.text, decoded.html, decoded.truncated ? .truncated : .complete))
                }
                try await store.saveTexts(updates)
            }
            if !whole.isEmpty {
                let results = try await conn.fetch(UIDSet.format(whole.map(\.uid)), "(UID BODY.PEEK[])", byUID: true, timeout: .seconds(300))
                let byUID = Dictionary(results.compactMap { r in r.uid.map { ($0, r) } }, uniquingKeysWith: { a, _ in a })
                for p in whole {
                    guard let raw = byUID[p.uid]?.section("") else {
                        try await store.markBodyState(messageID: p.messageID, .failed)
                        continue
                    }
                    let parsed = MIMEParser.parse(raw)
                    try await store.saveText(messageID: p.messageID, text: parsed.text, html: parsed.rawHTML,
                                             state: .complete, attachments: parsed.attachments.map(\.partInfo))
                }
            }
            done += pending.count
            await progress?(done)
            emit(.messagesChanged(account.id))
        }
        return done
    }

    /// Decodes fetched text parts; multiple plain parts are joined, likewise HTML parts.
    static func decodeTextParts(_ parts: [BodyPartInfo], from r: FetchItem, partial: Bool)
        -> (text: String?, html: String?, truncated: Bool) {
        var text: String?
        var html: String?
        var truncated = false
        for p in parts {
            guard let bytes = r.section(p.partID) else { continue }
            let cut = partial && (bytes.count >= partialLimit || p.size > partialLimit)
            if cut { truncated = true }
            let decoded = TransferDecoding.decode(bytes, encoding: p.encoding)
            let s = cut ? decodeCut(decoded, charset: p.charset) : Charset.decode(decoded, charset: p.charset)
            if p.subtype == "html" {
                html = html.map { $0 + "<hr>" + s } ?? s
            } else {
                text = text.map { $0 + "\n\n" + s } ?? s
            }
        }
        return (text, html, truncated)
    }

    /// A partially downloaded part may end in the middle of a multi-byte character: drop up to three
    /// trailing bytes before giving up on the declared charset.
    static func decodeCut(_ bytes: [UInt8], charset: String?) -> String {
        let enc = Charset.encoding(for: charset) ?? .utf8
        for k in 0...min(3, bytes.count) {
            if let s = String(bytes: bytes.dropLast(k), encoding: enc) { return s }
        }
        return Charset.decode(bytes, charset: charset)
    }
}

// MARK: - User Story 3: incremental, reconcile, backfill (research.md R5 steps 3–4, R7)

extension FolderSync {
    static let headerBatch = 500
    static let recentWindow = 1000
    static let flagChunk = 5000

    /// New mail since last time: `UID FETCH <max+1>:*`. With nothing new the server returns the last
    /// message again, so anything at or below max is ignored (data-model.md Folder.max_uid).
    func fetchNew(_ f: inout FolderState, _ conn: IMAPConnection) async throws {
        try checkDisk()
        try await store.establishArrivalBaseline(f)
        guard f.maxUID < UInt32.max else { return }
        let items = try await conn.fetch("\(f.maxUID + 1):*", Self.headerItems, byUID: true, timeout: .seconds(300))
        let maxUID = f.maxUID
        let fresh = items.compactMap(Self.newMessage).filter { $0.uid > maxUID }
        guard !fresh.isEmpty else { return }
        try await store.insertArrivals(folder: f, messages: fresh)
        f.maxUID = fresh.map(\.uid).max() ?? f.maxUID
        if f.oldestSyncedUID == nil { f.oldestSyncedUID = fresh.map(\.uid).min() }
        try await store.saveFolderState(f)
        emit(.messagesChanged(account.id))
    }

    /// Read flags and deletions made elsewhere. Every sync checks the newest 1000 messages (or asks a
    /// CONDSTORE server for changes only); a full check runs at most hourly. Local messages are removed
    /// only after the server's own SEARCH completed with OK (FR-012).
    func reconcile(_ f: inout FolderState, _ box: SelectedMailbox, _ conn: IMAPConnection) async throws {
        let now = env.now()
        let fullDue = f.lastFullReconcile.map { now.timeIntervalSince($0) >= env.fullReconcileInterval } ?? true
        var changed = false
        if fullDue {
            changed = try await fullReconcile(f, box, conn)
            f.lastFullReconcile = now
        } else {
            let condstore = await conn.capabilities.contains("CONDSTORE")
            if condstore, let since = f.highestModSeq, let current = box.highestModSeq {
                if current != since {
                    let items = try await conn.fetch("1:*", "(UID FLAGS)", byUID: true, changedSince: since)
                    changed = try await apply(items, to: f) || changed
                }
            } else {
                let recent = try await store.newestUIDs(folderID: f.id, limit: Self.recentWindow)
                if let lo = recent.min(), let hi = recent.max() {
                    let items = try await conn.fetch("\(lo):\(hi)", "(UID FLAGS)", byUID: true)
                    changed = try await apply(items, to: f) || changed
                }
            }
            changed = try await removeDeletedRecent(f, box, conn) || changed
        }
        if let m = box.highestModSeq { f.highestModSeq = m }
        try await store.saveFolderState(f)
        if changed { emit(.messagesChanged(account.id)) }
    }

    private func apply(_ items: [FetchItem], to f: FolderState) async throws -> Bool {
        var seen: [UInt32: Bool] = [:]
        for i in items { if let uid = i.uid, i.flags != nil { seen[uid] = i.isSeen } }
        guard !seen.isEmpty else { return false }
        try await store.applyFlags(folderID: f.id, seen: seen)
        return true
    }

    private func removeDeletedRecent(_ f: FolderState, _ box: SelectedMailbox, _ conn: IMAPConnection) async throws -> Bool {
        let recent = try await store.newestUIDs(folderID: f.id, limit: Self.recentWindow)
        guard let lo = recent.min(), let hi = recent.max() else { return false }
        let onServer = Set(try await conn.searchUIDs("UID \(lo):\(hi)"))
        guard recent.contains(where: { !onServer.contains($0) }) else { return false }
        let confirmed = try await verifiedUIDs(box, conn)
        let gone = recent.filter { !confirmed.contains($0) }
        guard !gone.isEmpty else { return false }
        try await store.deleteMessages(folderID: f.id, uids: gone)
        return true
    }

    private func verifiedUIDs(_ box: SelectedMailbox, _ conn: IMAPConnection) async throws -> Set<UInt32> {
        let uids = Set(try await conn.searchUIDs("ALL", timeout: .seconds(300)))
        guard uids.count == box.exists else {
            throw IMAPError.protocolError(L10n.tr("邮件数量发生变化，将在下次同步时重新核对"))
        }
        return uids
    }

    private func fullReconcile(_ f: FolderState, _ box: SelectedMailbox, _ conn: IMAPConnection) async throws -> Bool {
        let onServer = try await verifiedUIDs(box, conn)
        let local = try await store.localUIDs(folderID: f.id)
        var changed = false
        let kept = local.filter { onServer.contains($0) }
        var start = 0
        while start < kept.count {
            let chunk = Array(kept[start..<min(start + Self.flagChunk, kept.count)])
            let items = try await conn.fetch(UIDSet.format(chunk), "(UID FLAGS)", byUID: true, timeout: .seconds(300))
            changed = try await apply(items, to: f) || changed
            start += Self.flagChunk
        }
        let gone = local.filter { !onServer.contains($0) && $0 <= f.maxUID }
        if !gone.isEmpty {
            try await store.deleteMessages(folderID: f.id, uids: gone)
            changed = true
        }
        return changed
    }

    /// One step of history backfill: the next 500 older headers, then their text (FR-010). The checkpoint
    /// (data-model.md Folder.oldest_synced_uid) is saved after each step so an interrupted sync resumes there.
    func backfillStep(_ f: inout FolderState, _ conn: IMAPConnection, serverUIDs: inout [UInt32]?) async throws {
        try checkDisk()
        try await session.ensureSelected(conn, f.path)
        if serverUIDs == nil {
            let ids = Set(try await conn.searchUIDs("ALL", timeout: .seconds(300)))
            guard ids.count == f.serverCount else {
                throw IMAPError.protocolError(L10n.tr("邮件数量发生变化，将从断点重试"))
            }
            serverUIDs = ids.sorted()
        }
        let oldest = f.oldestSyncedUID ?? UInt32.max
        let older = (serverUIDs ?? []).filter { $0 < oldest }
        guard !older.isEmpty else {
            f.phase = .complete
            try await store.saveFolderState(f)
            emit(.messagesChanged(account.id))
            return
        }
        let batch = Array(older.suffix(Self.headerBatch))
        let items = try await conn.fetch(UIDSet.format(batch), Self.headerItems, byUID: true, timeout: .seconds(300))
        let messages = items.compactMap(Self.newMessage)
        guard Set(messages.map(\.uid)) == Set(batch) else {
            throw IMAPError.protocolError(L10n.tr("历史邮件列表发生变化，将从断点重试"))
        }
        try await store.insertMessages(folderID: f.id, messages)
        f.oldestSyncedUID = batch.min()
        try await store.saveFolderState(f)
        emit(.messagesChanged(account.id))
        try await downloadText(f, conn, maxMessages: Self.headerBatch)
        if older.count <= Self.headerBatch {
            f.phase = .complete
            try await store.saveFolderState(f)
            emit(.messagesChanged(account.id))
        }
    }
}
