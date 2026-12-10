//
//  LibrarySelection.swift
//  BabbleRead
//

import Foundation

/// Auswahlzustand eines Abschnitts (Serie, Verlag, Jahr, Lesestatus)
enum GroupSelectionState {
    case none
    case partial
    case all
}

/// Auswahl im Auswahlmodus der Mediathek.
///
/// Gespeichert werden nur die IDs der ausgewählten Comics. Der Zustand eines
/// Abschnitts wird daraus jedes Mal abgeleitet – wird ein einzelner Comic
/// abgewählt, ist sein Abschnitt dadurch automatisch „teilweise“ ausgewählt.
struct LibrarySelection: Equatable {

    private(set) var ids: Set<UUID> = []

    var count: Int { ids.count }
    var isEmpty: Bool { ids.isEmpty }

    func contains(_ comic: Comic) -> Bool {
        ids.contains(comic.id)
    }

    mutating func toggle(_ comic: Comic) {
        if ids.remove(comic.id) == nil {
            ids.insert(comic.id)
        }
    }

    func state(of section: LibrarySection) -> GroupSelectionState {
        let selected = section.comics.count { ids.contains($0.id) }

        if selected == 0 { return .none }
        return selected == section.comics.count ? .all : .partial
    }

    /// Vollständig ausgewählt → alle abwählen, sonst alle auswählen
    mutating func toggle(_ section: LibrarySection) {
        let sectionIDs = section.comics.map(\.id)

        if state(of: section) == .all {
            ids.subtract(sectionIDs)
        } else {
            ids.formUnion(sectionIDs)
        }
    }

    func allSelected(in sections: [LibrarySection]) -> Bool {
        !sections.isEmpty && sections.allSatisfy { state(of: $0) == .all }
    }

    mutating func selectAll(in sections: [LibrarySection]) {
        for section in sections {
            ids.formUnion(section.comics.map(\.id))
        }
    }

    mutating func removeAll() {
        ids.removeAll()
    }

    /// Beschränkt die Auswahl auf die sichtbaren Comics – nach Suche,
    /// Gruppenwechsel oder Löschen. Gelöscht wird so nur, was zu sehen ist.
    mutating func keepOnly(_ sections: [LibrarySection]) {
        guard !ids.isEmpty else { return }

        let visible = Set(sections.lazy.flatMap(\.comics).map(\.id))
        ids.formIntersection(visible)
    }
}
