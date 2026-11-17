//
//  TranslationDetailView.swift
//  ComicFlow
//
//  Created by Alex on 17.11.26.
//


import SwiftUI
import Translation

struct TranslationDetailView: View {

    let block: OCRTextBlock

    // Sprache des Original-Comics
    @State private var sourceLanguageIdentifier = "en"

    // Übersetzungszustand
    @State private var translatedText: String?
    @State private var isTranslating = false
    @State private var errorMessage: String?

    // Konfiguration für Apples Translation-Framework
    @State private var configuration:
        TranslationSession.Configuration?

    private var targetLanguageIdentifier: String {
        sourceLanguageIdentifier == "en" ? "de" : "en"
    }

    private var sourceLanguageName: String {
        sourceLanguageIdentifier == "en"
            ? "Englisch"
            : "Deutsch"
    }

    private var targetLanguageName: String {
        targetLanguageIdentifier == "en"
            ? "Englisch"
            : "Deutsch"
    }

    var body: some View {

        VStack(alignment: .leading, spacing: 18) {

            // Sprache des Comics auswählen
            Text("Sprache des Original-Comics")
                .font(.headline)

            Picker(
                "Comic-Sprache",
                selection: $sourceLanguageIdentifier
            ) {
                Text("Englisch").tag("en")
                Text("Deutsch").tag("de")
            }
            .pickerStyle(.segmented)

            Divider()

            // Originaltext
            Text("Original – \(sourceLanguageName)")
                .font(.headline)

            Text(block.text)
                .font(.title3)
                .frame(
                    maxWidth: .infinity,
                    alignment: .leading
                )

            Divider()

            // Übersetzung
            Text("Übersetzung – \(targetLanguageName)")
                .font(.headline)

            if let translatedText {

                Text(translatedText)
                    .font(.title3)
                    .frame(
                        maxWidth: .infinity,
                        alignment: .leading
                    )

            } else if isTranslating {

                ProgressView("Übersetze Comictext ...")

            } else {

                Text("Noch keine Übersetzung vorhanden.")
                    .foregroundStyle(.secondary)
            }

            if let errorMessage {

                Text(errorMessage)
                    .foregroundStyle(.red)
                    .font(.caption)
            }

            // Übersetzung starten
            Button {
                startTranslation()
            } label: {

                Label(
                    "Übersetzen",
                    systemImage: "translate"
                )
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .disabled(
                isTranslating || translatedText != nil
            )

            Spacer()
        }
        .padding()
        .frame(
            maxWidth: .infinity,
            maxHeight: .infinity,
            alignment: .topLeading
        )

        // Apple stellt hier die Übersetzungssitzung bereit
        .translationTask(configuration) { session in

            do {

                let response = try await session.translate(
                    block.text
                )

                translatedText = response.targetText

            } catch {

                errorMessage =
                    "Übersetzung fehlgeschlagen: " +
                    error.localizedDescription

                // Erneuten Versuch ermöglichen
                configuration = nil
            }

            isTranslating = false
        }

        // Bei einem Sprachwechsel alte Übersetzung löschen
        .onChange(of: sourceLanguageIdentifier) { _, _ in

            configuration = nil
            translatedText = nil
            errorMessage = nil
            isTranslating = false
        }
    }

    private func startTranslation() {

        translatedText = nil
        errorMessage = nil
        isTranslating = true

        let source = Locale.Language(
            identifier: sourceLanguageIdentifier
        )

        let target = Locale.Language(
            identifier: targetLanguageIdentifier
        )

        configuration = TranslationSession.Configuration(
            source: source,
            target: target
        )
    }
}
