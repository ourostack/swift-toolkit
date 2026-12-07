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
/// time while navigators laid out off screen (to count pages) moved from one chapter to the next. A view that shows
/// nothing in its window has nothing to cover, so it takes no snapshot.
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

    @Test func aSlideOffScreenTakesNoSnapshot() async {
        // Beside the window, as a page counter lays out its navigator.
        let (window, view, pages) = pagination(at: CGRect(x: 364, y: 0, width: 300, height: 400))
        defer { window.isHidden = true; withExtendedLifetime(pages) {} }
        #expect(await view.goToIndex(1, location: .start, options: NavigatorGoOptions(animated: false)))
        #expect(view.currentIndex == 1)
        #expect(view.slideSnapshotsTaken == 0, "a view showing nothing took a snapshot to cover its slide")
    }

    @Test func aSlideOnScreenIsCoveredByASnapshot() async {
        let (window, view, pages) = pagination(at: CGRect(x: 0, y: 0, width: 300, height: 400))
        defer { window.isHidden = true; withExtendedLifetime(pages) {} }
        #expect(await view.goToIndex(1, location: .start, options: NavigatorGoOptions(animated: false)))
        #expect(view.currentIndex == 1)
        #expect(view.slideSnapshotsTaken == 1)
    }

    /// An app that covers the slide itself (Gatefold draws its own page turns) takes neither the snapshot nor the 0.1 s
    /// wait behind it: on every turn into the next chapter, that wait alone held Gatefold's turn for 100 ms of the
    /// 125 to 294 ms it took (Gatefold probe 47782598339), against 2 to 40 ms for a turn within the chapter.
    @Test func aSlideTheAppCoversTakesNoSnapshotAndNoWait() async {
        let (window, view, pages) = pagination(at: CGRect(x: 0, y: 0, width: 300, height: 400))
        defer { window.isHidden = true; withExtendedLifetime(pages) {} }
        view.appCoversSlides = true
        let clock = ContinuousClock()
        let start = clock.now
        #expect(await view.goToIndex(1, location: .start, options: NavigatorGoOptions(animated: false)))
        let took = clock.now - start
        #expect(view.currentIndex == 1)
        #expect(view.slideSnapshotsTaken == 0, "a slide the app covers took a snapshot")
        #expect(took < .milliseconds(80), "a slide the app covers waited \(took)")
    }

    @Test func aSlidePartlyOnScreenIsCoveredByASnapshot() async {
        let (window, view, pages) = pagination(at: CGRect(x: 200, y: 0, width: 300, height: 400))
        defer { window.isHidden = true; withExtendedLifetime(pages) {} }
        #expect(await view.goToIndex(1, location: .start, options: NavigatorGoOptions(animated: false)))
        #expect(view.slideSnapshotsTaken == 1)
    }
}
