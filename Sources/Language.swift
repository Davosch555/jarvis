import Foundation

/// The interface language: German when the Mac's first preferred language is German, English otherwise.
enum Language {
    static let isGerman: Bool = Locale.preferredLanguages.first?.lowercased().hasPrefix("de") ?? false
}

/// Every user-facing text goes through here: the German wording first, then the English one.
func L(_ de: String, _ en: String) -> String {
    Language.isGerman ? de : en
}
