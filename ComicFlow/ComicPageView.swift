//
//  ComicPageView.swift
//  ComicFlow
//

import SwiftUI
import UIKit

/// Eine Comicseite im Reader: asynchron geladenes Bild, Zoom und
/// – falls vorhanden – die erkannten Textbereiche dieser Seite.
struct ComicPageView: View {

    let url: URL
    let imageCache: PageImageCache
    let isActive: Bool
    let analysis: PageAnalysis?
    let onSelectRegion: (TextRegion) -> Void

    @State private var image: UIImage?
    @State private var loadFailed = false

    var body: some View {
        Group {
            if let image {
                ZoomableView(contentSize: image.size, isActive: isActive) {
                    Image(uiImage: image)
                        .resizable()
                        .overlay {
                            if let analysis {
                                OCROverlayView(
                                    analysis: analysis,
                                    onSelectRegion: onSelectRegion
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

/// Übergangsdarstellung: antippbare Regionen (cyan) und ihr Platz für
/// Übersetzungen (gelb). Wird durch die dezente Markierung ersetzt.
/// Die Ansicht hat exakt die Größe des dargestellten Bildes.
private struct OCROverlayView: View {

    let analysis: PageAnalysis
    let onSelectRegion: (TextRegion) -> Void

    var body: some View {
        GeometryReader { geometry in

            let size = geometry.size

            ForEach(analysis.regions) { region in

                if let interior = region.bubble?.interior {
                    let box = viewRect(for: interior, in: size)

                    Rectangle()
                        .stroke(.yellow, lineWidth: 2)
                        .frame(width: box.width, height: box.height)
                        .position(x: box.midX, y: box.midY)
                        .allowsHitTesting(false)
                }
            }

            ForEach(analysis.regions) { region in

                let box = viewRect(for: region.displayBounds, in: size)

                Button {
                    onSelectRegion(region)
                } label: {
                    Rectangle()
                        .fill(Color.blue.opacity(0.12))
                        .overlay {
                            Rectangle()
                                .stroke(Color.cyan, lineWidth: 1)
                        }
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .frame(
                    width: max(box.width, 24),
                    height: max(box.height, 24)
                )
                .position(x: box.midX, y: box.midY)
                .accessibilityLabel(region.text)
            }
        }
    }

    /// Vision liefert normierte Koordinaten mit Ursprung unten links.
    private func viewRect(for normalizedBox: CGRect, in size: CGSize) -> CGRect {
        CGRect(
            x: normalizedBox.minX * size.width,
            y: (1 - normalizedBox.maxY) * size.height,
            width: normalizedBox.width * size.width,
            height: normalizedBox.height * size.height
        )
    }
}
