//
//  BubbleDetectionService.swift
//  BabbleRead
//

import Foundation
import CoreGraphics
import NaturalLanguage
import Accelerate

/// Ordnet erkannte Textzeilen Sprechblasen und Erzählboxen zu.
///
/// Verfahren: Ausgehend vom Hintergrund hinter jeder Textzeile wird die
/// zusammenhängende, einfarbige Fläche gefüllt (Region Growing). Bei einer
/// Sprechblase endet diese Fläche an der Kontur. Läuft sie dagegen über die
/// halbe Seite oder bis zum Rand, steht der Text frei auf der Bildfläche.
///
/// - Zeilen in derselben Fläche bilden **eine** Region (auch wenn die
///   geometrische Gruppierung sie getrennt hat).
/// - Zeilen in verschiedenen Flächen werden **nie** zusammengefasst.
/// - Zeilen ohne Blase behalten ihre geometrische Gruppierung –
///   es geht kein Text verloren.
nonisolated enum BubbleDetectionService {

    /// Erhöhen, wenn sich Parameter oder Verfahren ändern.
    static let version = 2

    /// Maximaler Helligkeitsunterschied zum Hintergrund, der noch zur Fläche zählt
    fileprivate static let colorTolerance = 40

    /// Größer als dieser Anteil der Seite kann keine Sprechblase sein
    fileprivate static let maxAreaFraction = 0.2

    /// Füllgrad der Bounding Box, ab dem die Fläche als Rechteck (Erzählbox) gilt.
    /// Zum Vergleich: Eine Ellipse füllt ihr Rechteck zu ca. 0,79.
    fileprivate static let captionFillRatio = 0.9

    /// Mindestanteil der Textfläche an der Blasenfläche (jeweils Bounding Box).
    /// In echten Sprechblasen füllt der Text typischerweise 25–70 %.
    fileprivate static let minTextCoverage = 0.12

    /// Mindestbreite (Pixel der Analysekarte), die ein Durchgang haben muss,
    /// damit die Füllung hindurchläuft. Schmale weiße Sprechblasen-Schwänze
    /// und Berührungspunkte zwischen Blasen sperren dadurch.
    fileprivate static let erosionRadius = 2

    /// Verhältnis Umfang² / (4π · Fläche), ab dem eine Kontur als
    /// „wolkig“ (Gedankenblase) gilt. Ein Kreis hat den Wert 1.
    /// Bewusst hoch angesetzt: Falsch erkannte Gedankenblasen sind
    /// schlimmer als als Sprechblase behandelte Gedankenblasen.
    fileprivate static let thoughtCompactness = 4.0

    // MARK: - Öffentliche Schnittstelle

    /// Erzeugt Regionen mit Sprechblasen-Zuordnung.
    /// - Parameter blocks: Ergebnis der geometrischen Gruppierung (Fallback)
    static func regions(
        lines: [OCRTextLine],
        blocks: [OCRTextBlock],
        raster: PageRaster
    ) -> [TextRegion] {

        var detector = FloodFillDetector(raster: raster)
        var labelForLine: [UUID: Int] = [:]

        for line in lines {
            if let label = detector.bubbleLabel(for: line.boundingBox) {
                labelForLine[line.id] = label
            }
        }

        // Flächen, in denen der Text nur einen winzigen Teil einnimmt, sind
        // keine Blasen, sondern einfarbige Bildflächen (Himmel, Wand, Eis …)
        let linesPerLabel = Dictionary(grouping: lines.filter { labelForLine[$0.id] != nil }) {
            labelForLine[$0.id] ?? -1
        }

        for (label, labelLines) in linesPerLabel
        where detector.textCoverage(label: label, lines: labelLines) < minTextCoverage {
            labelLines.forEach { labelForLine[$0.id] = nil }
        }

        // Zeilen, deren eigener Hintergrund zu wenig freie Fläche bot
        // (z. B. eng gesetzte Schrift), aber innerhalb einer erkannten Blase
        // liegen, gehören zu dieser Blase
        let validLabels = Set(labelForLine.values).sorted()

        for line in lines where labelForLine[line.id] == nil {
            let center = CGPoint(x: line.boundingBox.midX, y: line.boundingBox.midY)

            if let label = validLabels.first(where: { detector.contains(center, label: $0) }) {
                labelForLine[line.id] = label
            }
        }

        var blockIndexForLine: [UUID: Int] = [:]
        for (index, block) in blocks.enumerated() {
            block.lines.forEach { blockIndexForLine[$0.id] = index }
        }

        var regions: [TextRegion] = []
        var linesByLabel: [Int: [OCRTextLine]] = [:]

        for block in blocks {

            var freeLines: [OCRTextLine] = []

            for line in block.lines {
                if let label = labelForLine[line.id] {
                    linesByLabel[label, default: []].append(line)
                } else {
                    freeLines.append(line)
                }
            }

            if !freeLines.isEmpty {
                regions.append(freeRegion(lines: freeLines))
            }
        }

        for (label, bubbleLines) in linesByLabel {

            let clusters = stackedClusters(
                of: bubbleLines,
                blockIndexForLine: blockIndexForLine
            )

            // Mehrere nebeneinanderliegende Textgruppen in einer Fläche:
            // Das sind sich berührende Blasen, die getrennt bleiben müssen.
            for cluster in clusters {
                regions.append(
                    detector.bubbleRegion(
                        label: label,
                        lines: cluster,
                        sharesArea: clusters.count > 1
                    )
                )
            }
        }

        return sortedInReadingOrder(regions)
    }

    /// Fasst die Zeilen einer Fläche nach ihren geometrischen Blöcken zusammen.
    /// Blöcke werden nur vereint, wenn sie übereinander stehen (horizontale
    /// Überlappung) – innerhalb einer Blase ist Text vertikal gestapelt.
    private static func stackedClusters(
        of lines: [OCRTextLine],
        blockIndexForLine: [UUID: Int]
    ) -> [[OCRTextLine]] {

        let groups = Dictionary(grouping: lines) { blockIndexForLine[$0.id] ?? -1 }
            .values
            .map { $0 }

        // Begrenzungsrahmen werden mitgeführt statt je Vergleich neu berechnet
        var clusters: [(lines: [OCRTextLine], box: CGRect)] = []

        for group in groups {

            let box = boundingBox(of: group)

            let matching = clusters.indices.filter { index in
                let other = clusters[index].box
                let overlap = min(box.maxX, other.maxX) - max(box.minX, other.minX)
                return overlap >= 0.3 * min(box.width, other.width)
            }

            if let first = matching.first {
                clusters[first].lines.append(contentsOf: group)
                clusters[first].box = clusters[first].box.union(box)

                for index in matching.dropFirst().reversed() {
                    clusters[first].lines.append(contentsOf: clusters[index].lines)
                    clusters[first].box = clusters[first].box.union(clusters[index].box)
                    clusters.remove(at: index)
                }
            } else {
                clusters.append((group, box))
            }
        }

        return clusters.map(\.lines)
    }

    /// Regionen ohne Sprechblasenerkennung – direkt aus der geometrischen Gruppierung.
    static func regionsWithoutBubbles(blocks: [OCRTextBlock]) -> [TextRegion] {
        sortedInReadingOrder(blocks.map { freeRegion(lines: $0.lines) })
    }

    // MARK: - Hilfsfunktionen

    /// Gemeinsamer Rahmen mehrerer Zeilen (`.zero` bei leerer Eingabe)
    static func boundingBox(of lines: [OCRTextLine]) -> CGRect {
        lines.dropFirst().reduce(lines.first?.boundingBox ?? .zero) { $0.union($1.boundingBox) }
    }

    fileprivate static func freeRegion(lines: [OCRTextLine]) -> TextRegion {

        let text = lines.map(\.text).joined(separator: " ")
        let averageHeight = lines.map(\.boundingBox.height).reduce(0, +) / CGFloat(lines.count)
        let wordCount = text.split(separator: " ").count

        // Große, kurze Schrift außerhalb von Blasen ist meist ein Soundeffekt
        let isSoundEffect = OCRService.looksLikeSoundEffect(text) ||
            (averageHeight > 0.03 && wordCount <= 2)

        return TextRegion(
            lines: lines,
            kind: isSoundEffect ? .soundEffect : .other,
            bubble: nil,
            language: detectLanguage(of: text)
        )
    }

    fileprivate static func detectLanguage(of text: String) -> String? {

        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)

        // Sehr kurze Texte („Hey!“) liefern unsichere Ergebnisse
        guard let (language, probability) = recognizer
            .languageHypotheses(withMaximum: 1)
            .first,
              probability >= 0.5 else {
            return nil
        }

        return language.rawValue
    }

    private static func sortedInReadingOrder(_ regions: [TextRegion]) -> [TextRegion] {
        regions.sorted {
            if abs($0.boundingBox.maxY - $1.boundingBox.maxY) > 0.01 {
                return $0.boundingBox.maxY > $1.boundingBox.maxY
            }
            return $0.boundingBox.minX < $1.boundingBox.minX
        }
    }
}

// MARK: - Region Growing

/// Kapselt die Pixel-Markierungen einer Seite. Jede gefüllte Fläche erhält
/// ein Label; Zeilen, deren Hintergrund in derselben Fläche liegt,
/// gehören zur selben Blase.
nonisolated private struct FloodFillDetector {

    private struct Area {
        var isOpen = false
        var pixelCount = 0
        var minX = Int.max
        var maxX = Int.min
        var minY = Int.max
        var maxY = Int.min
        /// Pixelindizes – nur für mögliche Blasen behalten (nicht für offene Flächen)
        var pixels: [Int] = []
        /// Silhouette: äußerste linke/rechte Position je Pixelreihe (ab `minY`).
        /// Schließt die „Löcher“ der Buchstaben.
        var rowMin: [Int] = []
        var rowMax: [Int] = []

        func covers(x: Int, y: Int) -> Bool {
            let row = y - minY
            guard row >= 0, row < rowMin.count else { return false }
            return rowMin[row] <= x && rowMax[row] >= x
        }
    }

    private let raster: PageRaster
    private let maxArea: Int
    private var labels: [Int32]
    private var areas: [Area] = []

    /// Kleinste und größte Helligkeit im Umfeld (Quadrat mit `erosionRadius`)
    /// jedes Pixels. Einmal pro Seite berechnet – danach ist die Prüfung,
    /// ob ein Pixel begehbar ist, ein einfacher Vergleich.
    private let neighborhoodMin: [UInt8]
    private let neighborhoodMax: [UInt8]

    init(raster: PageRaster) {
        self.raster = raster
        self.maxArea = Int(Double(raster.width * raster.height) * BubbleDetectionService.maxAreaFraction)
        self.labels = [Int32](repeating: -1, count: raster.width * raster.height)

        let extremes = Self.neighborhoodExtremes(
            raster.luminance,
            width: raster.width,
            height: raster.height,
            radius: BubbleDetectionService.erosionRadius
        )
        self.neighborhoodMin = extremes.min
        self.neighborhoodMax = extremes.max
    }

    /// Minimum- und Maximum-Filter über ein Quadrat mit Kantenlänge
    /// `2 · radius + 1` – mit vImage (Accelerate), da ein Swift-Filter
    /// über eine Million Pixel zu langsam wäre.
    private static func neighborhoodExtremes(
        _ values: [UInt8],
        width: Int,
        height: Int,
        radius: Int
    ) -> (min: [UInt8], max: [UInt8]) {

        var source = values
        var minimum = [UInt8](repeating: 0, count: values.count)
        var maximum = [UInt8](repeating: 0, count: values.count)
        let kernel = vImagePixelCount(2 * radius + 1)

        source.withUnsafeMutableBytes { sourceBytes in
            minimum.withUnsafeMutableBytes { minimumBytes in
                maximum.withUnsafeMutableBytes { maximumBytes in

                    func buffer(_ bytes: UnsafeMutableRawBufferPointer) -> vImage_Buffer {
                        vImage_Buffer(
                            data: bytes.baseAddress,
                            height: vImagePixelCount(height),
                            width: vImagePixelCount(width),
                            rowBytes: width
                        )
                    }

                    var sourceBuffer = buffer(sourceBytes)
                    var minimumBuffer = buffer(minimumBytes)
                    var maximumBuffer = buffer(maximumBytes)
                    let flags = vImage_Flags(kvImageNoFlags)

                    vImageMin_Planar8(&sourceBuffer, &minimumBuffer, nil, 0, 0, kernel, kernel, flags)
                    vImageMax_Planar8(&sourceBuffer, &maximumBuffer, nil, 0, 0, kernel, kernel, flags)
                }
            }
        }

        return (minimum, maximum)
    }

    /// Liegt der (normierte) Punkt innerhalb der Silhouette der Fläche?
    func contains(_ point: CGPoint, label: Int) -> Bool {
        areas[label].covers(x: raster.pixelX(point.x), y: raster.pixelY(point.y))
    }

    /// Label der Blase, in der die Zeile liegt – oder nil, wenn sie frei steht.
    mutating func bubbleLabel(for box: CGRect) -> Int? {

        guard let background = raster.medianLuminance(in: box) else {
            return nil
        }

        let bounds = raster.pixelBounds(of: box)
        let radius = BubbleDetectionService.erosionRadius

        // Innerhalb einer Zeile gibt es durch die Erosion kaum freie Pixel.
        // Deshalb auch knapp oberhalb und unterhalb suchen – dort liegt
        // bei Sprechblasen ihr Innenraum.
        let margin = max(radius + 1, (bounds.y1 - bounds.y0) / 2)
        let searchY0 = max(0, bounds.y0 - margin)
        let searchY1 = min(raster.height, bounds.y1 + margin)

        var votes: [Int: Int] = [:]

        for y in searchY0..<searchY1 {
            for x in bounds.x0..<bounds.x1 {

                let index = y * raster.width + x

                if labels[index] == -1,
                   isPassable(x: x, y: y, reference: background) {
                    fill(from: index, reference: background)
                }

                let label = Int(labels[index])

                if label >= 0 {
                    votes[label, default: 0] += 1
                }
            }
        }

        // Die Fläche mit den meisten Hintergrundpixeln der Zeile gewinnt
        guard let (label, _) = votes.max(by: { $0.value < $1.value }) else {
            return nil
        }

        let area = areas[label]

        // Offen (Bildfläche) oder zu klein, um die Zeile zu umschließen
        // (z. B. das Innere eines Buchstabens) → keine Blase.
        // Die erodierte Fläche ist um `radius` kleiner als die echte.
        let tolerance = radius + 2

        guard !area.isOpen,
              area.minX <= bounds.x0 + tolerance, area.maxX >= bounds.x1 - 1 - tolerance,
              area.minY <= bounds.y0 + tolerance, area.maxY >= bounds.y1 - 1 - tolerance else {
            return nil
        }

        return label
    }

    /// Anteil der Textfläche an der Blasenfläche (Bounding Boxes)
    func textCoverage(label: Int, lines: [OCRTextLine]) -> Double {
        let area = areas[label]
        let text = raster.pixelBounds(of: OCRTextBlock(lines: lines).boundingBox)

        let textArea = Double((text.x1 - text.x0) * (text.y1 - text.y0))
        let bubbleArea = Double((area.maxX - area.minX + 1) * (area.maxY - area.minY + 1))

        return textArea / max(bubbleArea, 1)
    }

    /// Ein Pixel ist begehbar, wenn sein gesamtes Umfeld (Quadrat mit
    /// `erosionRadius`) zum Hintergrund passt – das entspricht einer Erosion.
    private func isPassable(x: Int, y: Int, reference: Int) -> Bool {

        let radius = BubbleDetectionService.erosionRadius

        guard x >= radius, y >= radius,
              x < raster.width - radius, y < raster.height - radius else {
            return false
        }

        let index = y * raster.width + x
        let tolerance = BubbleDetectionService.colorTolerance

        return Int(neighborhoodMin[index]) >= reference - tolerance &&
            Int(neighborhoodMax[index]) <= reference + tolerance
    }

    private mutating func fill(from seed: Int, reference: Int) {

        let label = Int32(areas.count)
        let width = raster.width
        let height = raster.height

        var area = Area()
        var stack = [seed]
        labels[seed] = label

        while let index = stack.popLast() {

            let x = index % width
            let y = index / width

            area.pixelCount += 1
            area.minX = min(area.minX, x)
            area.maxX = max(area.maxX, x)
            area.minY = min(area.minY, y)
            area.maxY = max(area.maxY, y)

            // Erreicht die Fläche den Seitenrand, ist sie keine geschlossene Blase
            let edge = BubbleDetectionService.erosionRadius + 1
            if x <= edge || y <= edge || x >= width - 1 - edge || y >= height - 1 - edge {
                area.isOpen = true
            }

            if area.pixelCount > maxArea {
                area.isOpen = true
            }

            if !area.isOpen {
                area.pixels.append(index)
            } else if !area.pixels.isEmpty {
                area.pixels = []
            }

            // 4er-Nachbarschaft: Diagonale Lücken in Konturen lassen nichts durch
            if x > 0 { visit(index - 1, reference: reference, label: label, stack: &stack) }
            if x < width - 1 { visit(index + 1, reference: reference, label: label, stack: &stack) }
            if y > 0 { visit(index - width, reference: reference, label: label, stack: &stack) }
            if y < height - 1 { visit(index + width, reference: reference, label: label, stack: &stack) }
        }

        if !area.isOpen {
            let rowCount = area.maxY - area.minY + 1
            area.rowMin = [Int](repeating: Int.max, count: rowCount)
            area.rowMax = [Int](repeating: Int.min, count: rowCount)

            for index in area.pixels {
                let row = index / width - area.minY
                let x = index % width
                area.rowMin[row] = min(area.rowMin[row], x)
                area.rowMax[row] = max(area.rowMax[row], x)
            }
        }

        areas.append(area)
    }

    private mutating func visit(_ index: Int, reference: Int, label: Int32, stack: inout [Int]) {
        guard labels[index] == -1,
              isPassable(x: index % raster.width, y: index / raster.width, reference: reference) else {
            return
        }

        labels[index] = label
        stack.append(index)
    }

    // MARK: - Blasen-Region erzeugen

    /// Blasenart aus Füllgrad (Kasten → Erzähltext) und Konturverlauf
    /// (stark gewellt → Gedankenblase)
    private func classify(_ area: Area) -> TextRegion.Kind {

        let rowCount = area.rowMin.count
        let rowMin = area.rowMin
        let rowMax = area.rowMax

        var filledArea = 0
        var perimeter = 0
        var previous: (min: Int, max: Int)?

        for row in 0..<rowCount where rowMin[row] <= rowMax[row] {
            let span = rowMax[row] - rowMin[row] + 1
            filledArea += span

            if let previous {
                perimeter += 2 + abs(rowMin[row] - previous.min) + abs(rowMax[row] - previous.max)
            } else {
                perimeter += span
            }

            previous = (rowMin[row], rowMax[row])
        }

        if let previous {
            perimeter += previous.max - previous.min + 1
        }

        let boxArea = (area.maxX - area.minX + 1) * rowCount
        let fillRatio = Double(filledArea) / Double(max(boxArea, 1))
        let compactness = Double(perimeter * perimeter) / (4 * .pi * Double(max(filledArea, 1)))

        if fillRatio >= BubbleDetectionService.captionFillRatio {
            return .caption
        }
        if compactness >= BubbleDetectionService.thoughtCompactness {
            return .thought
        }
        return .speech
    }

    /// - Parameter sharesArea: Die Fläche enthält mehrere nebeneinander
    ///   liegende Textgruppen (sich berührende Blasen). Grenzen und Innenraum
    ///   werden dann eng um den eigenen Text gelegt.
    func bubbleRegion(label: Int, lines: [OCRTextLine], sharesArea: Bool) -> TextRegion {

        let area = areas[label]
        let fillColor = medianColor(of: area)
        let textBox = BubbleDetectionService.boundingBox(of: lines)

        // Sich berührende Blasen: eng um den eigenen Text, immer Sprechblase –
        // die Klassifikation unten wäre für die gemeinsame Fläche ohnehin falsch
        if sharesArea {
            let padded = textBox.insetBy(dx: -0.01, dy: -0.008)

            return TextRegion(
                lines: lines,
                kind: .speech,
                bubble: Bubble(bounds: padded, interior: padded, fillColor: fillColor),
                language: BubbleDetectionService.detectLanguage(
                    of: lines.map(\.text).joined(separator: " ")
                )
            )
        }

        let kind = classify(area)

        // Die erodierte Fläche um den Radius wieder auf die echte Blasengröße weiten
        let radius = BubbleDetectionService.erosionRadius

        let areaBounds = raster.normalizedRect(
            x0: max(0, area.minX - radius),
            x1: min(raster.width, area.maxX + 1 + radius),
            y0: max(0, area.minY - radius),
            y1: min(raster.height, area.maxY + 1 + radius)
        )

        // Steht Text auf einer großen einfarbigen Bildfläche (Himmel, Eis),
        // wäre deren Umriss als Tippfläche viel zu groß. Deshalb auf eine
        // großzügige Umgebung des Textes begrenzen – echte Blasen sind
        // davon praktisch nicht betroffen.
        let neighborhood = textBox.insetBy(
            dx: -(textBox.width * 0.5 + 0.015),
            dy: -(textBox.height * 0.6 + 0.015)
        )
        let bounds = areaBounds.intersection(neighborhood).union(textBox)

        let interior = interiorRect(
            around: textBox,
            area: area,
            rowMin: area.rowMin,
            rowMax: area.rowMax
        )
        .intersection(bounds)
        .union(textBox)

        let bubble = Bubble(
            bounds: bounds,
            interior: interior,
            fillColor: fillColor,
            shape: shape(of: area, within: bounds)
        )

        return TextRegion(
            lines: lines,
            kind: kind,
            bubble: bubble,
            language: BubbleDetectionService.detectLanguage(
                of: lines.map(\.text).joined(separator: " ")
            )
        )
    }

    /// Median je Farbkanal. Robuster als der Mittelwert, da die Fläche auch
    /// ähnlich helle, aber farbige Pixel enthalten kann (z. B. Leuchtränder).
    private func medianColor(of area: Area) -> RGBAColor {

        var histograms = [[Int]](repeating: [Int](repeating: 0, count: 256), count: 3)
        var count = 0

        // Jedes vierte Pixel reicht für eine stabile Schätzung
        for index in stride(from: 0, to: area.pixels.count, by: 4) {
            let color = raster.color(atIndex: area.pixels[index])
            histograms[0][color.r] += 1
            histograms[1][color.g] += 1
            histograms[2][color.b] += 1
            count += 1
        }

        func median(_ histogram: [Int]) -> Double {
            PageRaster.median(ofHistogram: histogram, count: count).map { Double($0) / 255 } ?? 1
        }

        return RGBAColor(
            red: median(histograms[0]),
            green: median(histograms[1]),
            blue: median(histograms[2])
        )
    }

    /// Vereinfachte Silhouette mit 14 Zeilen, begrenzt auf `bounds`
    private func shape(of area: Area, within bounds: CGRect) -> [BubbleSpan] {

        let radius = BubbleDetectionService.erosionRadius
        let rowCount = area.rowMin.count
        let samples = 14

        return (0..<samples).compactMap { sample in

            let row = min(rowCount - 1, Int((Double(sample) + 0.5) / Double(samples) * Double(rowCount)))

            guard area.rowMin[row] <= area.rowMax[row] else { return nil }

            let y = 1 - (CGFloat(area.minY + row) + 0.5) / CGFloat(raster.height)
            let minX = CGFloat(area.rowMin[row] - radius) / CGFloat(raster.width)
            let maxX = CGFloat(area.rowMax[row] + 1 + radius) / CGFloat(raster.width)

            guard y >= bounds.minY, y <= bounds.maxY else { return nil }

            return BubbleSpan(
                y: y,
                minX: max(minX, bounds.minX),
                maxX: min(maxX, bounds.maxX)
            )
        }
    }

    /// Weitet den Textbereich schrittweise auf, solange das Rechteck
    /// vollständig innerhalb der Blasen-Silhouette bleibt.
    private func interiorRect(
        around textBox: CGRect,
        area: Area,
        rowMin: [Int],
        rowMax: [Int]
    ) -> CGRect {

        let start = raster.pixelBounds(of: textBox)

        var x0 = max(start.x0, area.minX)
        var x1 = min(start.x1, area.maxX + 1)
        var y0 = max(start.y0, area.minY)
        var y1 = min(start.y1, area.maxY + 1)

        func covers(row y: Int, from left: Int, to right: Int) -> Bool {
            let row = y - area.minY
            guard row >= 0, row < rowMin.count else { return false }
            return rowMin[row] <= left && rowMax[row] >= right - 1
        }

        func coversColumn(_ x: Int) -> Bool {
            (y0..<y1).allSatisfy { covers(row: $0, from: x, to: x + 1) }
        }

        var grew = true

        while grew {
            grew = false

            if covers(row: y0 - 1, from: x0, to: x1) { y0 -= 1; grew = true }
            if covers(row: y1, from: x0, to: x1) { y1 += 1; grew = true }
            if x0 > area.minX, coversColumn(x0 - 1) { x0 -= 1; grew = true }
            if x1 <= area.maxX, coversColumn(x1) { x1 += 1; grew = true }
        }

        // Etwas Abstand zur Kontur lassen, aber nie kleiner als der Text werden
        let margin = 2
        let interior = raster.normalizedRect(
            x0: min(x0 + margin, start.x0),
            x1: max(x1 - margin, start.x1),
            y0: min(y0 + margin, start.y0),
            y1: max(y1 - margin, start.y1)
        )

        return interior.union(textBox)
    }
}
