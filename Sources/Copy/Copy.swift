import Foundation

/// A shipped display language: every catalog translates every entry into it. English is the source language and comes
/// first; the rest follow their codes, which is also their order in Settings. Command names, settings keys, and JSON keys
/// are never translated.
public enum Language: String, Codable, CaseIterable {
    case english = "en"
    case german = "de"
    case spanish = "es"
    case french = "fr"
    case japanese = "ja"
    case korean = "ko"
    case brazilianPortuguese = "pt-BR"
    case simplifiedChinese = "zh-Hans"
    case traditionalChinese = "zh-Hant"

    /// Selects this language's catalog values. Cached because `L` runs often.
    public var locale: Locale { Self.locales[self]! }
    private static let locales = Dictionary(uniqueKeysWithValues: allCases.map { ($0, Locale(identifier: $0.rawValue)) })

    /// The language's name in that language, as macOS gives it, with its region or script ("Português (Brasil)", two Chinese).
    public var endonym: String {
        let name = locale.localizedString(forIdentifier: rawValue) ?? rawValue
        return name.prefix(1).uppercased(with: locale) + name.dropFirst()
    }

    /// The language whose code matches without regard to case, so `zh-hans` and `ZH-Hans` both find `zh-Hans`.
    public static func matching(_ code: String) -> Language? {
        allCases.first { $0.rawValue.caseInsensitiveCompare(code) == .orderedSame }
    }
}

public enum Copy {
    private static let lock = NSLock()
    private static var _language: Language = Copy.initialLanguage()

    /// The language in use. Changes when the `language` setting is loaded.
    public static var language: Language {
        get { lock.lock(); defer { lock.unlock() }; return _language }
        set { lock.lock(); _language = newValue; lock.unlock() }
    }

    /// The first of macOS's preferred languages that LazySpace ships, matched the way macOS matches an app's localizations; otherwise English.
    public static func systemLanguage(preferred: [String] = Locale.preferredLanguages) -> Language {
        let codes = Language.allCases.map(\.rawValue)
        return Bundle.preferredLocalizations(from: codes, forPreferences: preferred).first.flatMap(Language.init(rawValue:)) ?? .english
    }

    /// Applies the `language` setting. `LAZYSPACE_LANGUAGE` overrides it. "system" stays English in tests.
    public static func apply(setting: String) {
        if let forced = environmentLanguage() { language = forced; return }
        if let explicit = Language.matching(setting) { language = explicit; return }
        language = initialLanguage()
    }

    /// Language at launch, before settings are read: `LAZYSPACE_LANGUAGE` if set. Tests run in English.
    static func initialLanguage() -> Language {
        if let forced = environmentLanguage() { return forced }
        if NSClassFromString("XCTestCase") != nil { return .english }
        return systemLanguage()
    }

    private static func environmentLanguage() -> Language? {
        ProcessInfo.processInfo.environment["LAZYSPACE_LANGUAGE"].flatMap(Language.matching)
    }
}

/// The System Settings pane that grants window control.
public enum AccessPane {
    public static var supportsAppSelection: Bool {
        if #available(macOS 27.3, *) { return true }
        return false
    }

    public static var appAccessHelp: String { L(.copyAppAccessHelp(name())) }

    public static func name() -> String {
        supportsAppSelection ? L(.copySystemAppProtectionOverride) : L(.copyDeviceControlAndDataAccess)
    }
}

/// macOS item names as shown in macOS 27.0, without quotes.
public enum MacItem {
    public static func moveSpace(right: Bool) -> String {
        right ? L(.copyMoveRightASpace) : L(.copyMoveLeftASpace)
    }

    /// "Switch to Desktop N"; N stays when the number is unknown.
    public static func switchToDesktop(_ desktop: Int?) -> String {
        let number = desktop.map(String.init) ?? "N"
        return L(.copySwitchToDesktop(number))
    }

    public static var stageManager: String { L(.copyStageManager) }

    /// The login item switch. LazySpace's own setting uses the same words.
    public static var openAtLogin: String { L(.copyOpenAtLogin) }

    /// The System Settings › General pane for login items.
    public static func loginItems() -> String { L(.copyLoginItemsExtensions) }

    /// The Mission Control option.
    public static var separateSpaces: String { L(.copySeparateSpaces) }

    /// The Privacy & Security pane LazySpace never asks for; an entry switched off there refuses input observation.
    public static var inputMonitoring: String { L(.copyInputMonitoring) }
}

extension Copy {
    /// Name of a numbered desktop, as Mission Control shows it.
    public static func desktop(_ number: Int) -> String {
        L(.copyDesktop(String(number)))
    }

    /// A range of numbers in this language's form ("1–9" in English; other languages may use another mark).
    public static func numberRange(_ first: String, _ last: String) -> String {
        L(.copyNumberRange(first, last))
    }

    /// Numbered desktops from `first` to `last`, as one name ("Desktop 1–9").
    public static func desktops(_ first: Int, _ last: Int) -> String {
        L(.copyDesktop(numberRange(String(first), String(last))))
    }

    /// Separator for sentences joined at run time: a space in English, nothing in Japanese.
    public static var sentenceSeparator: String { L(.copySentenceSeparator) }

    /// Separator for the items of a list, such as app names.
    public static var listSeparator: String { L(.copyListSeparator) }

    /// Separator for clauses of one sentence.
    public static var clauseSeparator: String { L(.copyClauseSeparator) }
}

/// The current language's text for a catalog entry: `L(.menuArrangeNow)`.
public func L(_ resource: LocalizedStringResource) -> String {
    L(resource, in: Copy.language)
}

/// The text in an explicit language. The locale is always set: without it, plural rules would follow macOS's language.
public func L(_ resource: LocalizedStringResource, in language: Language) -> String {
    var resource = resource
    resource.locale = language.locale
    return String(localized: resource)
}
