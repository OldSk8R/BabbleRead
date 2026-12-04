//
//  ComicPageView.swift
//  ComicFlow
//

import SwiftUI
import UIKit

/// Eine Comicseite im Reader: asynchron geladenes Bild, Zoom und –
/// falls die Übersetzungsfunktion aktiv ist – die Übersetzungsebene.
struct ComicPageView: View {

    let url: URL
    let imageCache: PageImageCache
    let isActive: Bool

    /// nil = keine Markierungen/Übersetzungen anzeigen
    let analysis: PageAnalysis?
    let translationService: TranslationService
    let markerStyle: MarkerStyle
    let onTapRegion: (TextRegion) -> Void
    let onShowDetails: (TextRegion) -> Void

    @State private var image: UIImage?
    @State private var loadFailed = false
    @State private var zoomState = ZoomState()

    var body: some View {
        Group {
            if let image {
                ZoomableView(
                    contentSize: image.size,
                    isActive: isActive,
                    zoomState: zoomState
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
                                    onTap: onTapRegion,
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

            image = await imageCache.image(for: url)
            loadFailed = image == nil
        }
    }
}
