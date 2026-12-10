//
//  OPDSFeedParser.swift
//  BabbleRead
//

import Foundation

// MARK: - Modelle

/// Ein Download-Angebot eines Katalogeintrags (z. B. CBZ)
nonisolated struct OPDSAcquisition: Sendable, Hashable {
    let url: URL
    let type: String?
    let title: String?
    /// Dateigröße laut Katalog (Bytes)
    let length: Int64?

    /// BabbleRead importiert ZIP-basierte Comic-Archive (CBZ)
    var isImportable: Bool {
        let type = (type ?? "").lowercased()
        let pathExtension = url.pathExtension.lowercased()
        return type.contains("cbz") || type.contains("application/zip")
            || ["cbz", "zip"].contains(pathExtension)
            || url.path().lowercased().contains("/cbz")
    }

    /// Lesbarer Formatname („CBZ“, „EPUB“ …)
    var formatName: String {
        if let title, !title.isEmpty { return title.uppercased() }
        let type = (type ?? "").lowercased()
        if type.contains("cbz") { return "CBZ" }
        if type.contains("cbr") || type.contains("rar") { return "CBR" }
        if type.contains("epub") { return "EPUB" }
        if type.contains("pdf") { return "PDF" }
        return url.pathExtension.isEmpty ? (type.isEmpty ? "Datei" : type) : url.pathExtension.uppercased()
    }
}

/// Ein Eintrag eines OPDS-Feeds – entweder Navigation (Unterkatalog)
/// oder ein Comic mit Download-Angeboten.
nonisolated struct OPDSEntry: Identifiable, Sendable, Hashable {
    let id: String
    let title: String
    let authors: [String]
    let summary: String?
    let language: String?
    let publisher: String?
    let year: Int?
    let series: String?
    let seriesIndex: String?
    let categories: [String]
    let navigationURL: URL?
    let acquisitions: [OPDSAcquisition]
    let coverURL: URL?
    let thumbnailURL: URL?

    var isNavigation: Bool {
        acquisitions.isEmpty && navigationURL != nil
    }

    /// Bevorzugtes, von BabbleRead importierbares Download-Angebot
    var importableAcquisition: OPDSAcquisition? {
        acquisitions.first(where: \.isImportable)
    }
}

/// Ein geladener OPDS-Feed (eine Katalogseite)
nonisolated struct OPDSFeed: Sendable {
    let url: URL
    let title: String
    let entries: [OPDSEntry]
    let nextURL: URL?
    let upURL: URL?
    let startURL: URL?
    /// Suchvorlage mit `{searchTerms}` (relativ zu `url`)
    let searchTemplate: String?
    /// OpenSearch-Beschreibung, falls keine direkte Vorlage angegeben ist
    let openSearchURL: URL?

    /// Enthält mindestens einen Eintrag mit Download-Angebot
    var isAcquisitionFeed: Bool {
        entries.contains { !$0.acquisitions.isEmpty }
    }

    var supportsSearch: Bool {
        searchTemplate != nil || openSearchURL != nil
    }
}

// MARK: - Parser

/// Erkennt das Format einer Katalogantwort. Erweiterungspunkt für
/// OPDS 2.0 (JSON) – der Testserver (Calibre-Web) liefert nur OPDS 1.x.
nonisolated protocol OPDSFeedParsing {
    func parse(_ data: Data, baseURL: URL) throws -> OPDSFeed
}

/// OPDS 1.x (Atom/XML) mit Foundation `XMLParser`.
///
/// Namespace-tolerant; alle Links werden gegen die Feed-URL aufgelöst –
/// es werden keine Server-Pfade angenommen. Calibre-Web-Besonderheiten
/// (Serie nur als Text „SERIES: Name [n]“, Platzhalter-Datum „101-01-01“)
/// werden berücksichtigt.
nonisolated struct OPDS1AtomParser: OPDSFeedParsing {

    func parse(_ data: Data, baseURL: URL) throws -> OPDSFeed {
        let delegate = AtomDelegate(baseURL: baseURL)
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.delegate = delegate

        guard parser.parse(), delegate.isFeed else {
            throw OPDSError.notOPDS
        }

        return delegate.makeFeed()
    }

    // MARK: - XML-Verarbeitung

    private final class AtomDelegate: NSObject, XMLParserDelegate {

        private let baseURL: URL
        private(set) var isFeed = false

        private var path: [String] = []
        private var text = ""

        // Feed-Ebene
        private var feedTitle: String?
        private var feedLinks: [[String: String]] = []

        // Aktueller Eintrag
        private var entry: EntryBuilder?
        private var entries: [OPDSEntry] = []

        init(baseURL: URL) {
            self.baseURL = baseURL
        }

        private struct EntryBuilder {
            var id: String?
            var title: String?
            var authors: [String] = []
            var content = ""
            var summary: String?
            var language: String?
            var publisher: String?
            var dateText: String?
            var categories: [String] = []
            var links: [[String: String]] = []
        }

        func parser(
            _ parser: XMLParser,
            didStartElement elementName: String,
            namespaceURI: String?,
            qualifiedName: String?,
            attributes: [String: String] = [:]
        ) {
            let name = elementName.lowercased()

            if path.isEmpty {
                isFeed = name == "feed"
            }

            path.append(name)
            text = ""

            switch name {
            case "entry" where path.count == 2:
                entry = EntryBuilder()
            case "link":
                if entry != nil {
                    entry?.links.append(attributes)
                } else if path.count == 2 {
                    feedLinks.append(attributes)
                }
            case "category":
                if let label = attributes["label"] ?? attributes["term"], !label.isEmpty {
                    entry?.categories.append(label)
                }
            case "br" where path.contains("content"):
                entry?.content += "\n"
            default:
                break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            text += string
            if path.contains("content") {
                entry?.content += string
            }
        }

        /// Manche Server liefern Titel oder Beschreibungen als CDATA-Block
        func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
            guard let string = String(data: CDATABlock, encoding: .utf8) else { return }
            self.parser(parser, foundCharacters: string)
        }

        func parser(
            _ parser: XMLParser,
            didEndElement elementName: String,
            namespaceURI: String?,
            qualifiedName: String?
        ) {
            let name = elementName.lowercased()
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            let parent = path.dropLast().last

            if entry != nil {
                switch name {
                case "title" where parent == "entry": entry?.title = value
                case "id" where parent == "entry": entry?.id = value
                case "name" where parent == "author": if !value.isEmpty { entry?.authors.append(value) }
                case "summary" where parent == "entry": entry?.summary = value
                case "language": entry?.language = value
                case "publisher": entry?.publisher = value
                case "issued", "published": if entry?.dateText == nil { entry?.dateText = value }
                case "entry":
                    if let built = entry.flatMap(makeEntry) {
                        entries.append(built)
                    }
                    entry = nil
                default: break
                }
            } else if name == "title", path.count == 2 {
                feedTitle = value
            }

            path.removeLast()
            text = ""
        }

        // MARK: Zusammenbauen

        private func resolve(_ href: String?) -> URL? {
            guard let href, !href.isEmpty else { return nil }
            let encoded = href.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed.union(["%", "#", "?"])) ?? href
            return (URL(string: href, relativeTo: baseURL) ?? URL(string: encoded, relativeTo: baseURL))?.absoluteURL
        }

        private func makeEntry(_ builder: EntryBuilder) -> OPDSEntry? {

            var navigationURL: URL?
            var acquisitions: [OPDSAcquisition] = []
            var cover: URL?
            var thumbnail: URL?

            for link in builder.links {
                let rel = link["rel"] ?? ""
                let type = (link["type"] ?? "").lowercased()

                if rel.hasPrefix("http://opds-spec.org/acquisition"), let url = resolve(link["href"]) {
                    acquisitions.append(OPDSAcquisition(
                        url: url,
                        type: link["type"],
                        title: link["title"],
                        length: link["length"].flatMap { Int64($0) }
                    ))
                } else if rel == "http://opds-spec.org/image/thumbnail" || rel == "http://opds-spec.org/thumbnail" {
                    thumbnail = resolve(link["href"])
                } else if rel == "http://opds-spec.org/image" || rel == "http://opds-spec.org/cover" {
                    cover = resolve(link["href"])
                } else if type.contains("atom+xml") || type.contains("opds-catalog"),
                          navigationURL == nil,
                          rel != "alternate" {
                    navigationURL = resolve(link["href"])
                }
            }

            let content = builder.content.trimmingCharacters(in: .whitespacesAndNewlines)
            let series = Self.seriesInfo(in: content)

            // Beschreibung ohne die Calibre-Serienzeile
            let description = (builder.summary ?? content)
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty && !$0.uppercased().hasPrefix("SERIES:") }
                .joined(separator: "\n")

            let title = builder.title ?? "Ohne Titel"

            return OPDSEntry(
                id: builder.id ?? navigationURL?.absoluteString ?? title,
                title: title,
                authors: builder.authors,
                summary: description.isEmpty ? nil : description,
                language: builder.language,
                publisher: builder.publisher,
                year: Self.year(from: builder.dateText),
                series: series?.name,
                seriesIndex: series?.index,
                categories: builder.categories,
                navigationURL: navigationURL,
                acquisitions: acquisitions,
                coverURL: cover ?? thumbnail,
                thumbnailURL: thumbnail ?? cover
            )
        }

        func makeFeed() -> OPDSFeed {

            func link(_ rel: String) -> URL? {
                feedLinks.first { $0["rel"] == rel }.flatMap { resolve($0["href"]) }
            }

            let searchLinks = feedLinks.filter { $0["rel"] == "search" }
            let template = searchLinks.first {
                ($0["type"] ?? "").contains("atom") && ($0["href"] ?? "").contains("{searchTerms}")
            }?["href"]
            let openSearch = searchLinks.first {
                ($0["type"] ?? "").contains("opensearchdescription")
            }.flatMap { resolve($0["href"]) }

            return OPDSFeed(
                url: baseURL,
                title: feedTitle ?? "Katalog",
                entries: entries,
                nextURL: link("next"),
                upURL: link("up"),
                startURL: link("start"),
                searchTemplate: template,
                openSearchURL: openSearch
            )
        }

        /// „SERIES: Saga [1]“ → („Saga“, „1“)
        static func seriesInfo(in text: String) -> (name: String, index: String?)? {
            guard let match = text.firstMatch(of: /SERIES:\s*(.+?)\s*(?:\[([^\]]+)\])?\s*$/.anchorsMatchLineEndings()) else {
                return nil
            }
            let name = String(match.output.1).trimmingCharacters(in: .whitespaces)
            return name.isEmpty ? nil : (name, match.output.2.map(String.init))
        }

        /// Nur plausible Jahre – Calibre-Web liefert ohne Datum „101-01-01“
        static func year(from text: String?) -> Int? {
            guard let text, let match = text.firstMatch(of: /^(\d{4})/),
                  let year = Int(match.output.1), year >= 1800, year <= 2200 else {
                return nil
            }
            return year
        }
    }
}

/// Liest aus einer OpenSearch-Beschreibung die Suchvorlage für Atom-Feeds.
nonisolated enum OpenSearchParser {

    static func atomTemplate(in data: Data) -> String? {
        final class Delegate: NSObject, XMLParserDelegate {
            var template: String?
            var fallback: String?

            func parser(
                _ parser: XMLParser,
                didStartElement elementName: String,
                namespaceURI: String?,
                qualifiedName: String?,
                attributes: [String: String] = [:]
            ) {
                guard elementName.lowercased() == "url", let value = attributes["template"] else { return }
                if (attributes["type"] ?? "").contains("atom") {
                    template = template ?? value
                } else {
                    fallback = fallback ?? value
                }
            }
        }

        let delegate = Delegate()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.delegate = delegate
        parser.parse()
        return delegate.template ?? delegate.fallback
    }
}
