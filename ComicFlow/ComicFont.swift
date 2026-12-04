//
//  ComicFont.swift
//  ComicFlow
//

import SwiftUI
import UIKit
import CoreText

/// Schrift für eingeblendete Übersetzungen: „Comic Neue Bold“
/// (SIL Open Font License 1.1, siehe Fonts/ComicNeue-OFL.txt).
///
/// Die Schrift wird zur Laufzeit registriert – dadurch ist kein
/// `UIAppFonts`-Eintrag in der Info.plist nötig. Ist sie nicht verfügbar,
/// wird SF Pro Rounded verwendet.
enum ComicFont {

    static let postScriptName = "ComicNeue-Bold"

    /// Einmal beim App-Start aufrufen.
    static func register() {
        guard UIFont(name: postScriptName, size: 12) == nil,
              let url = Bundle.main.url(forResource: postScriptName, withExtension: "ttf")
                ?? Bundle.main.url(forResource: postScriptName, withExtension: "ttf", subdirectory: "Fonts") else {
            return
        }

        CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
    }

    static func uiFont(size: CGFloat) -> UIFont {
        if let font = UIFont(name: postScriptName, size: size) {
            return font
        }

        let system = UIFont.systemFont(ofSize: size, weight: .semibold)
        let rounded = system.fontDescriptor.withDesign(.rounded) ?? system.fontDescriptor
        return UIFont(descriptor: rounded, size: size)
    }

    static func font(size: CGFloat) -> Font {
        Font(uiFont(size: size))
    }
}

/// Berechnet die größte Schriftgröße, mit der ein Text in eine Fläche passt.
///
/// Gemessen wird mit derselben Schrift, Ausrichtung und demselben
/// Zeilenumbruch wie bei der Darstellung. Ergebnisse werden zwischengespeichert,
/// da sich Text und Fläche beim Zoomen nicht ändern.
enum TranslationTextLayout {

    private static var cache: [String: CGFloat?] = [:]

    /// - Returns: Schriftgröße oder `nil`, wenn der Text selbst mit
    ///   `minimum` nicht in die Fläche passt
    static func fittingFontSize(
        for text: String,
        in size: CGSize,
        maximum: CGFloat,
        minimum: CGFloat
    ) -> CGFloat? {

        guard size.width > 4, size.height > 4, maximum >= minimum else {
            return nil
        }

        let key = "\(text)|\(Int(size.width))x\(Int(size.height))|\(Int(maximum * 10))|\(Int(minimum * 10))"

        if let cached = cache[key] {
            return cached
        }

        let result: CGFloat?

        if fits(text, in: size, fontSize: maximum) {
            result = maximum
        } else if !fits(text, in: size, fontSize: minimum) {
            result = nil
        } else {
            // Binärsuche: 10 Schritte reichen für eine Genauigkeit < 0,1 pt
            var low = minimum
            var high = maximum

            for _ in 0..<10 {
                let middle = (low + high) / 2
                if fits(text, in: size, fontSize: middle) {
                    low = middle
                } else {
                    high = middle
                }
            }

            result = low
        }

        if cache.count > 2000 {
            cache.removeAll()
        }
        cache[key] = result
        return result
    }

    private static func fits(_ text: String, in size: CGSize, fontSize: CGFloat) -> Bool {

        let font = ComicFont.uiFont(size: fontSize)

        // Kein Wort darf breiter als die Fläche sein – sonst würde es
        // mitten im Wort umbrechen
        let longestWord = text
            .split(whereSeparator: \.isWhitespace)
            .map { ($0 as Substring).size(with: font) }
            .max() ?? 0

        guard longestWord <= size.width else {
            return false
        }

        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byWordWrapping

        let bounds = NSAttributedString(
            string: text,
            attributes: [.font: font, .paragraphStyle: paragraph]
        )
        .boundingRect(
            with: CGSize(width: size.width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            context: nil
        )

        return ceil(bounds.height) <= size.height
    }
}

private extension Substring {
    func size(with font: UIFont) -> CGFloat {
        ceil((String(self) as NSString).size(withAttributes: [.font: font]).width)
    }
}
