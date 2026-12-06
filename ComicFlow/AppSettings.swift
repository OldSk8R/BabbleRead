//
//  AppSettings.swift
//  ComicFlow
//

import Foundation

/// Schlüssel und Standardwerte der Benutzereinstellungen (`@AppStorage`).
///
/// Bewusst schlank gehalten: Jede Einstellung muss einen echten Mehrwert haben.
nonisolated enum AppSettings {

    enum Key {
        static let translationEnabled = "translationEnabled"
        static let targetLanguage = "translationTargetLanguage"
        static let detectBubbles = "detectBubbles"
        static let autoRecognizeText = "autoRecognizeText"
        static let markerStyle = "markerStyle"
        static let librarySortOrder = "librarySortOrder"
        static let libraryGroupedBySeries = "libraryGroupedBySeries"
    }

    static let translationEnabledDefault = true
    static let detectBubblesDefault = true
    static let autoRecognizeTextDefault = true
    static let markerStyleDefault = MarkerStyle.subtle

    /// Gerätesprache, falls es nicht Englisch ist (Comics sind meist englisch) –
    /// sonst Deutsch.
    static var targetLanguageDefault: String {
        let deviceLanguage = Locale.current.language.languageCode?.identifier ?? "de"
        return deviceLanguage == "en" ? "de" : deviceLanguage
    }

    /// Häufig genutzte Zielsprachen – erscheinen oben in der Auswahl.
    static let commonLanguages = ["de", "en", "fr", "it", "es", "ja"]
}

/// Darstellung der dezenten Markierung erkannter Texte
nonisolated enum MarkerStyle: String, CaseIterable, Identifiable, Sendable {
    case off
    case subtle
    case prominent

    var id: String { rawValue }

    var title: String {
        switch self {
        case .off: "Aus"
        case .subtle: "Dezent"
        case .prominent: "Deutlich"
        }
    }
}
