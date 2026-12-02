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

/// A spread's load that stands still after its document was answered is loaded again (gatefold#858). The reload is its
/// own navigation, and until that navigation commits, the page in the web view is still the first load's: a load
/// message then is the first load's. On CI a first load finished 251 ms after its reload, the app counted that as the
/// reload loading, and the reload's navigation was left in flight, the web view loading for the next two minutes
/// (gatefold#880's unit run, Dec 1). Here the first load's picture is held by the server, and comes before the reload commits,
/// or never.
@MainActor
final class SpreadReloaderWebKitTests: XCTestCase {
    private final class Page: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        let reloader = SpreadReloader()
        weak var webView: WKWebView?
        var commits = 0
        /// For each load message: whether it was the first load's, its reload stopped.
        var loads: [Bool] = []
        /// When the reload's go-ahead is decided: at once, or after the first load's message comes, before the reload
        /// is stopped (the reload then has its go-ahead and hasn't started) or after.
        var goAhead = GoAhead.atOnce
        private var heldGoAhead: (WKNavigationAction, (WKNavigationActionPolicy) -> Void)?

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard goAhead != .atOnce, navigationAction.navigationType == .reload else {
                return decisionHandler(reloader.allows(navigationAction) ? .allow : .cancel)
            }
            heldGoAhead = (navigationAction, decisionHandler)
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            reloader.didStartProvisional(navigation, in: webView)
        }

        private func decideHeldGoAhead() {
            guard let (action, decide) = heldGoAhead else { return }
            heldGoAhead = nil
            decide(reloader.allows(action) ? .allow : .cancel)
        }

        func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
            commits += 1
            reloader.didCommit(navigation)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            _ = reloader.didFail(navigation)
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let webView else { return }
            if goAhead == .beforeTheFirstLoadCounts { decideHeldGoAhead() }
            loads.append(reloader.pageLoaded(in: webView))
            decideHeldGoAhead()
        }
    }

    private enum GoAhead { case atOnce, afterTheFirstLoadCounts, beforeTheFirstLoadCounts }

    private let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 400, height: 600))

    override func setUp() {
        super.setUp()
        WebKitWarmth.warm()
    }

    private func wait(_ seconds: TimeInterval, until done: () -> Bool = { false }) {
        let end = Date().addingTimeInterval(seconds)
        while !done(), Date() < end {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
    }

    private enum Race {
        /// The first load's picture comes as the reload begins, before the reload's navigation is under way, and the
        /// reload's go-ahead is decided as `GoAhead` says.
        case firstLoadFinishesFirst(GoAhead)
        /// The reload commits, and the first load's picture never comes; the reload's own comes at once.
        case reloadCommitsFirst
        /// The reload commits, and no picture ever comes.
        case neitherLoads

        var holdsEveryPicture: Bool {
            if case .neitherLoads = self { true } else { false }
        }
    }

    /// Loads a page with a picture the server holds, then loads it again once the picture was asked for.
    private func reload(_ race: Race) -> (Page, WKWebView) {
        let page = Page()
        var pictures = 0
        var held = true
        let server = WebViewServer(scheme: "readium", formatSniffer: DefaultFormatSniffer())
        let base = server.serve(at: UUID().uuidString) { href in
            guard href.string.hasSuffix(".svg") else {
                return (DataResource(string: "<!DOCTYPE html><html><body><img src='cover.svg'><script>addEventListener('load', () => webkit.messageHandlers.loaded.postMessage(0))</script></body></html>"), .html)
            }
            pictures += 1
            if pictures == 1 || race.holdsEveryPicture {
                while held {
                    try? await Task.sleep(nanoseconds: 10_000_000)
                }
            }
            return (DataResource(string: "<svg xmlns='http://www.w3.org/2000/svg' width='10' height='10'/>"), MediaType("image/svg+xml")!)
        }
        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(server, forURLScheme: "readium")
        config.userContentController.add(page, name: "loaded")
        let webView = WKWebView(frame: window.bounds, configuration: config)
        webView.navigationDelegate = page
        page.webView = webView
        window.addSubview(webView)
        addTeardownBlock {
            held = false
            webView.removeFromSuperview()
        }

        webView.load(URLRequest(url: Link(href: "OEBPS/wrap0000.html").url(relativeTo: base).url))
        wait(30) { pictures == 1 }
        XCTAssertEqual(pictures, 1, "the first load asked for its picture")
        if case let .firstLoadFinishesFirst(goAhead) = race {
            page.goAhead = goAhead
            held = false
        }
        XCTAssertTrue(page.reloader.reload(webView), "the reload began")
        XCTAssertEqual(page.reloader.state, .provisional)
        wait(3)
        return (page, webView)
    }

    /// The first load finishes just after the reload began, before the reload's go-ahead: its page stays, and the
    /// reload is refused, leaving nothing in flight.
    func testAFirstLoadThatFinishesJustAfterItsReloadKeepsItsPage() {
        firstLoadKeepsItsPage(.afterTheFirstLoadCounts)
    }

    /// The same once the reload has its go-ahead and hasn't started: it is stopped as it starts. Stopped before, the
    /// web view went on loading with nothing in flight to end it.
    func testAFirstLoadThatFinishesAfterItsReloadsGoAheadKeepsItsPage() {
        firstLoadKeepsItsPage(.beforeTheFirstLoadCounts)
    }

    private func firstLoadKeepsItsPage(_ goAhead: GoAhead) {
        let (page, webView) = reload(.firstLoadFinishesFirst(goAhead))
        XCTAssertEqual(page.loads, [true], "one load message, the first load's")
        XCTAssertEqual(page.commits, 1, "the reload never replaced the page")
        XCTAssertEqual(page.reloader.state, .stopped)
        XCTAssertFalse(webView.isLoading, "nothing left in flight")
    }

    /// The reload commits before the first load's picture comes: the load message is the reload's own.
    func testAReloadThatCommitsIsTheOneThatLoads() {
        let (page, webView) = reload(.reloadCommitsFirst)
        XCTAssertEqual(page.commits, 2, "the reload replaced the page")
        XCTAssertEqual(page.loads, [false], "one load message, the reload's")
        XCTAssertEqual(page.reloader.state, .committed)
        XCTAssertFalse(webView.isLoading)
    }

    /// A reload that commits and never loads stays committed with no load message: the app's own wait on it runs on to
    /// its message.
    func testAReloadThatCommitsAndNeverLoadsIsStillCommitted() {
        let (page, webView) = reload(.neitherLoads)
        XCTAssertEqual(page.commits, 2)
        XCTAssertEqual(page.loads, [])
        XCTAssertEqual(page.reloader.state, .committed)
        XCTAssertTrue(webView.isLoading)
    }
}
