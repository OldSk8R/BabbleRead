//
//  PageAnalysisStore.swift
//  BabbleRead
//

import Foundation

/// Speichert die Analyse jeder Seite dauerhaft als JSON:
///
///     Application Support/ComicFlow/Library/<Comic-ID>/ocr/00001.json
///
/// Neben den Regionen werden die rohen OCR-Zeilen gespeichert. Ändert sich
/// nur die Gruppierung oder die Einstellung zur Sprechblasenerkennung, werden
/// die Regionen aus diesen Zeilen neu gebildet – ohne erneute Texterkennung.
nonisolated enum PageAnalysisStore {

    static func fileURL(comicID: UUID, pageURL: URL) -> URL {
        ComicStorage.folderURL(for: comicID)
            .appending(path: "ocr", directoryHint: .isDirectory)
            .appending(path: pageURL.deletingPathExtension().lastPathComponent)
            .appendingPathExtension("json")
    }

    /// Liefert eine gespeicherte Analyse, deren OCR-Version noch aktuell ist.
    /// Gruppierungsversion und Einstellung prüft `loadOrRegroup`.
    static func load(comicID: UUID, pageURL: URL) -> PageAnalysis? {

        let url = fileURL(comicID: comicID, pageURL: pageURL)

        guard let data = try? Data(contentsOf: url),
              let analysis = try? JSONDecoder().decode(PageAnalysis.self, from: data),
              analysis.ocrVersion == OCRService.ocrVersion else {
            return nil
        }

        return analysis
    }

    /// Lädt die gespeicherte Analyse und gruppiert sie bei Bedarf neu,
    /// falls sich Verfahren oder Einstellung seitdem geändert haben.
    static func loadOrRegroup(
        comicID: UUID,
        pageURL: URL,
        detectBubbles: Bool
    ) -> PageAnalysis? {

        guard let stored = load(comicID: comicID, pageURL: pageURL) else {
            return nil
        }

        if stored.groupingVersion == BubbleDetectionService.version,
           stored.bubbleDetectionEnabled == detectBubbles {

            // Ältere Analysen ohne Seitenverhältnis einmalig ergänzen
            guard stored.imageAspectRatio == nil else { return stored }

            var updated = stored
            updated.imageAspectRatio = OCRService.imageAspectRatio(of: pageURL)
            try? save(updated, comicID: comicID, pageURL: pageURL)
            return updated
        }

        let regrouped = OCRService.analysis(
            for: stored.lines,
            imageURL: pageURL,
            detectBubbles: detectBubbles
        )

        try? save(regrouped, comicID: comicID, pageURL: pageURL)
        return regrouped
    }

    static func save(_ analysis: PageAnalysis, comicID: UUID, pageURL: URL) throws {

        let url = fileURL(comicID: comicID, pageURL: pageURL)

        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )

        try JSONEncoder().encode(analysis).write(to: url, options: .atomic)
    }
}
