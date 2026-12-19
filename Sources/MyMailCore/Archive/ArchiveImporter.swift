import Foundation

/// Cancellation requests, readable from the import loop without waiting for the actor (cancel takes effect < 5 s).
final class ArchiveCancelFlags: @unchecked Sendable {
    private let lock = NSLock()
    private var ids = Set<Int64>()
    func request(_ id: Int64) { lock.lock(); ids.insert(id); lock.unlock() }
    func isRequested(_ id: Int64) -> Bool { lock.lock(); defer { lock.unlock() }; return ids.contains(id) }
    func clear(_ id: Int64) { lock.lock(); ids.remove(id); lock.unlock() }
}

/// Runs import jobs one at a time in the background (spec 009 research R907): read an item, parse it with the same
/// MIME parser as synced mail, store the original, then commit every 25 messages or 0.5 seconds in one transaction
/// (small enough that searches and the message list never wait long behind a commit, SC-905).
/// Between batches `MailStore` serves the interface. A job can be cancelled, survives a crash (it is resumed from
/// `resume_after`, and dedupe keys skip anything already committed) and pauses when the disk is nearly full.
actor ArchiveImporter {
    let store: MailStore
    let blobs: ArchiveBlobStore
    let now: @Sendable () -> Date
    let availableBytes: @Sendable () -> Int64
    let emit: @Sendable (MailEvent) -> Void
    let cancels = ArchiveCancelFlags()

    static let batchSize = 25
    static let batchInterval: TimeInterval = 0.5
    /// Stop writing when less than this is free (the rest of the Mac needs room too).
    static let minimumFreeBytes: Int64 = 500 * 1024 * 1024

    private var runner: Task<Void, Never>?
    private var again = false
    private(set) var currentJob: Int64?
    private var currentFolder: [Int64: String] = [:]

    init(store: MailStore, blobs: ArchiveBlobStore, now: @escaping @Sendable () -> Date,
         availableBytes: @escaping @Sendable () -> Int64, emit: @escaping @Sendable (MailEvent) -> Void) {
        self.store = store
        self.blobs = blobs
        self.now = now
        self.availableBytes = availableBytes
        self.emit = emit
    }

    /// Starts working through the queue of running jobs, if not already doing so.
    func kick() {
        again = true
        guard runner == nil else { return }
        runner = Task { await self.drain() }
    }

    private func drain() async {
        while again {
            again = false
            while let id = (try? await store.runningImportIDs())?.first {
                await run(id)
            }
        }
        runner = nil
    }

    /// Waits until the queue is empty (tests, shutdown).
    func waitUntilIdle() async {
        while let r = runner { await r.value }
    }

    /// Asks a job to stop. A queued job stops at once; the running one after its current batch.
    func cancel(_ id: Int64) async {
        if currentJob == id {
            cancels.request(id)
        } else if let s = try? await store.importStatus(id), s.state == .running {
            try? await store.setImportState(id, .cancelled, at: now())
            await announce(id)
        }
    }

    func folderName(of id: Int64) -> String? { currentFolder[id] }

    /// Stops a job and returns once it no longer writes (before its archive is deleted).
    func cancelAndWait(_ id: Int64) async {
        await cancel(id)
        while currentJob == id { try? await Task.sleep(for: .milliseconds(20)) }
    }

    private func announce(_ id: Int64) async {
        guard var s = try? await store.importStatus(id) else { return }
        s.currentFolder = currentFolder[id]
        emit(.archiveImportChanged(s))
    }

    // MARK: One job

    private func run(_ id: Int64) async {
        guard let job = try? await store.archiveJob(id) else { return }
        currentJob = id
        cancels.clear(id)
        defer {
            currentJob = nil
            cancels.clear(id)
            currentFolder[id] = nil
        }
        await announce(id)
        var batch = ArchiveBatch()
        var lastCommit = Date()
        var finalState = ArchiveImportState.completed
        var finalError: String?
        do {
            let source = try ArchiveSources.open(job.urls)
            var cursor = try source.cursor(from: job.resumeAfter, options: job.options)
            var sinceSpaceCheck = Int64.max
            while true {
                if cancels.isRequested(id) { finalState = .cancelled; break }
                guard let item = try cursor.next() else { break }
                if sinceSpaceCheck > 32 * 1024 * 1024 {
                    if availableBytes() < Self.minimumFreeBytes { finalState = .pausedDisk; break }
                    sinceSpaceCheck = 0
                }
                switch process(item, job: job, written: &sinceSpaceCheck) {
                case .record(let r):
                    batch.records.append(r)
                    currentFolder[id] = r.folderPath.joined(separator: " / ")
                case .failure(let f): batch.failures.append(f)
                case .nonMail: batch.nonMail += 1
                case .noSpace: finalState = .pausedDisk
                }
                if finalState == .pausedDisk { break }
                batch.processed += 1
                batch.position = item.position
                for w in item.warnings {
                    batch.failures.append(ArchiveFailureEntry(location: item.location, subject: Self.subject(of: item), reason: w, size: 0))
                }
                if batch.records.count >= Self.batchSize || Date().timeIntervalSince(lastCommit) >= Self.batchInterval {
                    try await commit(&batch, job: job)
                    lastCommit = Date()
                }
            }
        } catch let e as ArchiveSourceError {
            finalState = .failed
            finalError = e.userMessage
        } catch let e as MailError {
            if case .diskFull = e { finalState = .pausedDisk } else { finalState = .failed }
            finalError = e.userMessage
        } catch {
            finalState = .failed
            finalError = L10n.tr("导入中断：\(error.localizedDescription)")
        }
        do { try await commit(&batch, job: job) } catch {
            finalState = .failed
            finalError = L10n.tr("无法写入本机存储，已导入的邮件不受影响。请检查磁盘空间后继续。")
        }
        if finalState == .pausedDisk, finalError == nil {
            finalError = L10n.tr("磁盘空间不足，导入已暂停。请至少留出 500 MB 空间后继续。")
        }
        try? await store.setImportState(id, finalState, error: finalError, at: now())
        if let referenced = try? await store.referencedBlobs(accountID: job.accountID) {
            blobs.removeOrphans(account: job.accountID, keeping: referenced)
        }
        await announce(id)
        emit(.messagesChanged(job.accountID))
    }

    private func commit(_ batch: inout ArchiveBatch, job: ArchiveJob) async throws {
        guard !batch.isEmpty else { return }
        let b = batch
        batch = ArchiveBatch()
        _ = try await store.commitArchiveBatch(b, importID: job.id, accountID: job.accountID)
        await announce(job.id)
        if !b.records.isEmpty { emit(.messagesChanged(job.accountID)) }
    }

    private enum Outcome {
        case record(ArchiveRecord)
        case failure(ArchiveFailureEntry)
        case nonMail
        case noSpace
    }

    /// Parses one item and stores its original. Runs on the importer, never on `MailStore`.
    private func process(_ item: ImportItem, job: ArchiveJob, written: inout Int64) -> Outcome {
        switch item.content {
        case .nonMail:
            return .nonMail
        case .failure(let reason, let subject, let size):
            return .failure(ArchiveFailureEntry(location: item.location, subject: subject, reason: reason, size: size))
        case .mail(let raw):
            guard raw.count <= archiveMaxMessageBytes else {
                return .failure(ArchiveFailureEntry(location: item.location, subject: "", reason: .tooLarge, size: raw.count))
            }
            guard var record = Self.record(from: raw, item: item, options: job.options, importedAt: now()) else {
                return .failure(ArchiveFailureEntry(location: item.location, subject: Self.subject(of: item), reason: .unreadable, size: raw.count))
            }
            do {
                let w = try blobs.write(raw, account: job.accountID)
                record.blob = w.blob
                written += w.written
            } catch {
                if availableBytes() < Self.minimumFreeBytes { return .noSpace }
                return .failure(ArchiveFailureEntry(location: item.location, subject: record.subject, reason: .writeFailed, size: raw.count))
            }
            return .record(record)
        }
    }

    /// Builds the stored form of one message (contracts/import-formats.md §4). Nil when it has no mail headers at all.
    static func record(from raw: [UInt8], item: ImportItem, options: ArchiveImportOptions, importedAt now: Date) -> ArchiveRecord? {
        let parsed = MIMEParser.parse(raw)
        let h = parsed.headers
        guard !h.subject.isEmpty || !h.fromAddress.isEmpty || h.date != nil || !(h.messageID ?? "").isEmpty || !h.to.isEmpty else {
            return nil
        }
        let resolved = ArchiveDedupe.resolveDate(header: h.date, fallbacks: item.fallbackDates.map { Optional($0) } + [ArchiveDedupe.receivedDate(raw)],
                                                 importedAt: now)
        let blob = ArchiveBlobStore.hash(raw)
        let key = ArchiveDedupe.key(messageID: h.messageID, fromAddress: h.fromAddress, date: h.date, subject: h.subject,
                                    text: parsed.bodyText, rawHash: blob)
        var path = options.flatten ? options.prefix : options.prefix + item.folderPath
        if path.isEmpty { path = [L10n.tr("导入的邮件")] }
        return ArchiveRecord(folderPath: path, dedupeKey: key, blob: blob, messageID: h.messageID, date: resolved.date,
                             dateUncertain: resolved.uncertain, fromName: h.fromName, fromAddress: h.fromAddress, to: h.to, cc: h.cc,
                             subject: h.subject, seen: item.seen ?? true, flagged: item.flagged, size: raw.count,
                             text: parsed.text, html: parsed.rawHTML, attachments: parsed.attachments.map(\.partInfo),
                             replyContext: h.replyContext, source: item.location)
    }

    static func subject(of item: ImportItem) -> String {
        guard case .mail(let raw) = item.content else { return "" }
        return String(MIMEParser.parseHeaders(Array(raw.prefix(64 * 1024))).subject.prefix(200))
    }
}
