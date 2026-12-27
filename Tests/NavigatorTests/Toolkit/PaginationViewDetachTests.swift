//
//  Copyright 2026 Readium Foundation. All rights reserved.
//  Use of this source code is governed by the BSD-style license
//  available in the top-level LICENSE file of the project.
//

@testable import ReadiumNavigator
import Testing
import UIKit

/// A pagination view lets go of its pages as it is taken out of its superview, and nowhere else. A page made after that
/// kept its web view, and its web content process, for good: Gatefold takes a page counter down while the counter is
/// still finding its next chapter, and each one sent on that way leaked a web view (anyhoo#116).
@MainActor struct PaginationViewDetachTests {
    private final class Page: UIView, PageView {
        func go(to location: PageLocation, animated: Bool) async {}
    }

    private final class Pages: PaginationViewDelegate {
        var made: [Int] = []
        var reports = 0

        func paginationView(_ paginationView: PaginationView, pageViewAtIndex index: Int) -> (UIView & PageView)? {
            made.append(index)
            return Page(frame: paginationView.bounds)
        }

        func paginationViewDidUpdateViews(_ paginationView: PaginationView) {
            reports += 1
        }

        func paginationView(_ paginationView: PaginationView, positionCountAtIndex index: Int) -> Int {
            1
        }
    }

    /// Waits for the load run under way to end, which it reports whether or not it made a page.
    private func report(_ count: Int, of pages: Pages) async throws {
        for _ in 0 ..< 1000 where pages.reports < count {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        try #require(pages.reports >= count, "the load run never ended")
    }

    @Test func aViewTakenOutMakesNoPagesUntilItIsPutBack() async throws {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 300, height: 400))
        let view = PaginationView(frame: window.bounds, preloadPreviousPositionCount: 0, preloadNextPositionCount: 0, isScrollEnabled: true)
        let pages = Pages()
        view.delegate = pages
        window.addSubview(view)
        view.reloadAtIndex(0, location: .start, pageCount: 5, readingProgression: .ltr)
        try await report(1, of: pages)
        #expect(pages.made == [0])

        view.removeFromSuperview()
        #expect(view.isEmpty)
        let taken = pages.reports
        #expect(await view.goToIndex(3, location: .start, options: .init()))
        try await report(taken + 1, of: pages)
        #expect(pages.made == [0], "taken out, it made a page")
        #expect(view.isEmpty)

        // Put back, it makes the page it was sent to meanwhile.
        let before = pages.reports
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        window.addSubview(view)
        try await report(before + 1, of: pages)
        #expect(pages.made == [0, 3], "put back, it makes its page")
    }
}
