//
//  LibraryComponents.swift
//  ComicFlow
//

import SwiftUI
import UIKit

// MARK: - Cover

/// Lädt das Cover-Vorschaubild asynchron, damit das Scrollen
/// durch die Bibliothek nicht durch Dateizugriffe blockiert wird.
struct ComicCoverView: View {

    let coverURL: URL

    @State private var image: UIImage?

    var body: some View {
        Rectangle()
            .fill(.quaternary)
            .aspectRatio(2.0 / 3.0, contentMode: .fit)
            .overlay {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                } else {
                    Image(systemName: "book.closed")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                }
            }
            .clipShape(.rect(cornerRadius: 8))
            .shadow(color: .black.opacity(0.15), radius: 4, y: 2)
            .task(id: coverURL) {
                image = await Self.loadImage(at: coverURL)
            }
    }

    @concurrent
    nonisolated private static func loadImage(at url: URL) async -> UIImage? {
        guard let image = UIImage(contentsOfFile: url.path) else {
            return nil
        }

        return await image.byPreparingForDisplay()
    }
}

// MARK: - Rasterzelle

struct ComicGridItem: View {

    let comic: Comic

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {

            ComicCoverView(coverURL: comic.coverURL)

            Text(comic.title)
                .font(.subheadline)
                .fontWeight(.medium)
                .lineLimit(2)
                .multilineTextAlignment(.leading)

            if comic.lastReadPage > 0 {

                ProgressView(
                    value: Double(comic.lastReadPage + 1),
                    total: Double(max(comic.pageCount, 1))
                )
                .tint(.accentColor)

                Text("Seite \(comic.lastReadPage + 1) von \(comic.pageCount)")
                    .font(.caption)
                    .foregroundStyle(.secondary)

            } else {

                Text("\(comic.pageCount) Seiten")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - A–Z-Sprungleiste

/// Vertikale Buchstabenleiste wie in der Kontakte-App.
/// Antippen oder Darüberwischen springt zum passenden Abschnitt.
struct AlphabetIndexView: View {

    /// Buchstaben, zu denen es tatsächlich Comics gibt
    let availableLetters: Set<String>
    let onSelect: (String) -> Void

    @State private var selectedLetter: String?

    private let rowHeight: CGFloat = 16
    private let rowSpacing: CGFloat = 2
    private let verticalPadding: CGFloat = 6

    var body: some View {
        VStack(spacing: rowSpacing) {
            ForEach(AlphabetIndex.allEntries, id: \.self) { letter in
                Text(letter)
                    .font(.caption2.bold())
                    .foregroundStyle(
                        availableLetters.contains(letter)
                            ? AnyShapeStyle(.tint)
                            : AnyShapeStyle(.tertiary)
                    )
                    .frame(width: 22, height: rowHeight)
            }
        }
        .padding(.vertical, verticalPadding)
        .background(.ultraThinMaterial, in: .capsule)
        .contentShape(.rect)
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    select(atY: value.location.y)
                }
                .onEnded { _ in
                    selectedLetter = nil
                }
        )
        .sensoryFeedback(.selection, trigger: selectedLetter)
        .accessibilityElement()
        .accessibilityLabel("Alphabetischer Index")
        .accessibilityAdjustableAction { direction in
            adjustSelection(direction)
        }
    }

    private func select(atY y: CGFloat) {
        let entries = AlphabetIndex.allEntries
        let rawIndex = Int((y - verticalPadding) / (rowHeight + rowSpacing))
        let index = min(max(rawIndex, 0), entries.count - 1)

        guard let target = nearestAvailableLetter(from: index),
              target != selectedLetter else {
            return
        }

        selectedLetter = target
        onSelect(target)
    }

    /// Ist der berührte Buchstabe leer, wird zum nächsten
    /// vorhandenen Abschnitt danach (bzw. davor) gesprungen.
    private func nearestAvailableLetter(from index: Int) -> String? {
        let entries = AlphabetIndex.allEntries

        return entries[index...].first(where: availableLetters.contains)
            ?? entries[..<index].last(where: availableLetters.contains)
    }

    private func adjustSelection(_ direction: AccessibilityAdjustmentDirection) {
        let available = AlphabetIndex.allEntries.filter(availableLetters.contains)

        guard !available.isEmpty else { return }

        let currentIndex = selectedLetter.flatMap(available.firstIndex(of:)) ?? -1
        let newIndex: Int

        switch direction {
        case .increment:
            newIndex = min(currentIndex + 1, available.count - 1)
        case .decrement:
            newIndex = max(currentIndex - 1, 0)
        @unknown default:
            return
        }

        selectedLetter = available[newIndex]
        onSelect(available[newIndex])
    }
}
