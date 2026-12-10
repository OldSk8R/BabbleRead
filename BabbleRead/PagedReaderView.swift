//
//  PagedReaderView.swift
//  BabbleRead
//

import SwiftUI
import UIKit

/// Blätterbare Seitenansicht auf Basis von `UIPageViewController`.
///
/// Ersetzt `TabView(.page)`: Deren interne Paging-Ansicht blieb gelegentlich
/// in Ruhe zwischen zwei Seiten stehen (im Debugger nachgewiesen: Versatz
/// 17,35 Seiten, weder Ziehen noch Ausrollen aktiv). Hier gehört die
/// Wischbewegung allein UIKit:
/// - SwiftUI-Aktualisierungen ändern nur den Inhalt der Seiten, nie die Position.
/// - Die aktuelle Seite wird erst gemeldet, wenn ein Wechsel vollständig
///   abgeschlossen ist.
/// - Eine Änderung von außen (z. B. Sprung) wird nie während einer laufenden
///   Wischbewegung angewendet.
struct PagedReaderView<Page: View>: UIViewControllerRepresentable {

    let pageCount: Int
    @Binding var currentPage: Int
    let pageContent: (Int) -> Page

    init(
        pageCount: Int,
        currentPage: Binding<Int>,
        @ViewBuilder pageContent: @escaping (Int) -> Page
    ) {
        self.pageCount = pageCount
        self._currentPage = currentPage
        self.pageContent = pageContent
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIViewController(context: Context) -> UIPageViewController {

        let pageViewController = UIPageViewController(
            transitionStyle: .scroll,
            navigationOrientation: .horizontal,
            options: [.interPageSpacing: 16]
        )

        pageViewController.dataSource = context.coordinator
        pageViewController.delegate = context.coordinator
        pageViewController.view.backgroundColor = .clear

        if let first = context.coordinator.controller(for: currentPage) {
            pageViewController.setViewControllers([first], direction: .forward, animated: false)
        }

        return pageViewController
    }

    func updateUIViewController(_ pageViewController: UIPageViewController, context: Context) {

        let coordinator = context.coordinator
        coordinator.parent = self

        // Inhalte der lebenden Seiten aktualisieren (Analyse, Übersetzung …)
        coordinator.refreshLiveControllers()

        // Sprung von außen – nie während einer Wischbewegung
        guard !coordinator.isTransitioning,
              coordinator.displayedIndex(in: pageViewController) != currentPage,
              let target = coordinator.controller(for: currentPage) else {
            return
        }

        let direction: UIPageViewController.NavigationDirection =
            currentPage > (coordinator.displayedIndex(in: pageViewController) ?? 0) ? .forward : .reverse

        pageViewController.setViewControllers([target], direction: direction, animated: false)

        // Controller der alten Umgebung freigeben – jeder hält ein Vollbild
        coordinator.prune(around: currentPage)
    }

    // MARK: - Coordinator

    final class Coordinator: NSObject, UIPageViewControllerDataSource, UIPageViewControllerDelegate {

        var parent: PagedReaderView
        private(set) var isTransitioning = false

        /// Seiten-Controller im Umfeld der aktuellen Seite (wiederverwendet)
        private var controllers: [Int: PageHostingController<Page>] = [:]

        init(parent: PagedReaderView) {
            self.parent = parent
        }

        func controller(for index: Int) -> PageHostingController<Page>? {

            guard index >= 0, index < parent.pageCount else { return nil }

            if let existing = controllers[index] {
                return existing
            }

            let controller = PageHostingController(index: index, rootView: parent.pageContent(index))
            controllers[index] = controller
            return controller
        }

        func refreshLiveControllers() {
            for (index, controller) in controllers {
                controller.rootView = parent.pageContent(index)
            }
        }

        func displayedIndex(in pageViewController: UIPageViewController) -> Int? {
            (pageViewController.viewControllers?.first as? PageHostingController<Page>)?.index
        }

        /// Nur das Umfeld der aktuellen Seite behalten – begrenzt den Speicher
        func prune(around index: Int) {
            controllers = controllers.filter { abs($0.key - index) <= 2 }
        }

        // MARK: Data Source

        func pageViewController(
            _ pageViewController: UIPageViewController,
            viewControllerBefore viewController: UIViewController
        ) -> UIViewController? {
            guard let index = (viewController as? PageHostingController<Page>)?.index else { return nil }
            return controller(for: index - 1)
        }

        func pageViewController(
            _ pageViewController: UIPageViewController,
            viewControllerAfter viewController: UIViewController
        ) -> UIViewController? {
            guard let index = (viewController as? PageHostingController<Page>)?.index else { return nil }
            return controller(for: index + 1)
        }

        // MARK: Delegate

        func pageViewController(
            _ pageViewController: UIPageViewController,
            willTransitionTo pendingViewControllers: [UIViewController]
        ) {
            isTransitioning = true
        }

        func pageViewController(
            _ pageViewController: UIPageViewController,
            didFinishAnimating finished: Bool,
            previousViewControllers: [UIViewController],
            transitionCompleted completed: Bool
        ) {
            isTransitioning = false

            guard let index = displayedIndex(in: pageViewController) else { return }

            prune(around: index)

            // Erst nach abgeschlossenem Wechsel melden
            if completed, parent.currentPage != index {
                parent.currentPage = index
            }
        }
    }
}

/// Hosting-Controller einer einzelnen Seite – kennt seinen Seitenindex.
final class PageHostingController<Content: View>: UIHostingController<Content> {

    let index: Int

    init(index: Int, rootView: Content) {
        self.index = index
        super.init(rootView: rootView)
        // Die Seite füllt den Bereich vollständig; Sicherheitsabstände regelt der Reader
        safeAreaRegions = []
        view.backgroundColor = .clear
    }

    @available(*, unavailable)
    @MainActor required dynamic init?(coder aDecoder: NSCoder) {
        fatalError("init(coder:) wird nicht unterstützt")
    }
}
