//
//  OPDSDownloadManager.swift
//  BabbleRead
//

import Foundation
import Observation
import SwiftData

/// Warteschlange für Downloads aus Online-Bibliotheken.
///
/// Höchstens zwei Downloads laufen gleichzeitig; jeder Auftrag kann
/// abgebrochen und nach einem Fehler wiederholt werden. Jede Datei wird vor
/// der Übernahme geprüft (HTTP-Status, Größe, ZIP-Signatur) und dann über den
/// gemeinsamen `LibraryImporter` importiert – unvollständige oder ungültige
/// Downloads gelangen nie in die Mediathek.
@Observable
final class OPDSDownloadManager {

    enum State: Equatable {
        case queued
        case downloading
        case verifying
        case importing
        case completed
        case alreadyInLibrary
        case failed(String)
        case cancelled

        var isFinished: Bool {
            switch self {
            case .completed, .alreadyInLibrary, .failed, .cancelled: true
            default: false
            }
        }

        var isFailed: Bool {
            if case .failed = self { return true }
            return false
        }

        var isActive: Bool {
            switch self {
            case .downloading, .verifying, .importing: true
            default: false
            }
        }
    }

    struct Job: Identifiable {
        let id = UUID()
        let entry: OPDSEntry
        let acquisition: OPDSAcquisition
        let serverID: UUID
        let catalogURL: URL
        var state: State = .queued
        var receivedBytes: Int64 = 0
        var totalBytes: Int64?
        var importedTitle: String?

        var progress: Double? {
            guard let totalBytes, totalBytes > 0 else { return nil }
            return min(1, Double(receivedBytes) / Double(totalBytes))
        }
    }

    private(set) var jobs: [Job] = []

    /// Zuletzt erfolgreich importierter Titel – für eine kurze Erfolgsmeldung
    private(set) var lastImportedTitle: String?

    /// Zählt erfolgreiche Importe – löst die Erfolgsmeldung auch bei gleichem Titel aus
    private(set) var importCount = 0

    @ObservationIgnored private let container: ModelContainer
    @ObservationIgnored private var tasks: [UUID: Task<Void, Never>] = [:]

    /// Kennung des aktuellen Laufs je Auftrag. Nach Abbrechen und schnellem
    /// Wiederholen läuft der alte Lauf noch kurz weiter – er darf dann weder
    /// den Zustand noch den Task-Eintrag des neuen Laufs verändern.
    @ObservationIgnored private var runTokens: [UUID: UUID] = [:]
    @ObservationIgnored private let maxConcurrent = 2

    init(container: ModelContainer) {
        self.container = container
    }

    var pendingCount: Int {
        jobs.filter { !$0.state.isFinished }.count
    }

    func job(for entry: OPDSEntry) -> Job? {
        jobs.last { $0.entry.id == entry.id }
    }

    // MARK: - Steuerung

    /// Reiht Comics ein. Nicht importierbare Formate und bereits laufende
    /// Aufträge werden übersprungen.
    func enqueue(_ entries: [OPDSEntry], server: OPDSServer) {
        guard let catalogURL = server.catalogURL else { return }

        for entry in entries {
            guard let acquisition = entry.importableAcquisition,
                  !jobs.contains(where: { $0.entry.id == entry.id && !$0.state.isFinished }) else {
                continue
            }
            jobs.append(Job(
                entry: entry,
                acquisition: acquisition,
                serverID: server.id,
                catalogURL: catalogURL,
                totalBytes: acquisition.length
            ))
        }

        startNext()
    }

    func cancel(_ jobID: UUID) {
        tasks[jobID]?.cancel()
        tasks[jobID] = nil
        runTokens[jobID] = nil
        update(jobID) { job in
            if !job.state.isFinished { job.state = .cancelled }
        }
        startNext()
    }

    func cancelAll() {
        for job in jobs where !job.state.isFinished {
            cancel(job.id)
        }
    }

    func retry(_ jobID: UUID) {
        update(jobID) { job in
            job.state = .queued
            job.receivedBytes = 0
        }
        startNext()
    }

    func removeFinished() {
        jobs.removeAll { $0.state.isFinished }
    }

    // MARK: - Ablauf

    private func startNext() {
        let running = jobs.filter { $0.state.isActive }.count
        guard running < maxConcurrent else { return }

        for job in jobs where job.state == .queued && tasks[job.id] == nil {
            guard jobs.filter({ $0.state.isActive }).count < maxConcurrent else { break }

            update(job.id) { $0.state = .downloading }
            let token = UUID()
            runTokens[job.id] = token
            tasks[job.id] = Task { [weak self] in
                await self?.run(job, token: token)
            }
        }
    }

    private func run(_ job: Job, token: UUID) async {
        let context = container.mainContext

        // Zustandsänderungen nur, solange dieser Lauf der aktuelle ist
        func update(_ change: (inout Job) -> Void) {
            guard runTokens[job.id] == token else { return }
            self.update(job.id, change)
        }

        defer {
            if runTokens[job.id] == token {
                tasks[job.id] = nil
                runTokens[job.id] = nil
            }
            startNext()
        }

        do {
            // Bereits in der Mediathek? Dann gar nicht erst laden.
            if let known = LibraryImporter.existingComic(sourceIdentifier: job.entry.id, in: context) {
                update { $0.state = .alreadyInLibrary; $0.importedTitle = known.title }
                return
            }

            let serverID = job.serverID
            var descriptor = FetchDescriptor<OPDSServer>(predicate: #Predicate { $0.id == serverID })
            descriptor.fetchLimit = 1
            let server = try context.fetch(descriptor).first
            let client = OPDSClient(catalogURL: job.catalogURL, credentials: server?.credentials)

            let download = try await OPDSFileDownloader.download(
                request: client.request(for: job.acquisition.url),
                hadCredentials: client.credentials != nil
            ) { [manager = self] received, total in
                // Der Manager ist MainActor-gebunden (Sendable); die Meldung
                // wird dorthin weitergereicht
                Task { @MainActor in
                    guard manager.runTokens[job.id] == token else { return }
                    manager.update(job.id) { job in
                        job.receivedBytes = received
                        if let total { job.totalBytes = total }
                    }
                }
            }

            defer { try? FileManager.default.removeItem(at: download.fileURL) }

            update { $0.state = .verifying }
            try OPDSFileDownloader.verify(download, expectedLength: job.acquisition.length)

            // Abbruch während Download oder Prüfung: nicht mehr importieren
            try Task.checkCancellation()
            update { $0.state = .importing }

            let fileName = download.suggestedFileName
                ?? OPDSFileDownloader.sanitizedFileName(job.entry.title) + ".cbz"

            let result = try await LibraryImporter.importFile(
                at: download.fileURL,
                originalFileName: fileName,
                source: ImportSource(identifier: job.entry.id, serverID: job.serverID),
                updateMetadataIfKnown: false,
                context: context
            )

            switch result {
            case .imported(let comic):
                update { $0.state = .completed; $0.importedTitle = comic.title }
                lastImportedTitle = comic.title
                importCount += 1
            case .metadataUpdated(let comic), .duplicate(let comic):
                // Bereits vorhanden (z. B. früher lokal importiert): Herkunft
                // nachtragen, damit der Katalog ihn künftig sofort erkennt
                if comic.sourceIdentifier == nil {
                    comic.sourceIdentifier = job.entry.id
                    comic.sourceServerID = job.serverID
                    try? context.save()
                }
                update { $0.state = .alreadyInLibrary; $0.importedTitle = comic.title }
            }
        } catch is CancellationError {
            update { $0.state = .cancelled }
        } catch let error as URLError where error.code == .cancelled {
            update { $0.state = .cancelled }
        } catch {
            update { $0.state = .failed(error.localizedDescription) }
        }
    }

    private func update(_ jobID: UUID, _ change: (inout Job) -> Void) {
        guard let index = jobs.firstIndex(where: { $0.id == jobID }) else { return }
        change(&jobs[index])
    }
}

// MARK: - Einzelner Download

/// Lädt eine Datei mit Fortschrittsmeldung in eine temporäre Datei.
nonisolated enum OPDSFileDownloader {

    struct Result: Sendable {
        let fileURL: URL
        let contentType: String?
        let expectedLength: Int64?
        let suggestedFileName: String?
    }

    static func download(
        request: URLRequest,
        hadCredentials: Bool,
        progress: @escaping @Sendable (Int64, Int64?) -> Void
    ) async throws -> Result {

        let operation = DownloadOperation(progress: progress)
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 60
        configuration.httpCookieStorage = nil
        let session = URLSession(configuration: configuration, delegate: operation, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        do {
            let (fileURL, response) = try await operation.start(request, in: session)
            let http = response as? HTTPURLResponse

            if let http, let error = OPDSError.from(statusCode: http.statusCode, hadCredentials: hadCredentials) {
                try? FileManager.default.removeItem(at: fileURL)
                throw error
            }

            return Result(
                fileURL: fileURL,
                contentType: http?.value(forHTTPHeaderField: "Content-Type"),
                expectedLength: response.expectedContentLength > 0 ? response.expectedContentLength : nil,
                suggestedFileName: fileName(fromContentDisposition: http?.value(forHTTPHeaderField: "Content-Disposition"))
            )
        } catch let error as OPDSError {
            throw error
        } catch {
            throw OPDSError.from(error, hadCredentials: hadCredentials)
        }
    }

    /// Vollständigkeit und Format prüfen, bevor die Datei importiert wird
    static func verify(_ result: Result, expectedLength: Int64?) throws {

        let received = ComicImporter.fileSize(of: result.fileURL)

        // Größe laut Katalog bzw. Server muss exakt übereinstimmen
        if let expected = expectedLength ?? result.expectedLength, expected != received {
            throw OPDSError.incompleteDownload(expected: expected, received: received)
        }

        // Eine HTML-Seite (z. B. Anmeldeseite) ist kein Comic
        if let type = result.contentType?.lowercased(), type.contains("text/html") {
            throw OPDSError.invalidArchive
        }

        // ZIP-Signatur „PK\u{3}\u{4}“
        let handle = try FileHandle(forReadingFrom: result.fileURL)
        defer { try? handle.close() }
        let header = try handle.read(upToCount: 4) ?? Data()
        guard header == Data([0x50, 0x4B, 0x03, 0x04]) else {
            throw OPDSError.invalidArchive
        }
    }

    /// `filename*=UTF-8''…` bevorzugt, sonst `filename="…"`
    static func fileName(fromContentDisposition header: String?) -> String? {
        guard let header else { return nil }

        if let match = header.firstMatch(of: /filename\*\s*=\s*(?:UTF-8|utf-8)''([^;]+)/),
           let decoded = String(match.output.1).removingPercentEncoding {
            return sanitizedFileName(decoded)
        }
        if let match = header.firstMatch(of: /filename\s*=\s*"?([^";]+)"?/) {
            return sanitizedFileName(String(match.output.1))
        }
        return nil
    }

    static func sanitizedFileName(_ name: String) -> String {
        let cleaned = name
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "Comic" : cleaned
    }
}

/// Brücke zwischen `URLSessionDownloadTask` (Fortschritt) und async/await
nonisolated private final class DownloadOperation: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {

    /// Mindestabstand zwischen zwei Fortschrittsmeldungen. Jede Meldung
    /// aktualisiert die Oberfläche – pro empfangenem Datenblock wäre das zu oft.
    private static let progressInterval: Duration = .milliseconds(100)

    private let progress: @Sendable (Int64, Int64?) -> Void
    private let lock = NSLock()
    private var continuation: CheckedContinuation<(URL, URLResponse), Error>?
    private var movedFile: URL?
    private var task: URLSessionDownloadTask?
    private var isCancelled = false
    private var lastProgressReport: ContinuousClock.Instant?

    init(progress: @escaping @Sendable (Int64, Int64?) -> Void) {
        self.progress = progress
    }

    func start(_ request: URLRequest, in session: URLSession) async throws -> (URL, URLResponse) {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lock.withLock {
                    // Bereits abgebrochen, bevor der Download angelegt wurde
                    // (der Abbruch-Handler lief dann ins Leere)
                    if isCancelled {
                        continuation.resume(throwing: CancellationError())
                        return
                    }
                    self.continuation = continuation
                    let task = session.downloadTask(with: request)
                    self.task = task
                    task.resume()
                }
            }
        } onCancel: {
            lock.withLock { () -> URLSessionDownloadTask? in
                isCancelled = true
                return task
            }?.cancel()
        }
    }

    /// Zugangsdaten nicht an fremde Hosts oder unverschlüsselt weitergeben
    /// (gleiche Regel wie `RedirectGuard` für Katalogabrufe)
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(RedirectGuard.sanitized(request, originalURL: task.originalRequest?.url))
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        let now = ContinuousClock.now
        let shouldReport = lock.withLock { () -> Bool in
            if let last = lastProgressReport, now - last < Self.progressInterval,
               totalBytesWritten != totalBytesExpectedToWrite {
                return false
            }
            lastProgressReport = now
            return true
        }

        if shouldReport {
            progress(totalBytesWritten, totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : nil)
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        // Die temporäre Datei des Systems verschwindet nach dieser Methode.
        // Schlägt das Verschieben fehl, bleibt `movedFile` leer – der Abschluss
        // meldet dann einen Schreibfehler statt einer irreführenden Größenabweichung.
        let target = FileManager.default.temporaryDirectory
            .appending(path: "opds-\(UUID().uuidString).cbz")
        guard (try? FileManager.default.moveItem(at: location, to: target)) != nil else { return }
        lock.withLock { movedFile = target }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let (continuation, file) = lock.withLock { () -> (CheckedContinuation<(URL, URLResponse), Error>?, URL?) in
            defer { self.continuation = nil }
            return (self.continuation, movedFile)
        }

        if let error {
            if let file { try? FileManager.default.removeItem(at: file) }
            continuation?.resume(throwing: error)
        } else if let file, let response = task.response {
            continuation?.resume(returning: (file, response))
        } else {
            continuation?.resume(throwing: URLError(.cannotWriteToFile))
        }
    }
}
