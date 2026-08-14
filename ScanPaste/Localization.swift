import Foundation

enum L10n {
    static func string(_ key: String) -> String {
        Bundle.main.localizedString(forKey: key, value: nil, table: nil)
    }

    static func format(_ key: String, _ arguments: CVarArg...) -> String {
        String(format: string(key), locale: .current, arguments: arguments)
    }

    static func requestCount(_ count: Int) -> String {
        let format = String(localized: "menu.request_count")
        return String.localizedStringWithFormat(format, count)
    }

    static func webString(_ key: String, acceptLanguage: String?) -> String {
        webBundle(acceptLanguage: acceptLanguage)
            .localizedString(forKey: key, value: nil, table: nil)
    }

    static func webLanguageTag(acceptLanguage: String?) -> String {
        preferredWebLocalization(acceptLanguage: acceptLanguage) == "zh-Hans" ? "zh-CN" : "en"
    }

    private static func webBundle(acceptLanguage: String?) -> Bundle {
        let localization = preferredWebLocalization(acceptLanguage: acceptLanguage)
        guard let path = Bundle.main.path(forResource: localization, ofType: "lproj"),
              let bundle = Bundle(path: path) else {
            return .main
        }
        return bundle
    }

    private static func preferredWebLocalization(acceptLanguage: String?) -> String {
        guard let acceptLanguage else { return "en" }

        for preference in acceptLanguage.split(separator: ",") {
            let language = preference
                .split(separator: ";", maxSplits: 1)[0]
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            if language == "zh" ||
                language.hasPrefix("zh-hans") ||
                language.hasPrefix("zh-cn") ||
                language.hasPrefix("zh-sg") {
                return "zh-Hans"
            }
            if language == "en" || language.hasPrefix("en-") { return "en" }
        }
        return "en"
    }
}
