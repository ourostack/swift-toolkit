//
//  Copyright 2026 Readium Foundation. All rights reserved.
//  Use of this source code is governed by the BSD-style license
//  available in the top-level LICENSE file of the project.
//

import Foundation
@testable import ReadiumNavigator
import Testing
import UIKit
import WebKit

/// A scroll to the end of a paginated resource (`scrollToPosition(1)`, as a load sent to the end and the end hold
/// do) asks for the last screen, never for an offset past it. With two columns a screen, the virtual column gives the
/// resource an even number of columns, its width a whole number of screens, and the end snapped to a screen was the
/// width itself: a whole screen past the last spread. WebKit clamps that, but a page put there before the clamp has
/// no column in view (gatefold's CI, a back turn into a chapter whose paragraphs come late: its first words read at
/// the end, and the place written at 1.0).
///
/// The web view is set up as `EndSnapTests` sets its up, in a window: the script reads the screen's width and adds the
/// virtual column in animation frames, which a web view in no window never gets.
@MainActor @Suite(.serialized) final class ScrollToTheEndTests {
    private final class Loaded: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        var done: CheckedContinuation<Void, Never>?

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            done?.resume()
            done = nil
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {}
    }

    /// Columns 200 pt wide, two to a 400 pt screen; each block fills one column.
    private static func page(columns: Int) -> String {
        """
        <!doctype html><html><head>
        <meta name="viewport" content="width=device-width, height=device-height, initial-scale=1.0"/>
        <style>
        :root { height: 100vh; column-count: 2; column-gap: 0; column-fill: auto; overflow: hidden; }
        body { margin: 0; }
        .col { height: 100vh; }
        </style></head><body>\(String(repeating: "<div class=\"col\"></div>", count: columns))</body></html>
        """
    }

    private static let handlers = [
        "decorationActivated", "keyEventReceived", "log", "logError", "pointerEventReceived", "progressionChanged",
        "selectionChanged", "spreadLoadStarted", "spreadLoaded", "tap",
    ]

    /// Records each offset the page is asked to scroll to (as text, so a NaN shows), then scrolls as asked.
    private static let watch = """
    (function () {
      window.asked = [];
      const root = document.scrollingElement;
      const scroll = root.scrollTo.bind(root);
      root.scrollTo = function (options) { window.asked.push(String(options.left)); return scroll(options); };
      return true;
    })()
    """

    private let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 400, height: 300))

    private func load(columns: Int) async -> (WKWebView, Loaded) {
        let loaded = Loaded()
        let configuration = WKWebViewConfiguration()
        for name in Self.handlers {
            configuration.userContentController.add(loaded, name: name)
        }
        configuration.userContentController.addUserScript(WKUserScript(
            source: EPUBSpreadView.loadScript(named: "readium-reflowable"),
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false
        ))
        let web = WKWebView(frame: window.bounds, configuration: configuration)
        // As EPUBSpreadView and EPUBReflowableSpreadView set it up, paginated.
        web.scrollView.contentInset = .zero
        web.scrollView.contentInsetAdjustmentBehavior = .never
        web.scrollView.bounces = false
        web.scrollView.isPagingEnabled = true
        window.addSubview(web)
        window.isHidden = false
        web.navigationDelegate = loaded
        await withCheckedContinuation { continuation in
            loaded.done = continuation
            web.loadHTMLString(Self.page(columns: columns), baseURL: nil)
        }
        return (web, loaded)
    }

    private func number(_ web: WKWebView, _ script: String) async throws -> Int {
        let value = try await web.evaluateJavaScript(script)
        return try #require(value as? NSNumber).intValue
    }

    /// The page's offset and width once both have held still for a few reads.
    private func settled(_ web: WKWebView) async throws -> (x: Int, width: Int) {
        var last = (x: -1, width: -1), still = 0
        for _ in 0 ..< 60 {
            try await Task.sleep(nanoseconds: 50_000_000)
            let xAndWidth = try await number(web, "window.scrollX * 100000 + document.scrollingElement.scrollWidth")
            let now = (x: xAndWidth / 100_000, width: xAndWidth % 100_000)
            still = now == last ? still + 1 : 0
            last = now
            if still >= 4 { break }
        }
        return last
    }

    /// Six columns (three screens), seven (four, with the virtual column) and eight (four).
    @Test(arguments: [6, 7, 8])
    func aScrollToTheEndAsksForTheLastScreen(columns: Int) async throws {
        let (web, loaded) = await load(columns: columns)
        defer { withExtendedLifetime(loaded) {} }
        let start = try await settled(web)
        try #require(start.x == 0, "the page didn't load on its first screen: \(start)")
        try #require(start.width == (columns + 1) / 2 * 400, "the layout isn't whole screens of two columns: \(start)")
        _ = try await web.evaluateJavaScript(Self.watch)

        _ = try await web.evaluateJavaScript("readium.scrollToPosition('1', 'ltr', false); true")

        let asked = try #require(try await web.evaluateJavaScript("window.asked") as? [String])
        let end = try await settled(web)
        let last = start.width - 400
        let offset = try #require(asked.last.flatMap(Double.init), "the page was asked for no offset, or no number: \(asked)")
        #expect(offset <= Double(last), "asked for \(offset) of \(start.width) pt, past the last screen at \(last)")
        #expect(end.x == last, "the page isn't on its last screen: at \(end.x) of \(end.width) pt")
    }
}
