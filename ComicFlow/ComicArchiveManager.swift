//
//  ComicArchiveManager.swift
//  ComicFlow
//
//  Created by Alex on 11.11.26.
//

import Foundation
import ZIPFoundation

struct ComicArchiveManager {

    static func extractPages(
        from archiveURL: URL
    ) throws -> [URL] {

        let fileManager = FileManager.default

        // Zielordner für die Comicseiten
        let documents = fileManager.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        )[0]

        let outputFolder = documents
            .appendingPathComponent("ComicFlow")
            .appendingPathComponent("ExtractedPages")
            .appendingPathComponent(UUID().uuidString)

        try fileManager.createDirectory(
            at: outputFolder,
            withIntermediateDirectories: true
        )

        // ZIP-Archiv öffnen
        guard let archive = Archive(
            url: archiveURL,
            accessMode: .read
        ) else {
            throw NSError(
                domain: "ComicFlow",
                code: 1,
                userInfo: [
                    NSLocalizedDescriptionKey:
                        "CBZ-Archiv konnte nicht geöffnet werden."
                ]
            )
        }

        // Unterstützte Bildformate
        let imageExtensions = [
            "jpg", "jpeg", "png", "webp", "gif"
        ]

        // Bilddateien finden und sortieren
        let imageEntries = archive
            .filter { entry in
                imageExtensions.contains(
                    URL(fileURLWithPath: entry.path)
                        .pathExtension.lowercased()
                )
            }
            .sorted {
                $0.path.localizedStandardCompare($1.path)
                    == .orderedAscending
            }

        var extractedPages: [URL] = []

        // Bilder entpacken
        for (index, entry) in imageEntries.enumerated() {

            let ext = URL(fileURLWithPath: entry.path)
                .pathExtension.lowercased()

            let destination = outputFolder
                .appendingPathComponent(
                    String(format: "%05d", index + 1)
                )
                .appendingPathExtension(ext)

            try archive.extract(
                entry,
                to: destination
            )

            extractedPages.append(destination)
        }

        guard !extractedPages.isEmpty else {
            throw NSError(
                domain: "ComicFlow",
                code: 2,
                userInfo: [
                    NSLocalizedDescriptionKey:
                        "Keine Comicseiten im Archiv gefunden."
                ]
            )
        }

        return extractedPages
    }
}

