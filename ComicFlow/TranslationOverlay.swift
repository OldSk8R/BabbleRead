//
//  TranslationOverlay.swift
//  BabbleRead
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
                    layout: service.layout(for: region),
                    isVisible: service.isVisible(region),
                    markerStyle: markerStyle,
                    zoomState: zoomState,
                    onTap: { onTap(region) },
                    onShowDetails: { onShowDetails(region) }
                )
            }
        }
    }

    // MARK: Geometrie

    /// Normalisierte Vision-Box (Ursprung unten links) in Seitenkoordinaten
    static func viewRect(for box: CGRect, pageSize: CGSize) -> CGRect {
        CGRect(
            x: box.minX * pageSize.width,
            y: (1 - box.maxY) * pageSize.height,
            width: box.width * pageSize.width,
            height: box.height * pageSize.height
        )
    }

    /// Tippfläche einer Region – mindestens 44 pt auf dem Bildschirm
    static func tapRect(for bounds: CGRect, zoomScale: CGFloat) -> CGRect {
        let minimum = 44 / max(zoomScale, 0.01)
        let width = max(bounds.width, minimum)
        let height = max(bounds.height, minimum)
        return CGRect(
            x: bounds.midX - width / 2,
            y: bounds.midY - height / 2,
            width: width,
            height: height
        )
    }

    /// Liegt der Punkt (Seitenkoordinaten) auf der Tippfläche einer Region?
    static func hitsRegion(
        at point: CGPoint,
        in analysis: PageAnalysis,
        pageSize: CGSize,
        zoomScale: CGFloat
    ) -> Bool {
        analysis.regions.contains { region in
            let bounds = viewRect(for: region.displayBounds, pageSize: pageSize)
            return tapRect(for: bounds, zoomScale: zoomScale).contains(point)
        }
    }
}

// MARK: - Einzelne Region

private struct RegionOverlay: View {

    let region: TextRegion
    let pageSize: CGSize
    let state: TranslationService.RegionState?
    let layout: TranslationLayout?
    let isVisible: Bool
    let markerStyle: MarkerStyle
    let zoomState: ZoomState
    let onTap: () -> Void
    let onShowDetails: () -> Void

    var body: some View {

        let bounds = TranslationOverlay.viewRect(for: region.displayBounds, pageSize: pageSize)

        ZStack(alignment: .topLeading) {

            if isVisible, case .translated(let translation) = state, let layout {
                TranslatedRegionView(
                    translation: translation,
                    layout: layout,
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

            // Beide lesen den Zoomfaktor in eigenen Views: Beim Pinch-Zoom
            // ändert er sich jedes Frame, und nur sie hängen davon ab
            RegionTapArea(
                bounds: bounds,
                zoomState: zoomState,
                accessibilityText: accessibilityText,
                isVisible: isVisible,
                onTap: onTap,
                onShowDetails: onShowDetails
            )

            RegionIndicator(
                bounds: bounds,
                zoomState: zoomState,
                state: state,
                isVisible: isVisible,
                isWaitingForTranslation: isWaitingForTranslation,
                markerStyle: markerStyle
            )
        }
        .animation(.easeInOut(duration: 0.2), value: isVisible)
        .animation(.easeInOut(duration: 0.2), value: state)
        .animation(.easeInOut(duration: 0.2), value: layout)
    }

    /// Übersetzung läuft – oder ist da, aber ihre Platzierung noch nicht
    private var isWaitingForTranslation: Bool {
        switch state {
        case .loading: true
        case .translated: layout == nil
        default: false
        }
    }

    private var accessibilityText: String {
        if isVisible, case .translated(let translation) = state, layout != nil {
            return translation
        }
        return region.text
    }
}

/// Unsichtbare Tippfläche – mindestens 44 pt auf dem Bildschirm
private struct RegionTapArea: View {

    let bounds: CGRect
    let zoomState: ZoomState
    let accessibilityText: String
    let isVisible: Bool
    let onTap: () -> Void
    let onShowDetails: () -> Void

    var body: some View {

        let area = TranslationOverlay.tapRect(for: bounds, zoomScale: zoomState.scale)

        Color.clear
            .contentShape(.rect)
            .frame(width: area.width, height: area.height)
            .offset(x: area.minX, y: area.minY)
            .onTapGesture(perform: onTap)
            .onLongPressGesture(perform: onShowDetails)
            .accessibilityElement()
            .accessibilityLabel(accessibilityText)
            .accessibilityAddTraits(.isButton)
            .accessibilityHint(isVisible ? "Zeigt das Original" : "Zeigt die Übersetzung")
            .accessibilityAction(named: "Original und Übersetzung anzeigen", onShowDetails)
    }
}

/// Punkt, Ladeanzeige oder Fehlerhinweis an der oberen rechten Ecke.
/// Bleibt unabhängig vom Zoom gleich groß.
private struct RegionIndicator: View {

    let bounds: CGRect
    let zoomState: ZoomState
    let state: TranslationService.RegionState?
    let isVisible: Bool
    let isWaitingForTranslation: Bool
    let markerStyle: MarkerStyle

    var body: some View {

        let scale = 1 / zoomState.scale
        let inset = 5 * scale

        Group {
            if isVisible, isWaitingForTranslation {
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
}

// MARK: - Übersetzung an Originalposition

/// Übersetzter Text innerhalb der Sprechblase.
///
/// Die Platzierung wurde bereits im Hintergrund berechnet
/// (`TranslationLayoutEngine`) – hier wird sie nur auf die aktuelle
/// Darstellungsgröße umgerechnet. Mit erkannter Blase wird der Text in
/// der Blasenfarbe gesetzt und deckt das Original nahtlos ab, sonst
/// erscheint eine kompakte Karte.
private struct TranslatedRegionView: View {

    let translation: String
    let layout: TranslationLayout
    let pageSize: CGSize

    var body: some View {

        let rect = scaled(layout.rect)
        let fontSize = layout.fontSize * pageSize.height
        let padding = layout.padding * pageSize.height

        ZStack(alignment: .topLeading) {
            background(rect: rect)

            Text(translation)
                .font(ComicFont.font(size: fontSize))
                .multilineTextAlignment(.center)
                .foregroundStyle(textColor)
                .minimumScaleFactor(0.6)
                .lineLimit(nil)
                .padding(padding)
                .frame(width: rect.width, height: rect.height)
                .offset(x: rect.minX, y: rect.minY)
        }
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private func background(rect: CGRect) -> some View {

        let cornerRadius = min(rect.width, rect.height) * 0.22

        switch layout.style {
        case .bubble(let fill, _):
            // Nahtlos in der Farbe des Blaseninneren. Der Originaltext wird
            // separat abgedeckt, da die Textfläche anders geformt sein kann.
            let cover = scaled(layout.textCover)

            RoundedRectangle(cornerRadius: cornerRadius)
                .fill(Color(fill))
                .frame(width: rect.width, height: rect.height)
                .offset(x: rect.minX, y: rect.minY)

            RoundedRectangle(cornerRadius: 3)
                .fill(Color(fill))
                .frame(width: cover.width, height: cover.height)
                .offset(x: cover.minX, y: cover.minY)

        case .card:
            RoundedRectangle(cornerRadius: min(cornerRadius, 10))
                .fill(.regularMaterial)
                .overlay {
                    RoundedRectangle(cornerRadius: min(cornerRadius, 10))
                        .strokeBorder(.primary.opacity(0.15), lineWidth: 0.5)
                }
                .shadow(color: .black.opacity(0.25), radius: 3, y: 1)
                .frame(width: rect.width, height: rect.height)
                .offset(x: rect.minX, y: rect.minY)
        }
    }

    private var textColor: Color {
        switch layout.style {
        case .bubble(_, let darkText): darkText ? .black : .white
        case .card: .primary
        }
    }

    /// Normierte Koordinaten (oben links) → aktuelle Darstellungsgröße
    private func scaled(_ rect: CGRect) -> CGRect {
        CGRect(
            x: rect.minX * pageSize.width,
            y: rect.minY * pageSize.height,
            width: rect.width * pageSize.width,
            height: rect.height * pageSize.height
        )
    }
}

extension Color {
    init(_ color: RGBAColor) {
        self.init(.sRGB, red: color.red, green: color.green, blue: color.blue, opacity: color.alpha)
    }
}
