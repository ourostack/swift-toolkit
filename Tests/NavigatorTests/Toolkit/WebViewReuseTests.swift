//
//  Copyright 2026 Readium Foundation. All rights reserved.
//  Use of this source code is governed by the BSD-style license
//  available in the top-level LICENSE file of the project.
//

@testable import ReadiumNavigator
import UIKit
import XCTest

/// The web view of a spread just taken down is kept a moment for the next spread, which loads its resource in that
/// web view's running page process instead of starting a cold one.
@MainActor
class WebViewReuseTests: XCTestCase {
    private final class View {}

    /// The delayed calls the reuse asked for, run by the test.
    private var later: [(delay: TimeInterval, run: @MainActor () -> Void)] = []

    private func reuse() -> WebViewReuse<View> {
        WebViewReuse(after: { [unowned self] delay, run in later.append((delay, run)) })
    }

    /// Nothing given, nothing to take: the first spread makes its own.
    func testNothingGivenNothingTaken() {
        XCTAssertNil(reuse().take())
    }

    /// The web view given is the one the next spread takes, and only once.
    func testTheGivenWebViewIsTakenOnce() {
        let reuse = reuse()
        let view = View()
        reuse.give(view)
        XCTAssertTrue(reuse.take() === view)
        XCTAssertNil(reuse.take(), "a web view goes to one spread only")
    }

    /// Only the newest web view given is kept: one page process held, never more.
    func testOnlyTheNewestIsKept() {
        let reuse = reuse()
        let newer = View()
        reuse.give(View())
        reuse.give(newer)
        XCTAssertTrue(reuse.take() === newer)
        XCTAssertNil(reuse.take())
    }

    /// Not taken within its keep, the web view is let go, and its page process with it.
    func testNotTakenItIsLetGo() throws {
        let reuse = reuse()
        reuse.give(View())
        let release = try XCTUnwrap(later.last)
        XCTAssertEqual(release.delay, WebViewReuse<View>.keep)
        release.run()
        XCTAssertNil(reuse.take())
    }

    /// The let-go of a web view since taken never drops one given after it.
    func testAnOldLetGoKeepsANewerWebView() throws {
        let reuse = reuse()
        reuse.give(View())
        let first = try XCTUnwrap(later.last)
        _ = reuse.take()
        let view = View()
        reuse.give(view)
        first.run()
        XCTAssertTrue(reuse.take() === view)
    }

    /// Drained (memory pressure, or its navigator gone), it holds none.
    func testDrainedItHoldsNone() {
        let reuse = reuse()
        reuse.give(View())
        reuse.drain()
        XCTAssertNil(reuse.take())
    }

    /// A web view let go, not taken, is handed back to its giver's `letGo`, once: not taken within its keep, drained,
    /// or replaced by a newer one. The spread that gave it parks it in its window until then (`EPUBSpreadView`), so
    /// the giver takes it out of the window.
    func testAWebViewLetGoIsHandedBackOnce() throws {
        let reuse = reuse()
        var letGo: [String] = []
        reuse.give(View(), letGo: { letGo.append("timed out") })
        try XCTUnwrap(later.last).run()
        reuse.give(View(), letGo: { letGo.append("drained") })
        reuse.drain()
        reuse.give(View(), letGo: { letGo.append("replaced") })
        reuse.give(View(), letGo: { letGo.append("taken") })
        _ = reuse.take()
        for call in later {
            call.run()
        }
        XCTAssertEqual(letGo, ["timed out", "drained", "replaced"], "a web view taken is never let go")
    }
}

/// The web view of a spread just taken down waits in the window, out of sight, until the next spread takes it: out of
/// the window, its page process lost its visibility and the next spread's first request waited 591 to 972 ms before
/// reaching the server (gatefold#94).
@MainActor
class WebViewParkTests: XCTestCase {
    func testAParkedViewStaysInItsWindowOutOfSight() {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 300, height: 400))
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        let page = UIView(frame: window.bounds)
        window.addSubview(page)
        let view = UIView(frame: page.bounds)
        page.addSubview(view)
        WebViewPark.park(view, from: page)
        XCTAssertTrue(view.superview === window, "a parked view left the window")
        XCTAssertTrue(window.subviews.first === view, "a parked view lies beneath the page")
        XCTAssertFalse(view.isHidden, "hidden, its page process is no longer visible")
        XCTAssertLessThanOrEqual(view.alpha, 0.01)
        XCTAssertFalse(view.isUserInteractionEnabled)
        XCTAssertTrue(view.accessibilityElementsHidden, "a UI test would read the parked page")
        XCTAssertEqual(view.bounds.size, page.bounds.size, "a parked view keeps its size, so its page needs no new layout")
        WebViewPark.unpark(view)
        XCTAssertNil(view.superview, "let go, a parked view leaves the window")
    }

    /// Parking never takes the view out of its window: a web view put back into one sets up its interaction, and UIKit's
    /// focus system then looks for something to focus, which held main 27 to 87 ms on an iPad with a keyboard (gatefold
    /// run 47852947445).
    func testParkingKeepsTheViewInItsWindowThroughout() {
        final class Watched: UIView {
            var windows: [UIWindow?] = []
            override func didMoveToWindow() {
                super.didMoveToWindow()
                windows.append(window)
            }
        }
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 300, height: 400))
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        let page = UIView(frame: window.bounds)
        window.addSubview(page)
        let view = Watched(frame: page.bounds)
        page.addSubview(view)
        view.windows = []
        WebViewPark.park(view, from: page)
        XCTAssertTrue(view.superview === window)
        XCTAssertEqual(view.windows.count, 0, "parking moved the view out of its window and back")
    }

    /// A view a spread has taken from the park stays where the spread put it.
    func testUnparkingATakenViewLeavesIt() {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 300, height: 400))
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        let page = UIView(frame: window.bounds)
        window.addSubview(page)
        let view = UIView(frame: page.bounds)
        page.addSubview(view)
        WebViewPark.park(view, from: page)
        let next = UIView()
        next.addSubview(view)
        WebViewPark.unpark(view)
        XCTAssertTrue(view.superview === next)
    }
}
