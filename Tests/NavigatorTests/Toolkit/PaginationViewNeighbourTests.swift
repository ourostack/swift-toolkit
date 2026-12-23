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
        /// What the pagination last told it (`setInView`), nil before it said.
        var inView: Bool?

        init(index: Int, frame: CGRect, holds: Bool) {
            self.index = index
            self.holds = holds
            super.init(frame: frame)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError()
        }

        func go(to location: PageLocation, animated: Bool) async {
            if holds { await withCheckedContinuation { held = $0 } }
            went = true
        }

        func letGo() {
            holds = false; held?.resume(); held = nil
        }

        func setInView(_ inView: Bool) {
            self.inView = inView
        }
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

        func paginationView(_ paginationView: PaginationView, positionCountAtIndex index: Int) -> Int {
            1
        }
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
        let (window, view, pages) = pagination(holding: [3])
        defer { window.isHidden = true; withExtendedLifetime(pages) {} }
        await until { !pages.reports.isEmpty }
        view.setPreload(previous: 0, next: 1)
        await until { pages.made[1]?.went == true }
        pages.reports = []
        // A jump: the new place loads, then its own neighbour (held).
        #expect(await view.goToIndex(2, location: .start, options: NavigatorGoOptions(animated: false)))
        await until { pages.made[3] != nil && !pages.reports.isEmpty }
        #expect(pages.reports.first == [2], "the page in view was reported before its neighbour loaded")
        #expect(pages.made[3]?.went == false, "the neighbour is still loading")
        pages.made[3]?.letGo()
        await until { pages.reports.count > 1 }
        #expect(pages.reports.last == [2, 3])
    }

    /// A turn into the resource beside keeps the one it left as its neighbour, and loads none: just across a chapter's
    /// start, a turn back is the likelier next crossing. Gatefold's iPad probe 47772607054 loaded the chapter ahead
    /// during each turn across, then dropped it for the one left, which loaded again.
    @Test func aTurnIntoTheResourceBesideKeepsTheOneItLeftAsItsNeighbour() async {
        let (window, view, pages) = pagination()
        defer { window.isHidden = true; withExtendedLifetime(pages) {} }
        await until { !pages.reports.isEmpty }
        view.setPreload(previous: 0, next: 1)
        await until { pages.made[1]?.went == true }
        let left = pages.made[0]
        #expect(await view.goToIndex(1, location: .start, options: NavigatorGoOptions(animated: false)))
        await until { pages.reports.count > 2 }
        #expect(view.loadedViews.keys.sorted() == [0, 1], "the resource left stays loaded beside the page")
        #expect(pages.made[2] == nil, "nothing ahead loaded")
        #expect(view.loadedViews[0] === left, "the resource left was kept, not made again")
        // Asked again for the side it already keeps, it loads nothing.
        view.setPreload(previous: 1, next: 0)
        await until { pages.reports.count > 3 }
        #expect(pages.made[2] == nil && view.loadedViews[0] === left)
        // Back across: the resource it left is kept the same way.
        let ahead = pages.made[1]
        #expect(await view.goToIndex(0, location: .end, options: NavigatorGoOptions(animated: false)))
        await until { pages.reports.count > 4 }
        #expect(view.loadedViews.keys.sorted() == [0, 1])
        #expect(view.loadedViews[1] === ahead)
    }

    /// Each page is told whether it is the one in view or one loaded beside it, as it is laid out and as a turn
    /// moves the view: a spread beside it pauses its spinner (`EPUBSpreadView.setInView`). The chapter Gatefold keeps
    /// loaded beside the page turned its spinner unseen for its whole load, 7.5 s on CI (main run 47898273044).
    @Test func eachPageIsToldWhetherItIsInViewOrBesideIt() async {
        let (window, view, pages) = pagination(holding: [1])
        defer { window.isHidden = true; withExtendedLifetime(pages) {} }
        await until { !pages.reports.isEmpty }
        #expect(pages.made[0]?.inView == true, "the page in view was told so")
        view.setPreload(previous: 0, next: 1)
        await until { pages.made[1] != nil }
        #expect(pages.made[1]?.inView == false, "the neighbour, still loading, was told it is beside the page")
        pages.made[1]?.letGo()
        await until { pages.made[1]?.went == true }
        #expect(await view.goToIndex(1, location: .start, options: NavigatorGoOptions(animated: false)))
        #expect(pages.made[1]?.inView == true, "a turn into it told it it is in view")
        #expect(pages.made[0]?.inView == false, "and told the page it left that it is beside it now")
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

    /// A jump made while a neighbour asked for still loads: the loads queued for the jump go one at a time, its own
    /// page first, and the neighbour's load, once done, starts none of them beside it. It went on through the queue
    /// and loaded the jump's neighbour beside its page, whose web view then waited 5 to 6 s for its own load on
    /// Gatefold's CI, and a turn made then gave up (anyhoo probe run 51263912014).
    @Test func aJumpMadeWhileANeighbourLoadsLoadsItsOwnPageFirst() async {
        let (window, view, pages) = pagination(holding: [1, 3])
        defer { window.isHidden = true; withExtendedLifetime(pages) {} }
        await until { !pages.reports.isEmpty }
        view.setPreload(previous: 0, next: 1)
        await until { pages.made[1] != nil }
        #expect(await view.goToIndex(3, location: .start, options: NavigatorGoOptions(animated: false)))
        await until { pages.made[3] != nil }
        pages.made[1]?.letGo()
        await until { pages.made[4] != nil }
        #expect(pages.made[4] == nil, "the jump's neighbour loaded beside its page while the page still loaded")
        pages.made[3]?.letGo()
        await until { pages.made[4]?.went == true }
        #expect(view.loadedViews.keys.sorted() == [3, 4])
    }

    /// Neighbours asked for while a jump's page still loads wait for it, as they do behind any load under way.
    @Test func aNeighbourAskedForWhileAJumpLoadsWaitsForItsPage() async {
        let (window, view, pages) = pagination(holding: [3])
        defer { window.isHidden = true; withExtendedLifetime(pages) {} }
        await until { !pages.reports.isEmpty }
        #expect(await view.goToIndex(3, location: .start, options: NavigatorGoOptions(animated: false)))
        await until { pages.made[3] != nil }
        view.setPreload(previous: 0, next: 1)
        await until { pages.made[4] != nil }
        #expect(pages.made[4] == nil, "the neighbour loaded beside the jump's page while the page still loaded")
        pages.made[3]?.letGo()
        await until { pages.made[4]?.went == true }
        #expect(view.loadedViews.keys.sorted() == [3, 4])
    }

    @Test func noNeighbourLoadsUntilOneIsAskedFor() async {
        let (window, view, pages) = pagination()
        defer { window.isHidden = true; withExtendedLifetime(pages) {} }
        await until { !pages.reports.isEmpty }
        #expect(await view.goToIndex(1, location: .start, options: NavigatorGoOptions(animated: false)))
        await until { pages.reports.count > 1 }
        #expect(view.loadedViews.keys.sorted() == [1])
    }

    /// WebKit draws only the part of a web view inside its enclosing scroll view's bounds: a neighbour kept to the side
    /// was first drawn by the turn that showed it (gatefold#1173).
    @Test func aNeighbourWaitsBeneathThePageWhenAsked() async throws {
        let (window, view, pages) = pagination()
        defer { window.isHidden = true; withExtendedLifetime(pages) {} }
        await until { !pages.reports.isEmpty }
        view.neighboursWaitBeneath = true
        view.setPreload(previous: 0, next: 1)
        await until { pages.made[1]?.went == true }
        view.layoutIfNeeded()
        let page = try #require(pages.made[0]), neighbour = try #require(pages.made[1])
        let scroll = try #require(page.superview as? UIScrollView)
        #expect(neighbour.frame == page.frame && scroll.bounds.contains(neighbour.frame))
        #expect(neighbour.alpha < 0.02 && neighbour.accessibilityElementsHidden && neighbour.accessibilityElements?.isEmpty == true)
        #expect(scroll.subviews.firstIndex(of: neighbour)! < scroll.subviews.firstIndex(of: page)!)

        _ = await view.goToIndex(1, location: .start, options: .init(animated: false))
        #expect(scroll.bounds.contains(neighbour.frame) && neighbour.alpha == 1 && !neighbour.accessibilityElementsHidden && neighbour.accessibilityElements == nil)
        #expect(page.frame == neighbour.frame && page.alpha < 0.02 && page.accessibilityElementsHidden)
    }
}
