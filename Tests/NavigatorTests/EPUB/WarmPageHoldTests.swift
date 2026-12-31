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

    /// Waits for `spread`, held, to ask for its chapter, and expects it to as its warm page comes up: a hold that ran to
    /// its limit instead would keep him from his page for 8 s.
    private func expectAskedAsThePageComesUp(_ spread: EPUBSpreadView, _ what: String, line: UInt = #line) {
        XCTAssertNotNil(spread.warmPageHold, "premise: \(what) waits", line: line)
        var pageUp: Date?
        let observation = spread.webView.observe(\.isLoading) { webView, _ in
            MainActor.assumeIsolated {
                if pageUp == nil, !WarmPageHold.isComingUp(in: webView) { pageUp = Date() }
            }
        }
        let began = Date()
        wait(120) { spread.ownLoad != nil }
        let asked = Date()
        observation.invalidate()
        XCTAssertNotNil(spread.ownLoad, "\(what) never asked for its chapter", line: line)
        guard let pageUp else {
            // Only a machine so slow that the page took the whole limit may ask before the page is up.
            return XCTAssertGreaterThan(asked.timeIntervalSince(began), WarmPageHold.limit - 1, "\(what) asked before its warm page was up", line: line)
        }
        XCTAssertLessThan(asked.timeIntervalSince(pageUp), 2, "\(what) asked long after its warm page was up", line: line)
    }

    /// Fails while a spread asks for its chapter at once, on top of the warm page's load.
    func testAChapterInAWebViewStillOnItsWarmPageIsAskedForOnceThatPageIsUp() {
        let warm = EPUBNavigatorViewController.prewarmWebView()
        let model = makeModel()
        let spread = makeSpread(model)
        XCTAssertTrue(spread.webView === warm)
        XCTAssertNotNil(spread.warmPageHold)
        XCTAssertNil(spread.ownLoad, "it asked for its chapter while the warm page was loading")
        expectAskedAsThePageComesUp(spread, "the first spread")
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
        expectAskedAsThePageComesUp(second, "the next spread")
        wait(120) { second.ownLoadCommitted == true }
        XCTAssertEqual(second.ownLoadCommitted, true, "the next spread's chapter never committed")
        XCTAssertNil(first.ownLoad, "the spread let go asked for its chapter")
        model.reusableWebViews.drain()
    }

    /// A web view handed on from a closed book, taken while it loads the warm page in place of that book's.
    func testAHandedOnWebViewStillOnItsWarmPageIsWaitedForToo() {
        let model = makeModel()
        let closed = makeSpread(model)
        wait(120) { closed.ownLoadCommitted == true }
        XCTAssertEqual(closed.ownLoadCommitted, true)
        let webView = closed.webView
        closed.removeFromSuperview()
        model.reusableWebViews.drain()
        XCTAssertTrue(WarmWebView.shared.adopt(webView))

        let next = makeSpread(makeModel(), 1)
        XCTAssertTrue(next.webView === webView)
        XCTAssertEqual(next.ownLoadCommitted, false)
        XCTAssertEqual(next.documentRequest, DocumentRequests.Request(reached: false, finished: false))
        expectAskedAsThePageComesUp(next, "the next book's spread")
        wait(120) { next.ownLoadCommitted == true }
        XCTAssertEqual(next.ownLoadCommitted, true, "the next book's chapter never committed")
    }

    /// From the moment the spread is laid out until its chapter commits, the app reads a chapter still to come: never
    /// nil, which says the spread has no load of its own, and which an app waiting on the page takes for its end.
    func testWhileItWaitsTheAppReadsAChapterStillToCome() throws {
        let warm = try XCTUnwrap(EPUBNavigatorViewController.prewarmWebView() as? WKWebView)
        let navigator = try EPUBNavigatorViewController(publication: publication, initialLocation: nil)
        var wrong: [String] = []
        var events: [EPUBNavigatorViewController.SpreadLoadEvent] = []
        var readAsThePageCameUp = false
        func look(_ load: EPUBNavigatorViewController.SpreadLoad, _ at: String) {
            if load.committed == nil { wrong.append("\(at): committed is nil") }
            if load.requestReached == nil || load.responseFinished == nil { wrong.append("\(at): the request is nil") }
            if !events.contains(.requested), load.requestReached != false || load.responseFinished != false {
                wrong.append("\(at): the request reached the server before it was made")
            }
        }
        navigator.spreadLoadChanged = { load, event in
            guard load.webView === warm else { return }
            events.append(event)
            look(load, "at \(event)")
        }
        let observation = warm.observe(\.isLoading) { [weak navigator] warm, _ in
            MainActor.assumeIsolated {
                guard let load = navigator?.spreadLoads.first(where: { $0.webView === warm }) else { return }
                if !WarmPageHold.isComingUp(in: warm), !events.contains(.requested) { readAsThePageCameUp = true }
                look(load, "as isLoading turned \(warm.isLoading)")
            }
        }
        window.rootViewController = navigator
        defer { window.rootViewController = nil }
        func load() -> EPUBNavigatorViewController.SpreadLoad? {
            navigator.spreadLoads.first { $0.webView === warm }
        }
        wait(30) { load() != nil }
        XCTAssertTrue(WarmPageHold.isComingUp(in: warm), "premise: the spread took the web view before its page was up")
        wait(120) {
            guard let load = load() else { return false }
            look(load, "between")
            return load.committed == true
        }
        observation.invalidate()
        XCTAssertEqual(load()?.committed, true, "its chapter never committed")
        XCTAssertEqual(events.first, .began)
        XCTAssertTrue(readAsThePageCameUp, "premise: it was read as the warm page came up")
        XCTAssertEqual(wrong, [])
    }

    /// A fixed layout takes no warm web view and has no load of its own, so it reads nil still.
    func testAFixedLayoutStillHasNoLoadOfItsOwn() {
        _ = EPUBNavigatorViewController.prewarmWebView()
        let model = makeModel()
        let spreads = EPUBSpread.makeSpreads(for: publication, readingOrder: publication.readingOrder, readingProgression: .ltr, spread: false)
        let spread = EPUBFixedSpreadView(viewModel: model, spread: spreads[0], scripts: [])
        window.addSubview(spread)
        XCTAssertNil(spread.warmPageHold)
        XCTAssertNil(spread.ownLoadCommitted)
        XCTAssertNil(spread.documentRequest)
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
