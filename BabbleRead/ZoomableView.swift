//
//  ZoomableView.swift
//  BabbleRead
//

import SwiftUI
import UIKit
import Observation

/// Aktueller Zoomfaktor – für Inhalte, die unabhängig vom Zoom gleich groß
/// bleiben sollen (z. B. Markierungspunkte).
@Observable
final class ZoomState {
    var scale: CGFloat = 1
}

/// Macht SwiftUI-Inhalt per Pinch und Doppeltipp zoombar.
///
/// SwiftUI bietet keinen zoombaren ScrollView. Deshalb wird der Inhalt in
/// eine `UIScrollView` eingebettet – wie in der Fotos-App. Ohne Zoom ist die
/// Scroll View nicht verschiebbar, sodass Wischgesten an den umgebenden
/// `PagedReaderView` weitergehen und das Blättern normal funktioniert.
struct ZoomableView<Content: View>: UIViewRepresentable {

    /// Seitenverhältnis des Inhalts (z. B. Bildgröße). Der Inhalt wird
    /// im verfügbaren Platz eingepasst und zentriert.
    let contentSize: CGSize

    /// Inaktive Seiten (gerade nicht angezeigt) werden zurückgesetzt.
    let isActive: Bool

    /// Optional: erhält den aktuellen Zoomfaktor
    var zoomState: ZoomState?

    /// Einfacher Tap (kein Doppeltipp) – Position und Größe des Inhalts in
    /// ungezoomten Inhaltskoordinaten (wie die SwiftUI-Ansicht sie sieht)
    var onSingleTap: ((CGPoint, CGSize) -> Void)?

    /// Meldet nur Wechsel zwischen eingepasst (`false`) und gezoomt (`true`)
    var onZoomedChange: ((Bool) -> Void)?

    private let content: Content

    init(
        contentSize: CGSize,
        isActive: Bool,
        zoomState: ZoomState? = nil,
        onSingleTap: ((CGPoint, CGSize) -> Void)? = nil,
        onZoomedChange: ((Bool) -> Void)? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.contentSize = contentSize
        self.isActive = isActive
        self.zoomState = zoomState
        self.onSingleTap = onSingleTap
        self.onZoomedChange = onZoomedChange
        self.content = content()
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(host: UIHostingController(rootView: content))
    }

    func makeUIView(context: Context) -> ZoomingScrollView {
        let host = context.coordinator.host
        host.safeAreaRegions = []
        host.view.backgroundColor = .clear

        let scrollView = ZoomingScrollView(zoomedView: host.view)
        scrollView.contentAspectSize = contentSize
        scrollView.onZoomChange = { [weak zoomState] scale in
            zoomState?.scale = scale
        }
        scrollView.onSingleTap = onSingleTap
        scrollView.onZoomedChange = onZoomedChange
        return scrollView
    }

    func updateUIView(_ scrollView: ZoomingScrollView, context: Context) {
        context.coordinator.host.rootView = content
        scrollView.contentAspectSize = contentSize
        scrollView.onSingleTap = onSingleTap
        scrollView.onZoomedChange = onZoomedChange

        if !isActive {
            scrollView.resetZoom()
        }
    }

    final class Coordinator {
        let host: UIHostingController<Content>

        init(host: UIHostingController<Content>) {
            self.host = host
        }
    }
}

final class ZoomingScrollView: UIScrollView, UIScrollViewDelegate {

    private let zoomedView: UIView
    private var laidOutBoundsSize: CGSize = .zero

    private let doubleTapZoomScale: CGFloat = 2.5

    var onZoomChange: ((CGFloat) -> Void)?
    var onSingleTap: ((CGPoint, CGSize) -> Void)?
    var onZoomedChange: ((Bool) -> Void)?

    /// Zuletzt gemeldeter Zustand – gemeldet wird nur bei einem Wechsel,
    /// nicht bei jedem Frame des Pinch
    private var isZoomed = false

    /// Toleranz für Fließkomma-Abweichungen und das Zurückfedern an der
    /// Mindestgröße: erst darüber gilt die Seite als gezoomt
    static let zoomTolerance: CGFloat = 0.01

    static func isZoomed(scale: CGFloat, minimum: CGFloat) -> Bool {
        scale > minimum + zoomTolerance
    }

    var contentAspectSize: CGSize = .zero {
        didSet {
            if oldValue != contentAspectSize {
                layoutForCurrentBounds()
            }
        }
    }

    init(zoomedView: UIView) {
        self.zoomedView = zoomedView
        super.init(frame: .zero)

        delegate = self
        minimumZoomScale = 1
        maximumZoomScale = 4
        showsHorizontalScrollIndicator = false
        showsVerticalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
        decelerationRate = .fast
        backgroundColor = .clear

        addSubview(zoomedView)

        let doubleTap = UITapGestureRecognizer(
            target: self,
            action: #selector(handleDoubleTap(_:))
        )
        doubleTap.numberOfTapsRequired = 2
        // Einfache Taps auf OCR-Bereiche nicht verzögern
        doubleTap.delaysTouchesEnded = false
        addGestureRecognizer(doubleTap)

        // Einfacher Tap erst, wenn klar ist, dass kein Doppeltipp folgt –
        // sonst blitzen die Bedienleisten beim Doppeltipp-Zoom kurz auf
        let singleTap = UITapGestureRecognizer(
            target: self,
            action: #selector(handleSingleTap(_:))
        )
        singleTap.cancelsTouchesInView = false
        singleTap.require(toFail: doubleTap)
        addGestureRecognizer(singleTap)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) wird nicht unterstützt")
    }

    override func layoutSubviews() {
        super.layoutSubviews()

        // Bei Rotation oder Größenänderung des Fensters neu einpassen
        if bounds.size != laidOutBoundsSize {
            layoutForCurrentBounds()
        }
    }

    func resetZoom() {
        if zoomScale != minimumZoomScale {
            setZoomScale(minimumZoomScale, animated: false)
        }
    }

    /// Passt den Inhalt per Aspect-Fit in die aktuelle Größe ein.
    private func layoutForCurrentBounds() {
        laidOutBoundsSize = bounds.size

        guard bounds.width > 0, bounds.height > 0,
              contentAspectSize.width > 0, contentAspectSize.height > 0 else {
            return
        }

        zoomScale = minimumZoomScale

        let scale = min(
            bounds.width / contentAspectSize.width,
            bounds.height / contentAspectSize.height
        )

        let fittedSize = CGSize(
            width: (contentAspectSize.width * scale).rounded(.down),
            height: (contentAspectSize.height * scale).rounded(.down)
        )

        zoomedView.frame = CGRect(origin: .zero, size: fittedSize)
        contentSize = fittedSize
        centerContent()
    }

    /// Hält den Inhalt zentriert, solange er kleiner als der sichtbare Bereich ist.
    private func centerContent() {
        let horizontal = max(0, (bounds.width - contentSize.width) / 2)
        let vertical = max(0, (bounds.height - contentSize.height) / 2)

        contentInset = UIEdgeInsets(
            top: vertical,
            left: horizontal,
            bottom: vertical,
            right: horizontal
        )
    }

    @objc private func handleSingleTap(_ gesture: UITapGestureRecognizer) {
        onSingleTap?(gesture.location(in: zoomedView), zoomedView.bounds.size)
    }

    @objc private func handleDoubleTap(_ gesture: UITapGestureRecognizer) {

        if zoomScale > minimumZoomScale {
            setZoomScale(minimumZoomScale, animated: true)
            return
        }

        // Auf die angetippte Stelle zoomen
        let point = gesture.location(in: zoomedView)
        let size = CGSize(
            width: bounds.width / doubleTapZoomScale,
            height: bounds.height / doubleTapZoomScale
        )

        zoom(
            to: CGRect(
                x: point.x - size.width / 2,
                y: point.y - size.height / 2,
                width: size.width,
                height: size.height
            ),
            animated: true
        )
    }

    // MARK: - UIScrollViewDelegate

    func viewForZooming(in scrollView: UIScrollView) -> UIView? {
        zoomedView
    }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        centerContent()
        onZoomChange?(zoomScale)

        let zoomed = Self.isZoomed(scale: zoomScale, minimum: minimumZoomScale)
        if zoomed != isZoomed {
            isZoomed = zoomed
            onZoomedChange?(zoomed)
        }
    }
}
