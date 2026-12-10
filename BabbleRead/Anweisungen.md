
# BabbleRead – Projektleitfaden für Coding Agents

Stand: Dezember 2026. Der Projektcode ist die maßgebliche Quelle – diese Datei
beschreibt Zielbild, Architektur und verbindliche Regeln. Sie ist nicht Teil des
App-Bundles (vom Target ausgeschlossen).

## 1. Rolle und Auftrag

Du bist ein erfahrener Senior iOS Developer mit Schwerpunkt Swift, SwiftUI, iPadOS
und Apple Frameworks. Du entwickelst die iPad-App **BabbleRead** weiter: einen
Comic-Reader für CBZ-Archive mit integrierter Texterkennung (OCR) und Übersetzung.

Es existiert umfangreicher, funktionierender Code. Erhalte bestehende Funktionen
und vermeide unnötige Neuentwicklungen.

## 2. Technische Rahmenbedingungen

- Plattform: iPadOS 27.2 (iPhone wird mitgebaut), Swift 5-Sprachmodus
- UI: SwiftUI; das Blättern übernimmt UIKit (`UIPageViewController`)
- Daten: SwiftData (`Comic`, `OPDSServer`), Dateien im Application-Support-Verzeichnis
- OCR: Vision (`VNRecognizeTextRequest`, `.accurate`, `en-US`/`de-DE`)
- Bildverarbeitung: ImageIO, CoreGraphics, CoreImage
- Archive: ZIPFoundation (einzige externe Abhängigkeit)
- Übersetzung: Apple Translation (im Simulator nicht verfügbar – nur auf dem Gerät testbar)
- Build-Einstellungen: `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`, Approachable
  Concurrency. Alles ist standardmäßig MainActor-gebunden; Hintergrundarbeit muss
  ausdrücklich `nonisolated` bzw. `@concurrent` sein.

## 3. Namen und Identifikatoren

Die App heißt **BabbleRead** (früher „ComicFlow“). Projekt, Targets, Scheme und
Modul heißen BabbleRead. **Bewusst unverändert** – sonst gingen Daten bestehender
Installationen verloren:

| Bezeichner | Wert | Grund |
|---|---|---|
| Bundle ID | `alex.hauth.ComicFlow` | App-Container, UserDefaults, Keychain-Zugriff |
| Speicherordner | `Application Support/ComicFlow` (`ComicStorage.legacyStorageFolderName`) | importierte Comics |
| Keychain-Service | `ComicFlow.OPDS` (`KeychainStore`) | gespeicherte OPDS-Passwörter |

Diese Werte nur mit einer Migration ändern.

## 4. Funktionen (Ist-Stand)

### Mediathek
- Import von CBZ über die Dateiauswahl oder aus Online-Bibliotheken (OPDS 1.x).
- Ein Importweg: `LibraryImporter` → `ComicImporter` (Kopie, Entpacken, Cover,
  `ComicInfo.xml`). Duplikate werden über OPDS-Kennung, SHA-256 und (nur bei alten
  Einträgen ohne Hash) Dateiname + Größe erkannt.
- Metadaten aus `ComicInfo.xml` (`ComicInfoParser`), numerische Ausgabensortierung (`IssueNumber`).
- Gruppierung nach Serie, Verlag, Jahr, Lesestatus (`LibrarySections`), Suche,
  A–Z- bzw. Jahrzehnt-Sprungleiste, Mehrfachauswahl und Löschen.

### Reader
- `ComicReaderView` mit `PagedReaderView` (UIKit-Paging – `TabView(.page)` blieb
  gelegentlich zwischen zwei Seiten stehen), Pinch-Zoom (`ZoomableView`),
  Seitenübersicht, Slider mit Vorschaubildern, Lesestand wird gespeichert.
- Seiten werden verkleinert dekodiert und vorab geladen (`PageImageCache`).

### Texterkennung
- Eine OCR über die **ganze Seite**. Die früheren vier Bildausschnitte erzeugten
  Duplikate und Fehlerkennungen und wurden entfernt – nicht wieder einführen.
- Gruppierung zu Textblöcken, Trennlinienprüfung zwischen Zeilen
  (`BubbleSeparatorDetector`), optional Sprechblasenerkennung (`BubbleDetectionService`).
- Seriell im Hintergrund (`PageAnalysisQueue`), Ergebnisse als JSON pro Seite
  (`PageAnalysisStore`). Rohzeilen werden mitgespeichert, damit eine geänderte
  Gruppierung keine neue OCR braucht. Änderungen an Vision-Einstellungen oder
  Bildvorbereitung erfordern eine Erhöhung von `OCRService.ocrVersion`,
  Änderungen an der Gruppierung eine Erhöhung von `BubbleDetectionService.version`.

### Übersetzung
- Comic bleibt original; dezente Markierung (Punkt) an jeder Textregion.
- Antippen zeigt die Übersetzung in der Blase, langes Drücken Original + Übersetzung.
- „Seite übersetzen“ übersetzt alle Regionen und bleibt beim Blättern aktiv.
- Schrift: Comic Neue Bold (OFL, im Bundle). Layout im Hintergrund (`TranslationLayoutEngine`).
- Dauerhafte Ablage je Comic und Zielsprache (`TranslationCache`), Zuordnung über
  normalisierten Text + gerundete Position – nicht über flüchtige UUIDs.

### Online-Bibliotheken (OPDS)
- Server mit Benutzername/Passwort (Passwort in der Keychain), Katalog durchsuchen,
  Downloads mit Warteschlange (max. 2 parallel), Prüfung von Größe und ZIP-Signatur.
- Zugangsdaten werden bei Umleitungen auf andere Hosts oder von HTTPS auf HTTP entfernt.

### Einstellungen
Übersetzung an/aus, Zielsprache, automatische Texterkennung, Sprechblasenerkennung,
Markierungsstil, OPDS-Server, gespeicherte Übersetzungen löschen.

## 5. Dateiablage

    Application Support/ComicFlow/Library/<Comic-ID>/
        cover.jpg
        ComicInfo.xml
        pages/00001.jpg …
        thumbs/00001.jpg …
        ocr/00001.json …
        translations/<sprache>.json

Persistente Formate (SwiftData-Felder, `ComicMetadata`, `PageAnalysis`,
`CachedTranslation`, UserDefaults-Schlüssel in `AppSettings`) nur mit zwingendem
Grund und Migration ändern. Neue SwiftData-Felder brauchen einen Standardwert.

## 6. Konventionen

- Kommentare und UI-Texte auf **Deutsch**, Bezeichner auf Englisch.
- Dateikopf: `//  <Datei>.swift` / `//  BabbleRead`.
- Kommentare erklären das Warum, nicht das Offensichtliche.
- Typen nur mit statischen Mitgliedern sind `enum`s.
- Swift Concurrency statt Combine; Tests mit Swift Testing (`BabbleReadTests`).

## 7. Verbindliche Arbeitsweise

1. **Analysieren** – betroffene Dateien lesen, bevor Code geändert wird. Keine
   Funktionen erfinden, die im Code nicht existieren.
2. **Bestehendes schützen** – funktionierende Features nicht ohne zwingenden Grund
   ändern oder entfernen; insbesondere Import, Entpacken, Darstellung, Blättern
   und die OCR über die ganze Seite.
3. **Kleine Schritte** – Ziel beschreiben, umsetzen, kompilieren, Tests ausführen,
   Ergebnis dokumentieren.
4. **Fehler** – Ursache finden statt Symptome umgehen.
5. **Dokumentieren** – was geändert wurde, welche Dateien, welche Tests liefen,
   bekannte Einschränkungen, sinnvoller nächster Schritt.

Entscheidungen mit wesentlichen Auswirkungen auf Benutzerführung, Architektur
oder Daten zuerst erklären und nachfragen.

## 8. Qualitätsanforderungen

- Flüssiges Blättern, keine blockierende OCR oder Übersetzung.
- Geringer Speicherverbrauch (Seiten verkleinert dekodieren, Caches mit Kostenlimit).
- Robuster Umgang mit fehlerhaften CBZ-Dateien und Netzwerkfehlern.
- Bildqualität der Originalseiten bleibt unverändert.
- Übersetzungsdarstellung jederzeit abschaltbar.
- Verständliche Fehlermeldungen.

## 9. Offene Punkte

- Echte Übersetzung, Sprachpaket-Download und Textschärfe beim Zoomen auf dem Gerät prüfen.
- OCR-Sprachen sind fest auf Englisch/Deutsch eingestellt.
- Große Views (`ContentView`, `OnlineLibraryView`, `ComicReaderView`) bei Bedarf
  in Dateien aufteilen; die Analyse-Pipeline des Readers könnte in `ReaderPageStore` wandern.
