
import SwiftUI
import SwiftData
import Translation
import UIKit
import os

/// Seitenanalysen des geöffneten Comics.
///
/// Bewusst ein eigenes Observable statt `@State` im Reader: Trifft eine
/// Analyse ein, zeichnen nur die Views neu, die `analyses` lesen (die
/// geladenen Seiten und die Leistenknöpfe) – nicht der ganze Reader samt
/// `PagedReaderView`, der vielleicht gerade eine Seitenanimation ausführt.
@Observable
final class ReaderPageStore {
    var analyses: [URL: PageAnalysis] = [:]
    var analyzingPage: URL?
}

struct ComicReaderView: View {

    let comic: Comic
    private let pages: [URL]

    @State private var currentPage: Int
    @State private var imageCache = PageImageCache()
    @State private var translationService: TranslationService
    @State private var pageStore = ReaderPageStore()
    @State private var analysisQueue = PageAnalysisQueue()

    /// Seite, für die der Benutzer die Erkennung ausdrücklich angefordert hat
    @State private var requestedAnalysis: URL?

    @State private var detailRegion: TextRegion?
    @State private var showingSettings = false
    @State private var showingPageOverview = false
    @State private var showsNavigation = false

    /// Obere und untere Bedienleiste – immer gemeinsam sichtbar oder verborgen
    @State private var showsChrome = true

    /// Letzter gemeldeter Zoomzustand der aktiven Seite
    @State private var isPageZoomed = false
    @State private var thumbnailCache: PageThumbnailCache
    @State private var errorMessage: String?

    @Environment(\.scenePhase) private var scenePhase

    #if DEBUG
    @State private var hitchMonitor = FrameHitchMonitor()
    #endif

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

    /// Bewusst ohne Festplattenzugriffe (außer der kurzen Seitenliste):
    /// Der Initializer kann von SwiftUI jederzeit erneut aufgerufen werden.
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
        _thumbnailCache = State(initialValue: PageThumbnailCache(comicID: comic.id))
    }

    private var currentPageURL: URL? {
        pages.indices.contains(currentPage) ? pages[currentPage] : nil
    }

    /// Ändert sich einer dieser Werte, wird die aktuelle Seite neu vorbereitet
    private var analysisTrigger: String {
        "\(currentPage)-\(translationEnabled)-\(detectBubbles)-\(autoRecognizeText)-\(requestedAnalysis?.lastPathComponent ?? "")"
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
        // Untere Leiste schwebt über dem Comic, oberhalb des Home-Indikators
        .overlay(alignment: .bottom) {
            if showsChrome, !pages.isEmpty {
                bottomBar
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        // Obere Leiste: die Navigationsleiste liegt über der Seite, da der
        // Pager die Safe Area ignoriert – Ausblenden ändert seine Größe nicht
        .toolbarVisibility(showsChrome ? .visible : .hidden, for: .navigationBar)
        .statusBarHidden(!showsChrome)
        .persistentSystemOverlays(showsChrome ? .automatic : .hidden)
        .navigationTitle(comic.title)
        .navigationBarTitleDisplayMode(.inline)
        // Titel und Buttons auf dem schwarzen Hintergrund lesbar halten
        .toolbarColorScheme(.dark, for: .navigationBar)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                ReaderToolbarButtons(
                    pageURL: currentPageURL,
                    hasPages: !pages.isEmpty,
                    translationEnabled: translationEnabled,
                    autoRecognizeText: autoRecognizeText,
                    store: pageStore,
                    service: translationService,
                    onRecognize: { requestedAnalysis = currentPageURL },
                    onTogglePageTranslation: togglePageTranslation,
                    onShowPageOverview: { showingPageOverview = true },
                    onShowSettings: { showingSettings = true }
                )
            }
        }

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

        .onChange(of: currentPage, initial: true) { oldPage, newPage in
            PerformanceLog.signposter.emitEvent(
                "PageSettled",
                "\(oldPage) → \(newPage), \(pages[safe: newPage].flatMap(imageCache.cachedImage) == nil ? "cold" : "warm")"
            )

            detailRegion = nil
            translationService.pageDidChange()

            // Die neue Seite steht eingepasst – vom Zoom verborgene Leisten zurückholen
            if isPageZoomed {
                isPageZoomed = false
                setChromeVisible(true)
            }
            imageCache.updatePrefetchWindow(
                around: newPage,
                in: pages,
                movingForward: newPage >= oldPage
            )
        }

        // Seite vorbereiten: gespeicherte Analyse laden oder Text erkennen.
        // Wird beim Blättern abgebrochen – samt einer noch wartenden Erkennung.
        .task(id: analysisTrigger) {
            await prepareCurrentPage()
        }

        // Lesestand erst speichern, wenn der Benutzer auf der Seite verweilt.
        // Jeder Schreibvorgang aktualisiert die Bibliothek – beim zügigen
        // Blättern würde das bei jeder Seite den ganzen Reader neu aufbauen.
        .task(id: currentPage) {
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            saveReadingPosition()
        }

        .onChange(of: scenePhase) { _, phase in
            if phase != .active {
                saveReadingPosition()
                translationService.flush()
            }
        }

        .onChange(of: detectBubbles) {
            // Regionen werden mit der neuen Einstellung neu gebildet
            pageStore.analyses = [:]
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

        .onAppear {
            #if DEBUG
            hitchMonitor.start()
            #endif
        }

        .onDisappear {
            #if DEBUG
            hitchMonitor.stop()
            #endif
            saveReadingPosition()
            translationService.flush()
        }

        .sheet(isPresented: $showingSettings) {
            SettingsView {
                translationService.discardStoredTranslations()
            }
        }

        .sheet(isPresented: $showingPageOverview) {
            PageOverviewView(
                pages: pages,
                currentPage: $currentPage,
                thumbnails: thumbnailCache
            )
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

    // MARK: - Seiten

    private var pager: some View {

        ReaderPager(
            pages: pages,
            currentPage: $currentPage,
            imageCache: imageCache,
            store: pageStore,
            translationService: translationService,
            showsTranslationLayer: translationEnabled,
            markerStyle: markerStyle,
            onTapRegion: { region, url, aspectRatio in
                detailRegion = nil
                translationService.toggle(
                    region,
                    pageKey: Self.pageKey(for: url),
                    pageAspectRatio: aspectRatio
                )
            },
            onShowDetails: { region in
                detailRegion = region
            },
            onTapBackground: {
                setChromeVisible(!showsChrome)
            },
            onZoomedChange: { zoomed in
                // Nur Wechsel werden gemeldet: Hineinzoomen blendet aus,
                // Rückkehr zur eingepassten Seite blendet ein
                isPageZoomed = zoomed
                setChromeVisible(!zoomed)
            }
        )
        // Nur neu auswerten, wenn sich Seite oder Darstellung wirklich ändern
        .equatable()
        // Immer Vollbild: Die Bedienleisten liegen darüber, ihr Ein- und
        // Ausblenden ändert weder Größe noch Zoom der Seite
        .ignoresSafeArea()
        .accessibilityAction(named: showsChrome ? "Bedienelemente ausblenden" : "Bedienelemente einblenden") {
            setChromeVisible(!showsChrome)
        }
    }

    /// Seitenzahl und – aufgeklappt – die Schnellnavigation
    private var bottomBar: some View {
        VStack(spacing: 8) {
            if showsNavigation, pages.count > 1 {
                ReaderNavigationControls(
                    pages: pages,
                    currentPage: $currentPage,
                    thumbnails: thumbnailCache
                )
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            // Antippbare Seitenzahl – klappt die Schnellnavigation auf
            ReaderPageIndicator(
                currentPage: currentPage,
                pageCount: pages.count,
                isExpanded: $showsNavigation
            )
        }
        .padding(.bottom, 4)
    }

    private func setChromeVisible(_ visible: Bool) {
        guard showsChrome != visible else { return }
        withAnimation(.easeInOut(duration: 0.25)) {
            showsChrome = visible
        }
    }

    private func saveReadingPosition() {
        // Einseitige Comics: Seite 0 ist zugleich die letzte – das Datum
        // markiert sie als gelesen (siehe `Comic.readingStatus`)
        let finishedSinglePage = comic.pageCount == 1 && comic.lastReadDate == nil
        if comic.lastReadPage != currentPage || finishedSinglePage {
            comic.lastReadPage = currentPage
            comic.lastReadDate = .now
        }
    }

    // MARK: - Analyse

    private func prepareCurrentPage() async {

        guard translationEnabled, let pageURL = currentPageURL else {
            return
        }

        if pageStore.analyses[pageURL] == nil {
            await loadStoredAnalysis(for: pageURL)
        }

        let wantsAnalysis = autoRecognizeText
            || requestedAnalysis == pageURL
            || translationService.isPageModeActive

        if pageStore.analyses[pageURL] == nil, wantsAnalysis {

            // Bei schnellem Blättern keine Erkennung für übersprungene Seiten
            if requestedAnalysis != pageURL {
                try? await Task.sleep(for: .milliseconds(400))
            }
            guard !Task.isCancelled else { return }

            await analyze(pageURL)
        }

        // „Seite übersetzen“ bleibt beim Blättern aktiv
        if translationService.isPageModeActive, let analysis = pageStore.analyses[pageURL] {
            translationService.showPage(
                analysis.regions,
                pageKey: Self.pageKey(for: pageURL),
                pageAspectRatio: CGFloat(analysis.imageAspectRatio ?? 0.65)
            )
        }
    }

    private func loadStoredAnalysis(for pageURL: URL) async {

        let comicID = comic.id
        let bubbles = detectBubbles

        let result = await Task.detached(priority: .userInitiated) {
            let signpostID = PerformanceLog.signposter.makeSignpostID()
            let state = PerformanceLog.signposter.beginInterval("AnalysisLoad", id: signpostID)
            defer { PerformanceLog.signposter.endInterval("AnalysisLoad", state) }

            return PageAnalysisStore.loadOrRegroup(
                comicID: comicID,
                pageURL: pageURL,
                detectBubbles: bubbles
            )
        }.value

        // Eine inzwischen abgeschlossene Erkennung hat Vorrang. Ergebnisse
        // mit veralteter Einstellung (Sprechblasen umgeschaltet) verwerfen.
        if let result, pageStore.analyses[pageURL] == nil,
           result.bubbleDetectionEnabled == detectBubbles {
            pageStore.analyses[pageURL] = result
        }
    }

    /// Erkennung über die serielle Warteschlange: höchstens eine gleichzeitig,
    /// niedrige Priorität, abgebrochen sobald der Benutzer weiterblättert.
    private func analyze(_ pageURL: URL) async {

        pageStore.analyzingPage = pageURL
        defer {
            if pageStore.analyzingPage == pageURL {
                pageStore.analyzingPage = nil
            }
        }

        do {
            let analysis = try await analysisQueue.analyze(
                pageURL: pageURL,
                comicID: comic.id,
                detectBubbles: detectBubbles
            )

            // Die Texterkennung lässt sich nicht mitten im Lauf abbrechen und
            // liefert ihr Ergebnis womöglich erst nach einem Einstellungswechsel –
            // dann gehört es nicht mehr in den aktuellen Stand
            if analysis.bubbleDetectionEnabled == detectBubbles {
                pageStore.analyses[pageURL] = analysis
            }

            if requestedAnalysis == pageURL {
                requestedAnalysis = nil
            }
        } catch is CancellationError {
            // Seite verlassen – kein Fehler
        } catch {
            if requestedAnalysis == pageURL {
                requestedAnalysis = nil
            }
            // Nur melden, wenn der Benutzer noch auf dieser Seite ist
            if currentPageURL == pageURL {
                errorMessage = error.localizedDescription
            }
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

        if let analysis = pageStore.analyses[pageURL] {
            translationService.showPage(
                analysis.regions,
                pageKey: Self.pageKey(for: pageURL),
                pageAspectRatio: CGFloat(analysis.imageAspectRatio ?? 0.65)
            )
        } else {
            // Seite noch nicht analysiert: Seitenmodus vormerken – die
            // Seitenvorbereitung erkennt den Text und übersetzt danach
            translationService.activatePageMode()
            requestedAnalysis = pageURL
        }
    }

    /// Seitenschlüssel für den Übersetzungsspeicher (z. B. „00003“)
    static func pageKey(for url: URL) -> String {
        url.deletingPathExtension().lastPathComponent
    }
}

// MARK: - Seitenansicht

/// Die blätterbare Seitenansicht.
///
/// Das Blättern selbst übernimmt `PagedReaderView` (UIKit), da `TabView(.page)`
/// gelegentlich zwischen zwei Seiten stehen blieb. Zusätzlich wird die Ansicht
/// per `Equatable` nur aktualisiert, wenn sich ihre sichtbaren Eingaben
/// tatsächlich ändern – unnötige Neuauswertungen (z. B. beim Speichern des
/// Lesestands, das die Bibliothek neu zeichnen lässt) erreichen sie nicht.
/// Die Closures greifen auf dieselben, langlebigen Objekte zu und werden
/// deshalb beim Vergleich bewusst ignoriert.
private struct ReaderPager: View, Equatable {

    let pages: [URL]
    @Binding var currentPage: Int
    let imageCache: PageImageCache
    let store: ReaderPageStore
    let translationService: TranslationService
    let showsTranslationLayer: Bool
    let markerStyle: MarkerStyle
    let onTapRegion: (TextRegion, URL, CGFloat) -> Void
    let onShowDetails: (TextRegion) -> Void
    let onTapBackground: () -> Void
    let onZoomedChange: (Bool) -> Void

    nonisolated static func == (lhs: ReaderPager, rhs: ReaderPager) -> Bool {
        MainActor.assumeIsolated {
            lhs.pages == rhs.pages
                && lhs.currentPage == rhs.currentPage
                && lhs.showsTranslationLayer == rhs.showsTranslationLayer
                && lhs.markerStyle == rhs.markerStyle
                && lhs.imageCache === rhs.imageCache
                && lhs.store === rhs.store
                && lhs.translationService === rhs.translationService
        }
    }

    var body: some View {

        PagedReaderView(pageCount: pages.count, currentPage: $currentPage) { index in

            let url = pages[index]

            ComicPageView(
                url: url,
                imageCache: imageCache,
                isActive: index == currentPage,
                store: store,
                showsTranslationLayer: showsTranslationLayer,
                translationService: translationService,
                markerStyle: markerStyle,
                onTapRegion: { region, aspectRatio in
                    onTapRegion(region, url, aspectRatio)
                },
                onShowDetails: onShowDetails,
                onTapBackground: onTapBackground,
                onZoomedChange: onZoomedChange
            )
        }
    }
}

// MARK: - Werkzeugleiste

/// Eigene View, damit Änderungen an Analyse- und Übersetzungszustand nur
/// die Knöpfe neu zeichnen – nicht den Reader.
private struct ReaderToolbarButtons: View {

    let pageURL: URL?
    let hasPages: Bool
    let translationEnabled: Bool
    let autoRecognizeText: Bool
    let store: ReaderPageStore
    let service: TranslationService
    let onRecognize: () -> Void
    let onTogglePageTranslation: () -> Void
    let onShowPageOverview: () -> Void
    let onShowSettings: () -> Void

    var body: some View {

        if translationEnabled {

            if let pageURL, store.analyzingPage == pageURL {
                ProgressView()
                    .accessibilityLabel("Text wird erkannt")
            } else if let pageURL, store.analyses[pageURL] == nil, !autoRecognizeText {
                Button(action: onRecognize) {
                    Label("Text erkennen", systemImage: "text.viewfinder")
                }
                .disabled(!hasPages)
            }

            // Ein Schritt hin zur Übersetzung – und ein Schritt zurück zum Original
            Button(action: onTogglePageTranslation) {
                if service.hasVisibleTranslations || service.isPageModeActive {
                    Label("Original anzeigen", systemImage: "translate")
                        .symbolVariant(.circle.fill)
                } else {
                    Label("Seite übersetzen", systemImage: "translate")
                }
            }
            .disabled(!hasPages)
        }

        Button(action: onShowPageOverview) {
            Label("Seitenübersicht", systemImage: "square.grid.3x3")
        }
        .disabled(!hasPages)

        Button(action: onShowSettings) {
            Label("Einstellungen", systemImage: "gearshape")
        }
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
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
