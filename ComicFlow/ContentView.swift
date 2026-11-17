
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {

    // MARK: - App Zustand

    @State private var showingImporter = false
    @State private var showingResult = false

    @State private var selectedFileName = "Noch keine Datei geladen"
    @State private var statusMessage = ""

    @State private var importedFileURL: URL?

    @State private var extractedPages: [URL] = []
    // MARK: - Benutzeroberfläche

    var body: some View {

        NavigationStack {

            VStack(spacing: 25) {

                Image(systemName: "books.vertical")
                    .font(.system(size: 65))
                    .foregroundStyle(.blue)

                Text("ComicFlow")
                    .font(.largeTitle)
                    .bold()

                Text(selectedFileName)
                    .font(.headline)
                    .multilineTextAlignment(.center)

                Button {
                    showingImporter = true
                } label: {
                    Label(
                        "Comic-Datei laden",
                        systemImage: "folder"
                    )
                    .font(.title3)
                    .padding()
                }
                .buttonStyle(.borderedProminent)

                if importedFileURL != nil {

                    Button("Comic entpacken und lesen") {

                        do {
                            extractedPages =
                                try ComicArchiveManager.extractPages(
                                    from: importedFileURL!
                                )

                        } catch {
                            statusMessage = error.localizedDescription
                            showingResult = true
                        }
                    }
                    .buttonStyle(.borderedProminent)
                }

                if !extractedPages.isEmpty {

                    NavigationLink("Reader öffnen") {
                        ComicReaderView(pages: extractedPages)
                    }
                    .buttonStyle(.bordered)
                }

                Spacer()
            }
            .padding()
            .navigationTitle("Meine Comics")
        }

        // MARK: - Dateiauswahl

        .fileImporter(
            isPresented: $showingImporter,
            allowedContentTypes: [
                UTType(filenameExtension: "cbz") ?? .zip
            ],
            allowsMultipleSelection: false
        ) { result in

            switch result {

            case .success(let urls):

                if let url = urls.first {
                    importComic(from: url)
                }

            case .failure(let error):

                statusMessage = error.localizedDescription
                showingResult = true
            }
        }

        .alert(
            "ComicFlow",
            isPresented: $showingResult
        ) {
            Button("OK", role: .cancel) { }
        } message: {
            Text(statusMessage)
        }
    }

    // MARK: - Comic importieren

    private func importComic(from url: URL) {

        let hasAccess = url.startAccessingSecurityScopedResource()

        defer {
            if hasAccess {
                url.stopAccessingSecurityScopedResource()
            }
        }

        do {

            let fileManager = FileManager.default

            // App Speicher ermitteln

            let appSupport = fileManager.urls(
                for: .applicationSupportDirectory,
                in: .userDomainMask
            )[0]

            // Eigenen Comic-Ordner erstellen

            let comicFolder = appSupport
                .appendingPathComponent("ComicFlow")
                .appendingPathComponent("ImportedComics")

            try fileManager.createDirectory(
                at: comicFolder,
                withIntermediateDirectories: true
            )

            // Eindeutigen Dateinamen erzeugen

            let destination = comicFolder
                .appendingPathComponent(UUID().uuidString)
                .appendingPathExtension(
                    url.pathExtension
                )

            // Datei kopieren

            try fileManager.copyItem(
                at: url,
                to: destination
            )

            // Ergebnis speichern

            importedFileURL = destination
            selectedFileName = url.lastPathComponent

            statusMessage = """
            Comic erfolgreich importiert!

            Datei: \(url.lastPathComponent)

            Speicherort:
            \(destination.lastPathComponent)
            """

            showingResult = true

            print("Comic gespeichert: \(destination)")

        } catch {

            statusMessage = """
            Import fehlgeschlagen:

            \(error.localizedDescription)
            """

            showingResult = true
        }
    }
}
