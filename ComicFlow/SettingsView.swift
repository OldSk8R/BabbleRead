//
//  SettingsView.swift
//  BabbleRead
//

import SwiftUI
import Translation

/// Einstellungen für Texterkennung und Übersetzung.
struct SettingsView: View {

    @Environment(\.dismiss) private var dismiss

    /// Wird nach dem Löschen der Übersetzungen aufgerufen – der geöffnete
    /// Reader verwirft damit seinen Speicher-Cache.
    private let onTranslationsDeleted: (() -> Void)?

    init(onTranslationsDeleted: (() -> Void)? = nil) {
        self.onTranslationsDeleted = onTranslationsDeleted
    }

    @AppStorage(AppSettings.Key.translationEnabled)
    private var translationEnabled = AppSettings.translationEnabledDefault

    @AppStorage(AppSettings.Key.targetLanguage)
    private var targetLanguage = AppSettings.targetLanguageDefault

    @AppStorage(AppSettings.Key.detectBubbles)
    private var detectBubbles = AppSettings.detectBubblesDefault

    @AppStorage(AppSettings.Key.autoRecognizeText)
    private var autoRecognizeText = AppSettings.autoRecognizeTextDefault

    @AppStorage(AppSettings.Key.markerStyle)
    private var markerStyle = AppSettings.markerStyleDefault

    @State private var languages: [String] = []
    @State private var confirmingDeletion = false
    @State private var deletionMessage: String?

    var body: some View {
        NavigationStack {
            Form {

                Section {
                    NavigationLink {
                        OPDSServerListView()
                    } label: {
                        Label("Online-Bibliotheken", systemImage: "network")
                    }
                } footer: {
                    Text("OPDS-Server (z. B. Calibre-Web, Komga, Kavita), aus denen Comics geladen werden können.")
                }

                Section {
                    Toggle("Übersetzungsfunktion", isOn: $translationEnabled)
                } footer: {
                    Text("Ausgeschaltet verhält sich BabbleRead wie ein reiner Comic-Reader – ohne Texterkennung und Markierungen.")
                }

                Group {
                    Section("Übersetzung") {
                        Picker("Zielsprache", selection: $targetLanguage) {
                            ForEach(languageOptions, id: \.self) { identifier in
                                Text(Self.displayName(for: identifier)).tag(identifier)
                            }
                        }
                    }

                    Section {
                        Toggle("Sprechblasen automatisch erkennen", isOn: $detectBubbles)
                        Toggle("Text beim Öffnen einer Seite erkennen", isOn: $autoRecognizeText)
                    } header: {
                        Text("Texterkennung")
                    } footer: {
                        Text("Die Sprechblasenerkennung fasst den Text einer Blase zusammen und platziert Übersetzungen innerhalb der Blase. Ohne sie werden die Textbereiche der Texterkennung direkt verwendet.")
                    }

                    Section {
                        Picker("Markierung erkannter Texte", selection: $markerStyle) {
                            ForEach(MarkerStyle.allCases) { style in
                                Text(style.title).tag(style)
                            }
                        }
                    } header: {
                        Text("Darstellung")
                    } footer: {
                        Text("Übersetzbare Texte erhalten einen kleinen Punkt. „Deutlich“ tönt zusätzlich den antippbaren Bereich leicht ein.")
                    }

                    Section {
                        Button("Gespeicherte Übersetzungen löschen", role: .destructive) {
                            confirmingDeletion = true
                        }
                    } footer: {
                        if let deletionMessage {
                            Text(deletionMessage)
                        }
                    }
                }
                .disabled(!translationEnabled)
            }
            .navigationTitle("Einstellungen")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Fertig") {
                        dismiss()
                    }
                }
            }
            .confirmationDialog(
                "Alle gespeicherten Übersetzungen löschen?",
                isPresented: $confirmingDeletion,
                titleVisibility: .visible
            ) {
                Button("Löschen", role: .destructive) {
                    onTranslationsDeleted?()
                    TranslationCache.removeAllStoredTranslations()
                    deletionMessage = "Gespeicherte Übersetzungen wurden gelöscht."
                }
            } message: {
                Text("Erkannte Texte bleiben erhalten. Übersetzungen werden bei Bedarf neu erstellt.")
            }
            .task {
                await loadLanguages()
            }
        }
    }

    /// Häufige Sprachen zuerst, dann alphabetisch. Die aktuelle Auswahl ist
    /// immer enthalten, auch bevor die Liste geladen ist.
    private var languageOptions: [String] {
        var options = languages.isEmpty ? AppSettings.commonLanguages : languages

        if !options.contains(targetLanguage) {
            options.insert(targetLanguage, at: 0)
        }

        let common = AppSettings.commonLanguages.filter(options.contains)
        let others = options
            .filter { !common.contains($0) }
            .sorted { Self.displayName(for: $0) < Self.displayName(for: $1) }

        return common + others
    }

    private func loadLanguages() async {
        let supported = await LanguageAvailability().supportedLanguages
        var seen = Set<String>()

        languages = supported
            .map(\.minimalIdentifier)
            .filter { seen.insert($0).inserted }
    }

    static func displayName(for identifier: String) -> String {
        Locale.current.localizedString(forIdentifier: identifier)?
            .capitalized(with: Locale.current) ?? identifier
    }
}

#Preview {
    SettingsView()
}
