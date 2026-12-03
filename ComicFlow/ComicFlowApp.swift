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
    var body: some Scene {
        WindowGroup {
            ContentView()
        }
        .modelContainer(for: Comic.self)
    }
}
