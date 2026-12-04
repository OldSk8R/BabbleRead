
import SwiftUI
import SwiftData
import Translation
import UIKit

struct ComicReaderView: View {

    let comic: Comic
    private let pages: [URL]

    @State private var currentPage: Int
    @State private var imageCache = PageImageCache()
    @State private var translationService: TranslationService

    // Seitenanalysen – bleiben beim Blättern im Speicher
    @State private var analyses: [URL: PageAnalysis] = [:]
    @State private var analyzingPage: URL?

    @State private var detailRegion: TextRegion?
    @State private var showingSettings = false
    @State private var errorMessage: String?

    @AppStorage(AppSettings.Key.translationEnabled)
    private var translationEnabled = AppSettings.translationEnabledDefault

    @AppStorage(AppSettings.Key.targetLanguage)
    private var targetLanguage = AppSettings.targetLanguageDefault

    @AppStorage(AppSettings.Key.detectBubbles)
    private var detectBubbles = AppSettings.detectBubblesDefault

    @AppStorage(AppSettings.Key.autoRecognizeText)
    private var autoRecognizeText = AppSettings.autoRecognizeTextDefault

    @AppStorage(AppSettings.Key.markerStyle)
    private var markerStyle = AppSettings.markerStyleDefault

    init(comic: Comic) {
        self.comic = comic
        self.pages = comic.pageURLs

        // Dort weiterlesen, wo zuletzt aufgehört wurde
        let lastPage = min(max(comic.lastReadPage, 0), max(pages.count - 1, 0))
        _currentPage = State(initialValue: lastPage)

        let language = UserDefaults.standard.string(forKey: AppSettings.Key.targetLanguage)
            ?? AppSettings.targetLanguageDefault
        _translationService = State(
            initialValue: TranslationService(comicID: comic.id, targetLanguage: language)
        )
    }

    private var currentPageURL: URL? {
        pages.indices.contains(currentPage) ? pages[currentPage] : nil
    }

    private var currentAnalysis: PageAnalysis? {
        currentPageURL.flatMap { analyses[$0] }
    }

    /// Ändert sich einer dieser Werte, wird die aktuelle Seite neu vorbereitet
    private var analysisTrigger: String {
        "\(currentPage)-\(translationEnabled)-\(detectBubbles)-\(autoRecognizeText)"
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
        .toolbar { toolbarContent }

        .overlay(alignment: .bottom) {
            if let detailRegion {
                RegionDetailCard(
                    region: detailRegion,
                    state: translationService.state(for: detailRegion)
                ) {
                    self.detailRegion = nil
                }
                .padding()
                .padding(.bottom, 24)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.2), value: detailRegion?.id)

        .onChange(of: currentPage, initial: true) { _, newPage in
            detailRegion = nil
            comic.lastReadPage = newPage
            translationService.pageDidChange()
            prefetchNeighbors(of: newPage)
        }

        // Seite vorbereiten: gespeicherte Analyse laden oder Text erkennen
        .task(id: analysisTrigger) {
            await prepareCurrentPage()
        }

        .onChange(of: detectBubbles) {
            // Regionen werden mit der neuen Einstellung neu gebildet
            analyses = [:]
            translationService.hideAll()
        }

        .onChange(of: targetLanguage) { _, language in
            translationService.setTargetLanguage(language)
        }

        .onChange(of: translationEnabled) { _, enabled in
            if !enabled {
                translationService.hideAll()
                detailRegion = nil
            }
        }

        // Fehlen Sprachpakete, fragt das System hierüber nach dem Download
        .translationTask(translationService.downloadConfiguration) { session in
            await translationService.processPendingRequests(using: session)
        }

        .onDisappear {
            translationService.flush()
        }

        .sheet(isPresented: $showingSettings) {
            SettingsView()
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

    // MARK: - Werkzeugleiste

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {

        ToolbarItemGroup(placement: .topBarTrailing) {

            if translationEnabled {

                if analyzingPage != nil, analyzingPage == currentPageURL {
                    ProgressView()
                        .accessibilityLabel("Text wird erkannt")
                } else if currentAnalysis == nil, !autoRecognizeText {
                    Button {
                        Task { await analyzeCurrentPage() }
                    } label: {
                        Label("Text erkennen", systemImage: "text.viewfinder")
                    }
                    .disabled(pages.isEmpty)
                }

                // Ein Schritt hin zur Übersetzung – und ein Schritt zurück zum Original
                Button {
                    togglePageTranslation()
                } label: {
                    if translationService.hasVisibleTranslations || translationService.isPageModeActive {
                        Label("Original anzeigen", systemImage: "translate")
                            .symbolVariant(.circle.fill)
                    } else {
                        Label("Seite übersetzen", systemImage: "translate")
                    }
                }
                .disabled(pages.isEmpty)
            }

            Button {
                showingSettings = true
            } label: {
                Label("Einstellungen", systemImage: "gearshape")
            }
        }
    }

    // MARK: - Seiten

    private var pager: some View {

        VStack(spacing: 0) {

            TabView(selection: $currentPage) {

                ForEach(Array(pages.enumerated()), id: \.element) { index, url in

                    ComicPageView(
                        url: url,
                        imageCache: imageCache,
                        isActive: index == currentPage,
                        analysis: translationEnabled ? analyses[url] : nil,
                        translationService: translationService,
                        markerStyle: markerStyle,
                        onTapRegion: { region in
                            detailRegion = nil
                            translationService.toggle(region, pageKey: Self.pageKey(for: url))
                        },
                        onShowDetails: { region in
                            detailRegion = region
                        }
                    )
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

    // MARK: - Analyse

    private func prepareCurrentPage() async {

        guard translationEnabled, let pageURL = currentPageURL else {
            return
        }

        if analyses[pageURL] == nil {
            await loadStoredAnalysis(for: pageURL)
        }

        if analyses[pageURL] == nil, autoRecognizeText {
            // Bei schnellem Blättern keine Erkennung für übersprungene Seiten
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }

            await analyzeCurrentPage()
        }

        // „Seite übersetzen“ bleibt beim Blättern aktiv
        if translationService.isPageModeActive, let analysis = analyses[pageURL] {
            translationService.showPage(analysis.regions, pageKey: Self.pageKey(for: pageURL))
        }
    }

    private func loadStoredAnalysis(for pageURL: URL) async {

        let comicID = comic.id
        let bubbles = detectBubbles

        let result = await Task.detached(priority: .userInitiated) {
            PageAnalysisStore.loadOrRegroup(
                comicID: comicID,
                pageURL: pageURL,
                detectBubbles: bubbles
            )
        }.value

        // Eine inzwischen abgeschlossene Erkennung hat Vorrang
        if let result, analyses[pageURL] == nil {
            analyses[pageURL] = result
        }
    }

    private func analyzeCurrentPage() async {

        guard let pageURL = currentPageURL, analyzingPage != pageURL else {
            return
        }

        analyzingPage = pageURL
        defer {
            if analyzingPage == pageURL {
                analyzingPage = nil
            }
        }

        let comicID = comic.id
        let bubbles = detectBubbles

        do {
            // OCR, Sprechblasenerkennung und Speichern laufen im Hintergrund
            let analysis = try await Task.detached(priority: .userInitiated) {
                let analysis = try OCRService.analyzePage(at: pageURL, detectBubbles: bubbles)

                // Ein Speicherfehler soll das Ergebnis nicht verwerfen
                try? PageAnalysisStore.save(analysis, comicID: comicID, pageURL: pageURL)
                return analysis
            }.value

            analyses[pageURL] = analysis

        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - Übersetzung

    private func togglePageTranslation() {

        if translationService.hasVisibleTranslations || translationService.isPageModeActive {
            translationService.hideAll()
            detailRegion = nil
            return
        }

        guard let pageURL = currentPageURL else { return }

        if let analysis = analyses[pageURL] {
            translationService.showPage(analysis.regions, pageKey: Self.pageKey(for: pageURL))
        } else {
            // Seite noch nicht analysiert: Seitenmodus vormerken, die
            // Übersetzung startet, sobald die Analyse vorliegt
            translationService.activatePageMode()
            Task {
                await analyzeCurrentPage()
                await prepareCurrentPage()
            }
        }
    }

    /// Seitenschlüssel für den Übersetzungsspeicher (z. B. „00003“)
    static func pageKey(for url: URL) -> String {
        url.deletingPathExtension().lastPathComponent
    }
}

// MARK: - Detailkarte

/// Original und Übersetzung einer Region – per langem Drücken erreichbar.
private struct RegionDetailCard: View {

    let region: TextRegion
    let state: TranslationService.RegionState?
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {

            HStack {
                Text("Original")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Schließen", systemImage: "xmark.circle.fill", action: onClose)
                    .labelStyle(.iconOnly)
                    .foregroundStyle(.secondary)
                    .font(.title3)
            }

            Text(region.text)
                .textSelection(.enabled)

            Divider()

            Text("Übersetzung")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            switch state {
            case .translated(let translation):
                Text(translation)
                    .textSelection(.enabled)
            case .loading:
                ProgressView()
            case .failed(let message):
                Text(message)
                    .foregroundStyle(.orange)
            case nil:
                Text("Tippe auf die Sprechblase, um sie zu übersetzen.")
                    .foregroundStyle(.secondary)
            }
        }
        .padding()
        .frame(maxWidth: 560, alignment: .leading)
        .background(.regularMaterial, in: .rect(cornerRadius: 16))
        .shadow(color: .black.opacity(0.3), radius: 10, y: 4)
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
