//
//  ComicDetailView.swift
//  BabbleRead
//

import SwiftUI

/// Alle verfügbaren Informationen zu einem Comic – nur vorhandene Felder
/// werden angezeigt.
struct ComicDetailView: View {

    let comic: Comic
    let onRead: () -> Void

    @Environment(\.dismiss) private var dismiss

    private var metadata: ComicMetadata {
        comic.metadata ?? ComicMetadata()
    }

    var body: some View {
        NavigationStack {
            List {
                header

                section("Ausgabe", rows: [
                    ("Serie", comic.seriesName),
                    ("Ausgabe", comic.issueNumber.map { "#\($0)" }),
                    ("Band", metadata.volume.map(String.init)),
                    ("Erschienen", publicationDate),
                    ("Verlag", comic.publisher),
                    ("Genre", metadata.genre),
                    ("Format", metadata.format),
                    ("Sprache", language)
                ])

                section("Mitwirkende", rows: [
                    ("Autor", metadata.writer),
                    ("Zeichner", metadata.penciller),
                    ("Tusche", metadata.inker),
                    ("Farbe", metadata.colorist),
                    ("Lettering", metadata.letterer)
                ])

                section("Inhalt", rows: [
                    ("Charaktere", joined(metadata.characters)),
                    ("Teams", joined(metadata.teams)),
                    ("Schauplätze", joined(metadata.locations))
                ])

                if let summary = metadata.summary {
                    Section("Beschreibung") {
                        Text(summary)
                    }
                }

                if let web = metadata.web, let url = URL(string: web), url.scheme?.hasPrefix("http") == true {
                    Section {
                        Link(destination: url) {
                            Label("Website öffnen", systemImage: "safari")
                        }
                    }
                }

                section("Datei", rows: [
                    ("Dateiname", comic.originalFileName),
                    ("Größe", ByteCountFormatter.string(fromByteCount: comic.fileSize, countStyle: .file)),
                    ("Seiten", String(comic.pageCount)),
                    ("Importiert", comic.importDate.formatted(date: .abbreviated, time: .shortened))
                ])

                if comic.metadata == nil {
                    Section {
                        Text("Für diesen Comic sind keine Metadaten vorhanden. Enthält das Archiv eine ComicInfo.xml, werden sie beim erneuten Importieren der Datei ergänzt.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("Informationen")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Fertig") { dismiss() }
                }
            }
        }
    }

    private var header: some View {
        Section {
            HStack(alignment: .top, spacing: 16) {
                ComicCoverView(coverURL: comic.coverURL)
                    .frame(width: 110)

                VStack(alignment: .leading, spacing: 6) {
                    Text(comic.title)
                        .font(.title3.bold())

                    if let subtitle = comic.subtitle {
                        Text(subtitle)
                            .foregroundStyle(.secondary)
                    }

                    Spacer(minLength: 8)

                    Button {
                        dismiss()
                        onRead()
                    } label: {
                        Label(comic.lastReadPage > 0 ? "Weiterlesen" : "Lesen", systemImage: "book")
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
            .padding(.vertical, 4)
        }
    }

    /// Abschnitt nur anzeigen, wenn mindestens ein Wert vorhanden ist
    @ViewBuilder
    private func section(_ title: String, rows: [(String, String?)]) -> some View {
        let available = rows.compactMap { label, value in value.map { (label, $0) } }

        if !available.isEmpty {
            Section(title) {
                ForEach(available, id: \.0) { label, value in
                    LabeledContent(label, value: value)
                }
            }
        }
    }

    private var publicationDate: String? {
        guard let year = metadata.year else { return nil }

        if let month = metadata.month,
           let date = Calendar.current.date(from: DateComponents(year: year, month: month)) {
            return date.formatted(.dateTime.month(.wide).year())
        }
        return String(year)
    }

    private var language: String? {
        metadata.languageISO.map { Locale.current.localizedString(forIdentifier: $0) ?? $0 }
    }

    private func joined(_ value: String?) -> String? {
        let items = ComicMetadata.list(value)
        return items.isEmpty ? nil : items.joined(separator: ", ")
    }
}

#Preview {
    var metadata = ComicMetadata()
    metadata.title = "Saga (2012-)-#26"
    metadata.series = "Saga"
    metadata.number = "26.0"
    metadata.volume = 1
    metadata.year = 2015
    metadata.month = 2
    metadata.writer = "Brian K. Vaughan"
    metadata.penciller = "Fiona Staples"
    metadata.letterer = "Fonografiks"
    metadata.publisher = "Image Comics"
    metadata.genre = "Science-Fiction"
    metadata.languageISO = "en"
    metadata.characters = "Alana, Marko, Hazel"
    metadata.summary = "Alana und Marko sind weiter auf der Flucht."
    metadata.web = "https://imagecomics.com"

    let comic = Comic(id: UUID(), title: "saga_26", originalFileName: "Saga 026 (2015).cbz", fileSize: 48_000_000, pageCount: 32)
    comic.apply(metadata)

    return ComicDetailView(comic: comic) { }
}
