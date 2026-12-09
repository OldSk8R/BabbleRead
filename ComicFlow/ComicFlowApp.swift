//
//  ComicFlowApp.swift
//  ComicFlow
//
//  Created by Alex on 11.11.26.
//

import SwiftUI
import SwiftData

@main
struct ComicFlowApp: App {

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
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(downloadManager)
        }
        .modelContainer(container)
    }
}
