//
//  PageImageCache.swift
//  ComicFlow
//

import UIKit
import ImageIO

/// Lädt Comicseiten asynchron und hält die zuletzt benutzten im Speicher.
///
/// Eine Instanz pro geöffnetem Comic – beim Schließen des Readers wird
/// der Speicher automatisch freigegeben.
final class PageImageCache {

    /// Obergrenze für die längere Bildseite. Liegt deutlich über der
    /// Displayauflösung, damit auch beim Zoomen keine Details verloren
    /// gehen, verhindert aber, dass extrem große Scans den Speicher sprengen.
    nonisolated private static let maxPixelSize = 4096

    private let cache = NSCache<NSURL, UIImage>()
    private var loadingTasks: [URL: Task<UIImage?, Never>] = [:]

    init() {
        cache.countLimit = 7
        cache.totalCostLimit = 300 * 1024 * 1024
    }

    func cachedImage(for url: URL) -> UIImage? {
        cache.object(forKey: url as NSURL)
    }

    /// Liefert die Seite aus dem Cache oder dekodiert sie im Hintergrund.
    /// Gleichzeitige Anfragen für dieselbe Seite teilen sich einen Ladevorgang.
    func image(for url: URL) async -> UIImage? {

        if let cached = cachedImage(for: url) {
            return cached
        }

        if let runningTask = loadingTasks[url] {
            return await runningTask.value
        }

        let task = Task {
            await Self.decodeImage(at: url)
        }

        loadingTasks[url] = task
        let image = await task.value
        loadingTasks[url] = nil

        if let image {
            cache.setObject(image, forKey: url as NSURL, cost: image.memoryCost)
        }

        return image
    }

    /// Lädt Nachbarseiten vor, damit das Blättern ohne Wartezeit funktioniert.
    func prefetch(_ urls: [URL]) {
        for url in urls where cachedImage(for: url) == nil && loadingTasks[url] == nil {
            Task {
                _ = await image(for: url)
            }
        }
    }

    @concurrent
    nonisolated private static func decodeImage(at url: URL) async -> UIImage? {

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
