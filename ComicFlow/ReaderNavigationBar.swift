//
//  ReaderNavigationBar.swift
//  BabbleRead
//

import SwiftUI
import UIKit

/// Antippbare Seitenzahl unter dem Comic – klappt die Schnellnavigation auf.
struct ReaderPageIndicator: View {

    let currentPage: Int
    let pageCount: Int
    @Binding var isExpanded: Bool

    var body: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.2)) {
                isExpanded.toggle()
            }
        } label: {
            HStack(spacing: 6) {
                Text("Seite \(currentPage + 1) / \(pageCount)")
                    .monospacedDigit()
                Image(systemName: isExpanded ? "chevron.down" : "chevron.up")
                    .font(.caption2.bold())
            }
            .font(.caption)
            .foregroundStyle(.white.opacity(0.85))
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            // Schwebt über dem Comic – klar vom Seiteninhalt abgegrenzt
            .background(.ultraThinMaterial, in: .capsule)
            .environment(\.colorScheme, .dark)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .disabled(pageCount < 2)
        .accessibilityLabel("Seite \(currentPage + 1) von \(pageCount)")
        .accessibilityHint(isExpanded ? "Blendet die Seitennavigation aus" : "Blendet die Seitennavigation ein")
    }
}

/// Schnellnavigation: Schieberegler über alle Seiten mit schwebender
/// Vorschau der Zielseite (Scrubber) sowie Sprungknöpfen.
///
/// Gesprungen wird erst beim Loslassen: Zwischenpositionen lösen weder
/// Bilddekodierung noch OCR oder Übersetzung aus – nur das kleine
/// Vorschaubild wird geladen. Liegt als Overlay über der Seite, damit der
/// Comic beim Ein-/Ausblenden nicht neu eingepasst werden muss.
struct ReaderNavigationControls: View {

    let pages: [URL]
    @Binding var currentPage: Int
    let thumbnails: PageThumbnailCache

    /// Position des Schiebereglers (0-basiert) – während des Ziehens
    /// unabhängig von der tatsächlich angezeigten Seite
    @State private var sliderValue: Double = 0
    @State private var isScrubbing = false

    private var lastIndex: Int { max(pages.count - 1, 0) }

    var body: some View {
        controls
            .onAppear { sliderValue = Double(currentPage) }
            .onChange(of: currentPage) { _, page in
                if !isScrubbing {
                    sliderValue = Double(page)
                }
            }
    }

    // MARK: - Steuerung

    private var controls: some View {
        HStack(spacing: 12) {

            stepButton("Erste Seite", systemImage: "backward.end.fill", disabled: currentPage == 0) {
                jump(to: 0)
            }

            stepButton("Vorherige Seite", systemImage: "chevron.left", disabled: currentPage == 0) {
                jump(to: currentPage - 1)
            }

            Slider(
                value: $sliderValue,
                in: 0...Double(lastIndex),
                step: 1
            ) { editing in
                isScrubbing = editing
                if !editing {
                    jump(to: Int(sliderValue.rounded()))
                }
            }
            .tint(.white)
            .overlay {
                if isScrubbing {
                    GeometryReader { geometry in
                        let index = Int(sliderValue.rounded())
                        let fraction = lastIndex > 0 ? sliderValue / Double(lastIndex) : 0
                        // Der Regler-Knopf ist ca. 14 pt vom Rand entfernt
                        let x = 14 + (geometry.size.width - 28) * fraction

                        ScrubPreview(
                            pageURL: pages[index],
                            pageNumber: index + 1,
                            pageCount: pages.count,
                            thumbnails: thumbnails
                        )
                        // Vorschau folgt dem Regler, bleibt aber im Rahmen
                        .position(
                            x: min(max(x, 55), geometry.size.width - 55),
                            y: -95
                        )
                    }
                    .allowsHitTesting(false)
                }
            }
            .accessibilityLabel("Seite auswählen")
            .accessibilityValue("Seite \(Int(sliderValue.rounded()) + 1) von \(pages.count)")

            stepButton("Nächste Seite", systemImage: "chevron.right", disabled: currentPage >= lastIndex) {
                jump(to: currentPage + 1)
            }

            stepButton("Letzte Seite", systemImage: "forward.end.fill", disabled: currentPage >= lastIndex) {
                jump(to: lastIndex)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(maxWidth: 820)
        .background(.ultraThinMaterial, in: .capsule)
        .environment(\.colorScheme, .dark)
        .padding(.horizontal)
    }

    private func stepButton(
        _ title: String,
        systemImage: String,
        disabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.body.weight(.semibold))
                .frame(width: 44, height: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
        .disabled(disabled)
        .opacity(disabled ? 0.35 : 1)
        .accessibilityLabel(title)
    }

    private func jump(to index: Int) {
        let target = min(max(index, 0), lastIndex)
        sliderValue = Double(target)
        if target != currentPage {
            currentPage = target
        }
    }
}

/// Schwebende Vorschau der Zielseite während des Ziehens
private struct ScrubPreview: View {

    let pageURL: URL
    let pageNumber: Int
    let pageCount: Int
    let thumbnails: PageThumbnailCache

    @State private var image: UIImage?

    var body: some View {
        VStack(spacing: 6) {
            ZStack {
                Rectangle().fill(.black.opacity(0.4))
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                }
            }
            .frame(width: 90, height: 130)
            .clipShape(.rect(cornerRadius: 6))

            Text("Seite \(pageNumber) / \(pageCount)")
                .font(.caption.bold())
                .monospacedDigit()
                .foregroundStyle(.white)
        }
        .padding(8)
        .background(.ultraThinMaterial, in: .rect(cornerRadius: 12))
        .environment(\.colorScheme, .dark)
        .shadow(radius: 6)
        // Nur die zuletzt angesteuerte Seite laden – ältere Aufträge verfallen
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

#Preview("Aufgeklappt") {
    @Previewable @State var page = 11
    @Previewable @State var expanded = true

    VStack {
        Spacer()
        ReaderNavigationControls(
            pages: (1...145).map { URL(fileURLWithPath: "/tmp/\($0).jpg") },
            currentPage: $page,
            thumbnails: PageThumbnailCache(comicID: UUID())
        )
        ReaderPageIndicator(currentPage: page, pageCount: 145, isExpanded: $expanded)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(.black)
}
