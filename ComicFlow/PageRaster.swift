//
//  PageRaster.swift
//  BabbleRead
//

import CoreGraphics
import ImageIO
import Foundation
import UniformTypeIdentifiers

/// Verkleinerte Pixelkarte einer Comicseite für die Bildanalyse.
///
/// Wird einmal pro Seitenanalyse erzeugt und von der Trennlinien- und der
/// Sprechblasenerkennung gemeinsam genutzt. Die Auflösung reicht für
/// Blasenkonturen und hält die Analyse schnell.
nonisolated struct PageRaster: Sendable {

    static let defaultWidth = 1000

    let width: Int
    let height: Int

    /// Helligkeit 0–255 pro Pixel, Zeile für Zeile von oben
    let luminance: [UInt8]

    /// RGBA pro Pixel (4 Bytes), gleiche Anordnung wie `luminance`
    private let rgba: [UInt8]

    /// Dekodiert die Seite direkt in ungefähr der Zielgröße (ImageIO
    /// verkleinert beim Lesen) statt erst in voller Auflösung – bei großen
    /// Seiten spart das rund 100 MB Spitzenspeicher. Die EXIF-Ausrichtung
    /// wird wie in der Anzeige angewendet, damit die Koordinaten passen.
    init?(contentsOf url: URL, maxWidth: Int = defaultWidth) {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let size = PageImageIO.orientedPixelSize(of: source),
              size.width > 0 else {
            return nil
        }

        // Längste Seite so wählen, dass die Breite mindestens `maxWidth` beträgt
        let scale = min(1, Double(maxWidth) / Double(size.width))
        let longestSide = Int((Double(max(size.width, size.height)) * scale).rounded(.up))

        guard let image = PageImageIO.orientedImage(from: source, maxPixelSize: longestSide) else {
            return nil
        }

        // Zielgröße aus den Originalmaßen – unabhängig von Rundungen beim Dekodieren
        self.init(
            image: image,
            width: max(1, Int(Double(size.width) * scale)),
            height: max(1, Int(Double(size.height) * scale))
        )
    }

    private init?(image: CGImage, width: Int, height: Int) {

        var rgba = [UInt8](repeating: 0, count: width * height * 4)

        let rendered = rgba.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            ) else {
                return false
            }

            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }

        guard rendered else {
            return nil
        }

        var luminance = [UInt8](repeating: 0, count: width * height)

        for index in 0..<(width * height) {
            let r = Int(rgba[index * 4])
            let g = Int(rgba[index * 4 + 1])
            let b = Int(rgba[index * 4 + 2])
            luminance[index] = UInt8((r * 299 + g * 587 + b * 114) / 1000)
        }

        self.width = width
        self.height = height
        self.rgba = rgba
        self.luminance = luminance
    }

    // MARK: - Pixelzugriff

    func luminance(x: Int, y: Int) -> Int {
        Int(luminance[y * width + x])
    }

    func color(atIndex index: Int) -> (r: Int, g: Int, b: Int) {
        (Int(rgba[index * 4]), Int(rgba[index * 4 + 1]), Int(rgba[index * 4 + 2]))
    }

    // MARK: - Koordinaten

    // Vision: normiert, Ursprung unten links – Raster: Pixel, Ursprung oben links

    func pixelX(_ normalized: CGFloat) -> Int {
        min(max(Int(normalized * CGFloat(width)), 0), width)
    }

    func pixelY(_ normalized: CGFloat) -> Int {
        min(max(Int((1 - normalized) * CGFloat(height)), 0), height)
    }

    /// Pixelbereich einer normierten Box: `x0..<x1`, `y0..<y1`
    func pixelBounds(of box: CGRect) -> (x0: Int, x1: Int, y0: Int, y1: Int) {
        (pixelX(box.minX), pixelX(box.maxX), pixelY(box.maxY), pixelY(box.minY))
    }

    /// Umkehrung von `pixelBounds(of:)`
    func normalizedRect(x0: Int, x1: Int, y0: Int, y1: Int) -> CGRect {
        CGRect(
            x: CGFloat(x0) / CGFloat(width),
            y: 1 - CGFloat(y1) / CGFloat(height),
            width: CGFloat(x1 - x0) / CGFloat(width),
            height: CGFloat(y1 - y0) / CGFloat(height)
        )
    }

    /// Helligkeit des Hintergrunds hinter Text: Da Schrift nur einen kleinen
    /// Teil der Fläche bedeckt, ist der Median ein guter Schätzer.
    func medianLuminance(in box: CGRect) -> Int? {

        let bounds = pixelBounds(of: box)

        guard bounds.x1 > bounds.x0, bounds.y1 > bounds.y0 else {
            return nil
        }

        var histogram = [Int](repeating: 0, count: 256)
        var count = 0

        for y in bounds.y0..<bounds.y1 {
            for x in bounds.x0..<bounds.x1 {
                histogram[Int(luminance[y * width + x])] += 1
                count += 1
            }
        }

        return Self.median(ofHistogram: histogram, count: count)
    }

    /// Median eines 256-stufigen Histogramms mit `count` Einträgen
    static func median(ofHistogram histogram: [Int], count: Int) -> Int? {
        var accumulated = 0

        for (value, amount) in histogram.enumerated() {
            accumulated += amount
            if accumulated * 2 >= count {
                return value
            }
        }

        return nil
    }
}

/// Gemeinsame ImageIO-Hilfen für Seiten, Vorschaubilder und Texterkennung.
nonisolated enum PageImageIO {

    /// Pixelgröße nach Anwendung der EXIF-Ausrichtung – ohne zu dekodieren
    static func orientedPixelSize(of source: CGImageSource) -> (width: Int, height: Int)? {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else {
            return nil
        }

        // EXIF-Ausrichtung 5–8 bedeutet: Breite und Höhe sind vertauscht
        let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
        return orientation >= 5 ? (height, width) : (width, height)
    }

    /// Dekodiert ein Bild richtig ausgerichtet, auf Wunsch verkleinert.
    /// Ohne `maxPixelSize` in voller Auflösung. Kleinere Bilder werden nie
    /// hochskaliert.
    static func orientedImage(
        from source: CGImageSource,
        maxPixelSize: Int? = nil,
        cacheImmediately: Bool = false
    ) -> CGImage? {

        guard let size = maxPixelSize
                ?? orientedPixelSize(of: source).map({ max($0.width, $0.height) }) else {
            return nil
        }

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: cacheImmediately,
            kCGImageSourceThumbnailMaxPixelSize: size
        ]

        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    static func orientedImage(at url: URL, maxPixelSize: Int? = nil, cacheImmediately: Bool = false) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return nil
        }
        return orientedImage(from: source, maxPixelSize: maxPixelSize, cacheImmediately: cacheImmediately)
    }

    /// Schreibt ein JPEG (Cover, Seitenvorschauen)
    @discardableResult
    static func writeJPEG(_ image: CGImage, to url: URL, quality: Double) -> Bool {
        guard let destination = CGImageDestinationCreateWithURL(
            url as CFURL, UTType.jpeg.identifier as CFString, 1, nil
        ) else {
            return false
        }

        CGImageDestinationAddImage(
            destination, image,
            [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary
        )
        return CGImageDestinationFinalize(destination)
    }
}
