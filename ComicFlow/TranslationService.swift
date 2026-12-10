//
//  TranslationService.swift
//  BabbleRead
//

import Foundation
import Observation
import Translation

/// Übersetzt Textregionen eines Comics und verwaltet, welche Übersetzungen
/// gerade eingeblendet sind. Eine Instanz pro geöffnetem Comic.
///
/// - Sind die Sprachpakete installiert, wird direkt und ohne System-UI
///   übersetzt (`TranslationSession(installedSource:target:)`).
/// - Fehlen sie, wird `downloadConfiguration` gesetzt. Der Reader reicht
///   sie an `.translationTask` weiter; das System fragt dann nach dem
///   Download und ruft `processPendingRequests(using:)` auf.
@Observable
final class TranslationService {

    enum RegionState: Equatable {
        case loading
        case translated(String)
        case failed(String)
    }

    /// Zustand je Region-ID (nur für die aktuelle Zielsprache)
    private(set) var states: [String: RegionState] = [:]

    /// Regionen, deren Übersetzung gerade eingeblendet ist
    private(set) var visibleRegionIDs: Set<String> = []

    /// Im Hintergrund berechnete Platzierung je Region-ID
    private(set) var layouts: [String: TranslationLayout] = [:]

    /// „Seite übersetzen“ ist aktiv – bleibt beim Blättern aktiv
    private(set) var isPageModeActive = false

    /// Für `.translationTask`, wenn Sprachpakete heruntergeladen werden müssen
    var downloadConfiguration: TranslationSession.Configuration?

    private(set) var targetLanguage: String

    @ObservationIgnored private let comicID: UUID
    @ObservationIgnored private var cache: TranslationCache
    @ObservationIgnored private var sessions: [String: TranslationSession] = [:]
    @ObservationIgnored private var pendingRequests: [(region: TextRegion, pageKey: String)] = []
    @ObservationIgnored private var pageTask: Task<Void, Never>?
    @ObservationIgnored private var pageAspectRatios: [String: CGFloat] = [:]

    init(comicID: UUID, targetLanguage: String) {
        self.comicID = comicID
        self.targetLanguage = targetLanguage
        self.cache = TranslationCache(comicID: comicID, targetLanguage: targetLanguage)
    }

    var hasVisibleTranslations: Bool {
        !visibleRegionIDs.isEmpty
    }

    func isVisible(_ region: TextRegion) -> Bool {
        visibleRegionIDs.contains(region.id)
    }

    func state(for region: TextRegion) -> RegionState? {
        states[region.id]
    }

    func layout(for region: TextRegion) -> TranslationLayout? {
        layouts[region.id]
    }

    // MARK: - Benutzeraktionen

    /// Einzelne Region ein- bzw. ausblenden (Antippen)
    func toggle(_ region: TextRegion, pageKey: String, pageAspectRatio: CGFloat) {
        pageAspectRatios[pageKey] = pageAspectRatio

        if visibleRegionIDs.contains(region.id) {
            visibleRegionIDs.remove(region.id)
            return
        }

        visibleRegionIDs.insert(region.id)

        // Fehlgeschlagene Übersetzungen beim erneuten Antippen wiederholen
        if case .failed = states[region.id] {
            states[region.id] = nil
        }

        translate([region], pageKey: pageKey, cancellable: false)
    }

    /// Alle Regionen einer Seite übersetzen und einblenden
    func showPage(_ regions: [TextRegion], pageKey: String, pageAspectRatio: CGFloat) {
        pageAspectRatios[pageKey] = pageAspectRatio
        isPageModeActive = true
        visibleRegionIDs.formUnion(regions.map(\.id))
        translate(regions, pageKey: pageKey, cancellable: true)
    }

    /// Seitenmodus vormerken, bevor die Seite analysiert ist
    func activatePageMode() {
        isPageModeActive = true
    }

    /// Ein Schritt zurück zum Original
    func hideAll() {
        isPageModeActive = false
        visibleRegionIDs.removeAll()
        cancelPageWork()
    }

    /// Beim Blättern: laufende Seitenübersetzung abbrechen, Einzelübersetzungen
    /// der alten Seite ausblenden. Der Seitenmodus bleibt bestehen.
    func pageDidChange() {
        cancelPageWork()
        // Nur ändern, wenn nötig – jede Änderung löst Neuauswertungen aus
        if !isPageModeActive, !visibleRegionIDs.isEmpty {
            visibleRegionIDs.removeAll()
        }
    }

    func setTargetLanguage(_ language: String) {
        guard language != targetLanguage else { return }

        cache.flush()
        cancelPageWork()

        targetLanguage = language
        cache = TranslationCache(comicID: comicID, targetLanguage: language)
        sessions = [:]
        states = [:]
        layouts = [:]
        pendingRequests = []
        downloadConfiguration = nil
        visibleRegionIDs.removeAll()
    }

    func flush() {
        cache.flush()
    }

    #if DEBUG
    /// Nur für Vorschauen und Tests: Übersetzungen ohne Translation-Framework
    /// setzen (das im Simulator nicht verfügbar ist).
    func setPreviewTranslations(
        _ translations: [String: String],
        regions: [TextRegion],
        pageAspectRatio: CGFloat
    ) {
        for region in regions {
            guard let translation = translations[region.id] else { continue }
            states[region.id] = .translated(translation)
            visibleRegionIDs.insert(region.id)
            layouts[region.id] = TranslationLayoutEngine.layout(
                for: region,
                translation: translation,
                pageAspectRatio: pageAspectRatio
            )
        }
    }
    #endif

    // MARK: - Übersetzen

    private func translate(_ regions: [TextRegion], pageKey: String, cancellable: Bool) {

        var missing: [TextRegion] = []

        for region in regions {
            switch states[region.id] {
            case .translated, .loading:
                continue
            case .failed where cancellable:
                // Bei der Seitenübersetzung Fehler nicht endlos wiederholen
                continue
            default:
                break
            }

            if let cached = cache.translation(for: region, pageKey: pageKey) {
                deliver(cached, for: region, pageKey: pageKey)
            } else {
                missing.append(region)
            }
        }

        guard !missing.isEmpty else { return }

        missing.forEach { states[$0.id] = .loading }

        let task = Task { [weak self] in
            guard let self else { return }
            await self.run(missing, pageKey: pageKey)
        }

        if cancellable {
            pageTask = task
        }
    }

    private func run(_ regions: [TextRegion], pageKey: String) async {

        // Regionen ohne sicher erkannte Sprache übernehmen die häufigste Sprache der Seite
        let languages = regions.compactMap(\.language)
        let dominant = Dictionary(grouping: languages) { $0 }
            .max { $0.value.count < $1.value.count }?.key ?? "en"

        let groups = Dictionary(grouping: regions) { $0.language ?? dominant }
        let target = Locale.Language(identifier: targetLanguage)

        for (sourceIdentifier, group) in groups {

            guard !Task.isCancelled else {
                resetLoading(group)
                return
            }

            let source = Locale.Language(identifier: sourceIdentifier)

            // Text ist bereits in der Zielsprache
            if source.languageCode == target.languageCode {
                group.forEach { deliver($0.text, for: $0, pageKey: pageKey) }
                continue
            }

            let status = await LanguageAvailability().status(from: source, to: target)

            switch status {
            case .installed:
                let session = sessions[sourceIdentifier] ?? TranslationSession(
                    installedSource: source,
                    target: target
                )
                sessions[sourceIdentifier] = session
                await translate(group, using: session, pageKey: pageKey)

            case .supported:
                // Sprachpakete fehlen – Download über das System anfragen
                pendingRequests.append(contentsOf: group.map { ($0, pageKey) })
                requestDownload(source: source, target: target)

            case .unsupported:
                group.forEach {
                    states[$0.id] = .failed("Diese Sprachkombination wird nicht unterstützt.")
                }

            @unknown default:
                group.forEach {
                    states[$0.id] = .failed("Übersetzung ist nicht verfügbar.")
                }
            }
        }
    }

    /// Wird von `.translationTask` aufgerufen, sobald eine Session mit
    /// Download-Berechtigung bereitsteht.
    func processPendingRequests(using session: TranslationSession) async {

        let pending = pendingRequests
        pendingRequests = []

        for (pageKey, group) in Dictionary(grouping: pending, by: \.pageKey) {
            await translate(group.map(\.region), using: session, pageKey: pageKey)
        }
    }

    private func translate(
        _ regions: [TextRegion],
        using session: TranslationSession,
        pageKey: String
    ) async {

        let regionsByID = Dictionary(regions.map { ($0.id, $0) }) { first, _ in first }

        let requests = regionsByID.values.map {
            TranslationSession.Request(
                sourceText: Self.preparedSourceText($0.text),
                clientIdentifier: $0.id
            )
        }

        do {
            // Ergebnisse erscheinen einzeln, sobald sie fertig sind
            for try await response in session.translate(batch: requests) {

                guard let id = response.clientIdentifier,
                      let region = regionsByID[id] else {
                    continue
                }

                let translation = Self.restoredCase(response.targetText, original: region.text)
                deliver(translation, for: region, pageKey: pageKey)

                cache.store(
                    translation,
                    for: region,
                    sourceLanguage: response.sourceLanguage.minimalIdentifier,
                    pageKey: pageKey
                )
            }
        } catch {
            for region in regions where states[region.id] == .loading {
                states[region.id] = Task.isCancelled
                    ? nil
                    : .failed(Self.message(for: error))
            }
        }
    }

    // MARK: - Hilfsfunktionen

    /// Übersetzung übernehmen und ihre Platzierung im Hintergrund berechnen.
    /// Eingeblendet wird erst, wenn das Layout vorliegt – so bleibt die
    /// aufwendige Schriftgrößen-Suche vom Main Thread fern.
    private func deliver(_ translation: String, for region: TextRegion, pageKey: String) {

        states[region.id] = .translated(translation)

        let aspectRatio = pageAspectRatios[pageKey] ?? 0.65
        let language = targetLanguage

        Task { [weak self] in
            // Berechnung im Hintergrund, Übernahme auf dem MainActor
            let layout = await Task.detached(priority: .userInitiated) {
                TranslationLayoutEngine.layout(
                    for: region,
                    translation: translation,
                    pageAspectRatio: aspectRatio
                )
            }.value

            // Zielsprache inzwischen gewechselt → Ergebnis verwerfen
            guard let self, self.targetLanguage == language,
                  self.states[region.id] == .translated(translation) else {
                return
            }
            self.layouts[region.id] = layout
        }
    }

    private func requestDownload(source: Locale.Language, target: Locale.Language) {
        if downloadConfiguration?.source == source,
           downloadConfiguration?.target == target {
            downloadConfiguration?.invalidate()
        } else {
            downloadConfiguration = TranslationSession.Configuration(source: source, target: target)
        }
    }

    private func cancelPageWork() {
        pageTask?.cancel()
        pageTask = nil
    }

    private func resetLoading(_ regions: [TextRegion]) {
        for region in regions where states[region.id] == .loading {
            states[region.id] = nil
        }
    }

    private static func message(for error: Error) -> String {
        if let cocoaError = error as? CocoaError, cocoaError.code == .userCancelled {
            return "Der Download der Sprachpakete wurde abgebrochen."
        }
        return "Übersetzung fehlgeschlagen."
    }

    /// Comics sind oft durchgehend in Großbuchstaben gesetzt. Übersetzungs-
    /// modelle liefern mit normaler Groß-/Kleinschreibung deutlich bessere
    /// Ergebnisse – deshalb wird solcher Text vorher in Satzschreibung gebracht.
    nonisolated static func preparedSourceText(_ text: String) -> String {
        guard isAllCaps(text) else { return text }

        var result = ""
        var capitalizeNext = true

        for character in text.lowercased() {
            if capitalizeNext, character.isLetter {
                result.append(contentsOf: character.uppercased())
                capitalizeNext = false
            } else {
                result.append(character)
            }

            if ".!?".contains(character) {
                capitalizeNext = true
            }
        }

        // Englisches „I“ (auch „I'm“, „I'll“) wiederherstellen
        return result.replacing(/\bi\b/, with: "I")
    }

    /// Original in Großbuchstaben → Übersetzung ebenfalls in Großbuchstaben
    nonisolated static func restoredCase(_ translation: String, original: String) -> String {
        isAllCaps(original) ? translation.uppercased() : translation
    }

    nonisolated static func isAllCaps(_ text: String) -> Bool {
        let letters = text.filter(\.isLetter)
        return letters.count >= 2 && letters == letters.uppercased()
    }
}
