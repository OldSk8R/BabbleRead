//
//  LibraryComponents.swift
//  BabbleRead
//

import SwiftUI
import UIKit

// MARK: - Cover

/// Lädt das Cover-Vorschaubild asynchron, damit das Scrollen
/// durch die Bibliothek nicht durch Dateizugriffe blockiert wird.
///
/// Bereits geladene Cover liegen in einem kleinen Speicher-Cache: Die
/// Rasterzellen werden beim Scrollen verworfen und neu erzeugt – ohne
/// Cache flackerte beim Zurückscrollen kurz der Platzhalter auf.
struct ComicCoverView: View {

    let coverURL: URL

    @State private var image: UIImage?

    private static let cache: NSCache<NSURL, UIImage> = {
        let cache = NSCache<NSURL, UIImage>()
        cache.totalCostLimit = 80 * 1024 * 1024
        return cache
    }()

    init(coverURL: URL) {
        self.coverURL = coverURL
        _image = State(initialValue: Self.cache.object(forKey: coverURL as NSURL))
    }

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
                if let cached = Self.cache.object(forKey: coverURL as NSURL) {
                    image = cached
                    return
                }
                image = await Self.loadImage(at: coverURL)
                if let image, let cgImage = image.cgImage {
                    Self.cache.setObject(image, forKey: coverURL as NSURL, cost: cgImage.bytesPerRow * cgImage.height)
                }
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

    /// Auswahlzustand im Auswahlmodus – `nil` außerhalb des Auswahlmodus
    var isSelected: Bool? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {

            ComicCoverView(coverURL: comic.coverURL)
                .overlay {
                    if isSelected == true {
                        RoundedRectangle(cornerRadius: 8)
                            .strokeBorder(Color.accentColor, lineWidth: 3)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if let isSelected {
                        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                            .font(.title2)
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, isSelected ? Color.accentColor : Color.black.opacity(0.3))
                            .padding(6)
                    }
                }

            Text(comic.title)
                .font(.subheadline)
                .fontWeight(.medium)
                .lineLimit(2)
                .multilineTextAlignment(.leading)

            // „Serie #Nr · Jahr“ – nur, was der Titel nicht schon zeigt
            if let subtitle = comic.subtitle {
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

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
        .accessibilityAddTraits(isSelected == true ? .isSelected : [])
    }
}

// MARK: - A–Z-Sprungleiste

/// Vertikale Buchstabenleiste am rechten Rand.
///
/// Gegenüber der ersten Version für die Fingerbedienung ausgelegt:
/// - 44 pt breite, durchgehende Wischfläche (Apple-Empfehlung für Touch-Ziele)
/// - nutzt die verfügbare Höhe – Buchstaben werden so groß wie möglich
/// - der Buchstabe des sichtbaren Abschnitts ist hervorgehoben
/// - während des Wischens erscheint der Buchstabe groß in der Mitte
///   (über `scrubbingLetter`, angezeigt von der Bibliothek)
/// Nicht belegte Buchstaben sind abgeblendet; Wischen darüber springt zum
/// nächsten belegten Abschnitt.
struct AlphabetIndexView: View {

    /// Buchstaben, zu denen es tatsächlich Comics gibt
    let availableLetters: Set<String>

    /// Buchstabe des gerade sichtbaren Abschnitts
    let currentLetter: String?

    /// Buchstabe unter dem Finger (nil, wenn nicht gewischt wird)
    @Binding var scrubbingLetter: String?

    /// Einträge von oben nach unten – standardmäßig A–Z und „#“,
    /// bei der Jahresgruppierung die Jahrzehnte
    var entries: [String] = AlphabetIndex.allEntries

    var accessibilityTitle = "Alphabetischer Index"

    let onSelect: (String) -> Void
    private let verticalPadding: CGFloat = 8

    /// Zeilenhöhe aus der verfügbaren Höhe – im Hochformat groß,
    /// im Querformat so, dass alle 27 Einträge sicher passen
    private func rowHeight(for availableHeight: CGFloat) -> CGFloat {
        let usable = availableHeight - 2 * verticalPadding - 24
        return min(32, max(12, usable / CGFloat(entries.count)))
    }

    var body: some View {
        GeometryReader { geometry in
            let rowHeight = rowHeight(for: geometry.size.height)

            column(rowHeight: rowHeight)
                .frame(width: geometry.size.width, height: geometry.size.height)
        }
        // 44 pt breite Wischfläche (Apple-Empfehlung für Touch-Ziele)
        .frame(width: 44)
        .sensoryFeedback(.selection, trigger: scrubbingLetter)
        .accessibilityElement()
        .accessibilityLabel(accessibilityTitle)
        .accessibilityValue(currentLetter ?? "")
        .accessibilityAdjustableAction { direction in
            adjustSelection(direction)
        }
    }

    private func column(rowHeight: CGFloat) -> some View {
        VStack(spacing: 0) {
            ForEach(entries, id: \.self) { letter in
                Text(letter)
                    .font(.system(size: min(17, max(10, rowHeight * 0.62)), weight: .bold, design: .rounded))
                    .foregroundStyle(style(for: letter))
                    // Jahreszahlen dürfen schrumpfen, um in die Leiste zu passen
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .frame(width: letter.count > 1 ? 40 : 28, height: rowHeight)
                    .background {
                        if letter == highlightedLetter {
                            Capsule()
                                .fill(Color.accentColor.opacity(0.18))
                                .frame(
                                    width: letter.count > 1 ? 40 : min(26, rowHeight + 4),
                                    height: min(26, rowHeight + 4)
                                )
                        }
                    }
            }
        }
        .padding(.vertical, verticalPadding)
        .background(.ultraThinMaterial, in: .capsule)
        .frame(width: 44)
        .contentShape(.rect)
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    select(atY: value.location.y, rowHeight: rowHeight)
                }
                .onEnded { _ in
                    scrubbingLetter = nil
                }
        )
    }

    private var highlightedLetter: String? {
        scrubbingLetter ?? currentLetter
    }

    private func style(for letter: String) -> AnyShapeStyle {
        if letter == highlightedLetter {
            return AnyShapeStyle(Color.accentColor)
        }
        return availableLetters.contains(letter) ? AnyShapeStyle(.primary) : AnyShapeStyle(.quaternary)
    }

    private func select(atY y: CGFloat, rowHeight: CGFloat) {
        let rawIndex = Int((y - verticalPadding) / rowHeight)
        let index = min(max(rawIndex, 0), entries.count - 1)

        guard let target = nearestAvailableLetter(from: index),
              target != scrubbingLetter else {
            return
        }

        scrubbingLetter = target
        onSelect(target)
    }

    /// Ist der berührte Buchstabe leer, wird zum nächsten
    /// vorhandenen Abschnitt danach (bzw. davor) gesprungen.
    private func nearestAvailableLetter(from index: Int) -> String? {
        entries[index...].first(where: availableLetters.contains)
            ?? entries[..<index].last(where: availableLetters.contains)
    }

    private func adjustSelection(_ direction: AccessibilityAdjustmentDirection) {
        let available = entries.filter(availableLetters.contains)

        guard !available.isEmpty else { return }

        let currentIndex = currentLetter.flatMap(available.firstIndex(of:)) ?? -1
        let newIndex: Int

        switch direction {
        case .increment:
            newIndex = min(currentIndex + 1, available.count - 1)
        case .decrement:
            newIndex = max(currentIndex - 1, 0)
        @unknown default:
            return
        }

        onSelect(available[newIndex])
    }
}
