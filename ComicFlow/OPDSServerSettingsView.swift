//
//  OPDSServerSettingsView.swift
//  BabbleRead
//

import SwiftUI
import SwiftData

/// Liste der konfigurierten OPDS-Server (Einstellungen → Online-Bibliotheken)
struct OPDSServerListView: View {

    @Environment(\.modelContext) private var modelContext
    @Query(sort: \OPDSServer.createdAt) private var servers: [OPDSServer]

    @State private var editingServer: OPDSServer?
    @State private var addingServer = false

    var body: some View {
        List {
            if servers.isEmpty {
                ContentUnavailableView {
                    Label("Keine Online-Bibliotheken", systemImage: "network")
                } description: {
                    Text("Füge einen OPDS-Server hinzu, z. B. Calibre-Web, Komga oder Kavita in deinem Heimnetz.")
                }
            }

            ForEach(servers) { server in
                Button {
                    editingServer = server
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(server.name)
                                    .foregroundStyle(.primary)
                                if server.isPreferred {
                                    Image(systemName: "star.fill")
                                        .font(.caption)
                                        .foregroundStyle(.yellow)
                                        .accessibilityLabel("Bevorzugt")
                                }
                            }
                            Text(server.catalogURLString)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if !server.isEnabled {
                            Text("Deaktiviert")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .onDelete(perform: delete)
        }
        .navigationTitle("Online-Bibliotheken")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    addingServer = true
                } label: {
                    Label("Server hinzufügen", systemImage: "plus")
                }
            }
        }
        .sheet(isPresented: $addingServer) {
            OPDSServerEditView(server: nil)
        }
        .sheet(item: $editingServer) { server in
            OPDSServerEditView(server: server)
        }
    }

    private func delete(at offsets: IndexSet) {
        let removed = offsets.map { servers[$0] }
        removed.forEach(modelContext.delete)

        // Passwörter erst nach erfolgreichem Speichern entfernen – sonst
        // bliebe bei einem Fehler der Server ohne sein Passwort zurück
        if (try? modelContext.save()) != nil {
            removed.forEach { KeychainStore.deletePassword(for: $0.id) }
        }
    }
}

/// Server hinzufügen oder bearbeiten – inkl. Verbindungstest
struct OPDSServerEditView: View {

    /// nil = neuer Server
    let server: OPDSServer?

    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Query private var allServers: [OPDSServer]

    @State private var name = ""
    @State private var urlText = ""
    @State private var username = ""
    @State private var password = ""
    @State private var isEnabled = true
    @State private var isPreferred = false

    @State private var testState: TestState = .idle
    @FocusState private var focusedField: Field?

    private enum Field {
        case name, url, username, password
    }

    private enum TestState: Equatable {
        case idle
        case running
        case success(String)
        case failure(String)
    }

    private static let testResultID = "testResult"

    private var normalizedURL: URL? {
        OPDSServer.normalizedURL(from: urlText)
    }

    private var canSave: Bool {
        !name.trimmingCharacters(in: .whitespaces).isEmpty && normalizedURL != nil
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                Form {
                    Section {
                        TextField("Name", text: $name, prompt: Text("z. B. Comics zu Hause"))
                            .focused($focusedField, equals: .name)
                        TextField("Katalog-URL", text: $urlText, prompt: Text("http://192.168.1.20:8083/opds"))
                            .focused($focusedField, equals: .url)
                            .keyboardType(.URL)
                            .textContentType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    } header: {
                        Text("Server")
                    } footer: {
                        Text("Die Adresse des OPDS-Katalogs. Unverschlüsselte Verbindungen (http) sind nur im Heimnetz möglich.")
                    }

                    Section {
                        TextField("Benutzername", text: $username)
                            .focused($focusedField, equals: .username)
                            .textContentType(.username)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        SecureField("Passwort", text: $password)
                            .focused($focusedField, equals: .password)
                            .textContentType(.password)
                    } header: {
                        Text("Anmeldung (optional)")
                    } footer: {
                        Text("Das Passwort wird sicher im Schlüsselbund des iPads gespeichert.")
                    }

                    Section {
                        Toggle("Aktiviert", isOn: $isEnabled)
                        Toggle("Bevorzugter Server", isOn: $isPreferred)
                    }

                    Section {
                        Button {
                            // Tastatur schließen, damit das Ergebnis sichtbar wird
                            focusedField = nil
                            Task { await testConnection() }
                        } label: {
                            HStack {
                                Text("Verbindung testen")
                                Spacer()
                                if testState == .running {
                                    ProgressView()
                                }
                            }
                        }
                        .disabled(normalizedURL == nil || testState == .running)

                        switch testState {
                        case .success(let title):
                            Label("Verbunden mit „\(title)“", systemImage: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                                .id(Self.testResultID)
                        case .failure(let message):
                            Label(message, systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                                .id(Self.testResultID)
                        default:
                            EmptyView()
                        }
                    }
                }
                .onChange(of: testState) {
                    switch testState {
                    case .success, .failure:
                        withAnimation { proxy.scrollTo(Self.testResultID, anchor: .bottom) }
                    default:
                        break
                    }
                }
            }
            .navigationTitle(server == nil ? "Server hinzufügen" : "Server bearbeiten")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Abbrechen") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Sichern") { save() }
                        .disabled(!canSave)
                }
            }
            .onAppear(perform: load)
            .onChange(of: urlText) { testState = .idle }
            .onChange(of: username) { testState = .idle }
            .onChange(of: password) { testState = .idle }
        }
    }

    private func load() {
        guard let server else { return }
        name = server.name
        urlText = server.catalogURLString
        username = server.username ?? ""
        password = KeychainStore.password(for: server.id) ?? ""
        isEnabled = server.isEnabled
        isPreferred = server.isPreferred
    }

    private func testConnection() async {
        guard let url = normalizedURL else {
            testState = .failure(OPDSError.invalidURL.localizedDescription)
            return
        }

        testState = .running
        let credentials = username.isEmpty ? nil : OPDSCredentials(username: username, password: password)

        do {
            let title = try await OPDSClient(catalogURL: url, credentials: credentials).testConnection(url)
            testState = .success(title)
        } catch {
            testState = .failure(error.localizedDescription)
        }
    }

    private func save() {
        guard let url = normalizedURL else { return }

        let target = server ?? OPDSServer(name: name, catalogURLString: url.absoluteString)
        if server == nil {
            modelContext.insert(target)
        }

        target.name = name.trimmingCharacters(in: .whitespaces)
        target.catalogURLString = url.absoluteString
        target.username = username.isEmpty ? nil : username
        target.isEnabled = isEnabled
        target.isPreferred = isPreferred

        // Nur ein bevorzugter Server
        if isPreferred {
            for other in allServers where other.id != target.id {
                other.isPreferred = false
            }
        }

        KeychainStore.setPassword(username.isEmpty ? nil : password, for: target.id)
        try? modelContext.save()
        dismiss()
    }
}
