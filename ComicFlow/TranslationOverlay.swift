//
//  TranslationOverlay.swift
//  ComicFlow
//

import SwiftUI
import UIKit

/// Ebene über einer Comicseite: dezente Markierungen, Tippflächen und
/// eingeblendete Übersetzungen. Die Ansicht hat exakt die Größe des
/// dargestellten Bildes und zoomt mit ihm – Positionen stimmen daher
/// bei jeder Zoomstufe und Bildschirmgröße.
struct TranslationOverlay: View {

    let analysis: PageAnalysis
    let service: TranslationService
    let markerStyle: MarkerStyle
    let zoomState: ZoomState
    let onTap: (TextRegion) -> Void
    let onShowDetails: (TextRegion) -> Void

    var body: some View {
        GeometryReader { geometry in
            ForEach(analysis.regions) { region in
                RegionOverlay(
                    region: region,
                    pageSize: geometry.size,
                    state: service.state(for: region),
                    isVisible: service.isVisible(region),
                    markerStyle: markerStyle,
                    zoomState: zoomState,
                    onTap: { onTap(region) },
                    onShowDetails: { onShowDetails(region) }
                )
            }
        }
    }
}

// MARK: - Einzelne Region

private struct RegionOverlay: View {

    let region: TextRegion
    let pageSize: CGSize
    let state: TranslationService.RegionState?
    let isVisible: Bool
    let markerStyle: MarkerStyle
    let zoomState: ZoomState
    let onTap: () -> Void
    let onShowDetails: () -> Void

    var body: some View {

        let bounds = viewRect(for: region.displayBounds)

        ZStack(alignment: .topLeading) {

            if isVisible, case .translated(let translation) = state {
                TranslatedRegionView(
                    region: region,
                    translation: translation,
                    pageSize: pageSize
                )
                .transition(.opacity)
            } else if markerStyle == .prominent, !isVisible {
                RoundedRectangle(cornerRadius: min(bounds.width, bounds.height) * 0.2)
                    .fill(Color.accentColor.opacity(0.08))
                    .frame(width: bounds.width, height: bounds.height)
                    .offset(x: bounds.minX, y: bounds.minY)
                    .allowsHitTesting(false)
            }

            tapArea(bounds)

            indicator(bounds)
        }
        .animation(.easeInOut(duration: 0.2), value: isVisible)
        .animation(.easeInOut(duration: 0.2), value: state)
    }

    /// Unsichtbare Tippfläche – mindestens 44 pt auf dem Bildschirm
    private func tapArea(_ bounds: CGRect) -> some View {

        let minimum = 44 / zoomState.scale
        let width = max(bounds.width, minimum)
        let height = max(bounds.height, minimum)

        return Color.clear
            .contentShape(.rect)
            .frame(width: width, height: height)
            .offset(x: bounds.midX - width / 2, y: bounds.midY - height / 2)
            .onTapGesture(perform: onTap)
            .onLongPressGesture(perform: onShowDetails)
            .accessibilityElement()
            .accessibilityLabel(accessibilityText)
            .accessibilityAddTraits(.isButton)
            .accessibilityHint(isVisible ? "Zeigt das Original" : "Zeigt die Übersetzung")
            .accessibilityAction(named: "Original und Übersetzung anzeigen", onShowDetails)
    }

    /// Punkt, Ladeanzeige oder Fehlerhinweis an der oberen rechten Ecke.
    /// Bleibt unabhängig vom Zoom gleich groß.
    @ViewBuilder
    private func indicator(_ bounds: CGRect) -> some View {

        let scale = 1 / zoomState.scale
        let inset = 5 * scale

        Group {
            if isVisible, state == .loading {
                ProgressView()
                    .controlSize(.mini)
                    .padding(3)
                    .background(.ultraThinMaterial, in: .circle)
                    .scaleEffect(scale)
            } else if isVisible, case .failed = state {
                Image(systemName: "exclamationmark.circle.fill")
                    .font(.system(size: 14))
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, .orange)
                    .scaleEffect(scale)
            } else if !isVisible, markerStyle != .off {
                Circle()
                    .fill(Color.accentColor.opacity(0.55))
                    .overlay {
                        Circle().strokeBorder(.white.opacity(0.9), lineWidth: 1)
                    }
                    .frame(width: 6, height: 6)
                    .scaleEffect(scale)
            }
        }
        .frame(width: 1, height: 1)
        .offset(x: bounds.maxX - inset, y: bounds.minY + inset)
        .allowsHitTesting(false)
    }

    private var accessibilityText: String {
        if isVisible, case .translated(let translation) = state {
            return translation
        }
        return region.text
    }

    private func viewRect(for box: CGRect) -> CGRect {
        CGRect(
            x: box.minX * pageSize.width,
            y: (1 - box.maxY) * pageSize.height,
            width: box.width * pageSize.width,
            height: box.height * pageSize.height
        )
    }
}

// MARK: - Übersetzung an Originalposition

/// Übersetzter Text innerhalb der Sprechblase.
///
/// Mit erkannter Blase wird ihr Innenraum in der Blasenfarbe übermalt
/// (deckt den Originaltext nahtlos ab) und die Übersetzung darin gesetzt.
/// Ohne Blase erscheint eine kompakte Karte über dem Text. Passt der Text
/// nicht hinein, wächst die Karte über die Blase hinaus.
private struct TranslatedRegionView: View {

    let region: TextRegion
    let translation: String
    let pageSize: CGSize

    /// Untergrenze in Seitenpunkten (bei Zoom 1 noch gut lesbar)
    private let minimumFontSize: CGFloat = 7

    var body: some View {

        let layout = makeLayout()

        ZStack {
            background(for: layout)

            Text(translation)
                .font(ComicFont.font(size: layout.fontSize))
                .multilineTextAlignment(.center)
                .foregroundStyle(layout.textColor)
                .minimumScaleFactor(0.6)
                .lineLimit(nil)
                .padding(layout.padding)
                .frame(width: layout.rect.width, height: layout.rect.height)
        }
        .frame(width: layout.rect.width, height: layout.rect.height)
        .offset(x: layout.rect.minX, y: layout.rect.minY)
        .allowsHitTesting(false)
    }

    // MARK: Layout

    private struct Layout {
        var rect: CGRect
        var fontSize: CGFloat
        var padding: CGFloat
        var isExpandedCard: Bool
        var textColor: Color
    }

    private func makeLayout() -> Layout {

        let textRect = viewRect(for: region.boundingBox)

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

            for candidate in candidateRects(in: bubble, around: textRect) {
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
                return Layout(
                    rect: best.rect,
                    fontSize: best.size,
                    padding: min(best.rect.width, best.rect.height) * 0.04,
                    isExpandedCard: false,
                    textColor: textColor(on: bubble.fillColor)
                )
            }
        }

        // Ohne Blase oder wenn es in der Blase zu eng ist: Karte
        let baseRect = region.bubble.map { viewRect(for: $0.bounds) } ?? textRect.insetBy(dx: -4, dy: -3)

        if region.bubble == nil,
           let size = TranslationTextLayout.fittingFontSize(
            for: translation,
            in: baseRect.insetBy(dx: 4, dy: 3).size.scaled(0.95),
            maximum: maximumFontSize,
            minimum: minimumFontSize
           ) {
            return Layout(rect: baseRect, fontSize: size, padding: 4, isExpandedCard: false, textColor: .primary)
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

        return Layout(rect: expanded, fontSize: size, padding: 5, isExpandedCard: true, textColor: .primary)
    }

    /// Rechtecke innerhalb der Blasen-Silhouette, jeweils um die Textmitte:
    /// von flach und breit bis hoch und schmal – dazu der gespeicherte Innenraum.
    private func candidateRects(in bubble: Bubble, around textRect: CGRect) -> [CGRect] {

        var candidates = [viewRect(for: bubble.interior).union(textRect.insetBy(dx: -2, dy: -2))]

        guard let shape = bubble.shape, shape.count >= 3 else {
            return candidates
        }

        // Silhouette in Seitenpunkte (von oben nach unten)
        let rows = shape
            .map { (y: (1 - $0.y) * pageSize.height, minX: $0.minX * pageSize.width, maxX: $0.maxX * pageSize.width) }
            .sorted { $0.y < $1.y }

        let spacing = (rows[rows.count - 1].y - rows[0].y) / CGFloat(rows.count - 1)
        let centerY = textRect.midY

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

    @ViewBuilder
    private func background(for layout: Layout) -> some View {

        let cornerRadius = min(layout.rect.width, layout.rect.height) * 0.22

        if let bubble = region.bubble, !layout.isExpandedCard {
            // Nahtlos in der Farbe des Blaseninneren. Der Originaltext wird
            // separat abgedeckt, da die Textfläche anders geformt sein kann.
            let textRect = viewRect(for: region.boundingBox).insetBy(dx: -2, dy: -2)

            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: cornerRadius)
                    .fill(Color(bubble.fillColor))
                    .frame(width: layout.rect.width, height: layout.rect.height)

                RoundedRectangle(cornerRadius: 3)
                    .fill(Color(bubble.fillColor))
                    .frame(width: textRect.width, height: textRect.height)
                    .offset(x: textRect.minX - layout.rect.minX, y: textRect.minY - layout.rect.minY)
            }
            .frame(width: layout.rect.width, height: layout.rect.height, alignment: .topLeading)
        } else {
            RoundedRectangle(cornerRadius: min(cornerRadius, 10))
                .fill(.regularMaterial)
                .overlay {
                    RoundedRectangle(cornerRadius: min(cornerRadius, 10))
                        .strokeBorder(.primary.opacity(0.15), lineWidth: 0.5)
                }
                .shadow(color: .black.opacity(0.25), radius: 3, y: 1)
        }
    }

    private func textColor(on fill: RGBAColor) -> Color {
        let luminance = 0.299 * fill.red + 0.587 * fill.green + 0.114 * fill.blue
        return luminance > 0.5 ? .black : .white
    }

    private func viewRect(for box: CGRect) -> CGRect {
        CGRect(
            x: box.minX * pageSize.width,
            y: (1 - box.maxY) * pageSize.height,
            width: box.width * pageSize.width,
            height: box.height * pageSize.height
        )
    }
}

private extension CGSize {
    func scaled(_ factor: CGFloat) -> CGSize {
        CGSize(width: width * factor, height: height * factor)
    }
}

extension Color {
    init(_ color: RGBAColor) {
        self.init(.sRGB, red: color.red, green: color.green, blue: color.blue, opacity: color.alpha)
    }
}
