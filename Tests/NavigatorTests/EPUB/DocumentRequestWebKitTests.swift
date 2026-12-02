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

/// `WebViewServer` knows a spread's document request by its URL, as the navigator wrote it, against the URL WebKit
/// hands the server. If WebKit wrote a chapter's file name another way, that chapter's request would never be seen
/// reaching the server, and an app would blame WebKit for a load stuck in the server (gatefold#94). These load a document through WebKit
/// with a file name that has spaces, non-ASCII letters and parentheses, its URL made as the navigator makes it.
@MainActor
final class DocumentRequestWebKitTests: XCTestCase {
    private final class Navigation: NSObject, WKNavigationDelegate {
        var finished = 0

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            finished += 1
        }
    }

    private let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 400, height: 600))

    override func setUp() {
        super.setUp()
        WebKitWarmth.warm()
    }

    /// Spins the main run loop until `done`, at most `seconds`.
    private func wait(_ seconds: TimeInterval, until done: () -> Bool) {
        let end = Date().addingTimeInterval(seconds)
        while !done(), Date() < end {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
    }

    func testADocumentWhoseNameWebKitMayWriteAnotherWayIsSeenReachingTheServerAndFinishing() {
        let server = WebViewServer(scheme: "readium", formatSniffer: DefaultFormatSniffer())
        let base = server.serve(at: UUID().uuidString) { _ in
            (DataResource(string: "<!DOCTYPE html><html><body><p>Chapter</p></body></html>"), .xhtml)
        }
        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(server, forURLScheme: "readium")
        let navigation = Navigation()
        let webView = WKWebView(frame: window.bounds, configuration: config)
        webView.navigationDelegate = navigation
        window.addSubview(webView)
        defer { webView.removeFromSuperview() }

        // A publication's hrefs are written escaped; the navigator resolves them against its base URL.
        let link = Link(href: "OEBPS/Text/caf%C3%A9%20au%20lait%20(1).xhtml#p3")
        let url = link.url(relativeTo: base).url
        server.expectDocument(url, in: webView)
        XCTAssertEqual(server.documentRequest(in: webView), .init(reached: false, finished: false))
        webView.load(URLRequest(url: url))

        wait(60) { navigation.finished == 1 }
        XCTAssertEqual(navigation.finished, 1, "the page loaded")
        wait(5) { server.documentRequest(in: webView)?.finished == true }
        XCTAssertEqual(server.documentRequest(in: webView), .init(reached: true, finished: true), "WebKit asked for \(webView.url?.absoluteString ?? "nothing"), the navigator for \(url.absoluteString)")
    }

    /// A spread's document answered is told once, when the server has finished answering it, and the page's stylesheet
    /// answered is not: an app starts its wait for a load that stands still after its answer from it (gatefold#858).
    func testADocumentsAnswerIsToldOnceAndAStylesheetsIsNot() {
        let server = WebViewServer(scheme: "readium", formatSniffer: DefaultFormatSniffer())
        let base = server.serve(at: UUID().uuidString) { href in
            href.string.hasSuffix(".css")
                ? (DataResource(string: "p { color: black; }"), .css)
                : (DataResource(string: "<!DOCTYPE html><html><head><link rel='stylesheet' href='style.css'></head><body><p>Chapter</p></body></html>"), .xhtml)
        }
        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(server, forURLScheme: "readium")
        let navigation = Navigation()
        let webView = WKWebView(frame: window.bounds, configuration: config)
        webView.navigationDelegate = navigation
        window.addSubview(webView)
        defer { webView.removeFromSuperview() }

        let url = Link(href: "OEBPS/chapter1.xhtml").url(relativeTo: base).url
        var told: [DocumentRequests.Request?] = []
        server.expectDocument(url, in: webView, answered: { told.append(server.documentRequest(in: webView)) })
        webView.load(URLRequest(url: url))

        wait(60) { navigation.finished == 1 }
        XCTAssertEqual(navigation.finished, 1, "the page loaded")
        wait(1) { told.count > 1 }
        XCTAssertEqual(told, [.init(reached: true, finished: true)], "told once, with its request answered")
    }

    /// A spread's document request reaching the server is told, as it arrives and before it is answered, and the page's
    /// stylesheet's is not: an app hears a load move on by its events rather than looking at it again and again
    /// (gatefold#859).
    func testADocumentsRequestReachingTheServerIsToldAndAStylesheetsIsNot() {
        let server = WebViewServer(scheme: "readium", formatSniffer: DefaultFormatSniffer())
        let base = server.serve(at: UUID().uuidString) { href in
            href.string.hasSuffix(".css")
                ? (DataResource(string: "p { color: black; }"), .css)
                : (DataResource(string: "<!DOCTYPE html><html><head><link rel='stylesheet' href='style.css'></head><body><p>Chapter</p></body></html>"), .xhtml)
        }
        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(server, forURLScheme: "readium")
        let navigation = Navigation()
        let webView = WKWebView(frame: window.bounds, configuration: config)
        webView.navigationDelegate = navigation
        window.addSubview(webView)
        defer { webView.removeFromSuperview() }

        let url = Link(href: "OEBPS/chapter1.xhtml").url(relativeTo: base).url
        var told: [DocumentRequests.Request?] = []
        server.expectDocument(url, in: webView, reached: { told.append(server.documentRequest(in: webView)) })
        webView.load(URLRequest(url: url))

        wait(60) { navigation.finished == 1 }
        XCTAssertEqual(navigation.finished, 1, "the page loaded")
        wait(1) { told.count > 1 }
        XCTAssertEqual(told, [.init(reached: true, finished: false)], "told once, as it reached the server and before its answer")
    }

    /// The server records each step of a document's serve as it happens: the first load's resource from its route's
    /// handler, the next load's from its cache, each to its response sent (gatefold#94).
    func testADocumentsServeIsRecordedStepByStepAndItsNextLoadComesFromTheCache() {
        let server = WebViewServer(scheme: "readium", formatSniffer: DefaultFormatSniffer())
        let base = server.serve(at: UUID().uuidString) { _ in
            (DataResource(string: "<!DOCTYPE html><html><body><p>Chapter</p></body></html>"), .xhtml)
        }
        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(server, forURLScheme: "readium")
        let navigation = Navigation()
        let webView = WKWebView(frame: window.bounds, configuration: config)
        webView.navigationDelegate = navigation
        window.addSubview(webView)
        defer { webView.removeFromSuperview() }

        let url = Link(href: "OEBPS/chapter1.xhtml").url(relativeTo: base).url
        server.expectDocument(url, in: webView)
        XCTAssertNil(server.documentServe(in: webView), "nothing yet")
        webView.load(URLRequest(url: url))
        wait(60) { navigation.finished == 1 }
        XCTAssertEqual(navigation.finished, 1, "the page loaded")
        wait(5) { server.documentServe(in: webView)?.stage == .responseSent }
        XCTAssertEqual(server.documentServe(in: webView), DocumentServe(stage: .responseSent, cacheHit: false, stopped: false))

        server.expectDocument(url, in: webView)
        webView.load(URLRequest(url: url))
        wait(60) { navigation.finished == 2 }
        XCTAssertEqual(navigation.finished, 2, "the page loaded again")
        wait(5) { server.documentServe(in: webView)?.stage == .responseSent }
        XCTAssertEqual(server.documentServe(in: webView), DocumentServe(stage: .responseSent, cacheHit: true, stopped: false))
    }

    /// A document's request WebKit stops while the server waits on its resource is recorded stopped, at the step it
    /// stood at: the request a spread never got an answer to names where it stood and that WebKit gave it up
    /// (gatefold#94).
    func testADocumentsRequestWebKitStopsIsRecordedStoppedWhereItStood() {
        let server = WebViewServer(scheme: "readium", formatSniffer: DefaultFormatSniffer())
        var asked = false
        let base = server.serve(at: UUID().uuidString) { _ in
            asked = true
            // A resource slow to come: the request is stopped while the server waits on it.
            try? await Task.sleep(nanoseconds: 30_000_000_000)
            return (DataResource(string: "<!DOCTYPE html><html><body><p>Chapter</p></body></html>"), .xhtml)
        }
        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(server, forURLScheme: "readium")
        let webView = WKWebView(frame: window.bounds, configuration: config)
        window.addSubview(webView)
        defer { webView.removeFromSuperview() }

        let url = Link(href: "OEBPS/chapter1.xhtml").url(relativeTo: base).url
        server.expectDocument(url, in: webView)
        webView.load(URLRequest(url: url))
        wait(60) { asked }
        XCTAssertTrue(asked, "the request reached the server")
        XCTAssertEqual(server.documentServe(in: webView), DocumentServe(stage: .started, cacheHit: false, stopped: false), "waiting on its resource")

        webView.stopLoading()
        wait(5) { server.documentServe(in: webView)?.stopped == true }
        XCTAssertEqual(server.documentServe(in: webView), DocumentServe(stage: .started, cacheHit: false, stopped: true))
        XCTAssertEqual(server.documentRequest(in: webView), .init(reached: true, finished: false), "never answered")
    }
}
