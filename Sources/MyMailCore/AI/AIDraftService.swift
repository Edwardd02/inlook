import Foundation

/// Drafts written by AI (spec 008 User Story 3, FR-814～FR-817). Drafts go into inlook's local drafts only;
/// sending stays a click by the user. The AI can change only its own drafts the user has not opened.
public actor AIDraftService {
    let mail: MailService

    init(mail: MailService) {
        self.mail = mail
    }

    private static let keys: Set<String> = ["kind", "account", "source_id", "to", "cc", "bcc", "subject", "body"]

    func create(_ args: ToolArguments, policy: AIAccessPolicy, client: MCPClient) async throws -> JSONValue {
        try args.allow(Self.keys)
        guard let kindText = try args.string("kind") else { throw MCPError.invalidParams(L10n.tr("缺少 kind")) }
        let kind: ComposeKind
        switch kindText {
        case "new": kind = .new
        case "reply": kind = .reply
        case "reply_all": kind = .replyAll
        case "forward": kind = .forward
        default: throw MCPError.invalidParams(L10n.tr("kind 只能是 new、reply、reply_all 或 forward"))
        }
        let body = try Self.body(args, required: true) ?? ""
        let accounts = await mail.accounts()
        var draft: ComposeDraft
        if kind == .new {
            guard let accountID = try args.string("account") else { throw MCPError.invalidParams(L10n.tr("新邮件需要 account")) }
            try policy.requireAccount(accountID, what: .account)
            guard let account = accounts.first(where: { $0.id == accountID }) else { throw AIAccessPolicy.notFound(.account) }
            if account.isArchive { throw AIToolFailure(.unsupported, L10n.tr("存档账号不能发信")) }
            guard account.canSend else { throw AIToolFailure(.unsupported, L10n.tr("此账号无法发信，不能为它起草邮件")) }
            draft = try await mail.compose(kind: .new, accountID: accountID)
        } else {
            guard let sourceID = try args.int("source_id") else { throw MCPError.invalidParams(L10n.tr("回复或转发需要 source_id")) }
            guard let source = try? await mail.store.message(id: sourceID), policy.allows(account: source.summary.accountID) else {
                throw AIAccessPolicy.notFound()
            }
            var accountID = source.summary.accountID
            if source.summary.folderRole == .archive {
                // Archive mail is answered from a mail account the AI may use (spec 009 contracts/ai-access.md).
                let senders = accounts.filter { !$0.isArchive && $0.canSend && policy.allows(account: $0.id) }
                if let requested = try args.string("account") {
                    if accounts.first(where: { $0.id == requested })?.isArchive == true {
                        throw AIToolFailure(.unsupported, L10n.tr("存档账号不能发信"))
                    }
                    guard let chosen = senders.first(where: { $0.id == requested }) else { throw AIAccessPolicy.notFound(.account) }
                    accountID = chosen.id
                } else {
                    guard let first = senders.first else {
                        throw AIToolFailure(.unsupported, L10n.tr("存档不能发信，请先开放一个可以发信的账号"))
                    }
                    accountID = first.id
                }
            } else {
                if let requested = try args.string("account"), requested != accountID {
                    throw MCPError.invalidParams(L10n.tr("回复和转发使用原邮件所在的账号，请不要指定其他 account"))
                }
                guard accounts.first(where: { $0.id == accountID })?.canSend == true else {
                    throw AIToolFailure(.unsupported, L10n.tr("原邮件所在的账号无法发信，不能起草回复或转发"))
                }
            }
            do { draft = try await mail.compose(kind: kind, accountID: accountID, sourceID: sourceID) }
            catch MailError.messageNotFound { throw AIAccessPolicy.notFound() }
        }
        try Self.apply(args, to: &draft)
        // inlook appended the quote and signature; the AI's text goes above them.
        draft.body = body + draft.body
        if kind == .new {
            guard !draft.to.isEmpty else { throw MCPError.invalidParams(L10n.tr("新邮件至少需要一个收件人 to")) }
            guard !draft.subject.trimmingCharacters(in: .whitespaces).isEmpty else { throw MCPError.invalidParams(L10n.tr("新邮件需要 subject")) }
        }
        draft.updatedAt = mail.env.now()
        try await save(draft)
        try await mail.store.markAIDraft(draft.id, client: client.name)
        try await record(draft, state: .created, client: client)
        return ["draft_id": .string(draft.id.uuidString), "state": "created", "account": .string(draft.accountID),
                "subject": .string(draft.subject),
                "note": .string(L10n.tr("草稿已存入 inlook，由用户检查后自行发送。"))]
    }

    func update(_ args: ToolArguments, policy: AIAccessPolicy, client: MCPClient) async throws -> JSONValue {
        try args.allow(["draft_id", "to", "cc", "bcc", "subject", "body"])
        guard let text = try args.string("draft_id") else { throw MCPError.invalidParams(L10n.tr("缺少 draft_id")) }
        guard let id = UUID(uuidString: text) else { throw AIAccessPolicy.notFound(.draft) }
        // Only drafts this AI access created; the user's own drafts do not exist for the AI (FR-816).
        guard let mark = try await mail.store.aiDraftMark(id), var draft = try await mail.draft(id: id) else {
            throw AIAccessPolicy.notFound(.draft)
        }
        try policy.requireAccount(draft.accountID, what: .draft)
        guard mark.editable, draft.submissionState == .editable else {
            throw AIToolFailure(.draftLocked, L10n.tr("用户已打开或编辑这份草稿，AI 不能再修改它。"))
        }
        try Self.apply(args, to: &draft)
        if let body = try Self.body(args, required: false) {
            let suffix = Self.automaticSuffix(draft)
            draft.body = draft.body.hasSuffix(suffix) ? body + suffix : body
        }
        draft.revision += 1
        draft.updatedAt = mail.env.now()
        // The user may have opened it meanwhile.
        guard try await mail.store.aiDraftMark(id)?.editable == true else {
            throw AIToolFailure(.draftLocked, L10n.tr("用户已打开或编辑这份草稿，AI 不能再修改它。"))
        }
        try await save(draft)
        try await record(draft, state: .updated, client: client)
        return ["draft_id": .string(id.uuidString), "state": "updated", "subject": .string(draft.subject)]
    }

    /// The signature and quote inlook added (ComposeDraft.applySignature), kept below the AI's text.
    static func automaticSuffix(_ draft: ComposeDraft) -> String {
        guard let signature = draft.automaticSignature, let tail = draft.signatureTail else { return "" }
        return signature.isEmpty ? tail : "\n\n" + signature + tail
    }

    private static func body(_ args: ToolArguments, required: Bool) throws -> String? {
        guard let body = try args.string("body") else {
            if required { throw MCPError.invalidParams(L10n.tr("缺少 body")) }
            return nil
        }
        guard body.count <= AIService.maxBody else { throw MCPError.invalidParams(L10n.tr("正文不能超过 100000 个字符")) }
        return body
    }

    private static func apply(_ args: ToolArguments, to draft: inout ComposeDraft) throws {
        for (key, label) in [("to", L10n.tr("收件人")), ("cc", L10n.tr("抄送")), ("bcc", L10n.tr("密送"))] {
            guard let list = try args.strings(key) else { continue }
            let joined = list.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: ", ")
            guard Mailbox.list(joined) != nil else { throw MCPError.invalidParams(L10n.tr("\(label)地址格式不正确：\(joined)")) }
            switch key {
            case "to": draft.to = joined
            case "cc": draft.cc = joined
            default: draft.bcc = joined
            }
        }
        if let subject = try args.string("subject") {
            guard Mailbox.safeHeader(subject) else { throw MCPError.invalidParams(L10n.tr("主题不能包含换行或控制字符")) }
            draft.subject = subject
        }
    }

    private func save(_ draft: ComposeDraft) async throws {
        do { try await mail.saveDraft(draft) }
        catch { throw AIToolFailure(.unavailable, L10n.tr("无法保存草稿，请稍后重试。")) }
    }

    private func record(_ draft: ComposeDraft, state: AIItemState, client: MCPClient) async throws {
        let store = mail.store
        let now = mail.env.now()
        let batch = try await store.insertAIBatch(.draft, client: client.name, at: now)
        try await store.insertAIDraftItem(batch: batch, draft: draft, state: state, at: now)
        mail.emit(.draftsChanged)
        mail.emit(.aiActivityChanged)
    }
}
