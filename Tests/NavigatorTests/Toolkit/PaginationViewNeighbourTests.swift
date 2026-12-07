//
//  Copyright 2026 Readium Foundation. All rights reserved.
//  Use of this source code is governed by the BSD-style license
//  available in the top-level LICENSE file of the project.
//

@testable import ReadiumNavigator
import Testing
import UIKit

/// The pages beside the one in view can be asked for after the open (`setPreload`), so a turn into the next resource
/// finds it loaded, and they never hold the page in view: it is reported as soon as it has loaded, before any
/// neighbour. Preloaded from the start, Gatefold's first page waited three to six seconds on its neighbours, so it
/// preloads none; with none, a turn into the next chapter waited 1.4 s for it to load (Gatefold's CI, iPad probe
/// 47744438975).
@MainActor struct PaginationViewNeighbourTests {
    /// A page whose `go` returns only when the test lets it, so a load can be caught under way.
    final class Page: UIView, PageView {
        let index: Int
        var held: CheckedContinuation<Void, Never>?
        var holds = false
        var went = false

        init(index: Int, frame: CGRect, holds: Bool) {
            self.index = index
            self.holds = holds
            super.init(frame: frame)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        func go(to location: PageLocation, animated: Bool) async {
            if holds { await withCheckedContinuation { held = $0 } }
            went = true
        }

        func letGo() { holds = false; held?.resume(); held = nil }
    }

    final class Pages: PaginationViewDelegate {
        var made: [Int: Page] = [:]
        var reports: [[Int]] = []
        var holding: Set<Int> = []

        func paginationView(_ paginationView: PaginationView, pageViewAtIndex index: Int) -> (UIView & PageView)? {
            let page = Page(index: index, frame: paginationView.bounds, holds: holding.contains(index))
            made[index] = page
            return page
        }

        func paginationViewDidUpdateViews(_ paginationView: PaginationView) {
            reports.append(paginationView.loadedViews.keys.sorted())
        }

        func paginationView(_ paginationView: PaginationView, positionCountAtIndex index: Int) -> Int { 1 }
    }

    private func pagination(pages: Int = 5, holding: Set<Int> = []) -> (UIWindow, PaginationView, Pages) {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 300, height: 400))
        let view = PaginationView(frame: window.bounds, preloadPreviousPositionCount: 0, preloadNextPositionCount: 0, isScrollEnabled: true)
        let delegate = Pages()
        delegate.holding = holding
        view.delegate = delegate
        window.addSubview(view)
        window.makeKeyAndVisible()
        view.reloadAtIndex(0, location: .start, pageCount: pages, readingProgression: .ltr)
        return (window, view, delegate)
    }

    /// Lets the main actor run the pagination's load task until `done`, at most a second.
    private func until(_ done: () -> Bool) async {
        for _ in 0 ..< 200 where !done() {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
    }

    @Test func aNeighbourAskedForAfterTheOpenLoadsBesideThePage() async {
        let (window, view, pages) = pagination()
        defer { window.isHidden = true; withExtendedLifetime(pages) {} }
        await until { !pages.reports.isEmpty }
        #expect(view.loadedViews.keys.sorted() == [0])
        view.setPreload(previous: 0, next: 1)
        await until { pages.made[1]?.went == true }
        #expect(view.loadedViews.keys.sorted() == [0, 1], "the next resource was loaded beside the page")
        #expect(view.currentIndex == 0)
    }

    @Test func thePageInViewIsReportedBeforeItsNeighbourHasLoaded() async {
        let (window, view, pages) = pagination(holding: [2])
        defer { window.isHidden = true; withExtendedLifetime(pages) {} }
        await until { !pages.reports.isEmpty }
        view.setPreload(previous: 0, next: 1)
        await until { pages.made[2] != nil || pages.made[1]?.went == true }
        pages.reports = []
        // A turn into the next resource: it is loaded already, and its own neighbour (held) loads after it.
        #expect(await view.goToIndex(1, location: .start, options: NavigatorGoOptions(animated: false)))
        await until { pages.made[2] != nil && !pages.reports.isEmpty }
        #expect(pages.reports.first == [1], "the page in view was reported before its neighbour loaded")
        #expect(pages.made[2]?.went == false, "the neighbour is still loading")
        pages.made[2]?.letGo()
        await until { pages.reports.count > 1 }
        #expect(pages.reports.last == [1, 2])
    }

    @Test func aJumpDropsTheNeighbourOfThePlaceItLeft() async {
        let (window, view, pages) = pagination()
        defer { window.isHidden = true; withExtendedLifetime(pages) {} }
        await until { !pages.reports.isEmpty }
        view.setPreload(previous: 0, next: 1)
        await until { pages.made[1]?.went == true }
        #expect(await view.goToIndex(3, location: .start, options: NavigatorGoOptions(animated: false)))
        await until { pages.made[4]?.went == true }
        #expect(view.loadedViews.keys.sorted() == [3, 4], "only the new place and its own neighbour stay loaded")
    }

    @Test func noNeighbourLoadsUntilOneIsAskedFor() async {
        let (window, view, pages) = pagination()
        defer { window.isHidden = true; withExtendedLifetime(pages) {} }
        await until { !pages.reports.isEmpty }
        #expect(await view.goToIndex(1, location: .start, options: NavigatorGoOptions(animated: false)))
        await until { pages.reports.count > 1 }
        #expect(view.loadedViews.keys.sorted() == [1])
    }
}
