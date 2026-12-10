//
//  TextRegion.swift
//  BabbleRead
//

import Foundation
import CoreGraphics

/// Ein zusammenhängender, übersetzbarer Textbereich einer Comicseite –
/// im Idealfall der komplette Text einer Sprechblase.
///
/// Übersetzungsstatus und Zielsprache gehören bewusst nicht hierher:
/// Sie sind Laufzeit-Zustand der Übersetzung, damit Texterkennung und
/// Übersetzung unabhängig voneinander gespeichert und geändert werden können.
nonisolated struct TextRegion: Identifiable, Sendable, Codable {

    enum Kind: String, Sendable, Codable {
        case speech       // Sprechblase
        case thought      // Gedankenblase
        case caption      // Erzählbox
        case soundEffect  // Soundeffekt
        case other        // sonstiger Text (z. B. Schilder, Text auf Bildfläche)
    }

    /// Stabile ID aus gerundeter Position und Textinhalt – identisch bei
    /// erneuter Analyse derselben Seite, unabhängig von OCR-UUIDs.
    let id: String

    /// Originaltext in Lesereihenfolge
    let text: String

    /// Normierte Vision-Koordinaten (Ursprung unten links)
    let boundingBox: CGRect

    let lines: [OCRTextLine]

    /// Mittlere Erkennungswahrscheinlichkeit der Zeilen
    let confidence: Float

    /// Erkannte Sprache (BCP-47, z. B. „en“), falls bestimmbar
    let language: String?

    let kind: Kind

    /// Zugehörige Sprechblase, falls erkannt
    let bubble: Bubble?

    init(lines: [OCRTextLine], kind: Kind, bubble: Bubble?, language: String?) {

        let block = OCRTextBlock(lines: lines)

        self.text = block.text
        self.boundingBox = block.boundingBox
        self.lines = block.lines
        self.confidence = lines.map(\.confidence).reduce(0, +) / Float(max(lines.count, 1))
        self.kind = kind
        self.bubble = bubble
        self.language = language
        self.id = Self.stableID(text: block.text, box: block.boundingBox)
    }

    /// Fläche, die beim Antippen reagiert und in der die Übersetzung erscheint
    var displayBounds: CGRect {
        bubble?.bounds ?? boundingBox
    }

    // MARK: - Stabile ID

    static func normalizedText(_ text: String) -> String {
        text
            .lowercased()
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    private static func stableID(text: String, box: CGRect) -> String {
        // Auf 1 % der Seitengröße runden – kleine OCR-Schwankungen ändern die ID nicht
        let position = [box.minX, box.minY, box.width, box.height]
            .map { String(Int(($0 * 100).rounded())) }
            .joined(separator: "-")

        return "\(position)-\(fnv1a(normalizedText(text)))"
    }

    /// Stabiler Hash (Swifts `hashValue` ändert sich bei jedem App-Start)
    private static func fnv1a(_ string: String) -> String {
        var hash: UInt64 = 0xcbf29ce484222325

        for byte in string.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }

        return String(hash, radix: 36)
    }
}

/// Eine erkannte Sprechblase bzw. Erzählbox.
nonisolated struct Bubble: Sendable, Codable {

    /// Äußere Begrenzung der Blase (normiert, Vision-Koordinaten)
    let bounds: CGRect

    /// Größtes Rechteck innerhalb der Blase rund um den Text –
    /// hier kann die Übersetzung platziert werden, ohne die Kontur zu überdecken.
    let interior: CGRect

    /// Hintergrundfarbe des Blaseninneren (0–1)
    let fillColor: RGBAColor

    /// Vereinfachte Silhouette: linker/rechter Rand in einigen Höhen.
    /// Erlaubt bei der Darstellung, die für den Text günstigste Fläche
    /// innerhalb runder oder ovaler Blasen zu wählen.
    var shape: [BubbleSpan]? = nil
}

/// Eine Zeile der Blasen-Silhouette (normierte Vision-Koordinaten)
nonisolated struct BubbleSpan: Sendable, Codable {
    let y: CGFloat
    let minX: CGFloat
    let maxX: CGFloat
}

nonisolated struct RGBAColor: Sendable, Codable, Equatable {
    let red: Double
    let green: Double
    let blue: Double
    var alpha: Double = 1
}

/// Ergebnis der Analyse einer Seite – wird pro Seite gespeichert.
nonisolated struct PageAnalysis: Sendable, Codable {

    /// Version der Texterkennung (Vision-Einstellungen, Bildvorbereitung).
    /// Ändert sie sich, muss die OCR neu laufen.
    let ocrVersion: Int

    /// Version der Gruppierung/Sprechblasenerkennung. Ändert sie sich,
    /// reicht eine Neugruppierung der gespeicherten Zeilen.
    let groupingVersion: Int

    /// Ob die Regionen mit automatischer Sprechblasenerkennung entstanden sind
    let bubbleDetectionEnabled: Bool

    /// Rohe OCR-Zeilen – erlauben Neugruppierung ohne erneute OCR
    let lines: [OCRTextLine]

    let regions: [TextRegion]

    /// Breite / Höhe der Seite – für die Platzierung von Übersetzungen.
    /// Bei älteren gespeicherten Analysen fehlt der Wert (siehe `PageAnalysisStore`).
    var imageAspectRatio: Double? = nil

    /// Annahme für Seiten ohne bekanntes Seitenverhältnis (typisches Comicformat)
    static let fallbackAspectRatio: CGFloat = 0.65

    var pageAspectRatio: CGFloat {
        imageAspectRatio.map { CGFloat($0) } ?? Self.fallbackAspectRatio
    }
}

nonisolated extension CGRect {

    /// Normierte Vision-Box (Ursprung unten links) → Seitenkoordinaten
    /// (Ursprung oben links) in `size`
    func visionRect(in size: CGSize) -> CGRect {
        CGRect(
            x: minX * size.width,
            y: (1 - maxY) * size.height,
            width: width * size.width,
            height: height * size.height
        )
    }
}
