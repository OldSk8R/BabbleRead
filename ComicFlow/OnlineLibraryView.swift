//
//  OnlineLibraryView.swift
//  BabbleRead
//

import SwiftUI
import SwiftData
import ImageIO
import UIKit

/// Ziele innerhalb der Online-Bibliothek
enum OPDSRoute: Hashable {
    case feed(serverID: UUID, url: URL, title: String)
    case entry(serverID: UUID, entry: OPDSEntry)
}

// MARK: - Einstieg

/// Online-Bibliothek: Kataloge der eingerichteten OPDS-Server durchsuchen
/// und Comics herunterladen. Bewusst als eigener Bildschirm, getrennt von
/// der lokalen Mediathek.
struct OnlineLibraryView: View {

    let downloads: OPDSDownloadManager

    @Environment(\.dismiss) private var dismiss

    @Query(sort: \OPDSServer.createdAt) private var servers: [OPDSServer]

    @State private var path: [OPDSRoute] = []
    @State private var showingDownloads = false
    @State private var showingServerSettings = false
    @State private var toastTitle: String?

    /// Aktive Server, bevorzugter zuerst
    private var activeServers: [OPDSServer] {
        servers
            .filter(\.isEnabled)
            .sorted { $0.isPreferred && !$1.isPreferred }
    }

    var body: some View {
        NavigationStack(path: $path) {
            root
                .navigationDestination(for: OPDSRoute.self) { route in
                    destination(for: route)
                }
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Fertig") { dismiss() }
                    }
                }
        }
        .overlay(alignment: .bottom) {
            if let toastTitle {
                Label("„\(toastTitle)“ wurde zur Mediathek hinzugefügt", systemImage: "checkmark.circle.fill")
                    .font(.subheadline.weight(.medium))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(.regularMaterial, in: .capsule)
                    .padding(.bottom, 24)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .task(id: downloads.importCount) {
            guard downloads.importCount > 0, let title = downloads.lastImportedTitle else { return }
            withAnimation { toastTitle = title }
            try? await Task.sleep(for: .seconds(2.5))
            withAnimation { toastTitle = nil }
        }
        .sheet(isPresented: $showingDownloads) {
            OPDSDownloadsView(downloads: downloads)
        }
        .sheet(isPresented: $showingServerSettings) {
            NavigationStack {
                OPDSServerListView()
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Fertig") { showingServerSettings = false }
                        }
                    }
            }
        }
    }

    @ViewBuilder
    private var root: some View {
        let active = activeServers

        if active.count == 1, let server = active.first, let url = server.catalogURL {
            // Nur ein Server: direkt dessen Katalog
            feedView(server: server, url: url, title: server.name)
        } else {
            Group {
                if active.isEmpty {
                    ContentUnavailableView {
                        Label("Keine Online-Bibliothek", systemImage: "network.slash")
                    } description: {
                        Text("Richte einen OPDS-Server ein, z. B. Calibre-Web, Komga oder Kavita.")
                    } actions: {
                        Button("Server hinzufügen") { showingServerSettings = true }
                            .buttonStyle(.borderedProminent)
                    }
                } else {
                    List(active) { server in
                        if let url = server.catalogURL {
                            NavigationLink(value: OPDSRoute.feed(serverID: server.id, url: url, title: server.name)) {
                                Label {
                                    VStack(alignment: .leading) {
                                        Text(server.name)
                                        Text(url.absoluteString)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                } icon: {
                                    Image(systemName: server.isPreferred ? "star.fill" : "server.rack")
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Online-Bibliothek")
            .toolbar { downloadsButton }
        }
    }

    @ViewBuilder
    private func destination(for route: OPDSRoute) -> some View {
        switch route {
        case .feed(let serverID, let url, let title):
            if let server = servers.first(where: { $0.id == serverID }) {
                feedView(server: server, url: url, title: title)
            } else {
                ContentUnavailableView("Server nicht mehr vorhanden", systemImage: "network.slash")
            }
        case .entry(let serverID, let entry):
            if let server = servers.first(where: { $0.id == serverID }) {
                OPDSEntryDetailView(server: server, entry: entry, downloads: downloads)
                    .toolbar { downloadsButton }
            } else {
                ContentUnavailableView("Server nicht mehr vorhanden", systemImage: "network.slash")
            }
        }
    }

    private func feedView(server: OPDSServer, url: URL, title: String) -> some View {
        OPDSFeedView(server: server, url: url, title: title, downloads: downloads, path: $path)
            .id(url)
            .toolbar { downloadsButton }
    }

    @ToolbarContentBuilder
    private var downloadsButton: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            Button {
                showingDownloads = true
            } label: {
                Label("Downloads", systemImage: "arrow.down.circle")
            }
            .badge(downloads.pendingCount)
            .disabled(downloads.jobs.isEmpty)
        }
    }
}

// MARK: - Katalogseite

/// Eine Katalogseite: Navigation als Liste, Comics als Cover-Raster.
/// Mit Suche, Nachladen weiterer Seiten und Mehrfachauswahl.
struct OPDSFeedView: View {

    let server: OPDSServer
    let url: URL
    let title: String
    let downloads: OPDSDownloadManager
    @Binding var path: [OPDSRoute]

    @Query private var comics: [Comic]

    @State private var client: OPDSClient?
    @State private var feed: OPDSFeed?
    @State private var entries: [OPDSEntry] = []
    @State private var nextURL: URL?
    @State private var errorMessage: String?
    @State private var isLoadingMore = false
    @State private var loadMoreError: String?

    @State private var searchText = ""
    @State private var searchError: String?

    @State private var isSelecting = false
    @State private var selection: Set<String> = []

    private let columns = [
        GridItem(.adaptive(minimum: 140, maximum: 180), spacing: 20, alignment: .top)
    ]

    /// OPDS-Kennungen der Comics, die schon in der Mediathek liegen.
    /// Wird je Auswertung einmal gebildet und an Zellen weitergereicht –
    /// nicht pro Zelle neu.
    private var libraryIdentifiers: Set<String> {
        Set(comics.compactMap(\.sourceIdentifier))
    }

    private var navigationEntries: [OPDSEntry] {
        entries.filter { $0.acquisitions.isEmpty }
    }

    private var comicEntries: [OPDSEntry] {
        entries.filter { !$0.acquisitions.isEmpty }
    }

    var body: some View {
        content
            .navigationTitle(feed?.title.isEmpty == false && title.isEmpty ? feed?.title ?? title : title)
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $searchText, prompt: "Im Katalog suchen")
            .searchPresentationToolbarBehavior(.avoidHidingContent)
            .onSubmit(of: .search) { search() }
            .alert("Suche nicht möglich", isPresented: Binding(
                get: { searchError != nil },
                set: { if !$0 { searchError = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(searchError ?? "")
            }
            .toolbar {
                if !comicEntries.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(isSelecting ? "Fertig" : "Auswählen") {
                            isSelecting.toggle()
                            selection.removeAll()
                        }
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                if isSelecting {
                    selectionBar
                }
            }
            // Beim Zurücknavigieren erneut aufgerufen – geladene Seiten und
            // Scrollposition sollen dann erhalten bleiben
            .task {
                guard feed == nil else { return }
                await loadFirstPage()
            }
    }

    // MARK: Inhalt

    @ViewBuilder
    private var content: some View {
        if let errorMessage {
            ContentUnavailableView {
                Label("Katalog konnte nicht geladen werden", systemImage: "exclamationmark.triangle")
            } description: {
                Text(errorMessage)
            } actions: {
                Button("Erneut versuchen") {
                    Task { await loadFirstPage() }
                }
                .buttonStyle(.borderedProminent)
            }
        } else if feed == nil {
            ProgressView("Katalog wird geladen …")
        } else if entries.isEmpty {
            ContentUnavailableView("Keine Einträge", systemImage: "tray", description: Text("Dieser Bereich des Katalogs ist leer."))
        } else if comicEntries.isEmpty {
            navigationList
        } else {
            comicGrid
        }
    }

    private var navigationList: some View {
        List {
            ForEach(navigationEntries) { entry in
                navigationRow(entry)
            }
            loadMoreFooter
        }
    }

    @ViewBuilder
    private func navigationRow(_ entry: OPDSEntry) -> some View {
        if let target = entry.navigationURL {
            NavigationLink(value: OPDSRoute.feed(serverID: server.id, url: target, title: entry.title)) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.title)
                    if let summary = entry.summary, !summary.isEmpty {
                        Text(summary)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
            }
        } else {
            Text(entry.title)
                .foregroundStyle(.secondary)
        }
    }

    private var comicGrid: some View {
        ScrollView {
            // Navigationseinträge in einem gemischten Feed (selten) oberhalb
            if !navigationEntries.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(navigationEntries) { entry in
                        navigationRow(entry)
                            .padding(.vertical, 10)
                        Divider()
                    }
                }
                .padding(.horizontal)
            }

            let inLibrary = libraryIdentifiers

            LazyVGrid(columns: columns, spacing: 28) {
                ForEach(comicEntries) { entry in
                    comicCell(entry, inLibrary: inLibrary)
                }
            }
            .padding()

            loadMoreFooter
                .padding(.bottom)
        }
    }

    @ViewBuilder
    private func comicCell(_ entry: OPDSEntry, inLibrary: Set<String>) -> some View {
        let selectable = isSelectable(entry, inLibrary: inLibrary)
        let cell = OPDSEntryCell(
            entry: entry,
            client: client,
            isInLibrary: inLibrary.contains(entry.id),
            job: downloads.job(for: entry),
            selectionState: selectionState(for: entry, isSelectable: selectable)
        )

        if isSelecting {
            Button {
                toggleSelection(entry)
            } label: {
                cell
            }
            .buttonStyle(.plain)
            .disabled(!selectable)
        } else {
            NavigationLink(value: OPDSRoute.entry(serverID: server.id, entry: entry)) {
                cell
            }
            .buttonStyle(.plain)
        }
    }

    @ViewBuilder
    private var loadMoreFooter: some View {
        if nextURL != nil {
            HStack {
                Spacer()
                if isLoadingMore {
                    ProgressView()
                } else {
                    VStack(spacing: 6) {
                        if let loadMoreError {
                            Text(loadMoreError)
                                .font(.caption)
                                .foregroundStyle(.red)
                                .multilineTextAlignment(.center)
                        }
                        Button("Weitere laden") {
                            Task { await loadMore() }
                        }
                    }
                }
                Spacer()
            }
            .padding(.vertical, 8)
            .onAppear {
                // Automatisch nachladen, sobald das Listenende erreicht ist
                if loadMoreError == nil {
                    Task { await loadMore() }
                }
            }
        }
    }

    // MARK: Mehrfachauswahl

    private func selectionState(for entry: OPDSEntry, isSelectable: Bool) -> OPDSEntryCell.SelectionState? {
        guard isSelecting else { return nil }
        if selection.contains(entry.id) { return .selected }
        return isSelectable ? .unselected : .unavailable
    }

    private func isSelectable(_ entry: OPDSEntry, inLibrary: Set<String>) -> Bool {
        guard entry.importableAcquisition != nil,
              !inLibrary.contains(entry.id) else { return false }
        if let job = downloads.job(for: entry), !job.state.isFinished || job.state == .completed {
            return false
        }
        return true
    }

    private func toggleSelection(_ entry: OPDSEntry) {
        if selection.contains(entry.id) {
            selection.remove(entry.id)
        } else {
            selection.insert(entry.id)
        }
    }

    private var selectionBar: some View {
        let inLibrary = libraryIdentifiers
        let selectable = comicEntries.filter { isSelectable($0, inLibrary: inLibrary) }
        let allSelected = !selectable.isEmpty && selectable.allSatisfy { selection.contains($0.id) }

        return HStack {
            Button(allSelected ? "Keine auswählen" : "Alle auf dieser Seite") {
                if allSelected {
                    selection.removeAll()
                } else {
                    selection = Set(selectable.map(\.id))
                }
            }
            .disabled(selectable.isEmpty)

            Spacer()

            Button {
                let chosen = comicEntries.filter { selection.contains($0.id) }
                downloads.enqueue(chosen, server: server)
                selection.removeAll()
                isSelecting = false
            } label: {
                Label(
                    selection.count == 1 ? "1 Comic laden" : "\(selection.count) Comics laden",
                    systemImage: "arrow.down.circle"
                )
            }
            .buttonStyle(.borderedProminent)
            .disabled(selection.isEmpty)
        }
        .padding()
        .background(.bar)
    }

    // MARK: Laden

    private func makeClient() -> OPDSClient? {
        if let client { return client }
        guard let catalogURL = server.catalogURL else { return nil }
        let client = OPDSClient(catalogURL: catalogURL, credentials: server.credentials)
        self.client = client
        return client
    }

    private func loadFirstPage() async {
        guard let client = makeClient() else {
            errorMessage = OPDSError.invalidURL.localizedDescription
            return
        }

        errorMessage = nil
        do {
            let loaded = try await client.fetchFeed(url)
            feed = loaded
            entries = loaded.entries
            nextURL = loaded.nextURL
        } catch where Self.isCancellation(error) {
            // Ansicht verlassen – kein Fehler
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Abbruch durch Verlassen der Ansicht – Swift Concurrency oder URLSession
    private static func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        if let urlError = error as? URLError, urlError.code == .cancelled { return true }
        return false
    }

    private func loadMore() async {
        guard let client, let next = nextURL, !isLoadingMore else { return }

        isLoadingMore = true
        loadMoreError = nil
        defer { isLoadingMore = false }

        do {
            let page = try await client.fetchFeed(next)
            // Doppelte Einträge (bei verschobenen Seiten) nicht erneut anzeigen
            let known = Set(entries.map(\.id))
            entries += page.entries.filter { !known.contains($0.id) }
            nextURL = page.nextURL == next ? nil : page.nextURL
        } catch where Self.isCancellation(error) {
            // Ansicht verlassen – kein Fehler
        } catch {
            loadMoreError = error.localizedDescription
        }
    }

    private func search() {
        let term = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty, let feed, let client else { return }

        Task {
            do {
                let searchURL = try await client.searchURL(in: feed, for: term)
                path.append(.feed(serverID: server.id, url: searchURL, title: "Suche: \(term)"))
            } catch {
                searchError = error.localizedDescription
            }
        }
    }
}

// MARK: - Rasterzelle

struct OPDSEntryCell: View {

    enum SelectionState {
        case selected, unselected, unavailable
    }

    let entry: OPDSEntry
    let client: OPDSClient?
    let isInLibrary: Bool
    let job: OPDSDownloadManager.Job?
    let selectionState: SelectionState?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {

            OPDSCoverView(url: entry.thumbnailURL ?? entry.coverURL, client: client)
                .overlay(alignment: .topTrailing) { badge }
                .opacity(selectionState == .unavailable ? 0.5 : 1)

            Text(entry.title)
                .font(.subheadline)
                .fontWeight(.medium)
                .lineLimit(2)
                .multilineTextAlignment(.leading)

            if let subtitle = entry.subtitle {
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            status
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selectionState == .selected ? .isSelected : [])
    }

    @ViewBuilder
    private var badge: some View {
        if let selectionState, selectionState != .unavailable {
            Image(systemName: selectionState == .selected ? "checkmark.circle.fill" : "circle")
                .font(.title2)
                .symbolRenderingMode(.palette)
                .foregroundStyle(.white, selectionState == .selected ? Color.accentColor : Color.black.opacity(0.3))
                .padding(6)
        } else if isInLibrary {
            Image(systemName: "checkmark.circle.fill")
                .font(.title3)
                .symbolRenderingMode(.palette)
                .foregroundStyle(.white, .green)
                .padding(6)
                .accessibilityLabel("In der Mediathek")
        }
    }

    @ViewBuilder
    private var status: some View {
        if let job, !job.state.isFinished || job.state == .completed || isFailed(job) {
            OPDSJobStatusView(job: job, compact: true)
        } else if isInLibrary {
            Text("In der Mediathek")
                .font(.caption)
                .foregroundStyle(.green)
        } else if entry.importableAcquisition == nil {
            Text("Format nicht unterstützt")
                .font(.caption)
                .foregroundStyle(.orange)
        } else if let length = entry.importableAcquisition?.length {
            Text(ByteCountFormatter.string(fromByteCount: length, countStyle: .file))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func isFailed(_ job: OPDSDownloadManager.Job) -> Bool {
        if case .failed = job.state { return true }
        return false
    }
}

extension OPDSEntry {
    /// „Serie #Nr“, sonst Autor(en)
    var subtitle: String? {
        if let series {
            return seriesIndex.map { "\(series) #\($0)" } ?? series
        }
        return authors.isEmpty ? nil : authors.joined(separator: ", ")
    }
}

// MARK: - Cover mit Anmeldung

/// Cover aus dem Katalog. `AsyncImage` kann keine Zugangsdaten senden –
/// daher ein eigener Lader mit Speicher-Cache und Verkleinerung.
struct OPDSCoverView: View {

    let url: URL?
    let client: OPDSClient?

    @State private var image: UIImage?

    var body: some View {
        Rectangle()
            .fill(.quaternary)
            .aspectRatio(2.0 / 3.0, contentMode: .fit)
            .overlay {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                } else {
                    Image(systemName: "book.closed")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                }
            }
            .clipShape(.rect(cornerRadius: 8))
            .shadow(color: .black.opacity(0.15), radius: 4, y: 2)
            .task(id: url) {
                guard let url, let client else { return }
                image = await OPDSImageLoader.shared.image(for: url, client: client)
            }
    }
}

final class OPDSImageLoader {

    static let shared = OPDSImageLoader()

    private let cache: NSCache<NSURL, UIImage> = {
        let cache = NSCache<NSURL, UIImage>()
        cache.countLimit = 300
        // Ein 600-px-Cover belegt dekodiert rund 1–2 MB
        cache.totalCostLimit = 120 * 1024 * 1024
        return cache
    }()

    /// Laufende Ladevorgänge – gleichzeitige Anfragen (Raster und
    /// Detailansicht) teilen sich einen Download
    private var inFlight: [URL: Task<UIImage?, Never>] = [:]

    func image(for url: URL, client: OPDSClient) async -> UIImage? {
        if let cached = cache.object(forKey: url as NSURL) {
            return cached
        }
        if let running = inFlight[url] {
            return await running.value
        }

        let task = Task { () -> UIImage? in
            guard let data = try? await client.fetchImageData(url) else { return nil }
            return await Self.downsample(data)
        }
        inFlight[url] = task
        let image = await task.value
        inFlight[url] = nil

        if let image, let cgImage = image.cgImage {
            cache.setObject(image, forKey: url as NSURL, cost: cgImage.bytesPerRow * cgImage.height)
        }
        return image
    }

    /// Verkleinert auf Rastergröße – spart Speicher bei vielen Covern
    @concurrent
    nonisolated private static func downsample(_ data: Data) async -> UIImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 600
        ]

        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        return UIImage(cgImage: thumbnail)
    }
}

// MARK: - Detailansicht

struct OPDSEntryDetailView: View {

    let server: OPDSServer
    let entry: OPDSEntry
    let downloads: OPDSDownloadManager

    /// Nur der passende Comic (falls vorhanden) – nicht die ganze Mediathek
    @Query private var matchingComics: [Comic]
    @State private var client: OPDSClient?

    init(server: OPDSServer, entry: OPDSEntry, downloads: OPDSDownloadManager) {
        self.server = server
        self.entry = entry
        self.downloads = downloads

        let identifier = entry.id
        var descriptor = FetchDescriptor<Comic>(predicate: #Predicate { $0.sourceIdentifier == identifier })
        descriptor.fetchLimit = 1
        _matchingComics = Query(descriptor)
    }

    private var isInLibrary: Bool {
        !matchingComics.isEmpty
    }

    var body: some View {
        ScrollView {
            HStack(alignment: .top, spacing: 28) {

                OPDSCoverView(url: entry.coverURL ?? entry.thumbnailURL, client: client)
                    .frame(width: 240)

                VStack(alignment: .leading, spacing: 14) {

                    VStack(alignment: .leading, spacing: 4) {
                        Text(entry.title)
                            .font(.title.bold())
                        if let series = entry.series {
                            Text(entry.seriesIndex.map { "\(series) #\($0)" } ?? series)
                                .font(.title3)
                                .foregroundStyle(.secondary)
                        }
                    }

                    downloadSection

                    Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                        row("Autor", entry.authors.isEmpty ? nil : entry.authors.joined(separator: ", "))
                        row("Verlag", entry.publisher)
                        row("Jahr", entry.year.map(String.init))
                        row("Sprache", entry.language.flatMap { Locale.current.localizedString(forIdentifier: $0) } ?? entry.language)
                        row("Kategorien", entry.categories.isEmpty ? nil : entry.categories.joined(separator: ", "))
                        row("Format", entry.acquisitions.map(\.formatName).joined(separator: ", "))
                        row("Größe", (entry.importableAcquisition ?? entry.acquisitions.first)?.length
                            .map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) })
                    }
                    .font(.subheadline)

                    if let summary = entry.summary, !summary.isEmpty {
                        Text(summary)
                            .font(.body)
                            .textSelection(.enabled)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(28)
        }
        .navigationTitle(entry.title)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            if client == nil, let catalogURL = server.catalogURL {
                client = OPDSClient(catalogURL: catalogURL, credentials: server.credentials)
            }
        }
    }

    @ViewBuilder
    private var downloadSection: some View {
        let job = downloads.job(for: entry)

        if isInLibrary {
            Label("Bereits in der Mediathek", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
        } else if entry.importableAcquisition == nil {
            Label("Format nicht unterstützt – BabbleRead kann nur CBZ-Archive importieren.", systemImage: "exclamationmark.triangle")
                .foregroundStyle(.orange)
        } else if let job, !job.state.isFinished {
            VStack(alignment: .leading, spacing: 8) {
                OPDSJobStatusView(job: job, compact: false)
                Button("Abbrechen", role: .destructive) {
                    downloads.cancel(job.id)
                }
            }
            .frame(maxWidth: 360, alignment: .leading)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                if let job, case .failed = job.state {
                    OPDSJobStatusView(job: job, compact: false)
                }
                Button {
                    downloads.enqueue([entry], server: server)
                } label: {
                    Label("Herunterladen", systemImage: "arrow.down.circle")
                }
                .buttonStyle(.borderedProminent)
            }
        }
    }

    @ViewBuilder
    private func row(_ label: String, _ value: String?) -> some View {
        if let value, !value.isEmpty {
            GridRow {
                Text(label)
                    .foregroundStyle(.secondary)
                Text(value)
            }
        }
    }
}

// MARK: - Downloads

struct OPDSJobStatusView: View {

    let job: OPDSDownloadManager.Job
    let compact: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if job.state == .downloading {
                if let progress = job.progress {
                    ProgressView(value: progress)
                } else {
                    ProgressView()
                        .progressViewStyle(.linear)
                }
            }

            Text(statusText)
                .font(.caption)
                .foregroundStyle(statusColor)
                .lineLimit(compact ? 1 : nil)
        }
    }

    private var statusText: String {
        switch job.state {
        case .queued:
            return "Wartet …"
        case .downloading:
            let received = ByteCountFormatter.string(fromByteCount: job.receivedBytes, countStyle: .file)
            if let total = job.totalBytes {
                return "\(received) von \(ByteCountFormatter.string(fromByteCount: total, countStyle: .file))"
            }
            return received
        case .verifying:
            return "Wird geprüft …"
        case .importing:
            return "Wird importiert …"
        case .completed:
            return "In die Mediathek übernommen"
        case .alreadyInLibrary:
            return "Bereits in der Mediathek"
        case .failed(let message):
            return compact ? "Fehlgeschlagen" : message
        case .cancelled:
            return "Abgebrochen"
        }
    }

    private var statusColor: Color {
        switch job.state {
        case .completed, .alreadyInLibrary: .green
        case .failed: .red
        default: .secondary
        }
    }
}

/// Übersicht aller Downloads mit Abbrechen und Wiederholen
struct OPDSDownloadsView: View {

    let downloads: OPDSDownloadManager

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if downloads.jobs.isEmpty {
                    ContentUnavailableView("Keine Downloads", systemImage: "arrow.down.circle")
                } else {
                    List(downloads.jobs.reversed()) { job in
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(job.importedTitle ?? job.entry.title)
                                    .lineLimit(1)
                                OPDSJobStatusView(job: job, compact: false)
                            }

                            Spacer()

                            if !job.state.isFinished {
                                Button {
                                    downloads.cancel(job.id)
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.title2)
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Abbrechen")
                            } else if job.state == .cancelled || isFailed(job) {
                                Button {
                                    downloads.retry(job.id)
                                } label: {
                                    Image(systemName: "arrow.clockwise.circle.fill")
                                        .font(.title2)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Erneut versuchen")
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
            .navigationTitle("Downloads")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Fertig") { dismiss() }
                }
                ToolbarItemGroup(placement: .bottomBar) {
                    Button("Erledigte entfernen") {
                        downloads.removeFinished()
                    }
                    .disabled(!downloads.jobs.contains { $0.state.isFinished })

                    Spacer()

                    Button("Alle abbrechen", role: .destructive) {
                        downloads.cancelAll()
                    }
                    .disabled(downloads.pendingCount == 0)
                }
            }
        }
    }

    private func isFailed(_ job: OPDSDownloadManager.Job) -> Bool {
        if case .failed = job.state { return true }
        return false
    }
}
