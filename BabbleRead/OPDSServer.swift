//
//  OPDSServer.swift
//  BabbleRead
//

import Foundation
import Security
import SwiftData

/// Ein konfigurierter OPDS-Server (Online-Bibliothek).
///
/// Das Passwort wird **nicht** hier gespeichert, sondern in der iOS-Keychain
/// (`KeychainStore`), verknüpft über die Server-ID.
@Model
final class OPDSServer {

    @Attribute(.unique) var id: UUID
    var name: String

    /// Root-URL des OPDS-Katalogs, z. B. `http://192.168.1.112:8083/opds`
    var catalogURLString: String

    var username: String?
    var isEnabled: Bool = true
    var isPreferred: Bool = false
    var createdAt: Date = Date.now

    init(name: String, catalogURLString: String, username: String? = nil) {
        self.id = UUID()
        self.name = name
        self.catalogURLString = catalogURLString
        self.username = username
    }

    var catalogURL: URL? {
        OPDSServer.normalizedURL(from: catalogURLString)
    }

    /// Zugangsdaten für Netzwerkanfragen (Passwort aus der Keychain).
    /// Ein fehlender Keychain-Eintrag bedeutet ein leeres Passwort – manche
    /// Server (z. B. Calibre-Web) erlauben Konten ohne Passwort.
    var credentials: OPDSCredentials? {
        guard let username, !username.isEmpty else { return nil }
        return OPDSCredentials(username: username, password: KeychainStore.password(for: id) ?? "")
    }

    /// Client mit den Zugangsdaten dieses Servers
    func makeClient(catalogURL: URL) -> OPDSClient {
        OPDSClient(catalogURL: catalogURL, credentials: credentials)
    }

    /// Ergänzt ein fehlendes Schema (`http://`) und entfernt Leerzeichen.
    /// Gibt nur URLs mit Host und http/https-Schema zurück.
    static func normalizedURL(from text: String) -> URL? {
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }

        if !value.lowercased().hasPrefix("http://") && !value.lowercased().hasPrefix("https://") {
            value = "http://" + value
        }

        guard let url = URL(string: value),
              let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              url.host() != nil else {
            return nil
        }
        return url
    }
}

/// Benutzername + Passwort für HTTP-Basic-Authentifizierung
nonisolated struct OPDSCredentials: Sendable, Equatable {
    let username: String
    let password: String

    var basicAuthorizationHeader: String {
        "Basic " + Data("\(username):\(password)".utf8).base64EncodedString()
    }
}

/// Speichert OPDS-Passwörter sicher in der iOS-Keychain.
nonisolated enum KeychainStore {

    /// Name aus der Zeit, als die App noch „ComicFlow“ hieß. Darf nicht
    /// umbenannt werden – sonst sind die gespeicherten Passwörter
    /// bestehender Installationen nicht mehr auffindbar.
    private static let service = "ComicFlow.OPDS"

    private static func query(for serverID: UUID) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: serverID.uuidString
        ]
    }

    static func password(for serverID: UUID) -> String? {
        var query = query(for: serverID)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    /// Speichert oder ersetzt das Passwort; leeres Passwort löscht den Eintrag.
    @discardableResult
    static func setPassword(_ password: String?, for serverID: UUID) -> Bool {
        guard let password, !password.isEmpty else {
            return deletePassword(for: serverID)
        }

        let data = Data(password.utf8)
        let query = query(for: serverID)
        // Auch im Hintergrund nach dem ersten Entsperren nutzbar (z. B. für laufende Downloads)
        let accessibility = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let update: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: accessibility
        ]

        let status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        if status == errSecSuccess {
            return true
        }

        guard status == errSecItemNotFound else { return false }

        var item = query
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = accessibility
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }

    @discardableResult
    static func deletePassword(for serverID: UUID) -> Bool {
        let status = SecItemDelete(query(for: serverID) as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }
}
