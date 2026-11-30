//
//  Copyright 2026 Readium Foundation. All rights reserved.
//  Use of this source code is governed by the BSD-style license
//  available in the top-level LICENSE file of the project.
//

import UIKit
import WebKit
import XCTest

/// A spread's script posts `spreadLoadStarted` as soon as it is injected, at
/// the document's start. A handler registered after that loses the message:
/// the script throws, and `spreadLoaded` is never posted either, so the spread
/// stays hidden. `EPUBSpreadView` starts its load in `init` and registers its
/// handlers in `didMoveToSuperview`, which `PaginationView` calls in the same
/// main-thread turn. These tests check that order never loses a message, for a
/// new web view and for one reused from spread to spread, with the resource
/// served by a scheme handler as `WebViewServer` serves it.
@MainActor
final class ScriptMessageOrderTests: XCTestCase {
    private final class Inbox: NSObject, WKScriptMessageHandler {
        var bodies: [String] = []

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            bodies.append("\(message.name): \(message.body)")
        }
    }

    /// Serves a small page for any URL, from the main thread as WebKit calls it.
    private final class Server: NSObject, WKURLSchemeHandler {
        func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
            let html = Data("<!DOCTYPE html><html><body><p>\(task.request.url?.lastPathComponent ?? "")</p></body></html>".utf8)
            task.didReceive(URLResponse(url: task.request.url!, mimeType: "text/html", expectedContentLength: html.count, textEncodingName: "utf-8"))
            task.didReceive(html)
            task.didFinish()
        }

        func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {}
    }

    private final class Navigation: NSObject, WKNavigationDelegate {
        var finished = 0

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            finished += 1
        }
    }

    /// Posts at once, as the reflowable spread's script does, and reports a throw.
    private static let script = WKUserScript(
        source: """
        try { webkit.messageHandlers.started.postMessage(location.pathname); }
        catch (e) { webkit.messageHandlers.report.postMessage("lost at " + location.pathname + ": " + e.name); }
        """,
        injectionTime: .atDocumentStart,
        forMainFrameOnly: false
    )

    private let server = Server()
    private let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 400, height: 600))

    private func makeWebView(_ navigation: Navigation) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(server, forURLScheme: "probe")
        let webView = WKWebView(frame: window.bounds, configuration: config)
        webView.navigationDelegate = navigation
        window.addSubview(webView)
        return webView
    }

    /// The first web view after CI's simulator boots took 9.5 to 56 s to load its page: WebKit's page, GPU and
    /// networking processes each took 11 to 15 s to launch, and the scheme handler was asked for the page only after
    /// them (runs 46360160297 and 46361844438; 60 s was not enough in run 46356949492, nor 10 s in run 46355433066).
    /// One throwaway page goes first, so each test's own pages load in a warm WebKit.
    private static var warmed = false

    override func setUp() {
        super.setUp()
        guard !Self.warmed else { return }
        Self.warmed = true
        let navigation = Navigation()
        let webView = makeWebView(navigation)
        webView.load(URLRequest(url: URL(string: "probe://book/warm.html")!))
        wait(120) { navigation.finished == 1 }
        webView.removeFromSuperview()
    }

    /// Spins the main run loop until `done`, at most `seconds`.
    private func wait(_ seconds: TimeInterval, until done: () -> Bool) {
        let end = Date().addingTimeInterval(seconds)
        while !done(), Date() < end {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
    }

    /// The hazard itself: the page has run before the handler is there.
    func testAHandlerAddedAfterThePageRanLosesTheMessage() {
        let navigation = Navigation()
        let webView = makeWebView(navigation)
        let inbox = Inbox()
        let controller = webView.configuration.userContentController
        controller.addUserScript(Self.script)
        controller.add(inbox, name: "report")
        webView.load(URLRequest(url: URL(string: "probe://book/late.html")!))
        wait(60) { navigation.finished == 1 }
        XCTAssertEqual(navigation.finished, 1, "the page loaded")
        controller.add(inbox, name: "started")
        wait(1) { !inbox.bodies.isEmpty }
        XCTAssertEqual(inbox.bodies, ["report: lost at /late.html: TypeError"])
    }

    /// A new web view for each spread: the load starts, then the handlers are added in the same turn.
    func testANewWebViewsHandlersAddedRightAfterItsLoadGetTheMessage() {
        for n in 1 ... 30 {
            let navigation = Navigation()
            let webView = makeWebView(navigation)
            let inbox = Inbox()
            let controller = webView.configuration.userContentController
            controller.addUserScript(Self.script)
            webView.load(URLRequest(url: URL(string: "probe://book/new-\(n).html")!))
            controller.add(inbox, name: "report")
            controller.add(inbox, name: "started")
            let start = Date()
            wait(60) { navigation.finished == 1 }
            let loaded = Date().timeIntervalSince(start)
            // A message the page posted reaches its handler before the load's end is reported, or just after.
            wait(2) { !inbox.bodies.isEmpty }
            XCTAssertEqual(inbox.bodies, ["started: /new-\(n).html"],
                           "load \(n): finished \(navigation.finished) in \(String(format: "%.1f", loaded)) s")
            webView.removeFromSuperview()
        }
    }

    /// One web view reused from spread to spread: its handlers removed, the next load started, then its handlers
    /// added again in the same turn.
    func testAReusedWebViewsHandlersAddedRightAfterItsLoadGetTheMessage() {
        let navigation = Navigation()
        let webView = makeWebView(navigation)
        let controller = webView.configuration.userContentController
        controller.addUserScript(Self.script)
        for n in 1 ... 30 {
            let inbox = Inbox()
            controller.removeAllScriptMessageHandlers()
            let before = navigation.finished
            webView.load(URLRequest(url: URL(string: "probe://book/reused-\(n).html")!))
            controller.add(inbox, name: "report")
            controller.add(inbox, name: "started")
            let start = Date()
            wait(60) { navigation.finished == before + 1 }
            let loaded = Date().timeIntervalSince(start)
            wait(2) { !inbox.bodies.isEmpty }
            XCTAssertEqual(inbox.bodies, ["started: /reused-\(n).html"],
                           "load \(n): finished \(navigation.finished - before) in \(String(format: "%.1f", loaded)) s")
        }
    }
}
