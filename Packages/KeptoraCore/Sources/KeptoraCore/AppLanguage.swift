import Foundation

public enum AppLanguage: String, CaseIterable, Identifiable, Sendable {
    case system = "system"
    case english = "en"
    case turkish = "tr"
    case german = "de"
    case french = "fr"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .system: return L10n.tr("System Default")
        case .english: return "English"
        case .turkish: return "Türkçe"
        case .german: return "Deutsch"
        case .french: return "Français"
        }
    }

    public var locale: Locale? {
        switch self {
        case .system: return nil
        case .english: return Locale(identifier: "en")
        case .turkish: return Locale(identifier: "tr")
        case .german: return Locale(identifier: "de")
        case .french: return Locale(identifier: "fr")
        }
    }
}

public enum L10n {
    public static var currentLanguage: AppLanguage {
        let raw = UserDefaults.standard.string(forKey: AppStorageKeys.appLanguage) ?? AppLanguage.system.rawValue
        return AppLanguage(rawValue: raw) ?? .system
    }

    public static var currentLocale: Locale {
        currentLanguage.locale ?? .current
    }

    #if canImport(Darwin)
    public static func tr(_ key: String.LocalizationValue, bundle: Bundle? = nil, comment: StaticString? = nil) -> String {
        String(localized: key, bundle: localizedBundle(in: bundle ?? .main), locale: currentLocale, comment: comment)
    }

    public static func format(_ formatKey: String.LocalizationValue, _ arguments: CVarArg...) -> String {
        let template = tr(formatKey)
        return String(format: template, locale: currentLocale, arguments: arguments)
    }
    #else
    public static func tr(_ key: String, bundle: Bundle? = nil, comment _: StaticString? = nil) -> String {
        localizedBundle(in: bundle ?? .main).localizedString(forKey: key, value: key, table: nil)
    }

    public static func format(_ formatKey: String, _ arguments: CVarArg...) -> String {
        let template = tr(formatKey)
        return String(format: template, locale: currentLocale, arguments: arguments)
    }
    #endif

    // Locale formats numbers/plurals; it does not override the bundle's preferred
    // localization. Resolve the user's explicit app language before string lookup.
    private static func localizedBundle(in bundle: Bundle) -> Bundle {
        let language = currentLanguage
        guard language != .system, let path = bundle.path(forResource: language.rawValue, ofType: "lproj"),
              let localized = Bundle(path: path) else { return bundle }
        return localized
    }

    /// For keys with plural variations ("1 item" / "2 items"). `format` resolves the template without
    /// the count, so the catalog's plural rules never apply; this looks the key up as a plural format.
    public static func plural(_ key: String, _ count: Int, bundle: Bundle? = nil) -> String {
        let template = localizedBundle(in: bundle ?? .main).localizedString(forKey: key, value: nil, table: nil)
        return String(format: template, locale: currentLocale, count)
    }
}
