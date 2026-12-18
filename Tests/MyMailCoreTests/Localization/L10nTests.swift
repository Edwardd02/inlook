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

    /// Every literal passed to `L10n.tr` in the sources has an entry in all three languages.
    @Test func everyInterfaceStringIsTranslated() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let sources = root.appendingPathComponent("Sources")
        var keys: [String: String] = [:]
        let files = FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" } ?? []
        #expect(files.count > 50)
        for file in files {
            for key in Self.literals(in: try String(contentsOf: file, encoding: .utf8)) { keys[key] = file.lastPathComponent }
        }
        #expect(keys.count > 400)
        for language in ["en", "ja", "zh-Hans"] {
            let table = sources.appendingPathComponent("MyMailCore/Resources/\(language).lproj/Localizable.strings")
            let entries = try #require(NSDictionary(contentsOf: table) as? [String: String])
            let missing = keys.keys.filter { entries[$0] == nil }.sorted()
            #expect(missing.isEmpty, "\(language) is missing \(missing.prefix(10).map { "\($0) (\(keys[$0]!))" })")
        }
    }

    /// The keys `L10n.tr("…")` produces: interpolations become {0}, {1}, …
    static func literals(in source: String) -> [String] {
        var out: [String] = []
        let chars = Array(source)
        let token = Array("L10n.tr(\"")
        var i = 0
        while i + token.count <= chars.count {
            guard Array(chars[i..<(i + token.count)]) == token else { i += 1; continue }
            var k = i + token.count
            var key = ""
            var index = 0
            while k < chars.count, chars[k] != "\"" {
                if chars[k] == "\\", k + 1 < chars.count {
                    let next = chars[k + 1]
                    if next == "(" {
                        var depth = 1
                        k += 2
                        while k < chars.count, depth > 0 {
                            if chars[k] == "(" { depth += 1 } else if chars[k] == ")" { depth -= 1 }
                            k += 1
                        }
                        key += "{\(index)}"
                        index += 1
                        continue
                    }
                    key += next == "n" ? "\n" : String(next)
                    k += 2
                    continue
                }
                key.append(chars[k])
                k += 1
            }
            out.append(key)
            i = k + 1
        }
        return out
    }
}
