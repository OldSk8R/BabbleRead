//
//  PageThumbnailCache.swift
//  BabbleRead
//

import UIKit
import ImageIO
import UniformTypeIdentifiers

/// Kleine Vorschaubilder der Comicseiten für Seitenübersicht und Slider-Vorschau.
///
/// - Reduzierte Auflösung (max. 360 px) – die Seiten werden nie vollständig
///   in Originalgröße dekodiert (ImageIO liest JPEGs dafür verkleinert ein).
/// - Einmal erzeugt, als Datei gespeichert (`Library/<ID>/thumbs/`) und
///   danach wiederverwendet – auch beim nächsten Öffnen des Comics.
/// - Zusätzlich ein begrenzter Speicher-Cache für flüssiges Scrollen.
/// - Höchstens vier Vorschaubilder entstehen gleichzeitig; Anfragen von
///   Zellen, die inzwischen aus dem Bild gescrollt sind, verfallen.
final class PageThumbnailCache {

    nonisolated static let maxPixelSize = 360

    private let comicID: UUID
    private let cache = NSCache<NSURL, UIImage>()
    private let gate = ConcurrencyGate(limit: 4)

    init(comicID: UUID) {
        self.comicID = comicID
        cache.countLimit = 300
        cache.totalCostLimit = 60 * 1024 * 1024
    }

    func cachedThumbnail(for pageURL: URL) -> UIImage? {
        cache.object(forKey: pageURL as NSURL)
    }

    /// Liefert das Vorschaubild – aus dem Speicher, von der Festplatte
    /// oder neu erzeugt. Wird der Aufrufer abgebrochen (Zelle verschwindet),
    /// entfällt die Arbeit, sofern sie noch nicht begonnen hat.
    func thumbnail(for pageURL: URL) async -> UIImage? {

        if let cached = cachedThumbnail(for: pageURL) {
            return cached
        }

        await gate.wait()
        defer { Task { await gate.signal() } }

        guard !Task.isCancelled else { return nil }

        // Inzwischen von einer parallelen Anfrage erzeugt?
        if let cached = cachedThumbnail(for: pageURL) {
            return cached
        }

        let diskURL = ComicStorage.thumbnailURL(for: comicID, pageURL: pageURL)
        let image = await Self.loadOrCreate(page: pageURL, diskURL: diskURL)

        if let image, let cgImage = image.cgImage {
            cache.setObject(image, forKey: pageURL as NSURL, cost: cgImage.bytesPerRow * cgImage.height)
        }

        return image
    }

    @concurrent
    nonisolated private static func loadOrCreate(page: URL, diskURL: URL) async -> UIImage? {

        // Bereits erzeugt?
        if let stored = UIImage(contentsOfFile: diskURL.path) {
            return await stored.byPreparingForDisplay() ?? stored
        }

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]

        guard let source = CGImageSourceCreateWithURL(page as CFURL, nil),
              let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }

        // Auf Festplatte sichern – ein Fehler hier ist unkritisch
        try? FileManager.default.createDirectory(
            at: diskURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        if let destination = CGImageDestinationCreateWithURL(
            diskURL as CFURL, UTType.jpeg.identifier as CFString, 1, nil
        ) {
            CGImageDestinationAddImage(
                destination, thumbnail,
                [kCGImageDestinationLossyCompressionQuality: 0.75] as CFDictionary
            )
            CGImageDestinationFinalize(destination)
        }

        return UIImage(cgImage: thumbnail)
    }
}

/// Begrenzt, wie viele Aufgaben gleichzeitig laufen (einfache Semaphore).
actor ConcurrencyGate {

    private let limit: Int
    private var running = 0
    private var waiting: [CheckedContinuation<Void, Never>] = []

    init(limit: Int) {
        self.limit = limit
    }

    func wait() async {
        if running < limit {
            running += 1
            return
        }
        await withCheckedContinuation { waiting.append($0) }
    }

    func signal() {
        if waiting.isEmpty {
            running -= 1
        } else {
            // Platz direkt an den nächsten Wartenden weitergeben
            waiting.removeFirst().resume()
        }
    }
}
