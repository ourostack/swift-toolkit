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

/// A web view handed on from a closed book (`WarmWebView.adopt`) keeps nothing of that book for the next one's page to
/// see: not its page's globals, its selection, its words or its script message handlers (gatefold#1084).
///
/// An XCTest case, as the other tests that wait on WebKit are (`WarmWebViewPageTests`).
@MainActor
final class HandedOnWebViewPageTests: XCTestCase {
    private let publication = Publication(
        manifest: Manifest(
            metadata: Metadata(title: "Reflowable"),
            readingOrder: [Link(href: "chapter1.html")]
        )
    )

    override func setUp() {
        super.setUp()
        WebKitWarmth.warm()
        WarmWebView.shared.release()
    }

    override func tearDown() {
        WarmWebView.shared.release()
        super.tearDown()
    }

    /// Spins the main run loop until `done`, at most `seconds`.
    private func wait(_ seconds: TimeInterval, until done: () -> Bool) {
        let end = Date().addingTimeInterval(seconds)
        while !done(), Date() < end {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
    }

    /// The page's answer to `script`, as a string.
    private func run(_ script: String, in webView: WKWebView) -> String? {
        var result: Any?
        var answered = false
        webView.evaluateJavaScript(script) { value, error in
            result = value ?? error.map { "error: \($0)" }
            answered = true
        }
        wait(60) { answered }
        return result.map { "\($0)" }
    }

    private func load(_ html: String, at base: String, in webView: WKWebView) {
        webView.loadHTMLString(html, baseURL: URL(string: base))
        wait(120) { !webView.isLoading && webView.url?.absoluteString.hasPrefix(base) == true }
    }

    private final class Handler: NSObject, WKScriptMessageHandler {
        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {}
    }

    private let check = "[typeof window.closedBookMarker, typeof (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.closedBook), String(window.getSelection()), document.body ? document.body.textContent : ''].join('|')"

    func testTheNextBooksPageSeesNothingTheClosedBookSet() throws {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 400, height: 600))
        let closedModel = EPUBNavigatorViewModel(publication: publication, readingOrder: publication.readingOrder, config: .init())
        let webView = EPUBSpreadView.makeWebView(viewModel: closedModel)
        webView.frame = window.bounds
        window.addSubview(webView)
        webView.configuration.userContentController.add(Handler(), name: "closedBook")
        load("<html><body><p>Words of the closed book</p></body></html>", at: "readium://closed-book/", in: webView)
        XCTAssertEqual(
            run("window.closedBookMarker = 'closed'; window.getSelection().selectAllChildren(document.body); " + check, in: webView),
            "string|object|Words of the closed book|Words of the closed book",
            "the closed book's page didn't set its marker, handler and selection"
        )

        XCTAssertTrue(WarmWebView.shared.adopt(webView), "the closed book's web view wasn't kept")
        // In a window, so its page process isn't suspended while the warm page loads.
        window.addSubview(webView)
        wait(120) { webView.url == WarmWebView.page && !webView.isLoading }
        XCTAssertEqual(webView.url, WarmWebView.page, "it didn't load the warm page")
        XCTAssertEqual(run(check, in: webView), "undefined|undefined||", "the warm page sees the closed book's")

        let nextModel = EPUBNavigatorViewModel(publication: publication, readingOrder: publication.readingOrder, config: .init())
        let taken = try XCTUnwrap(WarmWebView.shared.take(for: nextModel), "the next book couldn't take it")
        XCTAssertTrue(taken === webView)
        load("<html><body></body></html>", at: "readium://next-book/", in: webView)
        XCTAssertEqual(run(check, in: webView), "undefined|undefined||", "the next book's page sees the closed book's")
        webView.removeFromSuperview()
    }

    /// A page let go lays out nothing on its way to the next spread: laid out again at each size its web view passed
    /// through, a long chapter in columns held that spread's request 1.6 s (gatefold#1156).
    func testAPageLetGoLaysOutNothing() throws {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 400, height: 600))
        window.isHidden = false
        defer { window.isHidden = true }
        let model = EPUBNavigatorViewModel(publication: publication, readingOrder: publication.readingOrder, config: .init())
        let spreads = EPUBSpread.makeSpreads(for: publication, readingOrder: publication.readingOrder, readingProgression: .ltr, spread: false)
        let spread = EPUBReflowableSpreadView(viewModel: model, spread: spreads[0], scripts: [], animatedLoad: false)
        spread.frame = window.bounds
        window.addSubview(spread)
        load("<html><body><p>Words</p></body></html>", at: "readium://book/", in: spread.webView)
        XCTAssertEqual(run("String(document.body.getClientRects().length)", in: spread.webView), "1")
        spread.removeFromSuperview()
        XCTAssertEqual(run("String(document.body.getClientRects().length)", in: spread.webView), "0", "the page let go is still laid out")
        model.reusableWebViews.drain()
    }
}
