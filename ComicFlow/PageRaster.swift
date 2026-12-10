//
//  PageRaster.swift
//  BabbleRead
//

import CoreGraphics
import ImageIO
import Foundation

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

    init?(contentsOf url: URL, maxWidth: Int = defaultWidth) {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return nil
        }

        self.init(image: image, maxWidth: maxWidth)
    }

    init?(image: CGImage, maxWidth: Int = defaultWidth) {

        let scale = min(1, Double(maxWidth) / Double(image.width))
        let width = max(1, Int(Double(image.width) * scale))
        let height = max(1, Int(Double(image.height) * scale))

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
