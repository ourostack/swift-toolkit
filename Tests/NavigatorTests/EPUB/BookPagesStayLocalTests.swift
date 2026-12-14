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

/// A book served by the navigator's own scheme loads only its own pages in its web views: a tapped web link goes to the
/// app (`navigator(_:presentExternalURL:)`), and a page or frame the book's own script sends to the web is never
/// loaded in place. So those web views skip WebKit's Safe Browsing check, which every navigation waited on: a median
/// 83 ms, and up to 1.4 s as a book opened (Gatefold's probe run 48086690740, all 240 navigations). A book whose pages
/// come from the web (`Publication.baseURL`) keeps the check, and its navigation as before.
///
/// An XCTest case, as the other tests that wait on WebKit are (`WarmWebViewPageTests`).
@MainActor
final class BookPagesStayLocalTests: XCTestCase {
    private let local = Publication(
        manifest: Manifest(metadata: Metadata(title: "Local"), readingOrder: [Link(href: "chapter1.html")])
    )

    private let remote = Publication(
        manifest: Manifest(
            metadata: Metadata(title: "Remote"),
            links: [Link(href: "https://example.org/books/remote/manifest.json", rels: [.`self`])],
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

    private func model(_ publication: Publication) -> EPUBNavigatorViewModel {
        EPUBNavigatorViewModel(publication: publication, readingOrder: publication.readingOrder, config: .init())
    }

    /// Spins the main run loop until `done`, at most `seconds`.
    private func wait(_ seconds: TimeInterval, until done: () -> Bool) {
        let end = Date().addingTimeInterval(seconds)
        while !done(), Date() < end {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
    }

    func testALocalBooksWebViewsSkipSafeBrowsingAndARemoteBooksKeepIt() throws {
        XCTAssertNotNil(remote.baseURL, "the remote book's pages come from the web")
        XCTAssertFalse(EPUBSpreadView.makeWebView(viewModel: model(local)).configuration.preferences.isFraudulentWebsiteWarningEnabled)
        XCTAssertTrue(EPUBSpreadView.makeWebView(viewModel: model(remote)).configuration.preferences.isFraudulentWebsiteWarningEnabled)
        let warm = try XCTUnwrap(EPUBNavigatorViewController.prewarmWebView() as? WKWebView)
        XCTAssertFalse(warm.configuration.preferences.isFraudulentWebsiteWarningEnabled, "the web view made ahead")
        XCTAssertNil(WarmWebView.shared.take(for: model(remote)), "a remote book took the web view made ahead, which skips the check")
        XCTAssertNotNil(WarmWebView.shared.take(for: model(local)), "a local book takes the web view made ahead")
    }

    func testALocalBooksSpreadLoadsOnlyItsOwnPagesInPlaceAndHandsATappedWebLinkToTheApp() throws {
        let base = try XCTUnwrap(model(local).publicationBaseURL)
        let scheme = try XCTUnwrap(base.url.scheme)
        func decide(_ url: String?, tapped: Bool = false) -> EPUBSpreadView.NavigationDecision {
            EPUBSpreadView.navigationDecision(for: url.flatMap(URL.init(string:)), tapped: tapped, base: base, localScheme: scheme, bookIsLocal: true)
        }
        let inPlace = [
            base.url.appendingPathComponent("chapter2.html").absoluteString, "\(scheme)://assets/readium.js",
            "about:blank", "about:srcdoc", "data:text/html,<p>",
        ]
        for url in inPlace {
            XCTAssertEqual(decide(url), .load, url)
        }
        for url in ["https://example.org/", "http://example.org/page.html", "file:///etc/hosts", "ftp://example.org/", nil] {
            XCTAssertEqual(decide(url), .cancel, url ?? "nil")
        }
        XCTAssertEqual(decide("https://example.org/", tapped: true), .externalLink(URL(string: "https://example.org/")!))
        XCTAssertEqual(decide(base.url.appendingPathComponent("chapter2.html").absoluteString, tapped: true), .internalLink("chapter2.html"))
        // A book whose pages come from the web navigates as before: only a tapped link is turned away, to the app.
        let web = try XCTUnwrap(HTTPURL(string: "https://example.org/books/remote/"))
        XCTAssertEqual(
            EPUBSpreadView.navigationDecision(for: URL(string: "https://example.org/books/remote/chapter2.html"), tapped: false, base: web, localScheme: scheme, bookIsLocal: false),
            .load
        )
        XCTAssertEqual(
            EPUBSpreadView.navigationDecision(for: URL(string: "https://example.net/"), tapped: true, base: web, localScheme: scheme, bookIsLocal: false),
            .externalLink(URL(string: "https://example.net/")!)
        )
    }

    func testAWebLinkTappedScriptedOrFramedInALocalBookIsNeverLoadedInItsSpread() throws {
        let navigator = try EPUBNavigatorViewController(publication: local, initialLocation: nil)
        let viewModel = model(local)
        let spread = try XCTUnwrap(EPUBSpread.makeSpreads(
            for: local, readingOrder: local.readingOrder, readingProgression: .ltr, spread: false
        ).first)
        let spreadView = EPUBReflowableSpreadView(viewModel: viewModel, spread: spread, scripts: [], animatedLoad: false)
        spreadView.delegate = navigator
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 400, height: 600))
        spreadView.frame = window.bounds
        window.addSubview(spreadView)
        let webView = spreadView.webView
        let page = try XCTUnwrap(viewModel.publicationBaseURL).url.appendingPathComponent("chapter1.html")
        webView.loadHTMLString(
            "<html><body><a id='web' href='https://example.org/'>web</a><iframe id='frame'></iframe></body></html>",
            baseURL: page
        )
        wait(120) { !webView.isLoading && webView.url == page }
        XCTAssertEqual(webView.url, page, "the page with the links didn't load")

        let scripts = [
            "document.getElementById('web').click()", "location.href = 'https://example.org/scripted'",
            "document.getElementById('frame').src = 'https://example.org/framed'",
        ]
        for script in scripts {
            webView.evaluateJavaScript(script)
            wait(3) { false }
            XCTAssertEqual(webView.url, page, "after \(script)")
        }
        var frame: Any?
        var answered = false
        webView.evaluateJavaScript("(() => { try { return document.getElementById('frame').contentWindow.location.href } catch (e) { return 'loaded elsewhere: ' + e } })()") { value, error in
            frame = value ?? error.map { "error: \($0)" }
            answered = true
        }
        wait(60) { answered }
        XCTAssertEqual(frame as? String, "about:blank", "the frame loaded a web page")
        _ = navigator
    }
}
