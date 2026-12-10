//
//  PageAnalysisQueue.swift
//  BabbleRead
//

import Foundation
import os

/// Führt Seitenanalysen (OCR + Sprechblasen) nacheinander im Hintergrund aus.
///
/// - höchstens **eine** Analyse gleichzeitig, damit sie beim zügigen Blättern
///   nicht mit der Seitenanimation um CPU und GPU konkurriert,
/// - niedrige Priorität (`.utility`),
/// - dieselbe Seite wird nicht doppelt erkannt: Eine erneute Anfrage
///   (z. B. nach kurzem Hin- und Zurückblättern) wartet auf den laufenden Auftrag,
/// - wird der letzte Wartende abgebrochen (Seite verlassen), wird auch der
///   Auftrag abgebrochen – sofern die Texterkennung noch nicht läuft.
actor PageAnalysisQueue {

    private struct Key: Hashable {
        let pageURL: URL
        let detectBubbles: Bool
    }

    /// Ende des zuletzt eingereihten Auftrags – der nächste wartet darauf
    private var tail: Task<Void, Never>?

    private struct Entry {
        let job: Task<PageAnalysis, Error>
        /// Aufrufer, die noch auf das Ergebnis warten
        var waiters = 1
        /// Davon bereits abgebrochene Aufrufer
        var cancelled = 0
    }

    /// Laufende oder wartende Aufträge
    private var inFlight: [Key: Entry] = [:]

    func analyze(
        pageURL: URL,
        comicID: UUID,
        detectBubbles: Bool
    ) async throws -> PageAnalysis {

        let key = Key(pageURL: pageURL, detectBubbles: detectBubbles)
        let job: Task<PageAnalysis, Error>

        if let existing = inFlight[key] {
            job = existing.job
            inFlight[key]?.waiters += 1
        } else {
            job = enqueue(pageURL: pageURL, comicID: comicID, detectBubbles: detectBubbles)
            inFlight[key] = Entry(job: job)
        }

        defer { leave(key, job: job) }

        return try await withTaskCancellationHandler {
            try await job.value
        } onCancel: {
            Task { await self.cancelIfUnused(key, job: job) }
        }
    }

    private func enqueue(pageURL: URL, comicID: UUID, detectBubbles: Bool) -> Task<PageAnalysis, Error> {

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

        return job
    }

    /// Ein Aufrufer verlässt den Auftrag erst, wenn dessen Ergebnis (oder
    /// Fehler) vorliegt – der letzte entfernt ihn.
    private func leave(_ key: Key, job: Task<PageAnalysis, Error>) {
        guard let entry = inFlight[key], entry.job == job else { return }

        if entry.waiters <= 1 {
            inFlight[key] = nil
        } else {
            inFlight[key]?.waiters -= 1
        }
    }

    /// Bricht den Auftrag erst ab, wenn alle Wartenden abgebrochen wurden
    private func cancelIfUnused(_ key: Key, job: Task<PageAnalysis, Error>) {
        guard var entry = inFlight[key], entry.job == job else {
            job.cancel()
            return
        }

        entry.cancelled += 1
        inFlight[key] = entry

        if entry.cancelled >= entry.waiters {
            job.cancel()
        }
    }
}
