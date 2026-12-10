//
//  ComicPageView.swift
//  BabbleRead
//

import SwiftUI
import UIKit
import os

/// Eine Comicseite im Reader: asynchron geladenes Bild, Zoom und –
/// falls die Übersetzungsfunktion aktiv ist – die Übersetzungsebene.
struct ComicPageView: View {

    let url: URL
    let imageCache: PageImageCache
    let isActive: Bool

    /// Die Seite liest ihre Analyse selbst aus dem Store – so zeichnet bei
    /// eintreffenden Ergebnissen nur sie neu, nicht der ganze Reader
    let store: ReaderPageStore
    let showsTranslationLayer: Bool
    let translationService: TranslationService
    let markerStyle: MarkerStyle
    /// Region + Seitenverhältnis (für die Platzierung der Übersetzung)
    let onTapRegion: (TextRegion, CGFloat) -> Void
    let onShowDetails: (TextRegion) -> Void
    /// Tap auf eine freie Stelle der Seite (keine Sprechblase)
    let onTapBackground: () -> Void
    /// Wechsel zwischen eingepasst und gezoomt – nur für die aktive Seite
    let onZoomedChange: (Bool) -> Void

    private var analysis: PageAnalysis? {
        showsTranslationLayer ? store.analyses[url] : nil
    }

    @State private var image: UIImage?
    @State private var loadFailed = false
    @State private var zoomState = ZoomState()

    var body: some View {
        Group {
            if let image {
                ZoomableView(
                    contentSize: image.size,
                    isActive: isActive,
                    zoomState: zoomState,
                    onSingleTap: handleTap,
                    onZoomedChange: { zoomed in
                        // Zurücksetzen inaktiver Seiten betrifft den Reader nicht
                        if isActive {
                            onZoomedChange(zoomed)
                        }
                    }
                ) {
                    Image(uiImage: image)
                        .resizable()
                        .overlay {
                            if let analysis {
                                TranslationOverlay(
                                    analysis: analysis,
                                    service: translationService,
                                    markerStyle: markerStyle,
                                    zoomState: zoomState,
                                    onTap: { region in
                                        onTapRegion(region, image.size.width / max(image.size.height, 1))
                                    },
                                    onShowDetails: onShowDetails
                                )
                            }
                        }
                }
            } else if loadFailed {
                ContentUnavailableView(
                    "Seite nicht lesbar",
                    systemImage: "exclamationmark.triangle"
                )
                .foregroundStyle(.white)
            } else {
                ProgressView()
                    .tint(.white)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: url) {
            // Bereits geladene Seiten ohne Flackern sofort anzeigen
            if let cached = imageCache.cachedImage(for: url) {
                image = cached
                return
            }

            let loaded = await imageCache.image(for: url)

            // Seite inzwischen verworfen (Controller außerhalb des Umfelds der
            // aktuellen Seite) – Ergebnis nicht mehr übernehmen
            guard !Task.isCancelled else { return }

            image = loaded
            loadFailed = loaded == nil
            PerformanceLog.signposter.emitEvent("PageDisplayed", "\(url.lastPathComponent)")
        }
    }

    /// Taps auf Sprechblasen behandelt die Übersetzungsebene selbst –
    /// sie dürfen die Bedienleisten nicht zusätzlich umschalten.
    private func handleTap(at point: CGPoint, pageSize: CGSize) {
        if let analysis,
           TranslationOverlay.hitsRegion(
               at: point,
               in: analysis,
               pageSize: pageSize,
               zoomScale: zoomState.scale
           ) {
            return
        }
        onTapBackground()
    }
}
