//
//  ComicArchiveManager.swift
//  BabbleRead
//
//  Created by Alex on 11.11.26.
//

import Foundation
import ZIPFoundation

/// Ergebnis des Entpackens: Seiten in Lesereihenfolge und – falls im
/// Archiv vorhanden – der Inhalt der `ComicInfo.xml`.
nonisolated struct ArchiveContents: Sendable {
    let pages: [URL]
    let comicInfoData: Data?
}

nonisolated enum ComicArchiveManager {

    /// Größere „ComicInfo.xml“-Dateien sind keine echten Metadaten
    private static let maxComicInfoSize: UInt64 = 1_048_576

    static func extractPages(
        from archiveURL: URL,
        to outputFolder: URL
    ) throws -> ArchiveContents {

        let fileManager = FileManager.default

        try fileManager.createDirectory(
            at: outputFolder,
            withIntermediateDirectories: true
        )

        let archive = try openArchive(at: archiveURL)

        let imageExtensions: Set<String> = ["jpg", "jpeg", "png", "webp", "gif"]

        // Bilddateien finden und in Lesereihenfolge bringen
        let imageEntries = archive
            .filter { entry in
                isRegularFile(entry) &&
                    imageExtensions.contains(
                        URL(fileURLWithPath: entry.path).pathExtension.lowercased()
                    )
            }
            .sorted {
                $0.path.localizedStandardCompare($1.path)
                    == .orderedAscending
            }

        var extractedPages: [URL] = []

        // Fortlaufend benannt (00001.jpg …) – unabhängig von Pfaden im Archiv,
        // damit kein Eintrag außerhalb des Zielordners landen kann
        for (index, entry) in imageEntries.enumerated() {

            let ext = URL(fileURLWithPath: entry.path)
                .pathExtension.lowercased()

            let destination = outputFolder
                .appendingPathComponent(
                    String(format: "%05d", index + 1)
                )
                .appendingPathExtension(ext)

            _ = try archive.extract(entry, to: destination)

            extractedPages.append(destination)
        }

        guard !extractedPages.isEmpty else {
            throw NSError(
                domain: "BabbleRead",
                code: 2,
                userInfo: [
                    NSLocalizedDescriptionKey:
                        "Keine Comicseiten im Archiv gefunden."
                ]
            )
        }

        return ArchiveContents(
            pages: extractedPages,
            comicInfoData: comicInfoData(in: archive)
        )
    }

    /// Liest nur die `ComicInfo.xml` – ohne Seiten zu entpacken
    /// (z. B. um Metadaten eines bereits importierten Comics zu aktualisieren).
    static func readComicInfo(from archiveURL: URL) throws -> Data? {
        comicInfoData(in: try openArchive(at: archiveURL))
    }

    // MARK: - Hilfsfunktionen

    private static func openArchive(at url: URL) throws -> Archive {
        do {
            return try Archive(url: url, accessMode: .read)
        } catch {
            throw NSError(
                domain: "BabbleRead",
                code: 1,
                userInfo: [
                    NSLocalizedDescriptionKey:
                        "CBZ-Archiv konnte nicht geöffnet werden."
                ]
            )
        }
    }

    /// Echte Datei – keine Ordner, Links oder macOS-Metadaten
    /// (`__MACOSX/`, `._Datei.jpg`)
    private static func isRegularFile(_ entry: Entry) -> Bool {
        entry.type == .file &&
            !entry.path.contains("__MACOSX") &&
            !URL(fileURLWithPath: entry.path).lastPathComponent.hasPrefix(".")
    }

    /// Sucht `ComicInfo.xml` an beliebiger Stelle im Archiv (Groß-/Kleinschreibung
    /// egal). macOS-Metadaten wie `__MACOSX/._ComicInfo.xml` werden ignoriert;
    /// bei mehreren Treffern gewinnt der mit dem kürzesten Pfad.
    /// Fehler beim Lesen führen zu `nil` – nie zum Abbruch des Imports.
    private static func comicInfoData(in archive: Archive) -> Data? {

        let candidate = archive
            .filter { entry in
                isRegularFile(entry) &&
                    URL(fileURLWithPath: entry.path).lastPathComponent.lowercased() == "comicinfo.xml" &&
                    entry.uncompressedSize <= maxComicInfoSize
            }
            .min { $0.path.split(separator: "/").count < $1.path.split(separator: "/").count }

        guard let candidate else { return nil }

        var data = Data()
        do {
            _ = try archive.extract(candidate, skipCRC32: false) { chunk in
                data.append(chunk)
            }
        } catch {
            return nil
        }

        return data.isEmpty ? nil : data
    }
}

