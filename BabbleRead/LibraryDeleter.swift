//
//  LibraryDeleter.swift
//  BabbleRead
//

import Foundation
import SwiftData

/// Ergebnis eines Löschvorgangs
struct LibraryDeletionResult {
    /// Aus der Mediathek entfernte Comics
    let deletedCount: Int
    /// Comics, deren Ordner nicht entfernt werden konnte. Die Reste räumt
    /// `ComicStorage.removeOrphanedFolders` beim nächsten Start auf.
    let failedFileRemovals: [String]
}

/// Der eine Löschweg aus der Mediathek – für einzelne Comics, Mehrfach-
/// auswahlen und komplette Gruppen (Gruppen sind nur abgeleitet, siehe
/// `LibrarySections`; eine Gruppe zu löschen heißt, ihre Comics zu löschen).
///
/// Ablauf: Einträge löschen → einmal speichern → Ordner entfernen.
/// Schlägt das Speichern fehl, wird zurückgerollt und keine Datei angefasst.
/// Ein Ordner ohne Eintrag ist harmlos und wird beim Start aufgeräumt,
/// ein Eintrag ohne Ordner wäre ein kaputter Comic.
enum LibraryDeleter {

    @discardableResult
    static func delete(_ ids: Set<UUID>, context: ModelContext) throws -> LibraryDeletionResult {

        guard !ids.isEmpty else {
            return LibraryDeletionResult(deletedCount: 0, failedFileRemovals: [])
        }

        let descriptor = FetchDescriptor<Comic>(predicate: #Predicate { ids.contains($0.id) })
        let comics = try context.fetch(descriptor)

        let deleted = comics.map { (id: $0.id, title: $0.title) }

        for comic in comics {
            context.delete(comic)
        }

        do {
            try context.save()
        } catch {
            context.rollback()
            throw error
        }

        var failures: [String] = []

        for comic in deleted {
            do {
                try ComicStorage.removeFiles(for: comic.id)
            } catch {
                failures.append(comic.title)
            }
        }

        return LibraryDeletionResult(deletedCount: deleted.count, failedFileRemovals: failures)
    }
}
