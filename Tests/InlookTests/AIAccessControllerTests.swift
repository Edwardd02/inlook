import Foundation
import Testing
import MyMailCore
@testable import inlook

@Suite("AI 访问设置页")
@MainActor
struct AIAccessControllerTests {
    @Test func connectionSnippetsPointAtTheHelper() throws {
        let c = AIAccessController()
        #expect(c.helperPath.hasSuffix("/Contents/MacOS/inlook-mcp"))
        let json = try JSONSerialization.jsonObject(with: Data(c.configJSON.utf8)) as? [String: Any]
        let servers = json?["mcpServers"] as? [String: Any]
        let inlook = servers?["inlook"] as? [String: Any]
        #expect(inlook?["command"] as? String == c.helperPath)
        #expect(c.claudeCodeCommand == "claude mcp add inlook -- \"\(c.helperPath)\"")
    }

    @Test func turningReadingOffTurnsOffWrites() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("inlook-ai-\(UUID().uuidString)")
        let service = try MailService(directory: dir, cacheDirectory: dir.appendingPathComponent("Cache"))
        let c = AIAccessController()
        await c.start(service: service)
        c.update(enabled: true, canDraft: true, canMoveJunk: true)
        #expect(c.settings.effectiveCanDraft && c.settings.effectiveCanMoveJunk)
        c.update(canRead: false)
        #expect(!c.settings.canDraft && !c.settings.canMoveJunk)
        try await Task.sleep(for: .milliseconds(200))
        let saved = await service.aiAccessSettings()
        #expect(saved.enabled && !saved.canRead && !saved.canDraft && !saved.canMoveJunk)
        await c.stop()
    }
}
