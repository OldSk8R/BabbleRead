
import SwiftUI
import SwiftData
import UIKit

struct ComicReaderView: View {

    let comic: Comic
    private let pages: [URL]

    @State private var currentPage: Int
    @State private var imageCache = PageImageCache()

    // OCR-Ergebnisse je Seite – bleiben beim Blättern erhalten
    @State private var analyses: [URL: PageAnalysis] = [:]
    @State private var showsTextRegions = true

    @State private var selectedRegion: TextRegion?
    @State private var showingOCR = false
    @State private var isRecognizing = false
    @State private var errorMessage: String?

    init(comic: Comic) {
        self.comic = comic
        self.pages = comic.pageURLs

        // Dort weiterlesen, wo zuletzt aufgehört wurde
        let lastPage = min(max(comic.lastReadPage, 0), max(pages.count - 1, 0))
        _currentPage = State(initialValue: lastPage)
    }

    private var currentPageURL: URL? {
        pages.indices.contains(currentPage) ? pages[currentPage] : nil
    }

    private var currentAnalysis: PageAnalysis? {
        currentPageURL.flatMap { analyses[$0] }
    }

    private var recognizedRegions: [TextRegion] {
        currentAnalysis?.regions ?? []
    }

    var body: some View {

        Group {
            if pages.isEmpty {
                ContentUnavailableView(
                    "Keine Seiten gefunden",
                    systemImage: "book.closed",
                    description: Text("Die Seiten dieses Comics fehlen. Bitte importiere ihn erneut.")
                )
                .foregroundStyle(.white)
            } else {
                pager
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.black)
        .navigationTitle(comic.title)
        .navigationBarTitleDisplayMode(.inline)
        // Titel und Buttons auf dem schwarzen Hintergrund lesbar halten
        .toolbarColorScheme(.dark, for: .navigationBar)

        .toolbar {

            if currentAnalysis != nil {
                ToolbarItem(placement: .topBarTrailing) {
                    Toggle(isOn: $showsTextRegions) {
                        Label("Textbereiche anzeigen", systemImage: "rectangle.dashed")
                    }
                    .toggleStyle(.button)
                }
            }

            ToolbarItem(placement: .topBarTrailing) {

                Button {
                    // Bereits erkannte Seiten nicht erneut analysieren
                    if currentAnalysis != nil {
                        showingOCR = true
                    } else {
                        recognizeCurrentPage()
                    }
                } label: {

                    if isRecognizing {
                        ProgressView()
                    } else {
                        Label(
                            currentAnalysis == nil ? "Text erkennen" : "Erkannter Text",
                            systemImage: "text.viewfinder"
                        )
                    }
                }
                .disabled(isRecognizing || pages.isEmpty)
            }
        }

        .onChange(of: currentPage, initial: true) { _, newPage in
            selectedRegion = nil
            showingOCR = false
            comic.lastReadPage = newPage
            prefetchNeighbors(of: newPage)
        }

        // Gespeicherte Erkennungsergebnisse der aktuellen Seite laden
        .task(id: currentPage) {
            await loadStoredResult(for: currentPageURL)
        }

        .sheet(isPresented: $showingOCR) {

            NavigationStack {

                Group {

                    if let selectedRegion {

                        TranslationDetailView(text: selectedRegion.text)

                    } else {

                        List(recognizedRegions) { region in

                            Button {
                                selectedRegion = region
                            } label: {

                                VStack(alignment: .leading, spacing: 6) {

                                    Text(region.text)
                                        .foregroundStyle(.primary)

                                    Text(
                                        "\(region.kind.rawValue) · \(region.lines.count) Zeilen"
                                    )
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
                .navigationTitle(
                    selectedRegion == nil
                        ? "Erkannter Text"
                        : "Textblock"
                )
                .toolbar {

                    ToolbarItem(placement: .topBarLeading) {

                        if selectedRegion != nil {

                            Button("Zurück") {
                                selectedRegion = nil
                            }
                        } else {

                            Button("Erneut erkennen", systemImage: "arrow.clockwise") {
                                showingOCR = false
                                recognizeCurrentPage()
                            }
                            .disabled(isRecognizing)
                        }
                    }

                    ToolbarItem(placement: .topBarTrailing) {

                        Button("Fertig") {
                            showingOCR = false
                            selectedRegion = nil
                        }
                    }
                }
            }
        }

        .alert(
            "Texterkennung fehlgeschlagen",
            isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )
        ) {
            Button("OK", role: .cancel) {
                errorMessage = nil
            }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private var pager: some View {

        VStack(spacing: 0) {

            TabView(selection: $currentPage) {

                ForEach(Array(pages.enumerated()), id: \.element) { index, url in

                    ComicPageView(
                        url: url,
                        imageCache: imageCache,
                        isActive: index == currentPage,
                        analysis: showsTextRegions ? analyses[url] : nil
                    ) { region in
                        selectedRegion = region
                        showingOCR = true
                    }
                    .tag(index)
                }
            }
            // Bei vielen Seiten sind Punkte nutzlos – die Seitenzahl reicht
            .tabViewStyle(.page(indexDisplayMode: .never))

            Text("Seite \(currentPage + 1) von \(pages.count)")
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.white.opacity(0.8))
                .padding(.vertical, 8)
        }
    }

    private func prefetchNeighbors(of page: Int) {
        let neighbors = [page - 1, page + 1, page + 2]
            .filter(pages.indices.contains)
            .map { pages[$0] }

        imageCache.prefetch(neighbors)
    }

    private func recognizeCurrentPage() {

        guard let imageURL = currentPageURL else {
            return
        }

        isRecognizing = true
        let comicID = comic.id

        Task {
            do {

                // OCR, Gruppierung und Speichern laufen abseits des Main Threads
                let result = try await Task.detached(
                    priority: .userInitiated
                ) {
                    let analysis = try OCRService.analyzePage(
                        at: imageURL,
                        detectBubbles: true
                    )

                    // Ein Speicherfehler soll das Ergebnis nicht verwerfen
                    try? PageAnalysisStore.save(
                        analysis,
                        comicID: comicID,
                        pageURL: imageURL
                    )

                    return analysis
                }.value

                analyses[imageURL] = result
                showsTextRegions = true

                // Liste nur öffnen, wenn noch dieselbe Seite sichtbar ist
                if imageURL == currentPageURL {
                    showingOCR = true
                }

            } catch {
                errorMessage = error.localizedDescription
            }

            isRecognizing = false
        }
    }

    private func loadStoredResult(for pageURL: URL?) async {

        guard let pageURL, analyses[pageURL] == nil else {
            return
        }

        let comicID = comic.id

        let result = await Task.detached(priority: .utility) {
            PageAnalysisStore.loadOrRegroup(
                comicID: comicID,
                pageURL: pageURL,
                detectBubbles: true
            )
        }.value

        // Eine inzwischen neu gestartete Erkennung hat Vorrang
        if let result, analyses[pageURL] == nil {
            analyses[pageURL] = result
        }
    }
}

#Preview {
    let comic = Comic(
        id: UUID(),
        title: "Vorschau-Comic",
        originalFileName: "Vorschau.cbz",
        fileSize: 0,
        pageCount: 3
    )

    let pagesFolder = ComicStorage.pagesFolderURL(for: comic.id)
    try? FileManager.default.createDirectory(at: pagesFolder, withIntermediateDirectories: true)

    // Erzeugt drei Testseiten im Hochformat
    for number in 1...3 {
        let url = pagesFolder.appending(path: String(format: "%05d.png", number))
        let image = UIGraphicsImageRenderer(size: CGSize(width: 800, height: 1200)).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 800, height: 1200))
            UIColor.systemRed.setStroke()
            context.stroke(CGRect(x: 20, y: 20, width: 760, height: 1160))
            ("Seite \(number)" as NSString).draw(
                at: CGPoint(x: 280, y: 560),
                withAttributes: [.font: UIFont.boldSystemFont(ofSize: 64)]
            )
        }
        try? image.pngData()?.write(to: url)
    }

    return NavigationStack {
        ComicReaderView(comic: comic)
    }
    .modelContainer(for: Comic.self, inMemory: true)
}
