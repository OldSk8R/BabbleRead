//
//  LibraryImporter.swift
//  BabbleRead
//

import Foundation
import SwiftData

/// Herkunft eines Comics aus einer Online-Bibliothek
nonisolated struct ImportSource: Sendable, Hashable {
    /// OPDS-Kennung des Katalogeintrags (z. B. `urn:uuid:…`)
    let identifier: String
    let serverID: UUID
}

enum LibraryImportResult {
    /// Neu in die Mediathek übernommen
    case imported(Comic)
    /// Bereits vorhanden – Metadaten aus der Datei aktualisiert
    case metadataUpdated(Comic)
    /// Bereits vorhanden – nichts verändert
    case duplicate(Comic)

    var comic: Comic {
        switch self {
        case .imported(let comic), .metadataUpdated(let comic), .duplicate(let comic): comic
        }
    }
}

/// Der eine Importweg in die Mediathek – genutzt von der Dateiauswahl und
/// von der Online-Bibliothek (OPDS).
///
/// Ablauf: Duplikatprüfung → `ComicImporter.importArchive` (Entpacken, Cover,
/// ComicInfo.xml) → Speichern. Ein vorhandener Comic wird nie überschrieben;
/// bei einem bekannten Archiv werden höchstens die Metadaten aktualisiert.
enum LibraryImporter {

    /// Prüft, ob ein Comic bereits in der Mediathek ist – über die
    /// OPDS-Kennung, den Dateiinhalt (SHA-256) oder Dateiname + Größe.
    static func existingComic(
        sourceIdentifier: String? = nil,
        fileName: String? = nil,
        fileSize: Int64? = nil,
        contentHash: String? = nil,
        in context: ModelContext
    ) -> Comic? {

        let comics = (try? context.fetch(FetchDescriptor<Comic>())) ?? []

        if let sourceIdentifier,
           let match = comics.first(where: { $0.sourceIdentifier == sourceIdentifier }) {
            return match
        }

        if let contentHash,
           let match = comics.first(where: { $0.contentHash == contentHash }) {
            return match
        }

        if let fileName, let fileSize {
            return comics.first { $0.originalFileName == fileName && $0.fileSize == fileSize }
        }

        return nil
    }

    /// Importiert eine Archivdatei (CBZ) in die Mediathek.
    ///
    /// - Parameters:
    ///   - originalFileName: Name der Archivdatei (bei Downloads aus dem Server-Header)
    ///   - source: Herkunft bei Online-Bibliotheken
    ///   - updateMetadataIfKnown: Bei bereits vorhandenem Comic die Metadaten
    ///     aus der Datei übernehmen (erneuter Import über die Dateiauswahl)
    static func importFile(
        at fileURL: URL,
        originalFileName: String,
        source: ImportSource? = nil,
        updateMetadataIfKnown: Bool = true,
        context: ModelContext
    ) async throws -> LibraryImportResult {

        let fileSize = ComicImporter.fileSize(of: fileURL)

        // Schnelle Prüfung ohne Dateiinhalt
        if let known = existingComic(
            sourceIdentifier: source?.identifier,
            fileName: originalFileName,
            fileSize: fileSize,
            in: context
        ) {
            return try await handleKnown(known, fileURL: fileURL, updateMetadata: updateMetadataIfKnown, context: context)
        }

        // Gleicher Inhalt unter anderem Namen?
        let hash = try await ComicImporter.contentHash(of: fileURL)

        if let known = existingComic(contentHash: hash, in: context) {
            return try await handleKnown(known, fileURL: fileURL, updateMetadata: updateMetadataIfKnown, context: context)
        }

        // Kopieren, Entpacken, Cover und Metadaten laufen im Hintergrund
        let imported = try await ComicImporter.importArchive(at: fileURL, originalFileName: originalFileName)

        let comic = Comic(imported)
        comic.contentHash = hash
        comic.sourceIdentifier = source?.identifier
        comic.sourceServerID = source?.serverID

        context.insert(comic)

        do {
            try context.save()
        } catch {
            context.delete(comic)
            try? ComicStorage.removeFiles(for: imported.id)
            throw error
        }

        return .imported(comic)
    }

    private static func handleKnown(
        _ comic: Comic,
        fileURL: URL,
        updateMetadata: Bool,
        context: ModelContext
    ) async throws -> LibraryImportResult {

        guard updateMetadata,
              let metadata = try await ComicImporter.refreshMetadata(from: fileURL, for: comic.id) else {
            return .duplicate(comic)
        }

        comic.apply(metadata)
        try context.save()
        return .metadataUpdated(comic)
    }
}
