import Foundation
import Testing
@testable import inlook

@Suite("旧软件包 ID 的设置迁移")
struct LegacySettingsTests {
    private func fresh() -> (UserDefaults, String, () -> Void) {
        let tag = UUID().uuidString
        let newName = "test.inlook.new.\(tag)", oldName = "test.inlook.old.\(tag)"
        let defaults = UserDefaults(suiteName: newName)!
        return (defaults, oldName, {
            defaults.removePersistentDomain(forName: newName)
            defaults.removePersistentDomain(forName: oldName)
        })
    }

    @Test func copiesOldSettingsOnce() {
        let (defaults, old, cleanup) = fresh()
        defer { cleanup() }
        defaults.setPersistentDomain(["NSWindow Frame main": "1 2 3 4", "blockRemoteImages": true], forName: old)
        defaults.set(false, forKey: "blockRemoteImages")  // 新位置已有的值不覆盖

        LegacySettings.migrate(defaults, from: old)
        #expect(defaults.string(forKey: "NSWindow Frame main") == "1 2 3 4")
        #expect(defaults.bool(forKey: "blockRemoteImages") == false)

        // 只搬一次：之后旧位置的变化不再带过来
        defaults.setPersistentDomain(["late": 1], forName: old)
        LegacySettings.migrate(defaults, from: old)
        #expect(defaults.object(forKey: "late") == nil)
    }

    @Test func nothingToCopy() {
        let (defaults, old, cleanup) = fresh()
        defer { cleanup() }
        LegacySettings.migrate(defaults, from: old)
        #expect(defaults.bool(forKey: "migratedFromLocalMymailApp"))
    }
}
