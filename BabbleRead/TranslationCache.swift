//
//  TranslationCache.swift
//  BabbleRead
//

import Foundation
import CoreGraphics

/// Eine gespeicherte Übersetzung.
nonisolated struct CachedTranslation: Codable, Sendable {

    /// Normalisierter Originaltext – primärer Zuordnungsschlüssel
    let normalizedText: String

    /// Gerundete Position (minX, minY, Breite, Höhe) – unterscheidet
    /// gleichlautende Texte auf derselben Seite
    let box: [Double]

    let sourceLanguage: String?
    let translation: String
    let date: Date
}

/// Dauerhafte Übersetzungen eines Comics in **einer** Zielsprache:
///
///     Application Support/ComicFlow/Library/<Comic-ID>/translations/<sprache>.json
///
/// Zuordnung über Seite + normalisierten Text (bei Dubletten die nächstgelegene
/// Position). Dadurch bleiben Übersetzungen auch nach einer erneuten oder
/// verbesserten Texterkennung auffindbar, solange der Text gleich bleibt.
/// Jede Zielsprache hat ihre eigene Datei – ein Sprachwechsel überschreibt nichts.
final class TranslationCache {

    let comicID: UUID
    let targetLanguage: String

    /// Seitenschlüssel (Dateiname ohne Endung) → Übersetzungen.
    /// Wird erst beim ersten Zugriff gelesen: Der Reader erzeugt den Cache
    /// sofort beim Öffnen, und Festplattenzugriffe gehören nicht in die
    /// Initialisierung einer View.
    private lazy var entries: [String: [CachedTranslation]] = {
        let url = Self.fileURL(comicID: comicID, targetLanguage: targetLanguage)
        return (try? Data(contentsOf: url))
            .flatMap { try? JSONDecoder().decode([String: [CachedTranslation]].self, from: $0) }
            ?? [:]
    }()

    private var saveTask: Task<Void, Never>?
    private var hasChanges = false

    /// Serielle Warteschlange für alle Dateizugriffe beim Schreiben und Löschen.
    /// Hält die Reihenfolge ein: Ein älterer Stand kann keinen neueren
    /// überschreiben, und ein Löschen wird nicht von einem davor
    /// angestoßenen Schreibvorgang rückgängig gemacht.
    nonisolated private static let ioQueue = DispatchQueue(label: "TranslationCache.io", qos: .utility)

    init(comicID: UUID, targetLanguage: String) {
        self.comicID = comicID
        self.targetLanguage = targetLanguage
    }

    nonisolated static func fileURL(comicID: UUID, targetLanguage: String) -> URL {
        ComicStorage.folderURL(for: comicID)
            .appending(path: "translations", directoryHint: .isDirectory)
            .appending(path: targetLanguage)
            .appendingPathExtension("json")
    }

    // MARK: - Lesen & Schreiben

    func translation(for region: TextRegion, pageKey: String) -> String? {

        let text = TextRegion.normalizedText(region.text)
        let candidates = entries[pageKey, default: []].filter { $0.normalizedText == text }

        let center = (region.boundingBox.midX, region.boundingBox.midY)

        return candidates.min { first, second in
            Self.distance(first.box, to: center) < Self.distance(second.box, to: center)
        }?.translation
    }

    func store(
        _ translation: String,
        for region: TextRegion,
        sourceLanguage: String?,
        pageKey: String
    ) {
        let box = region.boundingBox
        let entry = CachedTranslation(
            normalizedText: TextRegion.normalizedText(region.text),
            box: [box.minX, box.minY, box.width, box.height].map { (Double($0) * 100).rounded() / 100 },
            sourceLanguage: sourceLanguage,
            translation: translation,
            date: .now
        )

        var pageEntries = entries[pageKey, default: []]

        // Gleichen Text an (nahezu) gleicher Stelle ersetzen statt doppelt speichern
        pageEntries.removeAll {
            $0.normalizedText == entry.normalizedText && $0.box == entry.box
        }
        pageEntries.append(entry)
        entries[pageKey] = pageEntries
        hasChanges = true

        scheduleSave()
    }

    /// Schreibt ausstehende Änderungen sofort (z. B. beim Schließen des Readers).
    func flush() {
        saveTask?.cancel()
        saveTask = nil
        write()
    }

    /// Verwirft alle Übersetzungen im Speicher, ohne sie zu schreiben –
    /// nach dem Löschen in den Einstellungen bei geöffnetem Reader.
    func discardAll() {
        saveTask?.cancel()
        saveTask = nil
        hasChanges = false
        entries = [:]
    }

    // MARK: - Verwaltung

    /// Löscht die Übersetzungen aller Comics in allen Sprachen.
    /// Erkannte Texte (OCR) bleiben erhalten.
    nonisolated static func removeAllStoredTranslations() {
        ioQueue.async {
            let fileManager = FileManager.default
            let comicFolders = (try? fileManager.contentsOfDirectory(
                at: ComicStorage.libraryRoot,
                includingPropertiesForKeys: nil
            )) ?? []

            for folder in comicFolders {
                try? fileManager.removeItem(
                    at: folder.appending(path: "translations", directoryHint: .isDirectory)
                )
            }
        }
    }

    // MARK: - Hilfsfunktionen

    /// Mehrere Übersetzungen kurz nacheinander (ganze Seite) werden
    /// gebündelt gespeichert.
    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            self?.write()
        }
    }

    private func write() {
        // Ohne Änderungen nichts tun – sonst würde z. B. das Schließen des
        // Readers den Speicher unnötig laden und neu schreiben
        guard hasChanges else { return }
        hasChanges = false

        let snapshot = entries
        let url = Self.fileURL(comicID: comicID, targetLanguage: targetLanguage)

        // Kodieren und Schreiben abseits des Main Threads
        Self.ioQueue.async {
            guard let data = try? JSONEncoder().encode(snapshot) else { return }

            try? FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try? data.write(to: url, options: .atomic)
        }
    }

    private static func distance(_ box: [Double], to point: (CGFloat, CGFloat)) -> Double {
        guard box.count == 4 else { return .greatestFiniteMagnitude }
        let dx = box[0] + box[2] / 2 - Double(point.0)
        let dy = box[1] + box[3] / 2 - Double(point.1)
        return dx * dx + dy * dy
    }
}
