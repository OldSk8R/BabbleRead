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

        if let sourceIdentifier,
           let match = first(#Predicate<Comic> { $0.sourceIdentifier == sourceIdentifier }, in: context) {
            return match
        }

        if let contentHash,
           let match = first(#Predicate<Comic> { $0.contentHash == contentHash }, in: context) {
            return match
        }

        if let fileName, let fileSize {
            return first(#Predicate<Comic> {
                $0.originalFileName == fileName && $0.fileSize == fileSize
            }, in: context)
        }

        return nil
    }

    private static func first(_ predicate: Predicate<Comic>, in context: ModelContext) -> Comic? {
        var descriptor = FetchDescriptor<Comic>(predicate: predicate)
        descriptor.fetchLimit = 1
        return try? context.fetch(descriptor).first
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

        // Schnelle Prüfung ohne Dateiinhalt (OPDS-Kennung)
        if let source, let known = existingComic(sourceIdentifier: source.identifier, in: context) {
            return try await handleKnown(known, fileURL: fileURL, updateMetadata: updateMetadataIfKnown, context: context)
        }

        let hash = try await ComicImporter.contentHash(of: fileURL)

        // Gleicher Inhalt – auch unter anderem Namen
        if let known = existingComic(contentHash: hash, in: context) {
            return try await handleKnown(known, fileURL: fileURL, updateMetadata: updateMetadataIfKnown, context: context)
        }

        // Dateiname + Größe gilt nur für ältere Einträge ohne gespeicherten Hash.
        // Bei vorhandenem Hash hat die Prüfung oben bereits entschieden – sonst
        // bekäme ein anderes Archiv gleicher Größe fremde Metadaten.
        if let known = existingComic(fileName: originalFileName, fileSize: fileSize, in: context),
           known.contentHash == nil {
            return try await handleKnown(known, fileURL: fileURL, updateMetadata: updateMetadataIfKnown, context: context)
        }

        // Kopieren, Entpacken, Cover und Metadaten laufen im Hintergrund
        let imported = try await ComicImporter.importArchive(at: fileURL, originalFileName: originalFileName)

        // Abgebrochen (z. B. OPDS-Download) – nichts mehr übernehmen
        if Task.isCancelled {
            try? ComicStorage.removeFiles(for: imported.id)
            throw CancellationError()
        }

        // Während des Entpackens kann ein paralleler Import (Dateiauswahl oder
        // OPDS) denselben Inhalt übernommen haben. Zwischen dieser Prüfung und
        // `insert` liegt kein `await` – auf dem MainActor ist das atomar.
        if let known = existingComic(contentHash: hash, in: context) {
            try? ComicStorage.removeFiles(for: imported.id)
            return .duplicate(known)
        }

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
              let metadata = try await ComicImporter.refreshMetadata(from: fileURL, for: comic.id),
              metadata != comic.metadata else {
            return .duplicate(comic)
        }

        comic.apply(metadata)
        try context.save()
        return .metadataUpdated(comic)
    }
}
