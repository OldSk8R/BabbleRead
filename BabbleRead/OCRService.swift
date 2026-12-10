//
//  OCRService.swift
//  BabbleRead
//

import Foundation
import Vision
import CoreImage
import CoreImage.CIFilterBuiltins
import CoreGraphics
import ImageIO

// `nonisolated`: Das Projekt isoliert standardmäßig auf den MainActor.
// OCR soll aber im Hintergrund laufen, ohne die Oberfläche zu blockieren.
nonisolated struct OCRTextLine: Identifiable, Sendable, Codable {
    // Nur zur Laufzeit – wird bewusst nicht gespeichert (siehe CodingKeys)
    var id = UUID()
    let text: String
    let boundingBox: CGRect
    let confidence: Float

    init(text: String, boundingBox: CGRect, confidence: Float) {
        self.text = text
        self.boundingBox = boundingBox
        self.confidence = confidence
    }

    private enum CodingKeys: String, CodingKey {
        case text, boundingBox, confidence
    }

    /// Lesereihenfolge: von oben nach unten, bei gleicher Höhe von links
    /// (Vision-Koordinaten, Ursprung unten links)
    static func readingOrder(_ lhs: OCRTextLine, _ rhs: OCRTextLine) -> Bool {
        if lhs.boundingBox.midY != rhs.boundingBox.midY {
            return lhs.boundingBox.midY > rhs.boundingBox.midY
        }
        return lhs.boundingBox.minX < rhs.boundingBox.minX
    }
}

nonisolated struct OCRTextBlock: Identifiable, Sendable {

    let id: UUID
    let text: String
    let lines: [OCRTextLine]
    let boundingBox: CGRect

    /// Ein Block ohne Zeilen erhält ein leeres Rechteck (`.zero`).
    init(lines: [OCRTextLine]) {
        let orderedLines = lines.sorted(by: OCRTextLine.readingOrder)

        self.id = UUID()
        self.lines = orderedLines
        self.text = orderedLines
            .map(\.text)
            .joined(separator: " ")
        self.boundingBox = orderedLines.dropFirst().reduce(orderedLines.first?.boundingBox ?? .zero) {
            $0.union($1.boundingBox)
        }
    }
}

/// Texterkennung (Vision) und geometrische Gruppierung der erkannten Zeilen.
nonisolated enum OCRService {

    private static let soundWords: Set<String> = [
        "BOOM", "POW", "BANG", "CRASH",
        "SMASH", "WHAM", "ZAP", "BAM",
        "KAPOW", "WHOOSH", "THUD", "SLAM",
        "CRACK", "SNAP", "CLANG", "CLUNK",
        "THWACK", "SPLASH", "SMACK", "KABOOM", "CLICK", "TICK"
    ]

    static func looksLikeSoundEffect(_ text: String) -> Bool {
        let word = text
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .uppercased()
            .trimmingCharacters(in: .punctuationCharacters)

        return soundWords.contains(word)
    }

    /// Erkennt alle Textzeilen einer Seite, sortiert in Lesereihenfolge.
    static func recognizeText(in imageURL: URL) throws -> [OCRTextLine] {

        // Abbruch prüfen, bevor die teuren Schritte beginnen (z. B. wenn der
        // Benutzer bereits weitergeblättert hat). Vision selbst lässt sich
        // mitten im Lauf nicht abbrechen.
        try Task.checkCancellation()

        let pageImage = try prepareImage(from: imageURL)

        try Task.checkCancellation()

        return try recognize(in: pageImage).sorted(by: OCRTextLine.readingOrder)
    }

    /// Führt einen einzelnen OCR-Durchlauf aus
    private static func recognize(in image: CGImage) throws -> [OCRTextLine] {

        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.minimumTextHeight = 0.005
        request.recognitionLanguages = ["en-US", "de-DE"]
        request.usesLanguageCorrection = true

        // Weniger CPU/GPU-Konkurrenz mit der Darstellung (Seitenanimation).
        // Ändert nicht das Ergebnis, nur die Ressourcennutzung.
        request.preferBackgroundProcessing = true

        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])

        return (request.results ?? []).compactMap { observation in
            guard let candidate = observation.topCandidates(1).first else {
                return nil
            }

            return OCRTextLine(
                text: candidate.string,
                boundingBox: observation.boundingBox,
                confidence: candidate.confidence
            )
        }
    }

    /// Ein gemeinsamer Core-Image-Kontext (Apple rät davon ab, viele zu erzeugen).
    /// Niedrige GPU-Priorität: Die Bildvorbereitung darf die Animationen der
    /// Oberfläche nicht ausbremsen.
    private static let imageContext = CIContext(options: [
        .priorityRequestLow: true,
        .cacheIntermediates: false
    ])

    /// Version der Texterkennung. Erhöhen, wenn sich Vision-Einstellungen
    /// oder die Bildvorbereitung ändern – gespeicherte Zeilen werden dann neu erkannt.
    static let ocrVersion = 1

    /// Komplette Seitenanalyse: Texterkennung, Gruppierung und – falls
    /// aktiviert – Zuordnung zu Sprechblasen.
    static func analyzePage(
        at imageURL: URL,
        detectBubbles: Bool
    ) throws -> PageAnalysis {

        let lines = try recognizeText(in: imageURL)

        return analysis(for: lines, imageURL: imageURL, detectBubbles: detectBubbles)
    }

    /// Bildet Regionen aus bereits erkannten Zeilen (z. B. aus dem Speicher),
    /// ohne die Texterkennung zu wiederholen. Ist das Bild nicht lesbar,
    /// wird rein geometrisch gruppiert.
    static func analysis(
        for lines: [OCRTextLine],
        imageURL: URL,
        detectBubbles: Bool
    ) -> PageAnalysis {

        // Das Bild wird nur einmal geladen und von beiden Verfahren genutzt
        let raster = PageRaster(contentsOf: imageURL)

        let blocks = groupIntoBlocks(
            lines,
            separatorDetector: raster.map(BubbleSeparatorDetector.init(raster:))
        )

        let regions: [TextRegion]

        if detectBubbles, let raster {
            regions = BubbleDetectionService.regions(
                lines: lines,
                blocks: blocks,
                raster: raster
            )
        } else {
            regions = BubbleDetectionService.regionsWithoutBubbles(blocks: blocks)
        }

        return PageAnalysis(
            ocrVersion: ocrVersion,
            groupingVersion: BubbleDetectionService.version,
            bubbleDetectionEnabled: detectBubbles,
            lines: lines,
            regions: regions,
            imageAspectRatio: raster.map { Double($0.width) / Double($0.height) }
                ?? imageAspectRatio(of: imageURL)
        )
    }

    /// Seitenverhältnis aus dem Bild-Header – ohne das Bild zu dekodieren
    static func imageAspectRatio(of url: URL) -> Double? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let size = PageImageIO.orientedPixelSize(of: source),
              size.height > 0 else {
            return nil
        }
        return Double(size.width) / Double(size.height)
    }

    static func groupIntoBlocks(
        _ lines: [OCRTextLine],
        separatorDetector: BubbleSeparatorDetector? = nil
    ) -> [OCRTextBlock] {

        // Von oben nach unten sortieren
        let sortedLines = lines.sorted {
            $0.boundingBox.midY > $1.boundingBox.midY
        }

        var groups: [[OCRTextLine]] = []

        for line in sortedLines {

            // Prüfen, zu welchen bestehenden Gruppen
            // diese Zeile räumlich passen könnte
            let matchingGroups = groups.indices.filter { index in

                groups[index].contains { existingLine in

                    areLinesRelated(line, existingLine) &&
                        separatorDetector?.hasSeparator(
                            between: line.boundingBox,
                            and: existingLine.boundingBox
                        ) != true
                }
            }

            if matchingGroups.isEmpty {

                groups.append([line])

            } else {

                let firstIndex = matchingGroups[0]

                groups[firstIndex].append(line)

                // Falls mehrere Gruppen verbunden werden,
                // diese zusammenführen
                for index in matchingGroups.dropFirst().reversed() {

                    groups[firstIndex].append(
                        contentsOf: groups[index]
                    )

                    groups.remove(at: index)
                }
            }
        }

        return groups
            .map { OCRTextBlock(lines: $0) }
            .sorted {
                $0.boundingBox.midY > $1.boundingBox.midY
            }
    }


    // Prüft, ob zwei Textzeilen zusammengehören
    private static func areLinesRelated(
        _ first: OCRTextLine,
        _ second: OCRTextLine
    ) -> Bool {

        let a = first.boundingBox
        let b = second.boundingBox

        // Vertikalen Abstand berechnen
        let verticalGap = max(
            0,
            max(a.minY, b.minY) - min(a.maxY, b.maxY)
        )

        let allowedGap = max(
            0.012,
            max(a.height, b.height) * 1.6
        )

        // Zu weit auseinander? Dann gehören sie
        // wahrscheinlich nicht zusammen.
        guard verticalGap <= allowedGap else {
            return false
        }

        // Horizontale Überlappung berechnen
        let overlapWidth = max(
            0,
            min(a.maxX, b.maxX) - max(a.minX, b.minX)
        )

        let smallerWidth = max(
            0.0001,
            min(a.width, b.width)
        )

        let overlapRatio = overlapWidth / smallerWidth

        // Alternativ dürfen die Textmitten
        // relativ nahe beieinander liegen.
        let centerDistance = abs(a.midX - b.midX)

        return overlapRatio >= 0.25 ||
               centerDistance <= 0.06
    }

    

    /// Bereitet die Seite für Vision vor: Kontrast leicht anheben, Schrift-
    /// konturen schärfen und kleine Seiten verdoppeln (kleine Schrift wird
    /// so zuverlässiger erkannt). Die EXIF-Ausrichtung wird wie in der
    /// Anzeige angewendet, damit die Markierungen an der richtigen Stelle sitzen.
    ///
    /// Achtung: Änderungen hier erfordern eine Erhöhung von `ocrVersion`.
    private static func prepareImage(from url: URL) throws -> CGImage {

        guard let original = PageImageIO.orientedImage(at: url) else {
            throw ocrError(code: 1, "Comicbild konnte nicht geladen werden.")
        }

        let contrast = CIFilter.colorControls()
        contrast.inputImage = CIImage(cgImage: original)
        contrast.contrast = 1.15
        contrast.brightness = 0
        contrast.saturation = 1

        let sharpen = CIFilter.sharpenLuminance()
        sharpen.inputImage = contrast.outputImage
        sharpen.sharpness = 0.35

        guard var image = sharpen.outputImage else {
            throw ocrError(code: 2, "Bildvorbereitung fehlgeschlagen.")
        }

        if max(original.width, original.height) < 2200 {
            image = image.transformed(by: CGAffineTransform(scaleX: 2, y: 2))
        }

        guard let result = imageContext.createCGImage(image, from: image.extent) else {
            throw ocrError(code: 2, "Bildvorbereitung fehlgeschlagen.")
        }

        return result
    }

    private static func ocrError(code: Int, _ message: String) -> NSError {
        NSError(domain: "BabbleRead.OCR", code: code, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
