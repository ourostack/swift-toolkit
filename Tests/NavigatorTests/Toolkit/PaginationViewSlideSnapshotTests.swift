//
//  Copyright 2026 Readium Foundation. All rights reserved.
//  Use of this source code is governed by the BSD-style license
//  available in the top-level LICENSE file of the project.
//

@testable import ReadiumNavigator
import Testing
import UIKit

/// A slide to the next resource covers the pages with a snapshot of the view (`snapshotView(afterScreenUpdates:)`).
/// The snapshot waits on the render server on the main thread: in Gatefold's CI runs it held main 393 to 1252 ms, each
/// time while navigators laid out off screen (to count pages) moved from one chapter to the next. A navigator that is
/// never shown has nothing to cover, so its slides take no snapshot (`coversSlides`). One off screen only for now, such
/// as a page loaded beside the screen to be swapped in, keeps the cover: it is shown once it lands.
@MainActor struct PaginationViewSlideSnapshotTests {
    final class Page: UIView, PageView {
        func go(to location: PageLocation, animated: Bool) async {}
    }

    final class Pages: PaginationViewDelegate {
        func paginationView(_ paginationView: PaginationView, pageViewAtIndex index: Int) -> (UIView & PageView)? {
            Page(frame: paginationView.bounds)
        }

        func paginationViewDidUpdateViews(_ paginationView: PaginationView) {}

        func paginationView(_ paginationView: PaginationView, positionCountAtIndex index: Int) -> Int {
            1
        }
    }

    /// A pagination of two resources at `frame` in a 300 x 400 window, showing the first.
    private func pagination(at frame: CGRect) -> (UIWindow, PaginationView, Pages) {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 300, height: 400))
        let view = PaginationView(frame: frame, preloadPreviousPositionCount: 0, preloadNextPositionCount: 0, isScrollEnabled: true)
        let pages = Pages()
        view.delegate = pages
        window.addSubview(view)
        window.makeKeyAndVisible()
        view.reloadAtIndex(0, location: .start, pageCount: 2, readingProgression: .ltr)
        view.layoutIfNeeded()
        return (window, view, pages)
    }

    @Test func aSlideOfAViewNeverShownTakesNoSnapshot() async {
        let (window, view, pages) = pagination(at: CGRect(x: 364, y: 0, width: 300, height: 400))
        defer { window.isHidden = true; withExtendedLifetime(pages) {} }
        view.coversSlides = false
        #expect(await view.goToIndex(1, location: .start, options: NavigatorGoOptions(animated: false)))
        #expect(view.currentIndex == 1)
        #expect(view.slideSnapshotsTaken == 0, "a view never shown took a snapshot to cover its slide")
    }

    @Test func aSlideOnScreenOfAViewNeverShownTakesNoSnapshot() async {
        let (window, view, pages) = pagination(at: CGRect(x: 0, y: 0, width: 300, height: 400))
        defer { window.isHidden = true; withExtendedLifetime(pages) {} }
        view.coversSlides = false
        #expect(await view.goToIndex(1, location: .start, options: NavigatorGoOptions(animated: false)))
        #expect(view.slideSnapshotsTaken == 0)
    }

    /// Beside the screen, as a page loaded to be swapped in: it is shown once it lands, so its slide is covered.
    @Test func aSlideOffScreenIsStillCoveredByASnapshot() async {
        let (window, view, pages) = pagination(at: CGRect(x: 364, y: 0, width: 300, height: 400))
        defer { window.isHidden = true; withExtendedLifetime(pages) {} }
        #expect(await view.goToIndex(1, location: .start, options: NavigatorGoOptions(animated: false)))
        #expect(view.currentIndex == 1)
        #expect(view.slideSnapshotsTaken == 1)
    }

    @Test func aSlideOnScreenIsCoveredByASnapshot() async {
        let (window, view, pages) = pagination(at: CGRect(x: 0, y: 0, width: 300, height: 400))
        defer { window.isHidden = true; withExtendedLifetime(pages) {} }
        #expect(await view.goToIndex(1, location: .start, options: NavigatorGoOptions(animated: false)))
        #expect(view.currentIndex == 1)
        #expect(view.slideSnapshotsTaken == 1)
    }

    @Test func aSlidePartlyOnScreenIsCoveredByASnapshot() async {
        let (window, view, pages) = pagination(at: CGRect(x: 200, y: 0, width: 300, height: 400))
        defer { window.isHidden = true; withExtendedLifetime(pages) {} }
        #expect(await view.goToIndex(1, location: .start, options: NavigatorGoOptions(animated: false)))
        #expect(view.slideSnapshotsTaken == 1)
    }
}
