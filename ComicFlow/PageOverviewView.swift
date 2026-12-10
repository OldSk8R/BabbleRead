//
//  PageOverviewView.swift
//  BabbleRead
//

import SwiftUI
import UIKit

/// Seitenübersicht: alle Seiten als Vorschaubilder im Raster.
///
/// Lazy geladen (nur sichtbare Zellen fordern Vorschaubilder an), die aktuelle
/// Seite ist hervorgehoben und beim Öffnen sichtbar. Antippen springt zur
/// Seite und schließt die Übersicht.
struct PageOverviewView: View {

    let pages: [URL]
    @Binding var currentPage: Int
    let thumbnails: PageThumbnailCache

    @Environment(\.dismiss) private var dismiss

    // Mehrspaltig – passt sich Hoch- und Querformat automatisch an
    private let columns = [
        GridItem(.adaptive(minimum: 120, maximum: 170), spacing: 16, alignment: .top)
    ]

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 20) {
                        ForEach(Array(pages.enumerated()), id: \.element) { index, url in
                            Button {
                                currentPage = index
                                dismiss()
                            } label: {
                                PageThumbnailCell(
                                    pageURL: url,
                                    pageNumber: index + 1,
                                    isCurrent: index == currentPage,
                                    thumbnails: thumbnails
                                )
                            }
                            .buttonStyle(.plain)
                            .id(index)
                        }
                    }
                    .padding()
                }
                .onAppear {
                    proxy.scrollTo(currentPage, anchor: .center)
                }
            }
            .navigationTitle("Seitenübersicht")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Fertig") { dismiss() }
                }
            }
        }
    }
}

private struct PageThumbnailCell: View {

    let pageURL: URL
    let pageNumber: Int
    let isCurrent: Bool
    let thumbnails: PageThumbnailCache

    @State private var image: UIImage?

    var body: some View {
        VStack(spacing: 6) {
            Rectangle()
                .fill(.quaternary)
                .aspectRatio(2.0 / 3.0, contentMode: .fit)
                .overlay {
                    if let image {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFit()
                    }
                }
                .clipShape(.rect(cornerRadius: 6))
                .overlay {
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(isCurrent ? Color.accentColor : .clear, lineWidth: 3)
                }

            Text("\(pageNumber)")
                .font(.caption.weight(isCurrent ? .bold : .regular))
                .monospacedDigit()
                .foregroundStyle(isCurrent ? Color.accentColor : .secondary)
        }
        .contentShape(.rect)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Seite \(pageNumber)")
        .accessibilityAddTraits(isCurrent ? [.isButton, .isSelected] : .isButton)
        // Bricht beim Herausscrollen ab – unnötige Aufträge verfallen
        .task(id: pageURL) {
            if let cached = thumbnails.cachedThumbnail(for: pageURL) {
                image = cached
                return
            }
            let loaded = await thumbnails.thumbnail(for: pageURL)
            if !Task.isCancelled {
                image = loaded
            }
        }
    }
}

#Preview {
    @Previewable @State var page = 4

    let comicID = UUID()
    let folder = ComicStorage.pagesFolderURL(for: comicID)
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

    let pages = (1...24).map { number in
        let url = folder.appending(path: String(format: "%05d.png", number))
        let image = UIGraphicsImageRenderer(size: CGSize(width: 400, height: 600)).image { context in
            UIColor(hue: CGFloat(number) / 24, saturation: 0.35, brightness: 0.95, alpha: 1).setFill()
            context.fill(CGRect(x: 0, y: 0, width: 400, height: 600))
            ("\(number)" as NSString).draw(at: CGPoint(x: 150, y: 250), withAttributes: [.font: UIFont.boldSystemFont(ofSize: 90)])
        }
        try? image.pngData()?.write(to: url)
        return url
    }

    return PageOverviewView(pages: pages, currentPage: $page, thumbnails: PageThumbnailCache(comicID: comicID))
}
