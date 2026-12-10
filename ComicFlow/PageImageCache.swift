//
//  PageImageCache.swift
//  BabbleRead
//

import UIKit
import ImageIO
import os

/// Lädt und dekodiert Comicseiten im Hintergrund und hält die zuletzt
/// benutzten im Speicher.
///
/// - Dekodierung immer abseits des Main Threads (ImageIO, sofort dekodiert).
///   Die Bilder sind danach direkt darstellbar – Core Animation muss beim
///   ersten Anzeigen nichts mehr umwandeln (gemessen: `byPreparingForDisplay`
///   liefert dasselbe Bild zurück).
/// - Gleichzeitige Anfragen für dieselbe Seite teilen sich einen Ladevorgang.
/// - Ein Vorlade-Fenster um die aktuelle Seite sorgt dafür, dass die nächste
///   Seite schon fertig ist, bevor der Benutzer wischt.
///
/// Eine Instanz pro geöffnetem Comic – beim Schließen wird der Speicher frei.
final class PageImageCache {

    /// Obergrenze für die längere Bildseite. Liegt deutlich über der
    /// Displayauflösung, damit auch beim Zoomen keine Details verloren
    /// gehen, verhindert aber, dass extrem große Scans den Speicher sprengen.
    nonisolated private static let maxPixelSize = 4096

    private let cache = NSCache<NSURL, UIImage>()
    private struct Loading {
        let id: UUID
        let task: Task<UIImage?, Never>
    }

    private var loadingTasks: [URL: Loading] = [:]

    /// Vorlade-Aufträge, die abgebrochen werden dürfen, wenn sie nicht mehr
    /// gebraucht werden (z. B. nach einem Richtungswechsel)
    private var prefetchURLs: Set<URL> = []

    init() {
        // Aktuelle Seite + 3 vorgeladene + einige zuletzt gesehene.
        // NSCache gibt bei Speicherdruck automatisch Einträge frei.
        cache.countLimit = 8

        let physicalMemory = ProcessInfo.processInfo.physicalMemory
        cache.totalCostLimit = Int(min(400 * 1024 * 1024, physicalMemory / 10))
    }

    func cachedImage(for url: URL) -> UIImage? {
        cache.object(forKey: url as NSURL)
    }

    /// Liefert die Seite aus dem Cache oder dekodiert sie im Hintergrund.
    func image(for url: URL, priority: TaskPriority = .userInitiated) async -> UIImage? {

        if let cached = cachedImage(for: url) {
            return cached
        }

        // Eine angezeigte Seite darf nicht mehr als „abbrechbares Vorladen“ gelten
        prefetchURLs.remove(url)

        if let running = loadingTasks[url] {
            if let image = await running.task.value {
                return image
            }
            // Wurde der Vorlade-Auftrag zwischenzeitlich abgebrochen,
            // unten neu starten statt eine leere Seite zu zeigen
            if let cached = cachedImage(for: url) {
                return cached
            }
        }

        return await startLoading(url, priority: priority, isPrefetch: false).value
    }

    /// Bereitet die Nachbarn der aktuellen Seite vor:
    /// nächste Seite (in Leserichtung) hoch, vorherige mittel, übernächste niedrig.
    /// Nicht mehr benötigte Vorlade-Aufträge werden abgebrochen.
    func updatePrefetchWindow(around index: Int, in pages: [URL], movingForward: Bool) {

        let step = movingForward ? 1 : -1
        let wanted: [(offset: Int, priority: TaskPriority)] = [
            (step, .userInitiated),
            (-step, .medium),
            (2 * step, .utility)
        ]

        let targets = wanted.compactMap { item -> (URL, TaskPriority)? in
            let target = index + item.offset
            return pages.indices.contains(target) ? (pages[target], item.priority) : nil
        }

        let targetURLs = Set(targets.map(\.0))
        let currentURL = pages.indices.contains(index) ? pages[index] : nil

        // Veraltete Vorlade-Aufträge abbrechen (z. B. nach Richtungswechsel)
        for url in prefetchURLs where !targetURLs.contains(url) && url != currentURL {
            loadingTasks[url]?.task.cancel()
            loadingTasks[url] = nil
            prefetchURLs.remove(url)
        }

        for (url, priority) in targets where cachedImage(for: url) == nil && loadingTasks[url] == nil {
            prefetchURLs.insert(url)
            startLoading(url, priority: priority, isPrefetch: true)
        }
    }

    @discardableResult
    private func startLoading(_ url: URL, priority: TaskPriority, isPrefetch: Bool) -> Task<UIImage?, Never> {

        let id = UUID()

        let task = Task(priority: priority) { [weak self] () -> UIImage? in
            guard !Task.isCancelled else { return nil }

            let image = await Self.decodeImage(at: url, isPrefetch: isPrefetch)

            // Auch ein abgebrochenes, aber bereits fertiges Bild wird behalten
            if let image {
                self?.cache.setObject(image, forKey: url as NSURL, cost: image.memoryCost)
            }

            // Nur den eigenen Eintrag entfernen – nicht den eines neueren Auftrags
            if self?.loadingTasks[url]?.id == id {
                self?.loadingTasks[url] = nil
                self?.prefetchURLs.remove(url)
            }
            return image
        }

        loadingTasks[url] = Loading(id: id, task: task)
        return task
    }

    @concurrent
    nonisolated private static func decodeImage(at url: URL, isPrefetch: Bool) async -> UIImage? {

        let signpostID = PerformanceLog.signposter.makeSignpostID()
        let state = PerformanceLog.signposter.beginInterval(
            "PageDecode", id: signpostID,
            "\(url.lastPathComponent) \(isPrefetch ? "prefetch" : "on-demand")"
        )
        defer { PerformanceLog.signposter.endInterval("PageDecode", state) }

        // Thumbnails werden nie hochskaliert: Kleinere Bilder
        // bleiben in Originalgröße erhalten.
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]

        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cgImage = CGImageSourceCreateThumbnailAtIndex(
                source, 0, options as CFDictionary
              ) else {
            return nil
        }

        return UIImage(cgImage: cgImage)
    }
}

private extension UIImage {

    /// Ungefährer Speicherbedarf des dekodierten Bildes in Bytes.
    var memoryCost: Int {
        guard let cgImage else { return 0 }
        return cgImage.bytesPerRow * cgImage.height
    }
}
