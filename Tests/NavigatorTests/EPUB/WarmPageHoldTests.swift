//
//  Copyright 2026 Readium Foundation. All rights reserved.
//  Use of this source code is governed by the BSD-style license
//  available in the top-level LICENSE file of the project.
//

@testable import ReadiumNavigator
import ReadiumShared
import UIKit
import WebKit
import XCTest

/// A book opened just as the app's web view is made takes it while its warm page is still loading. Its chapter, asked
/// for on top of that load, was answered and never committed (anyhoo#1733), so the spread asks once the page is up.
///
/// An XCTest case, as the other tests that wait on WebKit are (`WarmWebViewPageTests`).
@MainActor
final class WarmPageHoldTests: XCTestCase {
    private let publication = Publication(
        manifest: Manifest(
            metadata: Metadata(title: "Reflowable"),
            readingOrder: [Link(href: "chapter1.xhtml", mediaType: .xhtml), Link(href: "chapter2.xhtml", mediaType: .xhtml)]
        ),
        container: CompositeContainer(["chapter1.xhtml", "chapter2.xhtml"].map {
            SingleResourceContainer(
                resource: DataResource(string: "<html xmlns=\"http://www.w3.org/1999/xhtml\"><head><title>Chapter</title></head><body><p>Chapter</p></body></html>"),
                at: AnyURL(string: $0)!
            )
        })
    )

    private let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 400, height: 600))

    override func setUp() {
        super.setUp()
        WebKitWarmth.warm()
        WarmWebView.shared.release()
        window.isHidden = false
    }

    override func tearDown() {
        WarmWebView.shared.release()
        window.subviews.forEach { $0.removeFromSuperview() }
        window.isHidden = true
        super.tearDown()
    }

    /// Spins the main run loop until `done`, at most `seconds`.
    private func wait(_ seconds: TimeInterval, until done: () -> Bool) {
        let end = Date().addingTimeInterval(seconds)
        while !done(), Date() < end {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
    }

    private func makeModel() -> EPUBNavigatorViewModel {
        EPUBNavigatorViewModel(publication: publication, readingOrder: publication.readingOrder, config: .init())
    }

    private func makeSpread(_ model: EPUBNavigatorViewModel, _ index: Int = 0) -> EPUBReflowableSpreadView {
        let spreads = EPUBSpread.makeSpreads(for: publication, readingOrder: publication.readingOrder, readingProgression: .ltr, spread: false)
        let view = EPUBReflowableSpreadView(viewModel: model, spread: spreads[index], scripts: [])
        view.frame = window.bounds
        window.addSubview(view)
        return view
    }

    /// Fails while a spread asks for its chapter at once, on top of the warm page's load.
    func testAChapterInAWebViewStillOnItsWarmPageIsAskedForOnceThatPageIsUp() {
        let warm = EPUBNavigatorViewController.prewarmWebView()
        let model = makeModel()
        let spread = makeSpread(model)
        XCTAssertTrue(spread.webView === warm)
        XCTAssertNotNil(spread.warmPageHold)
        XCTAssertNil(spread.ownLoad, "it asked for its chapter while the warm page was loading")
        wait(120) { spread.ownLoad != nil }
        XCTAssertNotNil(spread.ownLoad, "it never asked for its chapter")
        XCTAssertNil(spread.warmPageHold)
        XCTAssertEqual(spread.ownLoadCommitted, false, "the warm page's commit was taken for the chapter's")
        XCTAssertTrue(spread.awaitsOwnCommit)
        wait(120) { spread.ownLoadCommitted == true }
        XCTAssertEqual(spread.ownLoadCommitted, true, "its chapter never committed")
        XCTAssertEqual(spread.webView.url?.lastPathComponent, "chapter1.xhtml")
    }

    /// Once its page is up nothing is held: the chapter is asked for as the spread is made.
    func testAWebViewWhosePageIsUpAsksAtOnce() {
        var up = false
        let warm = EPUBNavigatorViewController.prewarmWebView { up = true }
        window.addSubview(warm)
        wait(120) { up }
        XCTAssertTrue(up)
        let model = makeModel()
        let spread = makeSpread(model)
        XCTAssertTrue(spread.webView === warm)
        XCTAssertNil(spread.warmPageHold)
        XCTAssertNotNil(spread.ownLoad)
    }

    /// A spread let go before its chapter was asked for asks for nothing, and the next one waits for the same page.
    func testASpreadLetGoWhileItWaitsLeavesThePageToTheNext() {
        let warm = EPUBNavigatorViewController.prewarmWebView()
        let model = makeModel()
        let first = makeSpread(model)
        XCTAssertNotNil(first.warmPageHold)
        first.removeFromSuperview()
        XCTAssertTrue(first.isCleared)
        let second = makeSpread(model, 1)
        XCTAssertTrue(second.webView === warm, "the next spread didn't take the web view let go")
        XCTAssertNotNil(second.warmPageHold, "the warm page's load was stopped")
        wait(120) { second.ownLoadCommitted == true }
        XCTAssertEqual(second.ownLoadCommitted, true, "the next spread's chapter never committed")
        XCTAssertNil(first.ownLoad, "the spread let go asked for its chapter")
        model.reusableWebViews.drain()
    }

    /// Kept again before its page was up, its load goes on, and it says so once.
    func testAdoptedWhileItsPageComesUpItIsUpOnce() throws {
        let warm = EPUBNavigatorViewController.prewarmWebView()
        let webView = try XCTUnwrap(WarmWebView.shared.take(for: makeModel()))
        XCTAssertTrue(webView === warm)
        XCTAssertTrue(WarmWebView.shared.adopt(webView))
        window.addSubview(webView)
        var ups = 0
        _ = EPUBNavigatorViewController.prewarmWebView { ups += 1 }
        XCTAssertEqual(ups, 0)
        wait(120) { ups > 0 }
        XCTAssertFalse(webView.isLoading)
        XCTAssertEqual(webView.url, WarmWebView.page)
        wait(0.5) { false }
        XCTAssertEqual(ups, 1)
    }

    /// Serves nothing, so its page never comes up.
    private final class Silent: NSObject, WKURLSchemeHandler {
        func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {}
        func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {}
    }

    private func makeSilentWebView() -> WKWebView {
        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(Silent(), forURLScheme: WarmWebView.scheme)
        let webView = WKWebView(frame: window.bounds, configuration: config)
        window.addSubview(webView)
        webView.load(URLRequest(url: WarmWebView.page))
        return webView
    }

    func testAPageThatNeverComesUpHoldsTheLoadNoLongerThanTheLimit() {
        let webView = makeSilentWebView()
        XCTAssertTrue(WarmPageHold.isComingUp(in: webView))
        var loads = 0
        let hold = WarmPageHold(in: webView, limit: 0.3) { loads += 1 }
        XCTAssertEqual(loads, 0)
        wait(30) { loads > 0 }
        XCTAssertTrue(webView.isLoading)
        webView.stopLoading()
        wait(0.5) { false }
        XCTAssertEqual(loads, 1)
        withExtendedLifetime(hold) {}
    }

    func testAPageThatStopsLoadingEndsTheHoldAndACancelledHoldNeverLoads() {
        let webView = makeSilentWebView()
        var loads = 0
        var cancelledLoads = 0
        let hold = WarmPageHold(in: webView, limit: 60) { loads += 1 }
        let cancelled = WarmPageHold(in: webView, limit: 0.3) { cancelledLoads += 1 }
        cancelled.cancel()
        webView.stopLoading()
        wait(30) { loads > 0 }
        wait(0.5) { false }
        XCTAssertEqual(loads, 1)
        XCTAssertEqual(cancelledLoads, 0)
        withExtendedLifetime(hold) {}
    }
}
