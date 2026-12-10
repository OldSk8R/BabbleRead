//
//  ContentView.swift
//  BabbleRead
//

import SwiftUI
import SwiftData
import UniformTypeIdentifiers

/// Comic-Bibliothek: Raster mit Covern, Suche, Gruppierung,
/// A–Z-Sprungleiste und Import.
struct ContentView: View {

    // MARK: - App Zustand

    @Environment(\.modelContext) private var modelContext

    @Query private var comics: [Comic]

    @State private var searchText = ""
    @State private var showingImporter = false
    @State private var isImporting = false
    @State private var alertMessage: String?
    @State private var comicToDelete: Comic?
    @State private var comicForDetails: Comic?
    @State private var showingSettings = false
    @State private var showingOnlineLibrary = false

    /// Auswahlmodus zum Löschen mehrerer Comics bzw. ganzer Gruppen
    @State private var isSelecting = false
    @State private var selection = LibrarySelection()
    @State private var showingDeleteConfirmation = false

    @Environment(OPDSDownloadManager.self) private var downloadManager
    @State private var navigationPath: [Comic] = []

    /// Comics, deren Metadaten beim letzten Import aktualisiert wurden
    @State private var updatedComics: [String] = []

    /// Zwischengespeicherte Abschnitte. Bei tausenden Comics kostet die
    /// Berechnung spürbar Zeit – sie darf nicht bei jeder Neuauswertung
    /// (z. B. beim Scrollen) laufen, sondern nur, wenn sich Eingaben ändern.
    @State private var sections: [LibrarySection] = []
    @State private var sectionsReady = false

    /// Wird erhöht, wenn sich Inhalte ändern, die die Sortierung beeinflussen
    /// (z. B. aktualisierte Metadaten), ohne dass sich die Comic-Liste ändert
    @State private var libraryVersion = 0

    private struct SectionsInput: Equatable {
        let ids: [UUID]
        let grouping: LibraryGrouping
        let search: String
        let version: Int
        let progress: [ReadingProgress]
    }

    /// Lesefortschritt eines Comics – bestimmt Gruppe und Reihenfolge beim Lesestatus
    private struct ReadingProgress: Equatable {
        let page: Int
        let date: Date?
    }

    /// Sprungleiste – zusammen mit den Abschnitten berechnet, nicht bei
    /// jedem Scrollschritt (das ändert `visibleSectionID` und damit `body`)
    private struct SectionIndex {
        var anchors: [String: String] = [:]
        var availableLetters: Set<String> = []
        var entries: [String] = []

        init() {}

        init(sections: [LibrarySection], grouping: LibraryGrouping) {
            anchors = LibrarySections.indexAnchors(for: sections)
            availableLetters = Set(anchors.keys)
            entries = LibrarySections.indexEntries(for: sections, grouping: grouping)
        }
    }

    @State private var sectionIndex = SectionIndex()

    private var sectionsInput: SectionsInput {
        SectionsInput(
            ids: comics.map(\.id),
            grouping: grouping,
            search: searchText,
            version: libraryVersion,
            // Nur beim Lesestatus relevant – sonst würde jeder Seitenwechsel
            // im Reader die Abschnitte der anderen Gruppierungen neu berechnen
            progress: grouping == .readingStatus
                ? comics.map { ReadingProgress(page: $0.lastReadPage, date: $0.lastReadDate) }
                : []
        )
    }

    /// Oberster sichtbarer Abschnitt – für die Hervorhebung in der Sprungleiste
    /// und als Sprungziel
    @State private var visibleSectionID: String?

    /// Buchstabe, über den gerade gewischt wird (große Anzeige in der Mitte)
    @State private var scrubbingLetter: String?

    @AppStorage(AppSettings.Key.libraryGrouping)
    private var grouping = LibraryGrouping.series

    private let columns = [
        GridItem(.adaptive(minimum: 100, maximum: 200), spacing: 20, alignment: .top)
    ]

    // MARK: - Benutzeroberfläche

    var body: some View {

        NavigationStack(path: $navigationPath) {

            Group {
                if comics.isEmpty {
                    emptyLibraryView
                } else if sections.isEmpty {
                    if sectionsReady {
                        ContentUnavailableView.search(text: searchText)
                    }
                } else {
                    libraryGrid(sections)
                }
            }
            .navigationTitle(isSelecting ? selectionTitle : "Meine Comics")
            .navigationDestination(for: Comic.self) { comic in
                ComicReaderView(comic: comic)
            }
            .searchable(text: $searchText, prompt: "Titel, Serie, Autor, Verlag, Charakter …")
            .safeAreaInset(edge: .bottom) {
                if isSelecting {
                    selectionBar
                }
            }
            .toolbar {
                if isSelecting {
                    selectionToolbar
                } else {
                    libraryToolbar
                }
            }
        }

        .onChange(of: sectionsInput, initial: true) {
            sections = LibrarySections.make(
                comics: comics,
                grouping: grouping,
                search: searchText
            )
            sectionIndex = SectionIndex(sections: sections, grouping: grouping)
            sectionsReady = true

            // Nur sichtbare Comics bleiben ausgewählt – gelöscht wird nie,
            // was gerade nicht zu sehen ist
            selection.keepOnly(sections)
            if comics.isEmpty {
                endSelection()
            }
        }

        // Comics aus älteren Versionen einmalig um Such- und Sortierfelder ergänzen
        .task {
            var migrated = false
            for comic in comics where comic.searchText.isEmpty {
                comic.apply(comic.metadata)
                migrated = true
            }
            if migrated {
                libraryVersion += 1
            }
        }

        .sheet(isPresented: $showingSettings) {
            SettingsView()
        }

        .fullScreenCover(isPresented: $showingOnlineLibrary) {
            OnlineLibraryView(downloads: downloadManager)
        }

        .sheet(item: $comicForDetails) { comic in
            ComicDetailView(comic: comic) {
                navigationPath.append(comic)
            }
        }

        // MARK: - Dateiauswahl

        .fileImporter(
            isPresented: $showingImporter,
            allowedContentTypes: [
                UTType(filenameExtension: "cbz") ?? .zip
            ],
            allowsMultipleSelection: true
        ) { result in

            switch result {

            case .success(let urls):
                importComics(from: urls)

            case .failure(let error):
                alertMessage = error.localizedDescription
            }
        }

        .alert(
            "BabbleRead",
            isPresented: Binding(
                get: { alertMessage != nil },
                set: { if !$0 { alertMessage = nil } }
            )
        ) {
            Button("OK", role: .cancel) { }
        } message: {
            Text(alertMessage ?? "")
        }

        .confirmationDialog(
            "Comic löschen?",
            isPresented: Binding(
                get: { comicToDelete != nil },
                set: { if !$0 { comicToDelete = nil } }
            ),
            presenting: comicToDelete
        ) { comic in
            Button("„\(comic.title)“ löschen", role: .destructive) {
                delete(comic)
            }
        } message: { _ in
            Text("Der Comic und alle seine Seiten werden von diesem iPad entfernt.")
        }

        .confirmationDialog(
            deleteConfirmationTitle,
            isPresented: $showingDeleteConfirmation,
            titleVisibility: .visible
        ) {
            Button(deleteButtonTitle, role: .destructive) {
                deleteSelection()
            }
            Button("Abbrechen", role: .cancel) { }
        } message: {
            Text(selection.count == 1
                 ? "Der Comic und alle seine Seiten werden von diesem iPad entfernt. Dies kann nicht rückgängig gemacht werden."
                 : "Die Comics und alle ihre Seiten werden von diesem iPad entfernt. Dies kann nicht rückgängig gemacht werden.")
        }
    }

    // MARK: - Symbolleisten

    @ToolbarContentBuilder
    private var libraryToolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button {
                showingSettings = true
            } label: {
                Label("Einstellungen", systemImage: "gearshape")
            }
        }

        if !comics.isEmpty {
            ToolbarItem(placement: .topBarLeading) {
                Button("Auswählen") {
                    isSelecting = true
                }
            }
        }

        ToolbarItem(placement: .primaryAction) {
            Button {
                showingOnlineLibrary = true
            } label: {
                Label("Online-Bibliothek", systemImage: "network")
            }
        }

        ToolbarItem(placement: .primaryAction) {
            groupingMenu
        }

        ToolbarItem(placement: .primaryAction) {
            if isImporting {
                ProgressView()
            } else {
                Button {
                    showingImporter = true
                } label: {
                    Label("Comic importieren", systemImage: "plus")
                }
            }
        }
    }

    @ToolbarContentBuilder
    private var selectionToolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            let allSelected = selection.allSelected(in: sections)

            Button(allSelected ? "Keine auswählen" : "Alle auswählen") {
                if allSelected {
                    selection.removeAll()
                } else {
                    selection.selectAll(in: sections)
                }
            }
            .disabled(sections.isEmpty)
        }

        ToolbarItem(placement: .confirmationAction) {
            Button("Fertig") {
                endSelection()
            }
        }
    }

    // MARK: - Auswahl

    private var selectionTitle: String {
        selection.isEmpty ? "Comics auswählen" : "\(selection.count) ausgewählt"
    }

    private var deleteConfirmationTitle: String {
        selection.count == 1 ? "1 Comic löschen?" : "\(selection.count) Comics löschen?"
    }

    private var deleteButtonTitle: String {
        selection.count == 1 ? "1 Comic löschen" : "\(selection.count) Comics löschen"
    }

    /// Auswahl links, Löschen deutlich abgesetzt rechts – damit ein Tippen
    /// auf die Auswahl nie versehentlich zum Löschen wird
    private var selectionBar: some View {
        HStack {
            Button("Auswahl aufheben") {
                selection.removeAll()
            }
            .disabled(selection.isEmpty)

            Spacer()

            Text(selection.count == 1 ? "1 Comic ausgewählt" : "\(selection.count) Comics ausgewählt")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .monospacedDigit()

            Spacer()

            Button(role: .destructive) {
                showingDeleteConfirmation = true
            } label: {
                Label("Löschen", systemImage: "trash")
            }
            .buttonStyle(.bordered)
            .tint(.red)
            .disabled(selection.isEmpty)
        }
        .padding()
        .background(.bar)
    }

    private func endSelection() {
        isSelecting = false
        selection.removeAll()
    }

    private var groupingMenu: some View {
        Menu {
            Picker("Gruppieren nach", selection: $grouping) {
                ForEach(LibraryGrouping.allCases) { option in
                    Label(option.label, systemImage: option.systemImage).tag(option)
                }
            }
        } label: {
            Label("Gruppieren", systemImage: "rectangle.3.group")
        }
    }

    private var emptyLibraryView: some View {
        ContentUnavailableView {
            Label("Noch keine Comics", systemImage: "books.vertical")
        } description: {
            Text("Importiere CBZ-Dateien, um deine Bibliothek aufzubauen.")
        } actions: {
            Button("Comic importieren") {
                showingImporter = true
            }
            .buttonStyle(.borderedProminent)
            .disabled(isImporting)
        }
    }

    private func libraryGrid(_ sections: [LibrarySection]) -> some View {

        let anchors = sectionIndex.anchors
        let showsIndex = anchors.count > 1
        // Vor dem ersten Scrollen gilt der erste Abschnitt als sichtbar
        let currentLetter = (sections.first { $0.id == visibleSectionID } ?? sections.first)?.indexLetter

        return ScrollView {

            LazyVStack(alignment: .leading, spacing: 28) {

                ForEach(sections) { section in

                    VStack(alignment: .leading, spacing: 12) {

                        sectionHeader(section)

                        LazyVGrid(columns: columns, alignment: .leading, spacing: 24) {

                            ForEach(section.comics) { comic in
                                gridCell(comic)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .id(section.id)
                }
            }
            .scrollTargetLayout()
            .padding(.horizontal)
            // Platz für die Sprungleiste lassen
            .padding(.trailing, showsIndex ? 44 : 0)
            .padding(.bottom)
        }
        .scrollPosition(id: $visibleSectionID, anchor: .top)
        .overlay(alignment: .trailing) {
            if showsIndex {
                AlphabetIndexView(
                    availableLetters: sectionIndex.availableLetters,
                    currentLetter: currentLetter,
                    scrubbingLetter: $scrubbingLetter,
                    entries: sectionIndex.entries,
                    accessibilityTitle: grouping == .year ? "Jahrzehnte" : "Alphabetischer Index"
                ) { letter in
                    // Ohne Animation – Springen soll sofort passieren
                    if let target = anchors[letter] {
                        visibleSectionID = target
                    }
                }
            }
        }
        .overlay {
            if let scrubbingLetter {
                Text(scrubbingLetter)
                    .font(.system(size: 72, weight: .bold, design: .rounded))
                    // Jahrzehnte („1990“) sind breiter als ein Buchstabe
                    .lineLimit(1)
                    .minimumScaleFactor(0.4)
                    .padding(.horizontal, 12)
                    .frame(width: 120, height: 120)
                    .background(.regularMaterial, in: .rect(cornerRadius: 24))
                    .allowsHitTesting(false)
            }
        }
    }

    /// Im Auswahlmodus wählt ein Tippen aus, sonst öffnet es den Reader
    @ViewBuilder
    private func gridCell(_ comic: Comic) -> some View {
        if isSelecting {
            Button {
                selection.toggle(comic)
            } label: {
                ComicGridItem(comic: comic, isSelected: selection.contains(comic))
            }
            .buttonStyle(.plain)
        } else {
            NavigationLink(value: comic) {
                ComicGridItem(comic: comic)
            }
            .buttonStyle(.plain)
            .contextMenu {
                Button("Informationen", systemImage: "info.circle") {
                    comicForDetails = comic
                }

                Button(
                    "Löschen",
                    systemImage: "trash",
                    role: .destructive
                ) {
                    comicToDelete = comic
                }
            }
        }
    }

    @ViewBuilder
    private func sectionHeader(_ section: LibrarySection) -> some View {
        if isSelecting {
            let state = selection.state(of: section)

            // Ganze Gruppe auswählen: vollständig → abwählen, sonst alle auswählen
            Button {
                selection.toggle(section)
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: selectionSymbol(for: state))
                        .font(.title2)
                        .foregroundStyle(state == .none ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tint))
                    sectionHeaderContent(section)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityValue(selectionDescription(for: state))
            .accessibilityHint("Wählt alle Comics dieser Gruppe aus oder ab")
        } else {
            sectionHeaderContent(section)
        }
    }

    private func selectionSymbol(for state: GroupSelectionState) -> String {
        switch state {
        case .none: "circle"
        case .partial: "minus.circle.fill"
        case .all: "checkmark.circle.fill"
        }
    }

    private func selectionDescription(for state: GroupSelectionState) -> String {
        switch state {
        case .none: "nicht ausgewählt"
        case .partial: "teilweise ausgewählt"
        case .all: "vollständig ausgewählt"
        }
    }

    private func sectionHeaderContent(_ section: LibrarySection) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if let systemImage = section.systemImage {
                Image(systemName: systemImage)
                    .font(.title2)
                    .foregroundStyle(.tint)
            }
            Text(section.title)
                .font(.title2.bold())
            Text(countLabel(section.comics.count))
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    /// Bei Serien zählen Ausgaben, sonst Comics
    private func countLabel(_ count: Int) -> String {
        if grouping == .series {
            count == 1 ? "1 Ausgabe" : "\(count) Ausgaben"
        } else {
            count == 1 ? "1 Comic" : "\(count) Comics"
        }
    }

    // MARK: - Comic importieren

    private func importComics(from urls: [URL]) {

        Task {
            isImporting = true
            defer { isImporting = false }

            var failures: [String] = []
            updatedComics = []

            for url in urls {
                do {
                    try await importComic(from: url)
                } catch {
                    failures.append(
                        "\(url.lastPathComponent): \(error.localizedDescription)"
                    )
                }
            }

            var messages: [String] = []

            if !updatedComics.isEmpty {
                messages.append("Metadaten aktualisiert:\n\(updatedComics.joined(separator: "\n"))")
            }
            if !failures.isEmpty {
                messages.append("Import fehlgeschlagen:\n\n\(failures.joined(separator: "\n\n"))")
            }
            if !messages.isEmpty {
                alertMessage = messages.joined(separator: "\n\n")
            }
        }
    }

    private func importComic(from url: URL) async throws {

        let hasAccess = url.startAccessingSecurityScopedResource()

        defer {
            if hasAccess {
                url.stopAccessingSecurityScopedResource()
            }
        }

        // Gemeinsamer Importweg (auch für die Online-Bibliothek):
        // Duplikate werden erkannt, bekannte Comics nur um Metadaten ergänzt
        let result = try await LibraryImporter.importFile(
            at: url,
            originalFileName: url.lastPathComponent,
            context: modelContext
        )

        switch result {
        case .imported:
            break
        case .metadataUpdated(let comic):
            libraryVersion += 1
            updatedComics.append(comic.title)
        case .duplicate:
            throw ComicImportError.alreadyImported
        }
    }

    // MARK: - Comic löschen

    private func delete(_ comic: Comic) {
        delete([comic.id])
    }

    private func deleteSelection() {
        delete(selection.ids)
        endSelection()
    }

    private func delete(_ ids: Set<UUID>) {
        do {
            let result = try LibraryDeleter.delete(ids, context: modelContext)

            if !result.failedFileRemovals.isEmpty {
                alertMessage = "Einige Dateien konnten nicht entfernt werden und werden beim nächsten Start aufgeräumt:\n\(result.failedFileRemovals.joined(separator: "\n"))"
            }
        } catch {
            alertMessage = "Löschen fehlgeschlagen: \(error.localizedDescription)"
        }
    }
}

#Preview("Leere Bibliothek") {
    let container = try! ModelContainer(
        for: Comic.self, OPDSServer.self,
        configurations: ModelConfiguration(isStoredInMemoryOnly: true)
    )

    ContentView()
        .modelContainer(container)
        .environment(OPDSDownloadManager(container: container))
}

#Preview("Mit Beispielen") {
    let container = try! ModelContainer(
        for: Comic.self, OPDSServer.self,
        configurations: ModelConfiguration(isStoredInMemoryOnly: true)
    )

    let titles = [
        "Asterix 1", "Asterix 2", "Batman: Year One", "Calvin & Hobbes",
        "Ärger im Paradies", "Spider-Man", "Watchmen", "1602"
    ]

    for (index, title) in titles.enumerated() {
        let comic = Comic(
            id: UUID(),
            title: title,
            originalFileName: "\(title).cbz",
            fileSize: 0,
            pageCount: 48
        )

        // Einige Comics als angelesen bzw. ganz gelesen markieren
        comic.lastReadPage = index.isMultiple(of: 2) ? index * 5 : 0
        if index == 7 {
            comic.lastReadPage = 47
        }
        if comic.lastReadPage > 0 {
            comic.lastReadDate = .now.addingTimeInterval(TimeInterval(-index * 3600))
        }
        container.mainContext.insert(comic)
    }

    // Comics mit Metadaten aus einer ComicInfo.xml
    for number in ["1", "2", "10", "26"] {
        var metadata = ComicMetadata()
        metadata.series = "Saga"
        metadata.number = number
        metadata.year = 2012 + (Int(number) ?? 0) / 10
        metadata.publisher = "Image Comics"

        let comic = Comic(
            id: UUID(),
            title: "saga_\(number)",
            originalFileName: "saga_\(number).cbz",
            fileSize: 0,
            pageCount: 32
        )
        comic.apply(metadata)
        container.mainContext.insert(comic)
    }

    return ContentView()
        .modelContainer(container)
        .environment(OPDSDownloadManager(container: container))
}
