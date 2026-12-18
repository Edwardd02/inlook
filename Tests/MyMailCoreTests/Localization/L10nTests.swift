import Foundation
import Testing
@testable import MyMailCore

@Suite("界面语言")
struct L10nTests {
    @Test(arguments: [
        ("ja-JP", "ja"),
        ("en-US", "en"),
        ("zh-Hant-TW", "zh-Hans"),
    ])
    func followsSupportedSystemLanguages(system: String, expected: String) {
        #expect(L10n.resolve(preference: "system", preferredLanguages: [system]) == expected)
    }

    @Test func savedLanguageOverridesSystem() {
        #expect(L10n.resolve(preference: "ja", preferredLanguages: ["en-US"]) == "ja")
        #expect(L10n.resolve(preference: "en", preferredLanguages: ["zh-CN"]) == "en")
    }

    @Test func unsupportedSystemLanguageFallsBackToEnglish() {
        #expect(L10n.resolve(preference: nil, preferredLanguages: ["fr-FR"]) == "en")
    }

    @Test func translatesRepresentativeInterfaceText() {
        #expect(L10n.render("全部收件箱", language: "zh-Hans") == "全部收件箱")
        #expect(L10n.render("全部收件箱", language: "en") == "All Inboxes")
        #expect(L10n.render("全部收件箱", language: "ja") == "すべての受信トレイ")
        #expect(L10n.render("写邮件", language: "en") == "New Message")
        #expect(L10n.render("通用", language: "ja") == "一般")
    }

    @Test func interpolationKeepsArgumentOrder() {
        let text: LocalizedText = "将 \(3) 封邮件标为已读，网页版和手机上也会同步。"
        #expect(L10n.render(text, language: "en") == "Mark 3 messages as read. This also updates webmail and other devices.")
        #expect(L10n.render(text, language: "ja") == "3件のメールを既読にします。Webメールや他の端末にも反映されます。")
    }

    @Test func userTextCannotInjectAnotherPlaceholder() {
        let text: LocalizedText = "无法读取“\("{1} résumé.pdf")”，请移除或重新选择"
        #expect(L10n.render(text, language: "en") == "Cannot read “{1} résumé.pdf”. Remove it or select it again.")
    }

    @Test func selectingLanguageChangesOnlyAppPreferences() {
        let name = "L10nTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }

        L10n.selectLanguage("ja", defaults: defaults)
        #expect(defaults.string(forKey: L10n.preferenceKey) == "ja")
        #expect(defaults.stringArray(forKey: "AppleLanguages") == ["ja"])

        L10n.selectLanguage("system", defaults: defaults)
        #expect(defaults.string(forKey: L10n.preferenceKey) == "system")
        #expect(defaults.persistentDomain(forName: name)?["AppleLanguages"] == nil)
    }
}
