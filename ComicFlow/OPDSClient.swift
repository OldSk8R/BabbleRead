//
//  OPDSClient.swift
//  BabbleRead
//

import Foundation

/// Verständliche Fehler der Online-Bibliothek
nonisolated enum OPDSError: LocalizedError, Equatable {
    case invalidURL
    case unreachable
    case timeout
    case unauthorized(hadCredentials: Bool)
    case forbidden
    case notFound
    case serverError(Int)
    case insecureConnectionBlocked
    case notOPDS
    case unsupportedVersion
    case noSearch
    case incompleteDownload(expected: Int64, received: Int64)
    case invalidArchive
    case unsupportedFormat(String)

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            "Die Adresse ist ungültig. Bitte die vollständige Katalog-URL angeben, z. B. http://192.168.1.20:8083/opds."
        case .unreachable:
            "Der Server ist nicht erreichbar. Prüfe Adresse, Port und ob sich das iPad im selben Netzwerk befindet."
        case .timeout:
            "Der Server antwortet nicht (Zeitüberschreitung)."
        case .unauthorized(let hadCredentials):
            hadCredentials
                ? "Anmeldung fehlgeschlagen – Benutzername oder Passwort ist falsch."
                : "Der Server verlangt eine Anmeldung. Bitte Benutzername und Passwort eintragen."
        case .forbidden:
            "Zugriff verweigert. Das Benutzerkonto hat keine Berechtigung (z. B. für Downloads)."
        case .notFound:
            "Unter dieser Adresse wurde nichts gefunden (404)."
        case .serverError(let code):
            "Der Server meldet einen Fehler (HTTP \(code))."
        case .insecureConnectionBlocked:
            "Unverschlüsselte Verbindungen (http) sind nur im Heimnetz erlaubt. Für Server im Internet bitte https verwenden."
        case .notOPDS:
            "Unter dieser Adresse wurde kein OPDS-Katalog gefunden."
        case .unsupportedVersion:
            "Dieser Server verwendet OPDS 2.0 (JSON). BabbleRead unterstützt derzeit OPDS 1.x."
        case .noSearch:
            "Dieser Katalog bietet keine Suche an."
        case .incompleteDownload(let expected, let received):
            "Der Download ist unvollständig (\(ByteCountFormatter.string(fromByteCount: received, countStyle: .file)) von \(ByteCountFormatter.string(fromByteCount: expected, countStyle: .file)))."
        case .invalidArchive:
            "Die heruntergeladene Datei ist kein gültiges Comic-Archiv (CBZ)."
        case .unsupportedFormat(let format):
            "Das Format \(format) wird von BabbleRead nicht unterstützt."
        }
    }

    static func from(_ error: Error, hadCredentials: Bool) -> Error {
        guard let urlError = error as? URLError else { return error }

        switch urlError.code {
        case .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed,
             .notConnectedToInternet, .networkConnectionLost, .resourceUnavailable:
            return OPDSError.unreachable
        case .timedOut:
            return OPDSError.timeout
        case .appTransportSecurityRequiresSecureConnection:
            return OPDSError.insecureConnectionBlocked
        case .userAuthenticationRequired, .userCancelledAuthentication:
            return OPDSError.unauthorized(hadCredentials: hadCredentials)
        case .badURL, .unsupportedURL:
            return OPDSError.invalidURL
        default:
            return urlError
        }
    }

    static func from(statusCode: Int, hadCredentials: Bool) -> OPDSError? {
        switch statusCode {
        case 200..<300: nil
        case 401: .unauthorized(hadCredentials: hadCredentials)
        case 403: .forbidden
        case 404: .notFound
        default: .serverError(statusCode)
        }
    }
}

/// Netzwerkzugriff auf einen OPDS-Server.
///
/// - Zugangsdaten (HTTP Basic) werden nur an den Host des Katalogs gesendet –
///   bei Umleitungen auf andere Hosts oder von HTTPS auf HTTP werden sie entfernt.
/// - Netzwerkzugriffe sind asynchron; das Feed-Parsing läuft im Hintergrund.
nonisolated struct OPDSClient: Sendable {

    let credentials: OPDSCredentials?

    /// Host (+ Port), an den Zugangsdaten gesendet werden dürfen
    let authorizedHost: String?

    init(catalogURL: URL, credentials: OPDSCredentials?) {
        self.credentials = credentials
        self.authorizedHost = Self.hostKey(catalogURL)
    }

    static let session: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 20
        configuration.httpCookieStorage = nil
        configuration.urlCache = URLCache(memoryCapacity: 8 * 1024 * 1024, diskCapacity: 64 * 1024 * 1024)
        return URLSession(configuration: configuration, delegate: RedirectGuard(), delegateQueue: nil)
    }()

    static func hostKey(_ url: URL) -> String? {
        guard let host = url.host()?.lowercased() else { return nil }
        return url.port.map { "\(host):\($0)" } ?? host
    }

    func request(for url: URL, accept: String? = nil) -> URLRequest {
        var request = URLRequest(url: url)
        if let accept {
            request.setValue(accept, forHTTPHeaderField: "Accept")
        }
        if let credentials, Self.hostKey(url) == authorizedHost {
            request.setValue(credentials.basicAuthorizationHeader, forHTTPHeaderField: "Authorization")
        }
        return request
    }

    // MARK: - Katalog

    func fetchFeed(_ url: URL) async throws -> OPDSFeed {

        let accept = "application/atom+xml;profile=opds-catalog, application/atom+xml, application/opds+json;q=0.8, */*;q=0.5"
        let (data, response) = try await load(request(for: url, accept: accept))

        let contentType = (response as? HTTPURLResponse)?
            .value(forHTTPHeaderField: "Content-Type")?.lowercased() ?? ""

        if contentType.contains("json") {
            throw OPDSError.unsupportedVersion
        }

        // Atom/XML – Parsing außerhalb des Main Threads
        return try await Task.detached(priority: .userInitiated) {
            try OPDS1AtomParser().parse(data, baseURL: response.url ?? url)
        }.value
    }

    /// Prüft Erreichbarkeit, Anmeldung und ob ein OPDS-Katalog vorliegt.
    /// Liefert den Katalogtitel.
    func testConnection(_ url: URL) async throws -> String {
        try await fetchFeed(url).title
    }

    /// URL einer Suchanfrage – aus der Vorlage des Feeds oder aus der
    /// OpenSearch-Beschreibung des Servers.
    func searchURL(in feed: OPDSFeed, for term: String) async throws -> URL {

        var template = feed.searchTemplate

        if template == nil, let openSearchURL = feed.openSearchURL {
            let (data, _) = try await load(request(for: openSearchURL))
            template = OpenSearchParser.atomTemplate(in: data)
        }

        guard let template else { throw OPDSError.noSearch }

        let encoded = term.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(["/", "?", "&", "#", "+"])) ?? term
        let filled = template
            .replacingOccurrences(of: "{searchTerms}", with: encoded)
            // Optionale OpenSearch-Parameter ({startPage?} …) entfernen
            .replacing(/\{[a-zA-Z:]+\?\}/, with: "")

        guard let url = URL(string: filled, relativeTo: feed.url)?.absoluteURL else {
            throw OPDSError.invalidURL
        }
        return url
    }

    /// Bilddaten (Cover) – mit Anmeldung, falls der Server sie verlangt
    func fetchImageData(_ url: URL) async throws -> Data {
        try await load(request(for: url, accept: "image/*")).0
    }

    // MARK: - Hilfsfunktionen

    private func load(_ request: URLRequest) async throws -> (Data, URLResponse) {
        let hadCredentials = credentials != nil

        do {
            let (data, response) = try await Self.session.data(for: request)

            if let http = response as? HTTPURLResponse,
               let error = OPDSError.from(statusCode: http.statusCode, hadCredentials: hadCredentials) {
                throw error
            }
            return (data, response)
        } catch let error as OPDSError {
            throw error
        } catch {
            throw OPDSError.from(error, hadCredentials: hadCredentials)
        }
    }
}

/// Entfernt Zugangsdaten bei Umleitungen auf einen anderen Host oder
/// von HTTPS auf unverschlüsseltes HTTP.
nonisolated final class RedirectGuard: NSObject, URLSessionTaskDelegate, Sendable {

    // Completion-Handler-Variante: Die async-Variante dieser Methode brachte
    // den Swift-Compiler zum Absturz (Xcode 27.2, Dezember 2026).
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(Self.sanitized(request, originalURL: task.originalRequest?.url))
    }

    /// Die umgeleitete Anfrage – ohne `Authorization`, wenn das Ziel ein
    /// anderer Host ist oder die Verbindung von HTTPS auf HTTP wechselt.
    static func sanitized(_ request: URLRequest, originalURL: URL?) -> URLRequest {
        guard let originalURL, let target = request.url else { return request }

        let otherHost = OPDSClient.hostKey(originalURL) != OPDSClient.hostKey(target)
        let downgraded = originalURL.scheme?.lowercased() == "https"
            && target.scheme?.lowercased() != "https"

        guard otherHost || downgraded else { return request }

        var redirected = request
        redirected.setValue(nil, forHTTPHeaderField: "Authorization")
        return redirected
    }
}
