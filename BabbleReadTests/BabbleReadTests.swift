//
//  BabbleReadTests.swift
//  BabbleReadTests
//

import Foundation
import SwiftData
import Testing
@testable import BabbleRead

/// Gruppierung und Sortierung der Bibliothek (`LibrarySections`)
@MainActor
struct LibrarySectionsTests {

    /// Hält die Comics in einem Speicher-Container, wie in der App
    private let container: ModelContainer

    init() throws {
        container = try ModelContainer(
            for: Comic.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
    }

    private func comic(
        _ title: String,
        series: String? = nil,
        number: String? = nil,
        year: Int? = nil,
        publisher: String? = nil,
        pages: Int = 20,
        lastReadPage: Int = 0,
        lastReadDate: Date? = nil
    ) -> Comic {
        let comic = Comic(
            id: UUID(),
            title: title,
            originalFileName: "\(title).cbz",
            fileSize: 0,
            pageCount: pages
        )

        if series != nil || number != nil || year != nil || publisher != nil {
            var metadata = ComicMetadata()
            metadata.series = series
            metadata.number = number
            metadata.year = year
            metadata.publisher = publisher
            comic.apply(metadata)
        }

        comic.lastReadPage = lastReadPage
        comic.lastReadDate = lastReadDate
        container.mainContext.insert(comic)
        return comic
    }

    /// Jeder Comic genau einmal – keine Duplikate, keiner verloren
    private func expectComplete(_ sections: [LibrarySection], _ comics: [Comic]) {
        let ids = sections.flatMap(\.comics).map(\.id)
        #expect(ids.count == comics.count)
        #expect(Set(ids) == Set(comics.map(\.id)))
        #expect(Set(sections.map(\.id)).count == sections.count)
    }

    // MARK: - Serie

    @Test func seriesSortsIssuesNumericallyAscending() {
        let comics = ["10", "2", "Annual 1", "1.5", "26", "1", "9"].map { (number: String) in
            comic("saga \(number)", series: "Saga", number: number)
        }

        let sections = LibrarySections.make(comics: comics, grouping: .series, search: "")

        #expect(sections.count == 1)
        #expect(sections[0].comics.map(\.issueNumber) == ["1", "1.5", "2", "9", "10", "26", "Annual 1"])
    }

    @Test func seriesGroupsAlphabeticallyWithNoSeriesLast() {
        let comics = [
            comic("Watchmen"),
            comic("x", series: "Saga", number: "1"),
            comic("Asterix"),
            comic("y", series: "Batman", number: "1")
        ]

        let sections = LibrarySections.make(comics: comics, grouping: .series, search: "")

        #expect(sections.map(\.title) == ["Batman", "Saga", LibrarySections.noSeriesTitle])
        #expect(sections.last?.comics.map(\.title) == ["Asterix", "Watchmen"])
        #expect(sections.first?.indexLetter == "B")
        expectComplete(sections, comics)
    }

    // MARK: - Alphabetische Kategorie („#“)

    @Test(arguments: [
        ("Asterix", "A"),
        ("batman", "B"),
        ("  Saga", "S"),
        ("Élan", "E"),
        ("10 Years To Death", "#"),
        ("1984", "#"),
        ("(Untitled)", "#"),
        ("!Mayday", "#"),
        ("", "#")
    ])
    func alphabetIndexCategorizes(title: String, letter: String) {
        #expect(AlphabetIndex.letter(for: title) == letter)
    }

    @Test func alphabetCompareSortsSymbolsLast() {
        let titles = ["1984", "Batman", "10 Years To Death", "asterix", "2 Guns", "#Hashtag"]
        let sorted = titles.sorted { AlphabetIndex.compare($0, $1) == .orderedAscending }

        #expect(Array(sorted.prefix(2)) == ["asterix", "Batman"])
        #expect(Set(sorted.suffix(4)) == ["1984", "10 Years To Death", "2 Guns", "#Hashtag"])
        // Innerhalb von „#“ numerisch: 2 < 10 < 1984
        let numeric = sorted.filter { $0.first?.isNumber == true }
        #expect(numeric == ["2 Guns", "10 Years To Death", "1984"])
    }

    @Test func seriesWithDigitsSortLastAndAnchorMatches() {
        let comics = [
            comic("a", series: "10 Years To Death", number: "1"),
            comic("b", series: "Asterix", number: "1"),
            comic("c", series: "1984", number: "1"),
            comic("d", series: "Batman", number: "1"),
            comic("Watchmen")
        ]

        let sections = LibrarySections.make(comics: comics, grouping: .series, search: "")

        #expect(sections.map(\.title) == [
            "Asterix", "Batman", "10 Years To Death", "1984", LibrarySections.noSeriesTitle
        ])
        #expect(sections.map(\.indexLetter) == ["A", "B", "#", "#", nil])
        #expect(LibrarySections.indexAnchors(for: sections)["#"] == "series:10 Years To Death")
        expectComplete(sections, comics)
    }

    @Test func noSeriesTitlesSortSymbolsLast() {
        let comics = [comic("1984"), comic("Watchmen"), comic("Asterix")]

        let sections = LibrarySections.make(comics: comics, grouping: .series, search: "")

        #expect(sections.last?.comics.map(\.title) == ["Asterix", "Watchmen", "1984"])
    }

    @Test func publisherWithDigitsSortsLast() {
        let comics = [
            comic("a", publisher: "2000 AD"),
            comic("b", publisher: "Image"),
            comic("c", publisher: "DC"),
            comic("d")
        ]

        let sections = LibrarySections.make(comics: comics, grouping: .publisher, search: "")

        #expect(sections.map(\.title) == ["DC", "Image", "2000 AD", LibrarySections.unknownPublisherTitle])
        #expect(sections.map(\.indexLetter) == ["D", "I", "#", nil])
    }

    @Test func seriesIsDefaultGrouping() {
        #expect(LibraryGrouping.allCases.first == .series)
        #expect(LibraryGrouping.allCases == [.series, .publisher, .year, .readingStatus])
    }

    // MARK: - Verlag und Jahr

    @Test func publisherGroupsWithUnknownLast() {
        let comics = [
            comic("a", series: "Saga", number: "10", publisher: "Image"),
            comic("b", series: "Saga", number: "2", publisher: "Image"),
            comic("c", series: "Batman", number: "1", publisher: "DC"),
            comic("d", series: "Spawn", number: "1", publisher: " "),
            comic("Ohne alles")
        ]

        let sections = LibrarySections.make(comics: comics, grouping: .publisher, search: "")

        #expect(sections.map(\.title) == ["DC", "Image", LibrarySections.unknownPublisherTitle])
        #expect(sections[1].comics.map(\.issueNumber) == ["2", "10"])
        #expect(sections[2].comics.count == 2)
        #expect(sections.map(\.indexLetter) == ["D", "I", nil])
        expectComplete(sections, comics)
    }

    @Test func yearGroupsNewestFirstWithUnknownLast() {
        let comics = [
            comic("a", series: "Saga", number: "2", year: 2012),
            comic("b", series: "Batman", number: "1", year: 1987),
            comic("c", series: "Saga", number: "1", year: 2012),
            comic("d", series: "Saga", number: "30", year: 2015),
            comic("Ohne Jahr")
        ]

        let sections = LibrarySections.make(comics: comics, grouping: .year, search: "")

        #expect(sections.map(\.title) == ["2015", "2012", "1987", LibrarySections.unknownYearTitle])
        #expect(sections[1].comics.map(\.issueNumber) == ["1", "2"])
        #expect(sections.map(\.indexLetter) == ["2010", "2010", "1980", nil])
        #expect(LibrarySections.indexEntries(for: sections, grouping: .year) == ["2010", "1980"])
        expectComplete(sections, comics)
    }

    // MARK: - Lesestatus

    @Test func readingStatusIsDerivedFromLastReadPage() {
        #expect(comic("a", pages: 20, lastReadPage: 0).readingStatus == .unread)
        #expect(comic("b", pages: 20, lastReadPage: 5).readingStatus == .inProgress)
        #expect(comic("c", pages: 20, lastReadPage: 19).readingStatus == .finished)
    }

    @Test func readingStatusSectionsInFixedOrder() {
        let now = Date.now
        let comics = [
            comic("Gelesen", pages: 10, lastReadPage: 9, lastReadDate: now),
            comic("Ungelesen B", series: "B", number: "1"),
            comic("Ungelesen A", series: "A", number: "1"),
            comic("Alt angelesen", pages: 10, lastReadPage: 3),
            comic("Früher", pages: 10, lastReadPage: 2, lastReadDate: now.addingTimeInterval(-3600)),
            comic("Gerade", pages: 10, lastReadPage: 4, lastReadDate: now)
        ]

        let sections = LibrarySections.make(comics: comics, grouping: .readingStatus, search: "")

        #expect(sections.map(\.title) == ["Weiter", "Ungelesen", "Gelesen"])
        #expect(sections[0].comics.map(\.title) == ["Gerade", "Früher", "Alt angelesen"])
        // Mit Serie + Nummer bildet `apply(_:)` den Titel „Serie #Nr“
        #expect(sections[1].comics.map(\.title) == ["A #1", "B #1"])
        #expect(sections.allSatisfy { $0.systemImage != nil })
        expectComplete(sections, comics)
    }

    @Test func emptyStatusGroupsAreOmitted() {
        let comics = [comic("a"), comic("b")]

        let sections = LibrarySections.make(comics: comics, grouping: .readingStatus, search: "")

        #expect(sections.map(\.title) == ["Ungelesen"])
    }

    // MARK: - Integrität

    @Test(arguments: LibraryGrouping.allCases)
    func everyComicAppearsExactlyOnce(grouping: LibraryGrouping) {
        let comics = [
            comic("a", series: "Saga", number: "1", year: 2012, publisher: "Image", lastReadPage: 5),
            comic("b", series: "Saga", number: "1", year: 2012, publisher: "Image"),
            comic("c", lastReadPage: 19),
            comic("d", series: "Batman", publisher: "DC"),
            comic("e", year: 2000)
        ]

        let sections = LibrarySections.make(comics: comics, grouping: grouping, search: "")

        expectComplete(sections, comics)
    }

    @Test(arguments: LibraryGrouping.allCases)
    func groupingDoesNotModifyComics(grouping: LibraryGrouping) {
        let comics = [
            comic("a", series: "Saga", number: "3", year: 2012, publisher: "Image", lastReadPage: 5),
            comic("b", lastReadPage: 19, lastReadDate: .now)
        ]
        let before = comics.map { comic -> [String?] in [comic.title, comic.seriesName, comic.issueNumber, comic.publisher, "\(comic.lastReadPage)", comic.lastReadDate?.description] }

        _ = LibrarySections.make(comics: comics, grouping: grouping, search: "")

        let after = comics.map { comic -> [String?] in [comic.title, comic.seriesName, comic.issueNumber, comic.publisher, "\(comic.lastReadPage)", comic.lastReadDate?.description] }
        #expect(before == after)
    }

    @Test func searchFiltersBeforeGrouping() {
        let comics = [
            comic("a", series: "Saga", number: "1"),
            comic("b", series: "Batman", number: "1")
        ]

        let sections = LibrarySections.make(comics: comics, grouping: .series, search: "sag")

        #expect(sections.map(\.title) == ["Saga"])
    }
}

/// Auswahl und Löschen in der Mediathek (`LibrarySelection`, `LibraryDeleter`)
@MainActor
struct LibraryDeletionTests {

    private let container: ModelContainer

    init() throws {
        container = try ModelContainer(
            for: Comic.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
    }

    private var context: ModelContext { container.mainContext }

    /// Comic mit Serie und einem (leeren) Ordner in der Bibliotheksablage
    private func comic(_ title: String, series: String) throws -> Comic {
        let comic = Comic(id: UUID(), title: title, originalFileName: "\(title).cbz", fileSize: 0, pageCount: 10)
        var metadata = ComicMetadata()
        metadata.series = series
        comic.apply(metadata)
        context.insert(comic)

        try FileManager.default.createDirectory(
            at: ComicStorage.pagesFolderURL(for: comic.id),
            withIntermediateDirectories: true
        )
        return comic
    }

    private func folderExists(_ id: UUID) -> Bool {
        FileManager.default.fileExists(atPath: ComicStorage.folderURL(for: id).path)
    }

    private func cleanUp(_ comics: [Comic]) {
        for comic in comics {
            try? ComicStorage.removeFiles(for: comic.id)
        }
    }

    // MARK: - Auswahl

    @Test func groupSelectionHasThreeStates() throws {
        let comics = [try comic("Saga 1", series: "Saga"), try comic("Saga 2", series: "Saga")]
        defer { cleanUp(comics) }
        let section = try #require(LibrarySections.make(comics: comics, grouping: .series, search: "").first)

        var selection = LibrarySelection()
        #expect(selection.state(of: section) == .none)

        selection.toggle(section)
        #expect(selection.state(of: section) == .all)
        #expect(selection.count == 2)

        // Einzelnen Comic abwählen → Gruppe nur noch teilweise ausgewählt
        selection.toggle(comics[0])
        #expect(selection.state(of: section) == .partial)

        // Teilweise → vollständig → keine
        selection.toggle(section)
        #expect(selection.state(of: section) == .all)
        selection.toggle(section)
        #expect(selection.state(of: section) == .none)
        #expect(selection.isEmpty)
    }

    @Test func selectionKeepsOnlyVisibleComics() throws {
        let comics = [try comic("Saga 1", series: "Saga"), try comic("Batman 1", series: "Batman")]
        defer { cleanUp(comics) }

        var selection = LibrarySelection()
        selection.selectAll(in: LibrarySections.make(comics: comics, grouping: .series, search: ""))
        #expect(selection.count == 2)

        selection.keepOnly(LibrarySections.make(comics: comics, grouping: .series, search: "saga"))
        #expect(selection.ids == [comics[0].id])
    }

    // MARK: - Löschen

    @Test func deletesOnlySelectedComicsAndTheirFiles() throws {
        let saga1 = try comic("Saga 1", series: "Saga")
        let saga2 = try comic("Saga 2", series: "Saga")
        let batman = try comic("Batman 1", series: "Batman")
        defer { cleanUp([saga1, saga2, batman]) }
        try context.save()

        let result = try LibraryDeleter.delete([saga1.id], context: context)

        #expect(result.deletedCount == 1)
        #expect(result.failedFileRemovals.isEmpty)
        let remaining = try context.fetch(FetchDescriptor<Comic>())
        #expect(Set(remaining.map(\.id)) == [saga2.id, batman.id])
        #expect(!folderExists(saga1.id))
        #expect(folderExists(saga2.id))
        #expect(folderExists(batman.id))
    }

    @Test func deletingGroupRemovesOnlyThatGroup() throws {
        let comics = [
            try comic("Saga 1", series: "Saga"),
            try comic("Saga 2", series: "Saga"),
            try comic("Batman 1", series: "Batman")
        ]
        defer { cleanUp(comics) }
        try context.save()

        let sections = LibrarySections.make(comics: comics, grouping: .series, search: "")
        let saga = try #require(sections.first { $0.title == "Saga" })
        var selection = LibrarySelection()
        selection.toggle(saga)

        let result = try LibraryDeleter.delete(selection.ids, context: context)
        #expect(result.deletedCount == 2)

        let remaining = try context.fetch(FetchDescriptor<Comic>())
        let after = LibrarySections.make(comics: remaining, grouping: .series, search: "")
        #expect(after.map(\.title) == ["Batman"])
        #expect(after.first?.comics.map(\.id) == [comics[2].id])
        #expect(folderExists(comics[2].id))
    }

    @Test func emptySelectionDeletesNothing() throws {
        let saga = try comic("Saga 1", series: "Saga")
        defer { cleanUp([saga]) }
        try context.save()

        let result = try LibraryDeleter.delete([], context: context)

        #expect(result.deletedCount == 0)
        #expect(try context.fetchCount(FetchDescriptor<Comic>()) == 1)
        #expect(folderExists(saga.id))
    }

    @Test func removesOnlyOrphanedComicFolders() throws {
        let kept = try comic("Saga 1", series: "Saga")
        let orphanID = UUID()
        let otherFolder = ComicStorage.libraryRoot.appending(path: "kein-comic-\(UUID().uuidString)", directoryHint: .isDirectory)
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: ComicStorage.folderURL(for: orphanID), withIntermediateDirectories: true)
        try fileManager.createDirectory(at: otherFolder, withIntermediateDirectories: true)
        defer {
            cleanUp([kept])
            try? fileManager.removeItem(at: ComicStorage.folderURL(for: orphanID))
            try? fileManager.removeItem(at: otherFolder)
        }

        // Ordner der echten App-Mediathek im Test-Host nicht anfassen
        let existing = (try? fileManager.contentsOfDirectory(at: ComicStorage.libraryRoot, includingPropertiesForKeys: nil))?
            .compactMap { UUID(uuidString: $0.lastPathComponent) }
            .filter { $0 != orphanID } ?? []

        ComicStorage.removeOrphanedFolders(keeping: Set(existing).union([kept.id]))

        #expect(!folderExists(orphanID))
        #expect(folderExists(kept.id))
        #expect(fileManager.fileExists(atPath: otherFolder.path))
    }
}

// MARK: - Metadaten

/// `ComicInfo.xml`-Auswertung und Ausgabenummern
struct ComicInfoParserTests {

    private func metadata(_ fields: String) -> ComicMetadata? {
        ComicInfoParser.parse(Data("<ComicInfo>\(fields)</ComicInfo>".utf8))
    }

    @Test func parsesBasicFields() {
        let result = metadata("<Series>Saga</Series><Number>26.0</Number><Year>2012</Year>")
        #expect(result?.series == "Saga")
        #expect(result?.number == "26.0")
        #expect(result?.year == 2012)
    }

    /// Früher Absturz bei `Int(Double)` außerhalb des Wertebereichs
    @Test func hugeNumbersAreIgnoredInsteadOfCrashing() {
        let result = metadata("<Series>X</Series><Year>1e300</Year><PageCount>99999999999999999999</PageCount>")
        #expect(result?.year == nil)
        #expect(result?.pageCount == nil)
    }

    @Test func rejectsNegativeYear() {
        #expect(metadata("<Series>X</Series><Year>-1</Year>")?.year == nil)
    }

    @Test(arguments: [
        ("26.0", 0, 26.0, ""),
        ("1A", 0, 1.0, "A"),
        ("½", 0, 0.5, ""),
        ("Annual 2", 1, 2.0, "Annual")
    ])
    func issueNumbers(raw: String, rank: Int, value: Double, suffix: String) {
        let issue = IssueNumber(raw)
        #expect(issue.rank == rank)
        #expect(issue.value == value)
        #expect(issue.suffix == suffix)
    }

    @Test func issueWithoutNumberRanksLast() {
        let issue = IssueNumber("Special")
        #expect(issue.rank == 2)
        #expect(issue.value == nil)
        #expect(IssueNumber.missingRank > issue.rank)
    }
}

// MARK: - Comic-Modell

@MainActor
struct ComicModelTests {

    private let container: ModelContainer

    init() throws {
        container = try ModelContainer(
            for: Comic.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
    }

    private func comic(pages: Int, series: String? = nil, number: String? = nil) -> Comic {
        let comic = Comic(id: UUID(), title: "Heft", originalFileName: "Heft.cbz", fileSize: 0, pageCount: pages)
        if series != nil || number != nil {
            var metadata = ComicMetadata()
            metadata.series = series
            metadata.number = number
            comic.apply(metadata)
        }
        container.mainContext.insert(comic)
        return comic
    }

    @Test func singlePageComicIsFinishedOnceOpened() {
        let single = comic(pages: 1)
        #expect(single.readingStatus == .unread)
        single.lastReadDate = .now
        #expect(single.readingStatus == .finished)
    }

    @Test func issueFormattingMatchesTitle() {
        let regular = comic(pages: 10, series: "Saga", number: "26")
        #expect(regular.title == "Saga #26")
        #expect(regular.formattedIssue == "#26")

        let annual = comic(pages: 10, series: "Saga", number: "Annual 1")
        #expect(annual.title == "Saga Annual 1")
        #expect(annual.formattedIssue == "Annual 1")
    }

    @Test func blankFileTitleFallsBack() {
        #expect(Comic.displayTitle(metadata: nil, issue: nil, fileTitle: "   ") == "Ohne Titel")
        #expect(Comic.displayTitle(metadata: nil, issue: nil, fileTitle: " Heft ") == "Heft")
    }

    /// Eine Serie namens „none“ darf nicht mit „Ohne Serie“ kollidieren
    @Test func sectionIDsAreUnique() {
        let comics = [
            comic(pages: 10, series: "none", number: "1"),
            comic(pages: 10)
        ]
        let sections = LibrarySections.make(comics: comics, grouping: .series, search: "")
        #expect(sections.count == 2)
        #expect(Set(sections.map(\.id)).count == 2)
    }
}

// MARK: - OPDS

struct OPDSTests {

    private let base = URL(string: "https://example.com/opds")!

    @Test func parsesCDATATitles() throws {
        let xml = """
        <feed xmlns="http://www.w3.org/2005/Atom">
          <title><![CDATA[Mein Katalog]]></title>
          <entry>
            <id>1</id>
            <title><![CDATA[Saga & Co]]></title>
            <link rel="http://opds-spec.org/acquisition" href="/get/1.cbz" type="application/vnd.comicbook+zip"/>
          </entry>
        </feed>
        """
        let feed = try OPDS1AtomParser().parse(Data(xml.utf8), baseURL: base)
        #expect(feed.title == "Mein Katalog")
        #expect(feed.entries.first?.title == "Saga & Co")
    }

    private func redirected(from original: String, to target: String) -> URLRequest {
        var request = URLRequest(url: URL(string: target)!)
        request.setValue("Basic abc", forHTTPHeaderField: "Authorization")
        return RedirectGuard.sanitized(request, originalURL: URL(string: original))
    }

    @Test func keepsCredentialsOnSameHost() {
        let request = redirected(from: "https://example.com/opds", to: "https://example.com/other")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Basic abc")
    }

    @Test func dropsCredentialsOnOtherHost() {
        let request = redirected(from: "https://example.com/opds", to: "https://cdn.example.net/file.cbz")
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
    }

    @Test func dropsCredentialsOnHTTPSDowngrade() {
        let request = redirected(from: "https://example.com/opds", to: "http://example.com/file.cbz")
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
    }
}
