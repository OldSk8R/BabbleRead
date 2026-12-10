//
//  PerformanceLog.swift
//  BabbleRead
//

import Foundation
import os
import QuartzCore

/// Messpunkte für Instruments („Points of Interest“) und die Konsole.
///
/// In Instruments mit dem Template „Time Profiler“ oder „Animation Hitches“
/// erscheinen die Intervalle unter „Points of Interest“:
/// - `PageDecode` – Laden + Dekodieren einer Seite (Metadaten: prefetch/on-demand)
/// - `PageAnalysis` – Texterkennung inkl. Sprechblasen (läuft im Hintergrund)
/// - `AnalysisLoad` – Laden einer gespeicherten Analyse
/// - `TranslationLayout` – Schriftgrößen-Berechnung einer Übersetzung
/// - Ereignis `PageSettled` – Seitenwechsel abgeschlossen (cold/warm: Seite war (nicht) im Cache)
/// - Ereignis `Hitch` – (nur DEBUG) ein Frame hat deutlich zu lange gedauert
nonisolated enum PerformanceLog {

    static let logger = Logger(subsystem: "alex.hauth.BabbleRead", category: "Performance")
    static let signposter = OSSignposter(subsystem: "alex.hauth.BabbleRead", category: .pointsOfInterest)
}

#if DEBUG
/// Erkennt hängende Frames auf dem Main Thread während des Lesens.
///
/// Ein `CADisplayLink` meldet jeden Frame. Liegen zwischen zwei Frames mehr als
/// `threshold`, war der Main Thread blockiert – das sieht der Benutzer als Ruckeln.
final class FrameHitchMonitor: NSObject {

    private var displayLink: CADisplayLink?
    private var lastTimestamp: CFTimeInterval = 0
    private let threshold: CFTimeInterval = 0.05

    func start() {
        guard displayLink == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    func stop() {
        displayLink?.invalidate()
        displayLink = nil
        lastTimestamp = 0
    }

    @objc private func tick(_ link: CADisplayLink) {
        defer { lastTimestamp = link.timestamp }
        guard lastTimestamp > 0 else { return }

        let gap = link.timestamp - lastTimestamp
        if gap > threshold {
            let milliseconds = Int(gap * 1000)
            PerformanceLog.signposter.emitEvent("Hitch", "\(milliseconds) ms")
            PerformanceLog.logger.warning("Hänger auf dem Main Thread: \(milliseconds) ms")
        }
    }
}
#endif
