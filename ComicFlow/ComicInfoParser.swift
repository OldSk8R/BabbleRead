//
//  ComicInfoParser.swift
//  BabbleRead
//

import Foundation

/// Metadaten eines Comics aus einer `ComicInfo.xml` (ComicRack-Format).
/// Alle Felder sind optional – Archive enthalten meist nur einen Teil davon.
nonisolated struct ComicMetadata: Codable, Sendable, Equatable {

    var title: String?
    var series: String?
    var number: String?
    var volume: Int?
    var year: Int?
    var month: Int?
    var writer: String?
    var penciller: String?
    var inker: String?
    var colorist: String?
    var letterer: String?
    var publisher: String?
    var genre: String?
    var summary: String?
    var pageCount: Int?
    var languageISO: String?
    var web: String?
    var format: String?
    var characters: String?
    var teams: String?
    var locations: String?

    var isEmpty: Bool {
        self == ComicMetadata()
    }

    /// Kommagetrennte Listenfelder (z. B. Characters) als Einzelwerte
    static func list(_ value: String?) -> [String] {
        (value ?? "")
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }
}

/// Liest eine `ComicInfo.xml` mit Foundations `XMLParser`.
///
/// Robust gegenüber den Varianten, die in der Praxis vorkommen:
/// - beliebige oder fehlende Namespace-Angaben (es zählt nur der lokale Name),
/// - Groß-/Kleinschreibung der Elementnamen,
/// - leere Felder und unbekannte Zusatzfelder,
/// - fehlerhafte Zeichencodierung (zweiter Versuch mit Neukodierung).
/// Bei unlesbarem XML wird `nil` geliefert – der Import läuft trotzdem weiter.
nonisolated enum ComicInfoParser {

    static func parse(_ data: Data) -> ComicMetadata? {

        if let metadata = parseOnce(data) {
            return metadata
        }

        // Zweiter Versuch: Datei ist oft falsch deklariert (z. B. „UTF-8“,
        // tatsächlich aber Latin-1 bzw. Windows-1252)
        for encoding in [String.Encoding.utf8, .windowsCP1252, .isoLatin1] {
            guard let text = String(data: data, encoding: encoding) else { continue }

            // Encoding-Angabe entfernen, damit der Parser UTF-8 annimmt
            let cleaned = text.replacing(/encoding\s*=\s*["'][^"']*["']/, with: "")

            if let metadata = parseOnce(Data(cleaned.utf8)) {
                return metadata
            }
        }

        return nil
    }

    private static func parseOnce(_ data: Data) -> ComicMetadata? {

        let collector = FieldCollector()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.delegate = collector

        guard parser.parse(), collector.foundRoot else {
            return nil
        }

        let metadata = collector.makeMetadata()
        return metadata.isEmpty ? nil : metadata
    }

    /// Sammelt die direkten Kindelemente von `<ComicInfo>`.
    private final class FieldCollector: NSObject, XMLParserDelegate {

        private(set) var foundRoot = false
        private var fields: [String: String] = [:]
        private var depth = 0
        private var currentField: String?
        private var currentText = ""

        func parser(
            _ parser: XMLParser,
            didStartElement elementName: String,
            namespaceURI: String?,
            qualifiedName: String?,
            attributes: [String: String] = [:]
        ) {
            depth += 1
            let name = elementName.lowercased()

            if depth == 1 {
                foundRoot = name == "comicinfo"
            } else if depth == 2, foundRoot {
                currentField = name
                currentText = ""
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if currentField != nil {
                currentText += string
            }
        }

        func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
            if currentField != nil, let text = String(data: CDATABlock, encoding: .utf8) {
                currentText += text
            }
        }

        func parser(
            _ parser: XMLParser,
            didEndElement elementName: String,
            namespaceURI: String?,
            qualifiedName: String?
        ) {
            if depth == 2, let field = currentField {
                let value = currentText.trimmingCharacters(in: .whitespacesAndNewlines)
                if !value.isEmpty, fields[field] == nil {
                    fields[field] = value
                }
                currentField = nil
            }
            depth -= 1
        }

        func makeMetadata() -> ComicMetadata {

            func text(_ key: String) -> String? { fields[key] }

            /// Toleriert „2012“, „ 2012 “, „26.0“ – nicht aber Unsinn wie „-1“ als Jahr
            func integer(_ key: String) -> Int? {
                guard let raw = fields[key]?.replacingOccurrences(of: ",", with: "."),
                      let value = Double(raw), value.isFinite, value >= 0 else {
                    return nil
                }
                return Int(value)
            }

            var metadata = ComicMetadata()
            metadata.title = text("title")
            metadata.series = text("series")
            metadata.number = text("number")
            metadata.volume = integer("volume")
            metadata.year = integer("year").flatMap { $0 > 0 ? $0 : nil }
            metadata.month = integer("month").flatMap { (1...12).contains($0) ? $0 : nil }
            metadata.writer = text("writer")
            metadata.penciller = text("penciller")
            metadata.inker = text("inker")
            metadata.colorist = text("colorist")
            metadata.letterer = text("letterer")
            metadata.publisher = text("publisher")
            metadata.genre = text("genre")
            metadata.summary = text("summary")
            metadata.pageCount = integer("pagecount").flatMap { $0 > 0 ? $0 : nil }
            metadata.languageISO = text("languageiso")
            metadata.web = text("web")
            metadata.format = text("format")
            metadata.characters = text("characters")
            metadata.teams = text("teams")
            metadata.locations = text("locations")
            return metadata
        }
    }
}

/// Ausgabenummer mit numerischer Sortierung.
///
/// Eine reine Textsortierung ergäbe 1, 10, 11, 2. Hier wird die Zahl
/// erkannt (inkl. Dezimalstellen, Brüchen, negativen Nummern) und der Rest
/// als Zusatz behandelt:
///
/// | Eingabe | Rang | Wert | Zusatz |
/// |---|---|---|---|
/// | `26.0` | 0 | 26 | – |
/// | `1A`, `1 Variant` | 0 | 1 | `A`, `Variant` |
/// | `½`, `1/2` | 0 | 0.5 | – |
/// | `Annual 2` | 1 | 2 | `Annual` |
/// | `Special` | 2 | – | `Special` |
///
/// Reguläre Ausgaben (Rang 0) stehen vor Sonderausgaben mit vorangestelltem
/// Text (Rang 1), Nummern ohne Zahl (Rang 2) stehen am Ende.
nonisolated struct IssueNumber: Sendable, Equatable {

    let raw: String
    let rank: Int
    let value: Double?
    let suffix: String

    init(_ raw: String) {
        self.raw = raw.trimmingCharacters(in: .whitespacesAndNewlines)

        // Unicode-Brüche in Dezimalschreibweise umwandeln
        var text = self.raw
        for (fraction, decimal) in ["½": ".5", "¼": ".25", "¾": ".75"] {
            text = text.replacingOccurrences(of: fraction, with: decimal)
        }

        guard let match = text.firstMatch(of: /-?\d*[.,]?\d+(?:\/\d+)?/) else {
            rank = 2
            value = nil
            suffix = self.raw
            return
        }

        let numberText = String(match.output).replacingOccurrences(of: ",", with: ".")
        let parts = numberText.split(separator: "/")

        if parts.count == 2, let numerator = Double(parts[0]), let denominator = Double(parts[1]), denominator != 0 {
            value = numerator / denominator
        } else {
            value = Double(numberText.hasPrefix(".") ? "0" + numberText : numberText)
        }

        let prefix = text[..<match.range.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
        let rest = text[match.range.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)

        rank = prefix.isEmpty ? 0 : 1
        suffix = [prefix, rest].filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// Anzeigeform: „26.0“ → „26“, sonst unverändert
    var display: String {
        if let value, suffix.isEmpty, value == value.rounded(), abs(value) < 1_000_000 {
            return String(Int(value))
        }
        return raw
    }

    /// Sortierreihenfolge innerhalb einer Serie
    static func < (lhs: IssueNumber, rhs: IssueNumber) -> Bool {
        if lhs.rank != rhs.rank { return lhs.rank < rhs.rank }
        if lhs.value != rhs.value {
            return (lhs.value ?? .greatestFiniteMagnitude) < (rhs.value ?? .greatestFiniteMagnitude)
        }
        if lhs.suffix.isEmpty != rhs.suffix.isEmpty { return lhs.suffix.isEmpty }
        return lhs.suffix.localizedStandardCompare(rhs.suffix) == .orderedAscending
    }
}
