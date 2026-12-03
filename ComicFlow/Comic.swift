//
//  Comic.swift
//  ComicFlow
//

import Foundation
import SwiftData

/// Ein importierter Comic in der Bibliothek.
///
/// Gespeichert werden nur Metadaten. Die Seiten liegen als Bilddateien
/// im Ordner `ComicStorage.folderURL(for: id)`. Es werden bewusst keine
/// absoluten Pfade gespeichert, da sich der Container-Pfad der App
/// zwischen Installationen ändern kann.
@Model
final class Comic {

    /// Stabile ID – bestimmt auch den Speicherordner des Comics.
    @Attribute(.unique) var id: UUID

    var title: String
    var originalFileName: String
    var fileSize: Int64
    var importDate: Date
    var pageCount: Int

    /// Zuletzt gelesene Seite (0-basiert). Der Standardwert erlaubt
    /// SwiftData die automatische Migration bestehender Bibliotheken.
    var lastReadPage: Int = 0

    init(
        id: UUID,
        title: String,
        originalFileName: String,
        fileSize: Int64,
        importDate: Date = .now,
        pageCount: Int
    ) {
        self.id = id
        self.title = title
        self.originalFileName = originalFileName
        self.fileSize = fileSize
        self.importDate = importDate
        self.pageCount = pageCount
    }

    convenience init(_ imported: ImportedComicData) {
        self.init(
            id: imported.id,
            title: imported.title,
            originalFileName: imported.originalFileName,
            fileSize: imported.fileSize,
            pageCount: imported.pageCount
        )
    }
}

extension Comic {

    var coverURL: URL {
        ComicStorage.coverURL(for: id)
    }

    /// Seiten in Lesereihenfolge (Dateien heißen 00001.jpg, 00002.png, …).
    var pageURLs: [URL] {
        ComicStorage.pageURLs(for: id)
    }

    /// Buchstabe für die A–Z-Sprungleiste. Umlaute und Akzente werden
    /// auf ihren Grundbuchstaben abgebildet, alles andere landet unter „#“.
    var indexLetter: String {
        let folded = title
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            .uppercased()

        guard let first = folded.first,
              AlphabetIndex.letters.contains(String(first)) else {
            return AlphabetIndex.otherSymbol
        }

        return String(first)
    }
}

/// Gemeinsame Definition der Buchstaben für Bibliothek und Sprungleiste.
enum AlphabetIndex {
    static let otherSymbol = "#"
    static let letters = "ABCDEFGHIJKLMNOPQRSTUVWXYZ".map(String.init)
    static let allEntries = letters + [otherSymbol]
}
