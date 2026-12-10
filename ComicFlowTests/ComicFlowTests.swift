//
//  ComicFlowTests.swift
//  ComicFlowTests
//

import Foundation
import SwiftData
import Testing
@testable import ComicFlow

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
        let comics = ["10", "2", "Annual 1", "1.5", "26", "1", "9"].map {
            comic("saga \($0)", series: "Saga", number: $0)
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
        #expect(sections[1].comics.map(\.title) == ["Ungelesen A", "Ungelesen B"])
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
        let before = comics.map { [$0.title, $0.seriesName, $0.issueNumber, $0.publisher, "\($0.lastReadPage)", $0.lastReadDate?.description] }

        _ = LibrarySections.make(comics: comics, grouping: grouping, search: "")

        let after = comics.map { [$0.title, $0.seriesName, $0.issueNumber, $0.publisher, "\($0.lastReadPage)", $0.lastReadDate?.description] }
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
