//
//  TranslationLayoutEngine.swift
//  BabbleRead
//

import Foundation
import CoreGraphics
import UIKit
import os

/// Ergebnis der Platzierung einer Übersetzung – in normierten Seitenkoordinaten
/// (0–1, Ursprung oben links), damit es für jede Darstellungsgröße und
/// Zoomstufe gilt.
nonisolated struct TranslationLayout: Sendable, Equatable {

    enum Style: Sendable, Equatable {
        /// In der Sprechblase, in deren Farbe
        case bubble(fill: RGBAColor, darkText: Bool)
        /// Karte über dem Text (keine Blase oder zu wenig Platz)
        case card
    }

    /// Fläche des Übersetzungstextes
    let rect: CGRect

    /// Abdeckung des Originaltextes (nur bei `.bubble`, sonst `rect`)
    let textCover: CGRect

    /// Schriftgröße relativ zur Seitenhöhe
    let fontSize: CGFloat

    /// Innenabstand relativ zur Seitenhöhe
    let padding: CGFloat

    let style: Style
}

/// Berechnet, wo und wie groß eine Übersetzung dargestellt wird.
///
/// Läuft im Hintergrund: Die Schriftgrößen-Suche misst viele Textvarianten
/// und hat früher auf dem Main Thread das Blättern ausgebremst (gemessen bis
/// ~1 s pro Seite im Debug-Build). Gerechnet wird in einer Referenzgröße –
/// Text und Fläche skalieren gemeinsam, das Ergebnis gilt daher für jede Größe.
nonisolated enum TranslationLayoutEngine {

    /// Referenz-Seitenhöhe in Punkten (etwa eine Comicseite auf dem iPad 11″)
    private static let referenceHeight: CGFloat = 1100

    /// Untergrenze der Schrift in Referenzpunkten (bei Zoom 1 noch lesbar)
    private static let minimumFontSize: CGFloat = 7

    static func layout(
        for region: TextRegion,
        translation: String,
        pageAspectRatio: CGFloat
    ) -> TranslationLayout {

        let signpostID = PerformanceLog.signposter.makeSignpostID()
        let state = PerformanceLog.signposter.beginInterval("TranslationLayout", id: signpostID)
        defer { PerformanceLog.signposter.endInterval("TranslationLayout", state) }

        let pageSize = CGSize(
            width: referenceHeight * max(pageAspectRatio, 0.1),
            height: referenceHeight
        )

        let points = computeLayout(region: region, translation: translation, pageSize: pageSize)

        func normalized(_ rect: CGRect) -> CGRect {
            CGRect(
                x: rect.minX / pageSize.width,
                y: rect.minY / pageSize.height,
                width: rect.width / pageSize.width,
                height: rect.height / pageSize.height
            )
        }

        return TranslationLayout(
            rect: normalized(points.rect),
            textCover: normalized(points.textCover),
            fontSize: points.fontSize / pageSize.height,
            padding: points.padding / pageSize.height,
            style: points.style
        )
    }

    // MARK: - Berechnung in Referenzpunkten

    private struct PointLayout {
        var rect: CGRect
        var textCover: CGRect
        var fontSize: CGFloat
        var padding: CGFloat
        var style: TranslationLayout.Style
    }

    private static func computeLayout(
        region: TextRegion,
        translation: String,
        pageSize: CGSize
    ) -> PointLayout {

        func viewRect(_ box: CGRect) -> CGRect {
            CGRect(
                x: box.minX * pageSize.width,
                y: (1 - box.maxY) * pageSize.height,
                width: box.width * pageSize.width,
                height: box.height * pageSize.height
            )
        }

        let textRect = viewRect(region.boundingBox)

        // Größte Schrift orientiert sich an der Originalbeschriftung –
        // so wirkt eine komplett übersetzte Seite einheitlich.
        let averageLineHeight = region.lines
            .map { $0.boundingBox.height * pageSize.height }
            .reduce(0, +) / CGFloat(max(region.lines.count, 1))
        let maximumFontSize = max(minimumFontSize, averageLineHeight * 1.15)

        if let bubble = region.bubble {

            // Unter allen Flächen innerhalb der Blase die wählen, in der
            // die Übersetzung am größten dargestellt werden kann
            var best: (rect: CGRect, size: CGFloat)?

            for candidate in candidateRects(in: bubble, around: textRect, pageSize: pageSize, viewRect: viewRect) {
                let padding = min(candidate.width, candidate.height) * 0.04

                guard let size = TranslationTextLayout.fittingFontSize(
                    for: translation,
                    in: candidate.insetBy(dx: padding, dy: padding).size.scaled(0.92),
                    maximum: maximumFontSize,
                    minimum: minimumFontSize
                ) else {
                    continue
                }

                if size > (best?.size ?? 0) + 0.2 {
                    best = (candidate, size)
                }
            }

            if let best {
                let fill = bubble.fillColor
                let luminance = 0.299 * fill.red + 0.587 * fill.green + 0.114 * fill.blue

                return PointLayout(
                    rect: best.rect,
                    textCover: textRect.insetBy(dx: -2, dy: -2),
                    fontSize: best.size,
                    padding: min(best.rect.width, best.rect.height) * 0.04,
                    style: .bubble(fill: fill, darkText: luminance > 0.5)
                )
            }
        }

        // Ohne Blase oder wenn es in der Blase zu eng ist: Karte
        let baseRect = region.bubble.map { viewRect($0.bounds) } ?? textRect.insetBy(dx: -4, dy: -3)

        if region.bubble == nil,
           let size = TranslationTextLayout.fittingFontSize(
            for: translation,
            in: baseRect.insetBy(dx: 4, dy: 3).size.scaled(0.95),
            maximum: maximumFontSize,
            minimum: minimumFontSize
           ) {
            return PointLayout(rect: baseRect, textCover: baseRect, fontSize: size, padding: 4, style: .card)
        }

        // Fallback: Karte wächst über den Originalbereich hinaus (auf Seite begrenzt)
        let expanded = baseRect
            .insetBy(dx: -baseRect.width * 0.3, dy: -baseRect.height * 0.3)
            .intersection(CGRect(origin: .zero, size: pageSize))

        let size = TranslationTextLayout.fittingFontSize(
            for: translation,
            in: expanded.insetBy(dx: 5, dy: 4).size.scaled(0.95),
            maximum: maximumFontSize,
            minimum: minimumFontSize
        ) ?? minimumFontSize

        return PointLayout(rect: expanded, textCover: expanded, fontSize: size, padding: 5, style: .card)
    }

    /// Rechtecke innerhalb der Blasen-Silhouette, jeweils um die Textmitte:
    /// von flach und breit bis hoch und schmal – dazu der gespeicherte Innenraum.
    private static func candidateRects(
        in bubble: Bubble,
        around textRect: CGRect,
        pageSize: CGSize,
        viewRect: (CGRect) -> CGRect
    ) -> [CGRect] {

        var candidates = [viewRect(bubble.interior).union(textRect.insetBy(dx: -2, dy: -2))]

        guard let shape = bubble.shape, shape.count >= 3 else {
            return candidates
        }

        // Silhouette in Seitenpunkte (von oben nach unten)
        let rows = shape
            .map { (y: (1 - $0.y) * pageSize.height, minX: $0.minX * pageSize.width, maxX: $0.maxX * pageSize.width) }
            .sorted { $0.y < $1.y }

        let spacing = (rows[rows.count - 1].y - rows[0].y) / CGFloat(rows.count - 1)
        let centerY = textRect.midY

        guard spacing > 0 else { return candidates }

        for halfHeight in stride(from: spacing, through: CGFloat(rows.count) * spacing / 2, by: spacing) {

            let window = rows.filter { abs($0.y - centerY) <= halfHeight }
            guard let left = window.map(\.minX).max(),
                  let right = window.map(\.maxX).min(),
                  let top = window.first?.y,
                  let bottom = window.last?.y else {
                continue
            }

            // Abstand zur Kontur: Die Silhouette ist nur in einzelnen Höhen
            // bekannt, die Ecken des Rechtecks könnten sonst über die Linie ragen
            let rect = CGRect(x: left, y: top, width: right - left, height: bottom - top)
                .insetBy(dx: (right - left) * 0.07, dy: (bottom - top) * 0.06)

            if rect.width > textRect.width * 0.5, rect.height > 4 {
                candidates.append(rect)
            }
        }

        return candidates
    }
}

private extension CGSize {
    nonisolated func scaled(_ factor: CGFloat) -> CGSize {
        CGSize(width: width * factor, height: height * factor)
    }
}
