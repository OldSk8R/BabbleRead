
import Foundation
import Vision
import CoreImage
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
}

nonisolated struct OCRTextBlock: Identifiable, Sendable {

    let id: UUID
    let text: String
    let lines: [OCRTextLine]
    let boundingBox: CGRect

    init(lines: [OCRTextLine]) {

        let orderedLines = lines.sorted {
            if $0.boundingBox.midY != $1.boundingBox.midY {
                return $0.boundingBox.midY > $1.boundingBox.midY
            }

            return $0.boundingBox.minX < $1.boundingBox.minX
        }

        self.id = UUID()
        self.lines = orderedLines
        self.text = orderedLines
            .map { $0.text }
            .joined(separator: " ")

        var combinedBox = orderedLines[0].boundingBox

        for line in orderedLines.dropFirst() {
            combinedBox = combinedBox.union(line.boundingBox)
        }

        self.boundingBox = combinedBox
    }
}


nonisolated struct OCRService {

    

    static func looksLikeSoundEffect(_ text: String) -> Bool {
        let normalized = text
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .uppercased()

        let word = normalized
            .trimmingCharacters(in: .punctuationCharacters)

        let soundWords: Set<String> = [
            "BOOM", "POW", "BANG", "CRASH",
            "SMASH", "WHAM", "ZAP", "BAM",
            "KAPOW", "WHOOSH", "THUD", "SLAM",
            "CRACK", "SNAP", "CLANG", "CLUNK",
            "THWACK", "SPLASH", "SMACK", "KABOOM", "CLICK", "TICK"
        ]

        return soundWords.contains(word)
    }
    
    
    static func recognizeText(
        in imageURL: URL
    ) throws -> [OCRTextLine] {

        // Vorhandene Bildvorbereitung verwenden
        // Abbruch prüfen, bevor die teuren Schritte beginnen (z. B. wenn der
        // Benutzer bereits weitergeblättert hat)
        try Task.checkCancellation()

        let pageImage = try prepareImage(from: imageURL)

        try Task.checkCancellation()

        let pageSize = CGSize(
            width: CGFloat(pageImage.width),
            height: CGFloat(pageImage.height)
        )

        // Erster Durchlauf: ganze Seite
        var allLines = try recognize(in: pageImage)

        
//        // Ausschnitte: jeweils 60 % der Bildbreite und -höhe
//        let tileWidth = max(1, Int(CGFloat(pageImage.width) * 0.6))
//        let tileHeight = max(1, Int(CGFloat(pageImage.height) * 0.6))
//
//        let width = pageImage.width
//        let height = pageImage.height
//
//        // Vier überlappende Bildausschnitte
//        let origins: [(Int, Int)] = [
//            (0, 0),
//            (width - tileWidth, 0),
//            (0, height - tileHeight),
//            (width - tileWidth, height - tileHeight)
//        ]
//
//        for (x, y) in origins {
//
//            let cropRect = CGRect(
//                x: CGFloat(x),
//                y: CGFloat(y),
//                width: CGFloat(tileWidth),
//                height: CGFloat(tileHeight)
//            )
//
//            guard let croppedImage = pageImage.cropping(
//                to: cropRect
//            ) else {
//                continue
//            }
//
//            // Ausschnitt separat analysieren
//            let cropLines = try recognize(in: croppedImage)
//
//            // Positionen zurück auf die ganze Comicseite übertragen
//            for line in cropLines {
//
//                let pageBox = mapToPage(
//                    line.boundingBox,
//                    cropRect: cropRect,
//                    pageSize: pageSize
//                )
//
//                allLines.append(
//                    OCRTextLine(
//                        text: line.text,
//                        boundingBox: pageBox,
//                        confidence: line.confidence
//                    )
//                )
//            }
//        }

        // Doppelte Erkennungen entfernen
        //let uniqueLines = removeDuplicates(allLines)
        let uniqueLines = allLines
        
#if DEBUG
for line in uniqueLines {
    if Self.looksLikeSoundEffect(line.text) {
        print("Möglicher Soundeffekt: \(line.text)")
    }
}
#endif

        
        
        // Von oben nach unten sortieren
        return uniqueLines.sorted {
            if $0.boundingBox.midY != $1.boundingBox.midY {
                return $0.boundingBox.midY > $1.boundingBox.midY
            }

            return $0.boundingBox.minX < $1.boundingBox.minX
        }
    }

    
    
    // Führt einen einzelnen OCR-Durchlauf aus
    private static func recognize(
        in image: CGImage
    ) throws -> [OCRTextLine] {

        let request = VNRecognizeTextRequest()

        request.recognitionLevel = .accurate
        request.minimumTextHeight = 0.005

        request.recognitionLanguages = [
            "en-US",
            "de-DE"
        ]

        request.usesLanguageCorrection = true

        // Weniger CPU/GPU-Konkurrenz mit der Darstellung (Seitenanimation).
        // Ändert nicht das Ergebnis, nur die Ressourcennutzung.
        request.preferBackgroundProcessing = true

        let handler = VNImageRequestHandler(
            cgImage: image,
            options: [:]
        )

        try handler.perform([request])

        return (request.results ?? []).compactMap { observation in

            guard let candidate =
                observation.topCandidates(1).first else {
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
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Double,
              let height = properties[kCGImagePropertyPixelHeight] as? Double,
              height > 0 else {
            return nil
        }

        // EXIF-Ausrichtung 5–8 bedeutet: Breite und Höhe sind vertauscht
        let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
        return orientation >= 5 ? height / width : width / height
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

    

    // Wandelt die Position eines Ausschnitts
    // in die Koordinaten der ganzen Comicseite um
    private static func mapToPage(
        _ box: CGRect,
        cropRect: CGRect,
        pageSize: CGSize
    ) -> CGRect {

        let minX = (
            cropRect.minX + box.minX * cropRect.width
        ) / pageSize.width

        let maxX = (
            cropRect.minX + box.maxX * cropRect.width
        ) / pageSize.width

        // Vision verwendet einen Ursprung unten links.
        // Die Ausschnitte werden dagegen von oben berechnet.
        let minY = 1 - (
            cropRect.minY + (1 - box.minY) * cropRect.height
        ) / pageSize.height

        let maxY = 1 - (
            cropRect.minY + (1 - box.maxY) * cropRect.height
        ) / pageSize.height

        return CGRect(
            x: minX,
            y: minY,
            width: maxX - minX,
            height: maxY - minY
        )
    }


    // Doppelte Texte anhand ihres Textes
    // und der räumlichen Überlappung entfernen
    private static func removeDuplicates(
        _ lines: [OCRTextLine]
    ) -> [OCRTextLine] {

        var uniqueLines: [OCRTextLine] = []

        for line in lines {

            let normalizedText = line.text
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()

            let duplicateIndex = uniqueLines.firstIndex { existing in

                let existingText = existing.text
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .lowercased()

                return normalizedText == existingText &&
                    intersectionOverUnion(
                        existing.boundingBox,
                        line.boundingBox
                    ) > 0.4
            }

            if let index = duplicateIndex {

                // Bei doppelter Erkennung die sicherere behalten
                if line.confidence > uniqueLines[index].confidence {
                    uniqueLines[index] = line
                }

            } else {
                uniqueLines.append(line)
            }
        }

        return uniqueLines
    }


    // Berechnet die Überlappung zweier Rechtecke
    private static func intersectionOverUnion(
        _ first: CGRect,
        _ second: CGRect
    ) -> CGFloat {

        let intersection = first.intersection(second)

        guard !intersection.isNull, !intersection.isEmpty else {
            return 0
        }

        let intersectionArea =
            intersection.width * intersection.height

        let unionArea =
            first.width * first.height +
            second.width * second.height -
            intersectionArea

        guard unionArea > 0 else {
            return 0
        }

        return intersectionArea / unionArea
    }

    

    private static func prepareImage(
        from url: URL
    ) throws -> CGImage {

        // Originalbild laden
        guard let source = CGImageSourceCreateWithURL(
            url as CFURL,
            nil
        ),
        let original = CGImageSourceCreateImageAtIndex(
            source,
            0,
            nil
        ) else {
            throw NSError(
                domain: "BabbleRead.OCR",
                code: 1,
                userInfo: [
                    NSLocalizedDescriptionKey:
                    "Comicbild konnte nicht geladen werden."
                ]
            )
        }

        var image = CIImage(cgImage: original)

        // Kontrast verbessern
        if let contrast = CIFilter(
            name: "CIColorControls"
        ) {
            contrast.setValue(
                image,
                forKey: kCIInputImageKey
            )

            contrast.setValue(
                1.15,
                forKey: kCIInputContrastKey
            )

            contrast.setValue(
                0.0,
                forKey: kCIInputBrightnessKey
            )

            image = contrast.outputImage ?? image
        }

        // Schriftkonturen leicht schärfen
        if let sharpen = CIFilter(
            name: "CISharpenLuminance"
        ) {
            sharpen.setValue(
                image,
                forKey: kCIInputImageKey
            )

            sharpen.setValue(
                0.35,
                forKey: "inputSharpness"
            )

            image = sharpen.outputImage ?? image
        }

        // Kleine Bilder vergrößern
        let largestDimension = max(
            original.width,
            original.height
        )

        if largestDimension < 2200 {
            image = image.transformed(
                by: CGAffineTransform(
                    scaleX: 2.0,
                    y: 2.0
                )
            )
        }

        // Bearbeitetes Bild erzeugen
        let context = Self.imageContext

        guard let result = context.createCGImage(
            image,
            from: image.extent
        ) else {
            throw NSError(
                domain: "BabbleRead.OCR",
                code: 2,
                userInfo: [
                    NSLocalizedDescriptionKey:
                    "Bildvorbereitung fehlgeschlagen."
                ]
            )
        }

        return result
    }
}
