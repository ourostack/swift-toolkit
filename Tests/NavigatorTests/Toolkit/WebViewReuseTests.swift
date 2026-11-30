//
//  Copyright 2026 Readium Foundation. All rights reserved.
//  Use of this source code is governed by the BSD-style license
//  available in the top-level LICENSE file of the project.
//

@testable import ReadiumNavigator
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
}
