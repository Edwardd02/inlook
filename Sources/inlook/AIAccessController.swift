import AppKit
import Foundation
import Observation
import MyMailCore

/// AI access from the app's side (spec 008): runs the local socket for `inlook-mcp`, holds what the
/// “AI 访问” settings page and the AI activity log show, and performs undo for the user.
@MainActor @Observable
final class AIAccessController {
    var settings = AIAccessSettings()
    var recent: [AIRecentAccess] = []
    var activity: [AIActivityBatch] = []
    var newActivity = 0
    /// Requests to move several messages, waiting for the user (spec 010 FR-1017).
    var proposals: [AIJunkProposal] = []
    private(set) var confirmsBatches = true
    var draftClients: [UUID: String] = [:]
    /// Why the socket could not be opened (for example, another copy of inlook already uses it).
    var listenError: String?
    var error: String?
    var undoing = Set<Int64>()
    var undoFailures: [Int64: String] = [:]

    private var announced: Int64 = 0
    private var service: MailService?
    private var aiService: AIService?
    private var server: MCPSocketServer?
    private var reloadTask: Task<Void, Never>?

    func start(service: MailService) async {
        guard self.service == nil else { return }
        self.service = service
        let ai = AIService(mail: service)
        aiService = ai
        await service.pruneAIRecords()
        let server = MCPSocketServer(path: service.aiSocketPath, backend: ai)
        do {
            try server.start()
            self.server = server
        } catch {
            listenError = L10n.tr("无法开启 AI 连接：可能另一个 inlook 正在运行并占用了它。请只保留一个 inlook 后重新打开。")
        }
        await reload()
    }

    func stop() async {
        await server?.stop()
        server = nil
    }

    func activityChanged() {
        reloadTask?.cancel()
        reloadTask = Task {
            try? await Task.sleep(for: .milliseconds(150))
            if Task.isCancelled { return }
            await reload()
        }
    }

    func reload() async {
        guard let service else { return }
        settings = await service.aiAccessSettings()
        recent = await service.aiRecentAccess()
        activity = await service.aiActivity()
        newActivity = await service.aiNewActivityCount()
        draftClients = await service.aiDraftClients()
        confirmsBatches = service.aiConfirmsBatches
        let known = proposals.map(\.id).min() ?? 0
        proposals = await aiService?.junkProposals() ?? []
        // A new request: one Dock hint, no window and no focus change.
        if let newest = proposals.map(\.id).min(), newest < known, newest < announced {
            announced = newest
            if !NSApp.isActive { NSApp.requestUserAttention(.informationalRequest) }
        }
    }

    // MARK: Settings (contracts/ui.md「AI 访问」页)

    func update(enabled: Bool? = nil, canRead: Bool? = nil, canDraft: Bool? = nil, canMoveJunk: Bool? = nil) {
        guard let service else { return }
        var s = settings
        if let enabled { s.enabled = enabled }
        if let canRead { s.canRead = canRead }
        if let canDraft { s.canDraft = canDraft }
        if let canMoveJunk { s.canMoveJunk = canMoveJunk }
        if !s.canRead { s.canDraft = false; s.canMoveJunk = false }
        settings = s
        Task {
            do { try await service.setAIAccess(enabled: s.enabled, canRead: s.canRead, canDraft: s.canDraft, canMoveJunk: s.canMoveJunk) }
            catch { self.error = L10n.tr("无法保存 AI 访问设置，请检查本机存储后重试。") }
            await reload()
        }
    }

    func setAccount(_ id: String, open: Bool) {
        guard let service else { return }
        if open { settings.accounts.insert(id) } else { settings.accounts.remove(id) }
        Task {
            do { try await service.setAIAccount(id, open: open) }
            catch { self.error = L10n.tr("无法保存 AI 访问设置，请检查本机存储后重试。") }
            await reload()
        }
    }

    func clearRecords() {
        guard let service else { return }
        Task {
            do { try await service.clearAIRecords() }
            catch { self.error = L10n.tr("无法清除记录，请稍后重试。") }
            await reload()
        }
    }

    func markViewed() {
        guard let service else { return }
        newActivity = 0
        Task {
            await service.markAIActivityViewed()
            await reload()
        }
    }

    // MARK: Requests waiting for the user (spec 010 contracts/ui.md AI)

    func setConfirmsBatches(_ on: Bool) {
        service?.setAIConfirmsBatches(on)
        confirmsBatches = on
    }

    /// Moves the chosen messages; returns the recorded batch.
    func approve(_ id: Int64, messages: Set<Int64>) async -> Int64? {
        guard let aiService else { return nil }
        error = nil
        do {
            let result = try await aiService.approveJunk(id, messages: messages)
            await reload()
            markViewed() // the user just did this; it is not news
            if result.skipped > 0 { error = L10n.tr("有 \(result.skipped) 封没有移动：等待期间已置顶、移走或不再开放给 AI。") }
            return result.batch
        } catch let failure as AIToolFailure {
            error = L10n.tr("没有移动任何邮件：\(failure.message)")
        } catch {
            self.error = L10n.tr("没有移动任何邮件，请稍后重试。")
        }
        await reload()
        return nil
    }

    func decline(_ id: Int64) {
        error = nil
        Task { await aiService?.declineJunk(id); await reload() }
    }

    // MARK: Undo (contracts/ui.md AI 操作记录)

    func defaultRemovesRules(_ items: [Int64]) async -> Bool {
        await service?.aiDefaultRemovesRules(items) ?? false
    }

    func undo(_ items: [Int64], removeRules: Bool) async {
        guard let aiService, !items.isEmpty else { return }
        undoing.formUnion(items)
        for id in items { undoFailures[id] = nil }
        defer { undoing.subtract(items) }
        do {
            let result = try await aiService.undoJunk(items, removeRules: removeRules)
            if result.unrecoverable > 0 {
                error = L10n.tr("有 \(result.unrecoverable) 封邮件无法还原：服务器已删除。")
            }
        } catch {
            for id in items { undoFailures[id] = L10n.tr("撤销失败，请检查网络后重试。") }
        }
        await reload()
    }

    // MARK: Connecting (research R811)

    /// The helper inside the running app bundle.
    var helperPath: String {
        Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/inlook-mcp").path
    }

    var helperExists: Bool { FileManager.default.isExecutableFile(atPath: helperPath) }

    /// False when running from a build folder: rebuilding or moving inlook changes the path.
    var isInstalled: Bool {
        let path = Bundle.main.bundleURL.path
        return path.hasPrefix("/Applications/") || path.hasPrefix(NSHomeDirectory() + "/Applications/")
    }

    /// The `mcpServers` JSON most desktop clients accept.
    var configJSON: String {
        let path = helperPath.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        return "{\n  \"mcpServers\": {\n    \"inlook\": {\n      \"command\": \"\(path)\"\n    }\n  }\n}"
    }

    var claudeCodeCommand: String {
        "claude mcp add inlook -- \"\(helperPath)\""
    }

    func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
