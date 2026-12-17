import Foundation

/// 软件包 ID 从 local.mymail.app 改成了 local.inlook.app，偏好设置随之换了存放位置。
/// 首次以新 ID 启动时，把旧位置里的设置（窗口大小、分栏宽度、设置页选项等）搬过来一次。
enum LegacySettings {
    static let oldDomain = "local.mymail.app"
    private static let migratedKey = "migratedFromLocalMymailApp"

    /// 必须在窗口建立之前调用，窗口位置才能沿用
    static func migrate(_ defaults: UserDefaults = .standard, from oldDomain: String = oldDomain) {
        guard defaults.object(forKey: migratedKey) == nil else { return }
        defaults.set(true, forKey: migratedKey)
        guard Bundle.main.bundleIdentifier != oldDomain,
              let old = defaults.persistentDomain(forName: oldDomain) else { return }
        for (key, value) in old where defaults.object(forKey: key) == nil {
            defaults.set(value, forKey: key)
        }
    }
}
