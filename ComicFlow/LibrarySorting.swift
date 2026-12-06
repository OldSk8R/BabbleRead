//
//  LibrarySorting.swift
//  ComicFlow
//

import Foundation

/// Sortierungen der Bibliothek
enum LibrarySortOrder: String, CaseIterable, Identifiable {
    case title
    case series
    case issueAscending
    case issueDescending
    case year
    case publisher
    case recentlyAdded

    var id: String { rawValue }

    var label: String {
        switch self {
        case .title: "Titel"
        case .series: "Serie"
        case .issueAscending: "Ausgabe aufsteigend"
        case .issueDescending: "Ausgabe absteigend"
        case .year: "Erscheinungsjahr"
        case .publisher: "Verlag"
        case .recentlyAdded: "Zuletzt hinzugefügt"
        }
    }

    /// Bei diesen Sortierungen sind die Abschnitte Buchstaben – die
    /// alphabetische Sprungleiste ist dann sinnvoll
    var usesLetterSections: Bool {
        switch self {
        case .title, .series, .issueAscending, .issueDescending: true
        case .year, .publisher, .recentlyAdded: false
        }
    }
}

/// Ein Abschnitt der Bibliothek (Buchstabe, Serie, Jahr …)
struct LibrarySection: Identifiable {
    let id: String
    let title: String
    /// Buchstabe für die Sprungleiste (nur bei alphabetischen Abschnitten)
    let indexLetter: String?
    let comics: [Comic]
}

/// Bildet die Abschnitte der Bibliothek aus Suche, Sortierung und Gruppierung.
///
/// Rein funktional und unabhängig von der Darstellung – so wird die
/// Berechnung einmal pro Änderung ausgeführt (nicht pro Kachel) und lässt sich
/// testen. Gesucht und sortiert wird über die beim Import vorberechneten
/// Felder (`searchText`, `issueSortValue` …), das bleibt auch bei tausenden
/// Comics schnell.
enum LibrarySections {

    static let noSeriesTitle = "Ohne Serie"

    static func make(
        comics: [Comic],
        sort: LibrarySortOrder,
        groupedBySeries: Bool,
        search: String
    ) -> [LibrarySection] {

        let matching = filter(comics, search: search)

        if groupedBySeries {
            return seriesSections(matching, descending: sort == .issueDescending)
        }

        switch sort {
        case .title:
            return letterSections(
                matching.sorted { titleOrder($0, $1) },
                letter: { $0.indexLetter }
            )

        case .series, .issueAscending, .issueDescending:
            let descending = sort == .issueDescending
            return letterSections(
                matching.sorted { seriesOrder($0, $1, descending: descending) },
                letter: { AlphabetIndex.letter(for: seriesKey($0)) }
            )

        case .year:
            return keyedSections(
                matching,
                key: { $0.publicationYear.map(String.init) },
                missing: "Ohne Jahr",
                keyOrder: { $0 > $1 }
            )

        case .publisher:
            return keyedSections(
                matching,
                key: { $0.publisher },
                missing: "Ohne Verlag",
                keyOrder: { $0.localizedStandardCompare($1) == .orderedAscending }
            )

        case .recentlyAdded:
            let sorted = matching.sorted { $0.importDate > $1.importDate }
            return sorted.isEmpty ? [] : [
                LibrarySection(id: "recent", title: "Zuletzt hinzugefügt", indexLetter: nil, comics: sorted)
            ]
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
        lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
    }

    /// Comics ohne Serie werden wie eine eigene „Serie“ ihres Titels behandelt
    static func seriesKey(_ comic: Comic) -> String {
        comic.seriesName ?? comic.title
    }

    /// Serie A–Z, darin numerisch nach Ausgabe, bei Gleichstand nach Titel
    static func seriesOrder(_ lhs: Comic, _ rhs: Comic, descending: Bool = false) -> Bool {

        let series = seriesKey(lhs).localizedStandardCompare(seriesKey(rhs))
        if series != .orderedSame {
            return series == .orderedAscending
        }

        if !sameIssue(lhs, rhs) {
            return descending ? issueOrder(rhs, lhs) : issueOrder(lhs, rhs)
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

    private static func sameIssue(_ lhs: Comic, _ rhs: Comic) -> Bool {
        lhs.issueSortRank == rhs.issueSortRank
            && lhs.issueSortValue == rhs.issueSortValue
            && (lhs.issueSortSuffix ?? "") == (rhs.issueSortSuffix ?? "")
    }

    // MARK: - Abschnitte

    /// A–Z, „#“ am Ende; Reihenfolge innerhalb bleibt wie sortiert
    private static func letterSections(
        _ sorted: [Comic],
        letter: (Comic) -> String
    ) -> [LibrarySection] {

        let grouped = Dictionary(grouping: sorted, by: letter)

        return AlphabetIndex.allEntries.compactMap { entry in
            grouped[entry].map {
                LibrarySection(id: "letter-\(entry)", title: entry, indexLetter: entry, comics: $0)
            }
        }
    }

    /// Ein Abschnitt pro Serie, Ausgaben numerisch; „Ohne Serie“ am Ende
    private static func seriesSections(_ comics: [Comic], descending: Bool) -> [LibrarySection] {

        let grouped = Dictionary(grouping: comics) { $0.seriesName ?? "" }

        let names = grouped.keys
            .filter { !$0.isEmpty }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }

        var sections = names.map { name in
            LibrarySection(
                id: "series-\(name)",
                title: name,
                indexLetter: AlphabetIndex.letter(for: name),
                comics: (grouped[name] ?? []).sorted { seriesOrder($0, $1, descending: descending) }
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

    /// Abschnitte nach einem Schlüssel (Jahr, Verlag); fehlende Werte am Ende
    private static func keyedSections(
        _ comics: [Comic],
        key: (Comic) -> String?,
        missing: String,
        keyOrder: (String, String) -> Bool
    ) -> [LibrarySection] {

        let grouped = Dictionary(grouping: comics) { key($0) ?? "" }
        let keys = grouped.keys.filter { !$0.isEmpty }.sorted(by: keyOrder)

        var sections = keys.map { value in
            LibrarySection(
                id: "key-\(value)",
                title: value,
                indexLetter: nil,
                comics: (grouped[value] ?? []).sorted { seriesOrder($0, $1) }
            )
        }

        if let rest = grouped[""] {
            sections.append(
                LibrarySection(id: "key-none", title: missing, indexLetter: nil, comics: rest.sorted { seriesOrder($0, $1) })
            )
        }

        return sections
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
