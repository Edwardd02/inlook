import Foundation

/// Stable source keys with positional arguments, shared by SwiftUI and core error messages.
public struct LocalizedText: ExpressibleByStringLiteral, ExpressibleByStringInterpolation, Sendable {
    let key: String
    let arguments: [String]

    public init(stringLiteral value: String) {
        key = value
        arguments = []
    }

    public init(_ value: String) {
        key = value
        arguments = []
    }

    public init(stringInterpolation: StringInterpolation) {
        key = stringInterpolation.key
        arguments = stringInterpolation.arguments
    }

    public struct StringInterpolation: StringInterpolationProtocol {
        var key = ""
        var arguments: [String] = []
        public init(literalCapacity: Int, interpolationCount: Int) {
            arguments.reserveCapacity(interpolationCount)
        }
        public mutating func appendLiteral(_ literal: String) { key += literal }
        public mutating func appendInterpolation<T>(_ value: T) {
            key += "{\(arguments.count)}"
            arguments.append(String(describing: value))
        }
    }
}

public enum L10n {
    public static let supportedLanguages = ["zh-Hans", "en", "ja"]
    public static let preferenceKey = "interfaceLanguage"

    // Resolve once per launch so cached core status and native menus use the same language.
    public static let languageCode = resolve(
        preference: ProcessInfo.processInfo.environment["INLOOK_LANGUAGE"]
            ?? UserDefaults.standard.string(forKey: preferenceKey),
        preferredLanguages: Locale.preferredLanguages
    )
    public static let locale = Locale(identifier: languageCode)

    public static func resolve(preference: String?, preferredLanguages: [String]) -> String {
        if let preference, supportedLanguages.contains(preference) { return preference }
        for code in preferredLanguages {
            let code = code.lowercased().replacingOccurrences(of: "_", with: "-")
            if code == "ja" || code.hasPrefix("ja-") { return "ja" }
            if code == "en" || code.hasPrefix("en-") { return "en" }
            if code == "zh" || code.hasPrefix("zh-") { return "zh-Hans" }
        }
        return "en"
    }

    public static func tr(_ text: LocalizedText) -> String {
        render(text, language: languageCode)
    }

    public static func render(_ text: LocalizedText, language: String) -> String {
        format(template(text.key, language: language), arguments: text.arguments)
    }

    static func template(_ key: String, language: String) -> String {
        guard let path = Bundle.module.path(forResource: language, ofType: "lproj"),
              let bundle = Bundle(path: path) else { return key }
        return bundle.localizedString(forKey: key, value: key, table: "Localizable")
    }

    static func format(_ template: String, arguments: [String]) -> String {
        // Replace only template tokens. User-supplied braces never become another argument.
        let pattern = try! NSRegularExpression(pattern: #"\{([0-9]+)\}"#)
        let source = template as NSString
        var result = template
        for match in pattern.matches(in: template, range: NSRange(location: 0, length: source.length)).reversed() {
            guard let index = Int(source.substring(with: match.range(at: 1))),
                  arguments.indices.contains(index),
                  let range = Range(match.range, in: result) else { continue }
            result.replaceSubrange(range, with: arguments[index])
        }
        return result
    }

    /// Changes only this app's language preferences. The next launch also updates AppKit menus.
    public static func selectLanguage(_ code: String, defaults: UserDefaults = .standard) {
        guard code == "system" || supportedLanguages.contains(code) else { return }
        defaults.set(code, forKey: preferenceKey)
        if code == "system" {
            defaults.removeObject(forKey: "AppleLanguages")
        } else {
            defaults.set([code], forKey: "AppleLanguages")
        }
    }
}
