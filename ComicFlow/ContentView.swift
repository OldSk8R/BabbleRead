
import SwiftUI
import SwiftData
import UniformTypeIdentifiers

/// Comic-Bibliothek: Raster mit Covern, Suche, A–Z-Sprungleiste und Import.
struct ContentView: View {

    // MARK: - App Zustand

    @Environment(\.modelContext) private var modelContext

    @Query(sort: [SortDescriptor(\Comic.title, comparator: .localizedStandard)])
    private var comics: [Comic]

    @State private var searchText = ""
    @State private var showingImporter = false
    @State private var isImporting = false
    @State private var alertMessage: String?
    @State private var comicToDelete: Comic?
    @State private var showingSettings = false

    private let columns = [
        GridItem(.adaptive(minimum: 150, maximum: 200), spacing: 20, alignment: .top)
    ]

    private var filteredComics: [Comic] {
        guard !searchText.isEmpty else {
            return comics
        }

        return comics.filter {
            $0.title.localizedStandardContains(searchText)
        }
    }

    /// Comics nach Anfangsbuchstaben gruppiert, „#“ am Ende.
    private var sections: [(letter: String, comics: [Comic])] {
        let grouped = Dictionary(grouping: filteredComics, by: \.indexLetter)

        return AlphabetIndex.allEntries.compactMap { letter in
            grouped[letter].map { (letter, $0) }
        }
    }

    // MARK: - Benutzeroberfläche

    var body: some View {

        NavigationStack {

            Group {
                if comics.isEmpty {
                    emptyLibraryView
                } else if filteredComics.isEmpty {
                    ContentUnavailableView.search(text: searchText)
                } else {
                    libraryGrid
                }
            }
            .navigationTitle("Meine Comics")
            .navigationDestination(for: Comic.self) { comic in
                ComicReaderView(comic: comic)
            }
            .searchable(text: $searchText, prompt: "Comics durchsuchen")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        showingSettings = true
                    } label: {
                        Label("Einstellungen", systemImage: "gearshape")
                    }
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
        }

        .sheet(isPresented: $showingSettings) {
            SettingsView()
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
            "ComicFlow",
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

    private var libraryGrid: some View {

        ScrollViewReader { proxy in

            ScrollView {

                LazyVStack(alignment: .leading, spacing: 28) {

                    ForEach(sections, id: \.letter) { section in

                        VStack(alignment: .leading, spacing: 12) {

                            Text(section.letter)
                                .font(.title2.bold())

                            LazyVGrid(columns: columns, alignment: .leading, spacing: 24) {

                                ForEach(section.comics) { comic in

                                    NavigationLink(value: comic) {
                                        ComicGridItem(comic: comic)
                                    }
                                    .buttonStyle(.plain)
                                    .contextMenu {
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
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .id(section.letter)
                    }
                }
                .padding(.horizontal)
                // Platz für die Sprungleiste lassen
                .padding(.trailing, 28)
                .padding(.bottom)
            }
            .overlay(alignment: .trailing) {
                if sections.count > 1 {
                    AlphabetIndexView(
                        availableLetters: Set(sections.map(\.letter))
                    ) { letter in
                        proxy.scrollTo(letter, anchor: .top)
                    }
                    .padding(.trailing, 6)
                }
            }
        }
    }

    // MARK: - Comic importieren

    private func importComics(from urls: [URL]) {

        Task {
            isImporting = true
            defer { isImporting = false }

            var failures: [String] = []

            for url in urls {
                do {
                    try await importComic(from: url)
                } catch {
                    failures.append(
                        "\(url.lastPathComponent): \(error.localizedDescription)"
                    )
                }
            }

            if !failures.isEmpty {
                alertMessage = """
                Import fehlgeschlagen:

                \(failures.joined(separator: "\n\n"))
                """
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

        // Dieselbe Datei nicht doppelt importieren
        let fileName = url.lastPathComponent
        let fileSize = ComicImporter.fileSize(of: url)

        if comics.contains(where: {
            $0.originalFileName == fileName && $0.fileSize == fileSize
        }) {
            throw ComicImportError.alreadyImported
        }

        // Kopieren, Entpacken und Cover laufen im Hintergrund
        let imported = try await ComicImporter.importArchive(at: url)

        modelContext.insert(Comic(imported))

        do {
            try modelContext.save()
        } catch {
            try? ComicStorage.removeFiles(for: imported.id)
            throw error
        }
    }

    // MARK: - Comic löschen

    private func delete(_ comic: Comic) {

        let id = comic.id
        modelContext.delete(comic)

        do {
            try modelContext.save()
            try ComicStorage.removeFiles(for: id)
        } catch {
            alertMessage = "Löschen fehlgeschlagen: \(error.localizedDescription)"
        }
    }
}

#Preview("Leere Bibliothek") {
    ContentView()
        .modelContainer(for: Comic.self, inMemory: true)
}

#Preview("Mit Beispielen") {
    let container = try! ModelContainer(
        for: Comic.self,
        configurations: ModelConfiguration(isStoredInMemoryOnly: true)
    )

    let titles = [
        "Asterix 1", "Asterix 2", "Batman: Year One", "Calvin & Hobbes",
        "Ärger im Paradies", "Saga Vol. 1", "Spider-Man", "Watchmen", "1602"
    ]

    for (index, title) in titles.enumerated() {
        let comic = Comic(
            id: UUID(),
            title: title,
            originalFileName: "\(title).cbz",
            fileSize: 0,
            pageCount: 48
        )

        // Einige Comics als angelesen markieren
        comic.lastReadPage = index.isMultiple(of: 2) ? index * 5 : 0
        container.mainContext.insert(comic)
    }

    return ContentView()
        .modelContainer(container)
}
