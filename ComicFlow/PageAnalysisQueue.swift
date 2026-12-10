//
//  PageAnalysisQueue.swift
//  BabbleRead
//

import Foundation
import os

/// Führt Seitenanalysen (OCR + Sprechblasen) nacheinander im Hintergrund aus.
///
/// Vorher konnte jede kurz besuchte Seite eine eigene, nicht abbrechbare
/// Analyse starten – beim zügigen Blättern liefen mehrere gleichzeitig und
/// konkurrierten mit der Seitenanimation um CPU und GPU. Jetzt gilt:
/// - höchstens **eine** Analyse gleichzeitig,
/// - niedrige Priorität (`.utility`),
/// - wird der Aufrufer abgebrochen (Seite verlassen), wird auch der
///   Auftrag abgebrochen – sofern die Texterkennung noch nicht läuft.
actor PageAnalysisQueue {

    /// Ende des zuletzt eingereihten Auftrags – der nächste wartet darauf
    private var tail: Task<Void, Never>?

    func analyze(
        pageURL: URL,
        comicID: UUID,
        detectBubbles: Bool
    ) async throws -> PageAnalysis {

        let previous = tail

        let job = Task.detached(priority: .utility) { () throws -> PageAnalysis in
            await previous?.value
            try Task.checkCancellation()

            let signpostID = PerformanceLog.signposter.makeSignpostID()
            let state = PerformanceLog.signposter.beginInterval(
                "PageAnalysis", id: signpostID, "\(pageURL.lastPathComponent)"
            )
            defer { PerformanceLog.signposter.endInterval("PageAnalysis", state) }

            let analysis = try OCRService.analyzePage(at: pageURL, detectBubbles: detectBubbles)

            // Ist die Erkennung einmal fertig, wird das Ergebnis auf jeden Fall
            // gespeichert – auch wenn der Benutzer inzwischen weitergeblättert hat
            try? PageAnalysisStore.save(analysis, comicID: comicID, pageURL: pageURL)
            return analysis
        }

        tail = Task {
            _ = try? await job.value
        }

        return try await withTaskCancellationHandler {
            try await job.value
        } onCancel: {
            job.cancel()
        }
    }
}
