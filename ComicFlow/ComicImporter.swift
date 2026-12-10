//
//  ComicImporter.swift
//  BabbleRead
//

import Foundation
import CryptoKit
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
    let metadata: ComicMetadata?
}

nonisolated enum ComicImportError: LocalizedError {
    case alreadyImported

    var errorDescription: String? {
        switch self {
        case .alreadyImported:
            "Dieser Comic befindet sich bereits in der Bibliothek. Das Archiv enthält keine neuen Metadaten."
        }
    }
}

/// Dateiablage der Bibliothek:
///
///     Application Support/ComicFlow/Library/<Comic-ID>/
///         cover.jpg
///         ComicInfo.xml                 (falls im Archiv vorhanden)
///         pages/00001.jpg, 00002.jpg, …
///         thumbs/00001.jpg, …           (Seitenvorschauen, bei Bedarf erzeugt)
///         ocr/00001.json, …             (siehe `PageAnalysisStore`)
///         translations/<sprache>.json   (siehe `TranslationCache`)
nonisolated enum ComicStorage {

    /// Ordnername aus der Zeit, als die App noch „ComicFlow“ hieß.
    /// Darf nicht umbenannt werden – sonst findet die App die importierten
    /// Comics bestehender Installationen nicht mehr.
    static let legacyStorageFolderName = "ComicFlow"

    static var libraryRoot: URL {
        URL.applicationSupportDirectory
            .appending(path: legacyStorageFolderName, directoryHint: .isDirectory)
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

    static func thumbnailURL(for id: UUID, pageURL: URL) -> URL {
        folderURL(for: id)
            .appending(path: "thumbs", directoryHint: .isDirectory)
            .appending(path: pageURL.deletingPathExtension().lastPathComponent)
            .appendingPathExtension("jpg")
    }

    static func comicInfoURL(for id: UUID) -> URL {
        folderURL(for: id).appending(path: "ComicInfo.xml")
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

    /// Entfernt Comic-Ordner ohne zugehörigen Eintrag in der Mediathek –
    /// z. B. nach einem fehlgeschlagenen Löschen oder wenn eine Texterkennung
    /// nach dem Löschen noch in den Ordner geschrieben hat.
    /// Nur beim Start aufrufen, solange kein Import läuft.
    static func removeOrphanedFolders(keeping ids: Set<UUID>) {
        let folders = (try? FileManager.default.contentsOfDirectory(
            at: libraryRoot,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )) ?? []

        for folder in folders {
            // Nur Ordner mit Comic-ID als Namen – alles andere bleibt unberührt
            guard let id = UUID(uuidString: folder.lastPathComponent),
                  !ids.contains(id) else {
                continue
            }
            try? FileManager.default.removeItem(at: folder)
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
    /// 3. ComicInfo.xml auswerten und ablegen
    /// 4. Cover-Vorschaubild erzeugen
    ///
    /// Der Aufrufer muss den Security-Scoped-Zugriff auf `sourceURL`
    /// für die Dauer des Aufrufs offen halten.
    ///
    /// - Parameter originalFileName: Name der Archivdatei, falls er vom Dateinamen
    ///   der Quelle abweicht (z. B. bei Downloads mit temporärem Namen)
    @concurrent
    static func importArchive(
        at sourceURL: URL,
        originalFileName: String? = nil
    ) async throws -> ImportedComicData {

        let fileName = originalFileName ?? sourceURL.lastPathComponent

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

            let contents = try ComicArchiveManager.extractPages(
                from: temporaryCopy,
                to: ComicStorage.pagesFolderURL(for: id)
            )
            let pages = contents.pages

            // Metadaten sind optional: Fehlende oder fehlerhafte ComicInfo.xml
            // verhindert den Import nicht
            let metadata = storeComicInfo(contents.comicInfoData, for: id)

            // Ein fehlendes Cover soll den Import nicht scheitern lassen –
            // die Bibliothek zeigt dann einen Platzhalter.
            try? createCover(
                from: pages[0],
                to: ComicStorage.coverURL(for: id)
            )

            return ImportedComicData(
                id: id,
                title: title(for: URL(fileURLWithPath: fileName)),
                originalFileName: fileName,
                fileSize: fileSize(of: sourceURL),
                pageCount: pages.count,
                metadata: metadata
            )

        } catch {
            // Halb importierte Comics nicht liegen lassen
            try? fileManager.removeItem(at: comicFolder)
            throw error
        }
    }

    /// Liest nur die Metadaten eines Archivs (ohne Seiten zu entpacken) und
    /// legt die ComicInfo.xml im Ordner des bestehenden Comics ab.
    /// Für den erneuten Import eines bereits vorhandenen Comics.
    @concurrent
    static func refreshMetadata(from sourceURL: URL, for id: UUID) async throws -> ComicMetadata? {

        let fileManager = FileManager.default
        let temporaryCopy = fileManager.temporaryDirectory
            .appending(path: "\(UUID().uuidString).cbz")

        defer { try? fileManager.removeItem(at: temporaryCopy) }

        try fileManager.copyItem(at: sourceURL, to: temporaryCopy)
        let data = try ComicArchiveManager.readComicInfo(from: temporaryCopy)
        return storeComicInfo(data, for: id)
    }

    /// Wertet die ComicInfo.xml aus und sichert die Rohdatei im Comic-Ordner –
    /// so können spätere Parser-Verbesserungen sie ohne Archiv neu einlesen.
    private static func storeComicInfo(_ data: Data?, for id: UUID) -> ComicMetadata? {
        guard let data, let metadata = ComicInfoParser.parse(data) else {
            return nil
        }

        try? data.write(to: ComicStorage.comicInfoURL(for: id), options: .atomic)
        return metadata
    }

    /// SHA-256 einer Datei (Hex), blockweise gelesen – auch große Archive
    /// belegen dabei kaum Speicher.
    @concurrent
    static func contentHash(of url: URL) async throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }

        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1_048_576), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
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
