import Foundation

enum AppLanguage {
    static let preferenceKey = "app.language"
    static let defaultCode = "zh-Hans"

    static var selectedCode: String {
        UserDefaults.standard.string(forKey: preferenceKey) ?? defaultCode
    }

    static var availableCodes: [String] {
        Bundle.main.localizations.filter { $0 != "Base" }.sorted()
    }

    static func name(for code: String) -> String {
        Locale(identifier: code).localizedString(forIdentifier: code) ?? code
    }

    static func text(_ key: String, _ arguments: CVarArg...) -> String {
        let code = selectedCode
        let bundle = resources(for: code) ?? resources(for: defaultCode)
        let fallback = resources(for: defaultCode)?.localizedString(forKey: key, value: key, table: "AppText") ?? key
        let format = bundle?.localizedString(forKey: key, value: fallback, table: "AppText") ?? fallback
        let countPositions = arguments.enumerated().compactMap { index, value in
            (value as? String) == "1" ? String(index + 1) : nil
        }
        let variant = key + ".one." + countPositions.joined(separator: ".")
        let copy = countPositions.isEmpty ? format
            : bundle?.localizedString(forKey: variant, value: format, table: "AppText") ?? format
        guard !arguments.isEmpty else { return format }
        return String(format: copy, locale: Locale(identifier: code), arguments: arguments)
    }

    static func lookReminder(failed: Int, loadFailed: Int, unfinished: Int) -> String {
        var parts = [String]()
        if failed > 0 { parts.append(text("up.left.recognition", String(failed))) }
        if loadFailed > 0 { parts.append(text("up.left.load", String(loadFailed))) }
        if unfinished > 0 { parts.append(text("up.left.unfinished", String(unfinished))) }
        return parts.isEmpty ? "" : text("up.left", parts.joined(separator: text("，")))
    }

    static func garmentTitle(color: String?, style: String?) -> String {
        let parts = [color, style].compactMap { $0 }.filter { !$0.isEmpty }.map { text($0) }
        return parts.joined(separator: text("garment.title.separator"))
    }

    private static func resources(for code: String) -> Bundle? {
        guard let path = Bundle.main.path(forResource: code, ofType: "lproj") else { return nil }
        return Bundle(path: path)
    }
}
