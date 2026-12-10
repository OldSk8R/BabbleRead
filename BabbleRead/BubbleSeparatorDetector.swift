//
//  BubbleSeparatorDetector.swift
//  BabbleRead
//

import CoreGraphics

/// Erkennt, ob zwischen zwei Textzeilen eine Sprechblasen-Grenze liegt.
///
/// Rein geometrische Regeln können eng gestapelte Sprechblasen nicht
/// trennen, da deren Abstand oft kaum größer ist als der Zeilenabstand.
/// Zwischen zwei Blasen verläuft aber fast immer eine Kontur oder der
/// Hintergrund wechselt. Genau das wird im Spalt zwischen den Zeilen geprüft.
///
/// Lebt nur für eine Gruppierung (nicht threadsicher): Die Hintergrund-
/// helligkeit jeder Zeile wird zwischengespeichert, da dieselbe Zeile mit
/// vielen anderen verglichen wird.
nonisolated final class BubbleSeparatorDetector {

    /// Helligkeitsunterschied (0–255), ab dem ein Pixel nicht mehr
    /// zum Hintergrund der Zeile gehört.
    private static let contrastThreshold = 70

    /// Länge einer durchgehenden Kontur (relativ zur geprüften Breite),
    /// ab der eine Pixelreihe als Trennlinie gilt. Es zählt bewusst die
    /// längste zusammenhängende Strecke und nicht der Gesamtanteil:
    /// Nicht erkannte Schrift im Spalt besteht aus vielen kurzen Stücken,
    /// eine Blasenkontur dagegen aus einem durchgehenden Strich.
    private static let separatorRunRatio = 0.5

    /// Unterschied der Hintergrundhelligkeit beider Zeilen, ab dem sie
    /// als unterschiedliche Bereiche gelten (z. B. Blase vs. Bildfläche).
    private static let backgroundDifferenceThreshold = 60

    private let raster: PageRaster

    private struct BoxKey: Hashable {
        let x, y, width, height: CGFloat
        init(_ box: CGRect) {
            (x, y, width, height) = (box.minX, box.minY, box.width, box.height)
        }
    }

    private var backgrounds: [BoxKey: Int?] = [:]

    init(raster: PageRaster) {
        self.raster = raster
    }

    private func background(of box: CGRect) -> Int? {
        let key = BoxKey(box)
        if let cached = backgrounds[key] {
            return cached
        }
        let value = raster.medianLuminance(in: box)
        backgrounds[key] = value
        return value
    }

    /// `first` und `second` sind normierte Vision-Koordinaten (Ursprung unten links).
    func hasSeparator(between first: CGRect, and second: CGRect) -> Bool {

        // Hintergrund der beiden Zeilen vergleichen
        guard let firstBackground = background(of: first),
              let secondBackground = background(of: second) else {
            return false
        }

        if abs(firstBackground - secondBackground) > Self.backgroundDifferenceThreshold {
            return true
        }

        // Spalt zwischen den Zeilen bestimmen
        let upper = first.midY > second.midY ? first : second
        let lower = first.midY > second.midY ? second : first

        let gapTop = raster.pixelY(upper.minY)
        let gapBottom = raster.pixelY(lower.maxY)

        // Zeilen berühren oder überlappen sich – kein Spalt zum Prüfen
        guard gapBottom - gapTop >= 2 else {
            return false
        }

        // Horizontal nur dort prüfen, wo sich beide Zeilen überlappen.
        // Ohne Überlappung den Bereich zwischen den Zeilenmitten nehmen.
        var spanStart = max(first.minX, second.minX)
        var spanEnd = min(first.maxX, second.maxX)

        if spanEnd - spanStart < 0.01 {
            spanStart = min(first.midX, second.midX)
            spanEnd = max(first.midX, second.midX)
        }

        let xStart = raster.pixelX(spanStart)
        let xEnd = raster.pixelX(spanEnd)

        guard xEnd - xStart >= 3 else {
            return false
        }

        let reference = (firstBackground + secondBackground) / 2
        let requiredRun = Int(Double(xEnd - xStart) * Self.separatorRunRatio)

        // Je eine Reihe Abstand zu den Zeilen halten (Unterlängen, Ränder)
        for y in (gapTop + 1)..<gapBottom {

            var currentRun = 0

            for x in xStart..<xEnd {

                if differsFromBackground(x: x, aroundY: y, reference: reference) {
                    currentRun += 1

                    if currentRun >= requiredRun {
                        return true
                    }
                } else {
                    currentRun = 0
                }
            }
        }

        return false
    }

    /// Prüft das Pixel und seine vertikalen Nachbarn. So bleibt auch eine
    /// leicht schräge oder gebogene Kontur eine zusammenhängende Strecke.
    private func differsFromBackground(x: Int, aroundY y: Int, reference: Int) -> Bool {

        for row in max(0, y - 1)...min(raster.height - 1, y + 1) {
            if abs(raster.luminance(x: x, y: row) - reference) > Self.contrastThreshold {
                return true
            }
        }

        return false
    }
}
