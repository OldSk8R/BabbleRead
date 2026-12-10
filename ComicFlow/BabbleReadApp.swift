//
//  BabbleReadApp.swift
//  BabbleRead
//
//  Created by Alex on 11.11.26.
//

import SwiftUI
import SwiftData

@main
struct BabbleReadApp: App {

    private let container: ModelContainer

    /// Lebt so lange wie die App – Downloads laufen weiter, auch wenn
    /// die Online-Bibliothek geschlossen wird
    @State private var downloadManager: OPDSDownloadManager

    init() {
        ComicFont.register()

        do {
            container = try ModelContainer(for: Comic.self, OPDSServer.self)
        } catch {
            fatalError("Mediathek konnte nicht geöffnet werden: \(error)")
        }
        _downloadManager = State(initialValue: OPDSDownloadManager(container: container))

        // Reste gelöschter Comics entfernen. Ist die Mediathek unlesbar oder leer,
        // wird nichts angefasst: Ein leerer Store bei vorhandenen Ordnern deutet
        // auf einen neu angelegten Store hin – sonst gingen alle Comics verloren.
        if let comics = try? container.mainContext.fetch(FetchDescriptor<Comic>()),
           !comics.isEmpty {
            ComicStorage.removeOrphanedFolders(keeping: Set(comics.map(\.id)))
        }
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(downloadManager)
        }
        .modelContainer(container)
    }
}
