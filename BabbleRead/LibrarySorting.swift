//
//  LibrarySorting.swift
//  BabbleRead
//

import Foundation

/// Gruppierungen der Bibliothek. Die Reihenfolge innerhalb der Gruppen ist
/// fest vorgegeben – Ausgaben stehen immer aufsteigend.
enum LibraryGrouping: String, CaseIterable, Identifiable {
    case series
    case publisher
    case year
    case readingStatus

    var id: String { rawValue }

    var label: String {
        switch self {
        case .series: "Serie"
        case .publisher: "Verlag"
        case .year: "Erscheinungsjahr"
        case .readingStatus: "Lesestatus"
        }
    }

    var systemImage: String {
        switch self {
        case .series: "books.vertical"
        case .publisher: "building.2"
        case .year: "calendar"
        case .readingStatus: "bookmark"
        }
    }
}

/// Ein Abschnitt der Bibliothek (Serie, Verlag, Jahr, Lesestatus)
struct LibrarySection: Identifiable {
    let id: String
    let title: String
    /// Eintrag der Sprungleiste: Buchstabe (Serie, Verlag) bzw. Jahrzehnt (Jahr)
    let indexLetter: String?
    /// Symbol im Abschnittskopf (nur beim Lesestatus)
    var systemImage: String? = nil
    let comics: [Comic]
}

/// Bildet die Abschnitte der Bibliothek aus Suche und Gruppierung.
///
/// Rein funktional und unabhängig von der Darstellung – so wird die
/// Berechnung einmal pro Änderung ausgeführt (nicht pro Kachel) und lässt sich
/// testen. Gesucht und sortiert wird über die beim Import vorberechneten
/// Felder (`searchText`, `issueSortValue` …), das bleibt auch bei tausenden
/// Comics schnell. Jeder Comic landet in genau einem Abschnitt; die Comics
/// selbst werden nie verändert.
enum LibrarySections {

    static let noSeriesTitle = "Ohne Serie"
    static let unknownPublisherTitle = "Unbekannter Verlag"
    static let unknownYearTitle = "Unbekanntes Erscheinungsjahr"

    static func make(
        comics: [Comic],
        grouping: LibraryGrouping,
        search: String
    ) -> [LibrarySection] {

        let matching = filter(comics, search: search)

        switch grouping {
        case .series:
            return seriesSections(matching)

        case .publisher:
            return keyedSections(
                matching,
                prefix: "publisher",
                key: { $0.publisher },
                missing: unknownPublisherTitle,
                indexKey: { AlphabetIndex.letter(for: $0) },
                keyOrder: { AlphabetIndex.compare($0, $1) == .orderedAscending }
            )

        case .year:
            // Neueste Jahre zuerst
            return keyedSections(
                matching,
                prefix: "year",
                key: { $0.publicationYear.map(String.init) },
                missing: unknownYearTitle,
                indexKey: { decade($0) },
                keyOrder: { $0.localizedStandardCompare($1) == .orderedDescending }
            )

        case .readingStatus:
            return statusSections(matching)
        }
    }

    // MARK: - Suche

    /// Alle Wörter der Suche müssen vorkommen – egal in welchem Feld
    /// (Titel, Serie, Nummer, Writer, Penciller, Verlag, Genre, Charaktere)
    static func filter(_ comics: [Comic], search: String) -> [Comic] {

        let words = Comic.normalizedSearchText([search])
            .split(whereSeparator: \.isWhitespace)
            .map(String.init)

        guard !words.isEmpty else { return comics }

        return comics.filter { comic in
            words.allSatisfy { comic.searchText.contains($0) }
        }
    }

    // MARK: - Reihenfolgen

    static func titleOrder(_ lhs: Comic, _ rhs: Comic) -> Bool {
        AlphabetIndex.compare(lhs.title, rhs.title) == .orderedAscending
    }

    /// Comics ohne Serie werden wie eine eigene „Serie“ ihres Titels behandelt
    static func seriesKey(_ comic: Comic) -> String {
        nonEmpty(comic.seriesName) ?? comic.title
    }

    /// Serie A–Z (Ziffern und Sonderzeichen als „#“ danach), darin numerisch aufsteigend nach Ausgabe, bei Gleichstand nach Titel
    static func seriesOrder(_ lhs: Comic, _ rhs: Comic) -> Bool {

        let series = AlphabetIndex.compare(seriesKey(lhs), seriesKey(rhs))
        if series != .orderedSame {
            return series == .orderedAscending
        }

        if !sameIssue(lhs, rhs) {
            return issueOrder(lhs, rhs)
        }

        return titleOrder(lhs, rhs)
    }

    /// Numerische Ausgabenreihenfolge (siehe `IssueNumber`)
    static func issueOrder(_ lhs: Comic, _ rhs: Comic) -> Bool {
        if lhs.issueSortRank != rhs.issueSortRank {
            return lhs.issueSortRank < rhs.issueSortRank
        }
        if lhs.issueSortValue != rhs.issueSortValue {
            return (lhs.issueSortValue ?? .greatestFiniteMagnitude) < (rhs.issueSortValue ?? .greatestFiniteMagnitude)
        }
        let lhsSuffix = lhs.issueSortSuffix ?? ""
        let rhsSuffix = rhs.issueSortSuffix ?? ""
        if lhsSuffix.isEmpty != rhsSuffix.isEmpty {
            return lhsSuffix.isEmpty
        }
        return lhsSuffix.localizedStandardCompare(rhsSuffix) == .orderedAscending
    }

    /// Zuletzt gelesene zuerst; Comics ohne Lesedatum (ältere Versionen)
    /// danach nach Serie und Ausgabe
    static func recentlyReadOrder(_ lhs: Comic, _ rhs: Comic) -> Bool {
        switch (lhs.lastReadDate, rhs.lastReadDate) {
        case let (lhsDate?, rhsDate?) where lhsDate != rhsDate:
            return lhsDate > rhsDate
        case (.some, nil):
            return true
        case (nil, .some):
            return false
        default:
            return seriesOrder(lhs, rhs)
        }
    }

    private static func sameIssue(_ lhs: Comic, _ rhs: Comic) -> Bool {
        lhs.issueSortRank == rhs.issueSortRank
            && lhs.issueSortValue == rhs.issueSortValue
            && (lhs.issueSortSuffix ?? "") == (rhs.issueSortSuffix ?? "")
    }

    /// Leere oder nur aus Leerzeichen bestehende Werte gelten als fehlend;
    /// „Saga “ und „Saga“ landen in derselben Gruppe
    private static func nonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    // MARK: - Abschnitte
    //
    // IDs benannter Abschnitte haben die Form „präfix:wert“, der Abschnitt für
    // fehlende Werte „präfix-none“ – so kollidiert eine Serie namens „none“
    // nicht mit „Ohne Serie“.

    /// Ein Abschnitt pro Serie, Ausgaben numerisch aufsteigend; „Ohne Serie“ am Ende
    private static func seriesSections(_ comics: [Comic]) -> [LibrarySection] {

        let grouped = Dictionary(grouping: comics) { nonEmpty($0.seriesName) ?? "" }

        let names = grouped.keys
            .filter { !$0.isEmpty }
            .sorted { AlphabetIndex.compare($0, $1) == .orderedAscending }

        var sections = names.map { name in
            LibrarySection(
                id: "series:\(name)",
                title: name,
                indexLetter: AlphabetIndex.letter(for: name),
                comics: (grouped[name] ?? []).sorted { seriesOrder($0, $1) }
            )
        }

        if let withoutSeries = grouped[""] {
            sections.append(
                LibrarySection(
                    id: "series-none",
                    title: noSeriesTitle,
                    indexLetter: nil,
                    comics: withoutSeries.sorted { titleOrder($0, $1) }
                )
            )
        }

        return sections
    }

    /// Abschnitte nach einem Schlüssel (Verlag, Jahr); fehlende Werte am Ende
    private static func keyedSections(
        _ comics: [Comic],
        prefix: String,
        key: (Comic) -> String?,
        missing: String,
        indexKey: (String) -> String?,
        keyOrder: (String, String) -> Bool
    ) -> [LibrarySection] {

        let grouped = Dictionary(grouping: comics) { nonEmpty(key($0)) ?? "" }
        let keys = grouped.keys.filter { !$0.isEmpty }.sorted(by: keyOrder)

        var sections = keys.map { value in
            LibrarySection(
                id: "\(prefix):\(value)",
                title: value,
                indexLetter: indexKey(value),
                comics: (grouped[value] ?? []).sorted { seriesOrder($0, $1) }
            )
        }

        if let rest = grouped[""] {
            sections.append(
                LibrarySection(
                    id: "\(prefix)-none",
                    title: missing,
                    indexLetter: nil,
                    comics: rest.sorted { seriesOrder($0, $1) }
                )
            )
        }

        return sections
    }

    /// Feste Reihenfolge: Weiter → Ungelesen → Gelesen; leere Gruppen entfallen
    private static func statusSections(_ comics: [Comic]) -> [LibrarySection] {

        let grouped = Dictionary(grouping: comics, by: \.readingStatus)

        let groups: [(ReadingStatus, String, String, String, (Comic, Comic) -> Bool)] = [
            (.inProgress, "status-inProgress", "Weiter", "book", { recentlyReadOrder($0, $1) }),
            (.unread, "status-unread", "Ungelesen", "circle", { seriesOrder($0, $1) }),
            (.finished, "status-finished", "Gelesen", "checkmark.circle", { seriesOrder($0, $1) })
        ]

        return groups.compactMap { status, id, title, symbol, order in
            guard let members = grouped[status], !members.isEmpty else { return nil }
            return LibrarySection(
                id: id,
                title: title,
                indexLetter: nil,
                systemImage: symbol,
                comics: members.sorted(by: order)
            )
        }
    }

    /// Jahrzehnt eines Jahres für die Sprungleiste: „1987“ → „1980“
    static func decade(_ year: String) -> String? {
        Int(year).map { String($0 / 10 * 10) }
    }

    /// Einträge der Sprungleiste: A–Z bzw. die vorhandenen Jahrzehnte
    /// in der Reihenfolge der Abschnitte (neueste zuerst)
    static func indexEntries(for sections: [LibrarySection], grouping: LibraryGrouping) -> [String] {
        guard grouping == .year else { return AlphabetIndex.allEntries }

        var entries: [String] = []
        for section in sections {
            if let entry = section.indexLetter, !entries.contains(entry) {
                entries.append(entry)
            }
        }
        return entries
    }

    /// Sprungziel je Buchstabe: der erste Abschnitt mit diesem Buchstaben
    static func indexAnchors(for sections: [LibrarySection]) -> [String: String] {
        var anchors: [String: String] = [:]
        for section in sections {
            if let letter = section.indexLetter, anchors[letter] == nil {
                anchors[letter] = section.id
            }
        }
        return anchors
    }
}
