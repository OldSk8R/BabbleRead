//
//  ComicImporter.swift
//  ComicFlow
//

import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Ergebnis eines erfolgreichen Imports – wird anschließend auf dem
/// MainActor in ein `Comic`-Modell übernommen.
nonisolated struct ImportedComicData: Sendable {
    let id: UUID
    let title: String
    let originalFileName: String
    let fileSize: Int64
    let pageCount: Int
}

nonisolated enum ComicImportError: LocalizedError {
    case alreadyImported

    var errorDescription: String? {
        switch self {
        case .alreadyImported:
            "Dieser Comic befindet sich bereits in der Bibliothek."
        }
    }
}

/// Dateiablage der Bibliothek:
///
///     Application Support/ComicFlow/Library/<Comic-ID>/
///         cover.jpg
///         pages/00001.jpg, 00002.jpg, …
nonisolated enum ComicStorage {

    static var libraryRoot: URL {
        URL.applicationSupportDirectory
            .appending(path: "ComicFlow", directoryHint: .isDirectory)
            .appending(path: "Library", directoryHint: .isDirectory)
    }

    static func folderURL(for id: UUID) -> URL {
        libraryRoot.appending(path: id.uuidString, directoryHint: .isDirectory)
    }

    static func pagesFolderURL(for id: UUID) -> URL {
        folderURL(for: id).appending(path: "pages", directoryHint: .isDirectory)
    }

    static func coverURL(for id: UUID) -> URL {
        folderURL(for: id).appending(path: "cover.jpg")
    }

    static func pageURLs(for id: UUID) -> [URL] {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: pagesFolderURL(for: id),
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )) ?? []

        return files.sorted {
            $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent)
                == .orderedAscending
        }
    }

    static func removeFiles(for id: UUID) throws {
        let folder = folderURL(for: id)

        if FileManager.default.fileExists(atPath: folder.path) {
            try FileManager.default.removeItem(at: folder)
        }
    }
}

nonisolated enum ComicImporter {

    static func fileSize(of url: URL) -> Int64 {
        let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize
        return Int64(size ?? 0)
    }

    /// Importiert eine CBZ-Datei abseits des Main Threads:
    /// 1. Datei in ein temporäres Verzeichnis kopieren
    /// 2. Bildseiten in den Bibliotheksordner entpacken
    /// 3. Cover-Vorschaubild erzeugen
    ///
    /// Der Aufrufer muss den Security-Scoped-Zugriff auf `sourceURL`
    /// für die Dauer des Aufrufs offen halten.
    @concurrent
    static func importArchive(at sourceURL: URL) async throws -> ImportedComicData {

        let fileManager = FileManager.default
        let id = UUID()
        let comicFolder = ComicStorage.folderURL(for: id)

        let temporaryCopy = fileManager.temporaryDirectory
            .appending(path: "\(id.uuidString).cbz")

        defer {
            try? fileManager.removeItem(at: temporaryCopy)
        }

        do {
            try fileManager.copyItem(at: sourceURL, to: temporaryCopy)

            try fileManager.createDirectory(
                at: comicFolder,
                withIntermediateDirectories: true
            )

            let pages = try ComicArchiveManager.extractPages(
                from: temporaryCopy,
                to: ComicStorage.pagesFolderURL(for: id)
            )

            // Ein fehlendes Cover soll den Import nicht scheitern lassen –
            // die Bibliothek zeigt dann einen Platzhalter.
            try? createCover(
                from: pages[0],
                to: ComicStorage.coverURL(for: id)
            )

            return ImportedComicData(
                id: id,
                title: title(for: sourceURL),
                originalFileName: sourceURL.lastPathComponent,
                fileSize: fileSize(of: sourceURL),
                pageCount: pages.count
            )

        } catch {
            // Halb importierte Comics nicht liegen lassen
            try? fileManager.removeItem(at: comicFolder)
            throw error
        }
    }

    /// Dateiname ohne Archiv-Endungen – auch doppelte wie „Heft.cbz.cbz“.
    static func title(for url: URL) -> String {

        let archiveExtensions: Set<String> = ["cbz", "zip"]
        var name = url

        while archiveExtensions.contains(name.pathExtension.lowercased()) {
            name = name.deletingPathExtension()
        }

        let title = name.lastPathComponent
        return title.isEmpty ? url.lastPathComponent : title
    }

    /// Erzeugt ein verkleinertes JPEG der ersten Seite, damit die
    /// Bibliothek nicht die Seiten in voller Auflösung laden muss.
    private static func createCover(from pageURL: URL, to coverURL: URL) throws {

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 600
        ]

        guard let source = CGImageSourceCreateWithURL(pageURL as CFURL, nil),
              let thumbnail = CGImageSourceCreateThumbnailAtIndex(
                source, 0, options as CFDictionary
              ),
              let destination = CGImageDestinationCreateWithURL(
                coverURL as CFURL,
                UTType.jpeg.identifier as CFString,
                1,
                nil
              ) else {
            throw CocoaError(.fileWriteUnknown)
        }

        CGImageDestinationAddImage(
            destination,
            thumbnail,
            [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary
        )

        guard CGImageDestinationFinalize(destination) else {
            throw CocoaError(.fileWriteUnknown)
        }
    }
}
