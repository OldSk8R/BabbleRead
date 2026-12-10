//
//  Comic.swift
//  BabbleRead
//

import Foundation
import SwiftData

/// Ein importierter Comic in der Bibliothek.
///
/// Gespeichert werden nur Metadaten. Die Seiten liegen als Bilddateien
/// im Ordner `ComicStorage.folderURL(for: id)`. Es werden bewusst keine
/// absoluten Pfade gespeichert, da sich der Container-Pfad der App
/// zwischen Installationen ändern kann.
///
/// Alle nach der ersten Version hinzugekommenen Felder sind optional bzw.
/// haben Standardwerte – SwiftData übernimmt bestehende Bibliotheken dadurch
/// automatisch (Lightweight Migration).
@Model
final class Comic {

    /// Stabile, interne ID – bestimmt auch den Speicherordner des Comics.
    @Attribute(.unique) var id: UUID

    /// Anzeigename. Wird aus den Metadaten abgeleitet (siehe `apply(_:)`),
    /// sonst aus dem Dateinamen.
    var title: String

    /// Name der importierten Archivdatei – bleibt immer unverändert
    var originalFileName: String
    var fileSize: Int64
    var importDate: Date
    var pageCount: Int

    /// Zuletzt gelesene Seite (0-basiert)
    var lastReadPage: Int = 0

    /// Zeitpunkt des letzten Lesens – `nil` bei Comics aus älteren Versionen
    var lastReadDate: Date?

    /// Titel aus dem Dateinamen. `nil` bei Comics aus älteren Versionen –
    /// dort ist `title` noch der Dateititel (wird beim ersten `apply` übernommen).
    var fileTitle: String?

    /// Vollständige Metadaten aus der `ComicInfo.xml`
    var metadata: ComicMetadata?

    // Aus den Metadaten abgeleitet – für schnelle Suche und Sortierung,
    // ohne bei jedem Vergleich die Metadaten auszuwerten
    var seriesName: String?
    var issueNumber: String?
    var issueSortRank: Int = 3  // = IssueNumber.missingRank (Literal für das SwiftData-Schema)
    var issueSortValue: Double?
    var issueSortSuffix: String?
    var publicationYear: Int?
    var publisher: String?

    /// Normalisierter Suchtext über alle durchsuchbaren Felder
    var searchText: String = ""

    // Herkunft und Duplikaterkennung

    /// Kennung des Katalogeintrags bei Online-Bibliotheken (OPDS `id`)
    var sourceIdentifier: String?

    /// Server, von dem der Comic geladen wurde
    var sourceServerID: UUID?

    /// SHA-256 der importierten Archivdatei (Hex) – erkennt identische Dateien
    /// unabhängig vom Dateinamen. Bei Comics aus älteren Versionen `nil`.
    var contentHash: String?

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
        self.fileTitle = title
        self.originalFileName = originalFileName
        self.fileSize = fileSize
        self.importDate = importDate
        self.pageCount = pageCount
        apply(nil)
    }

    convenience init(_ imported: ImportedComicData) {
        self.init(
            id: imported.id,
            title: imported.title,
            originalFileName: imported.originalFileName,
            fileSize: imported.fileSize,
            pageCount: imported.pageCount
        )
        apply(imported.metadata)
    }

    /// Übernimmt Metadaten und berechnet alle abgeleiteten Felder.
    /// Einzige Stelle dafür – genutzt von Import, Re-Import und Migration.
    func apply(_ metadata: ComicMetadata?) {

        if fileTitle == nil {
            fileTitle = title
        }

        self.metadata = metadata

        let issue = metadata?.number.map(IssueNumber.init)

        seriesName = metadata?.series
        issueNumber = issue?.display
        issueSortRank = issue?.rank ?? IssueNumber.missingRank
        issueSortValue = issue?.value
        issueSortSuffix = issue?.suffix
        publicationYear = metadata?.year
        publisher = metadata?.publisher

        title = Self.displayTitle(metadata: metadata, issue: issue, fileTitle: fileTitle ?? title)

        searchText = Self.normalizedSearchText([
            title,
            fileTitle,
            seriesName,
            issueNumber,
            metadata?.writer,
            metadata?.penciller,
            publisher,
            metadata?.genre,
            metadata?.characters
        ])
    }

    /// Priorität: ComicInfo `Title` → `Series #Number` → Dateiname
    static func displayTitle(metadata: ComicMetadata?, issue: IssueNumber?, fileTitle: String) -> String {
        if let title = metadata?.title {
            return title
        }

        if let series = metadata?.series {
            if let issue {
                // „#“ nur bei regulären Nummern: „Saga #26“, aber „Saga Annual 1“
                return issue.rank == 0 ? "\(series) #\(issue.display)" : "\(series) \(issue.display)"
            }
            return series
        }

        let trimmed = fileTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Ohne Titel" : trimmed
    }

    /// Klein geschrieben, ohne Akzente/Umlaut-Punkte: „Ärger“ findet „arger“ und „ärger“
    static func normalizedSearchText(_ parts: [String?]) -> String {
        parts
            .compactMap { $0 }
            .joined(separator: " ")
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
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

    /// Lesestatus – abgeleitet aus `lastReadPage`, wird nicht gespeichert.
    /// Ein Comic gilt als gelesen, sobald die letzte Seite erreicht wurde.
    /// Bei einseitigen Comics genügt das Öffnen (`lastReadDate` gesetzt).
    var readingStatus: ReadingStatus {
        if pageCount == 1 {
            return lastReadDate == nil ? .unread : .finished
        }
        guard lastReadPage > 0 else { return .unread }
        return lastReadPage >= pageCount - 1 ? .finished : .inProgress
    }

    /// Zusatzzeile für die Kachel: „Serie #Nr · Jahr“ – nur, was der Titel
    /// nicht ohnehin schon zeigt
    var subtitle: String? {
        var parts: [String] = []

        if let seriesName, !title.localizedCaseInsensitiveContains(seriesName) {
            parts.append(formattedIssue.map { "\(seriesName) \($0)" } ?? seriesName)
        } else if let issueNumber, let formattedIssue,
                  !title.hasSuffix(" \(issueNumber)"), !title.hasSuffix("#\(issueNumber)") {
            parts.append(formattedIssue)
        }

        if let publicationYear {
            parts.append(String(publicationYear))
        }

        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// Ausgabenummer für die Anzeige – „#“ nur bei regulären Nummern
    /// („#26“, aber „Annual 1“), wie in `displayTitle`
    var formattedIssue: String? {
        issueNumber.map { issueSortRank == 0 ? "#\($0)" : $0 }
    }
}

/// Lesefortschritt eines Comics
enum ReadingStatus {
    /// Begonnen, aber noch nicht bis zur letzten Seite gelesen
    case inProgress
    /// Noch nicht begonnen (auch: kein gespeicherter Fortschritt)
    case unread
    /// Bis zur letzten Seite gelesen
    case finished
}

/// Gemeinsame Definition der Buchstaben für Bibliothek und Sprungleiste.
enum AlphabetIndex {
    static let otherSymbol = "#"
    static let letters = "ABCDEFGHIJKLMNOPQRSTUVWXYZ".map(String.init)
    static let allEntries = letters + [otherSymbol]

    static func letter(for text: String) -> String {
        let folded = text
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            .uppercased()

        guard let first = folded.first,
              letters.contains(String(first)) else {
            return otherSymbol
        }

        return String(first)
    }

    /// Alphabetischer Vergleich passend zur Sprungleiste: zuerst nach
    /// Kategorie (A–Z, „#“ zuletzt), innerhalb einer Kategorie natürlich
    /// sortiert („2“ vor „10“, ohne Groß-/Kleinschreibung). So stehen Titel
    /// mit Ziffern oder Sonderzeichen am Anfang dort, wo „#“ hinspringt.
    static func compare(_ lhs: String, _ rhs: String) -> ComparisonResult {
        let lhsRank = rank(of: letter(for: lhs))
        let rhsRank = rank(of: letter(for: rhs))
        if lhsRank != rhsRank {
            return lhsRank < rhsRank ? .orderedAscending : .orderedDescending
        }
        return lhs.trimmingCharacters(in: .whitespacesAndNewlines)
            .localizedStandardCompare(rhs.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private static func rank(of entry: String) -> Int {
        allEntries.firstIndex(of: entry) ?? allEntries.count
    }
}
