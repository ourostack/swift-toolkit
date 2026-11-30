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

/// A load sent to the end of a resource scrolls to progression 1. When the resource's layout has just grown to an odd
/// number of columns, two to a screen, its script has not yet added the blank column that makes the count even: the
/// scroll goes past the end the scroll view can reach, and the scroll view clamps it to the end of the odd layout, half
/// a screen short of a page boundary. The blank column then comes, and the script snaps the page to a boundary. It must
/// snap to the last screen, where the user turned back to, not the screen before it (gatefold run 46460535318: a turn
/// back into a chapter whose paragraphs came late landed a spread short of its end, at 34400 of 37152 pt).
///
/// The web view is set up as `EPUBSpreadView` and `EPUBReflowableSpreadView` set theirs up, with Readium CSS's viewport
/// meta: the clamp is the native scroll view's, so a plain web view (zoomed to fit a 980 pt page, no paging) doesn't
/// show it.
@MainActor @Suite(.serialized) final class EndSnapTests {
    private final class Loaded: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        var done: CheckedContinuation<Void, Never>?

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            done?.resume()
            done = nil
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {}
    }

    /// Columns 200 pt wide, two to a 400 pt screen; each block fills one column.
    private static let page = """
    <!doctype html><html><head>
    <meta name="viewport" content="width=device-width, height=device-height, initial-scale=1.0"/>
    <style>
    :root { height: 100vh; column-count: 2; column-gap: 0; column-fill: auto; overflow: hidden; }
    body { margin: 0; }
    .col { height: 100vh; }
    </style></head><body><div class="col"></div><div class="col"></div><div class="col"></div><div class="col"></div></body></html>
    """

    private static let handlers = [
        "decorationActivated", "keyEventReceived", "log", "logError", "pointerEventReceived", "progressionChanged",
        "selectionChanged", "spreadLoadStarted", "spreadLoaded", "tap",
    ]

    private let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 400, height: 300))

    private func load() async -> (WKWebView, Loaded) {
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
            web.loadHTMLString(Self.page, baseURL: nil)
        }
        return (web, loaded)
    }

    private func number(_ web: WKWebView, _ script: String) async throws -> Int {
        let value = try await web.evaluateJavaScript(script)
        return try #require(value as? NSNumber).intValue
    }

    /// The page's offset and width, and the scroll view's offset, once all three have held still for a few reads.
    private func settled(_ web: WKWebView) async throws -> (x: Int, width: Int, nativeX: Int) {
        var last = (x: -1, width: -1, nativeX: -1), still = 0
        for _ in 0 ..< 60 {
            try await Task.sleep(nanoseconds: 50_000_000)
            let xAndWidth = try await number(web, "window.scrollX * 100000 + document.scrollingElement.scrollWidth")
            let now = (x: xAndWidth / 100_000, width: xAndWidth % 100_000, nativeX: Int(web.scrollView.contentOffset.x))
            still = now == last ? still + 1 : 0
            last = now
            if still >= 4 { break }
        }
        return last
    }

    @Test func aScrollToTheEndOfAnOddLayoutLandsOnTheLastScreenOnceItsBlankColumnComes() async throws {
        let (web, loaded) = await load()
        defer { withExtendedLifetime(loaded) {} }
        // The resource as it loaded: four columns, two screens, the script's first look at its width done.
        let start = try await settled(web)
        try #require(start.x == 0)
        try #require(start.width == 800)

        // Its late paragraphs come: seven columns. The load's scroll to the end goes in the same turn, before the
        // script has seen the new width.
        _ = try await web.evaluateJavaScript("""
        for (var i = 0; i < 3; i++) { var c = document.createElement('div'); c.className = 'col'; document.body.appendChild(c); }
        readium.scrollToPosition(1, 'ltr', false);
        true
        """)

        let end = try await settled(web)
        #expect(end.width == 1600, "the blank column that makes the count even never came")
        #expect(end.x == end.width - 400, "the page snapped to \(end.x) of \(end.width) pt, not to its last screen")
        #expect(end.nativeX == end.x, "the scroll view is at \(end.nativeX), the page at \(end.x)")
    }

    /// The scroll view can move the page back after the snap above: its content size still had the odd layout's
    /// width, so it clamped the snapped offset to that layout's end and sent the page that offset, half a screen short
    /// (EndSnapTests probe, swift-toolkit run 46516088142: snapped to 1200, moved back to 1000, then snapped to 800).
    /// When the script next looks at the layout, a page left inside its last screen goes to the last screen.
    @Test func aPageMovedBackInsideItsLastScreenGoesToTheLastScreenWhenTheLayoutIsLookedAtAgain() async throws {
        let (web, loaded) = await load()
        defer { withExtendedLifetime(loaded) {} }
        _ = try await settled(web)
        _ = try await web.evaluateJavaScript("""
        for (var i = 0; i < 4; i++) { var c = document.createElement('div'); c.className = 'col'; document.body.appendChild(c); }
        true
        """)
        let grown = try await settled(web)
        try #require(grown.width == 1600)

        // Half a screen short of the end, as the scroll view left it, and the body's size changes in the same turn, so
        // the script looks at the layout again (its ResizeObserver).
        _ = try await web.evaluateJavaScript("""
        document.scrollingElement.scrollLeft = 1000;
        document.body.style.paddingRight = '1px';
        true
        """)

        let end = try await settled(web)
        try #require(end.width == 1600, "the body's padding changed the layout")
        #expect(end.x == 1200, "the page snapped to \(end.x) of \(end.width) pt, not to its last screen")
        #expect(end.nativeX == end.x, "the scroll view is at \(end.nativeX), the page at \(end.x)")
    }

    /// A page off a boundary on an earlier screen still snaps back to the start of that screen.
    @Test func aPageOffABoundaryOnAnEarlierScreenSnapsToItsStart() async throws {
        let (web, loaded) = await load()
        defer { withExtendedLifetime(loaded) {} }
        _ = try await settled(web)
        _ = try await web.evaluateJavaScript("""
        for (var i = 0; i < 4; i++) { var c = document.createElement('div'); c.className = 'col'; document.body.appendChild(c); }
        true
        """)
        let grown = try await settled(web)
        try #require(grown.width == 1600)

        _ = try await web.evaluateJavaScript("""
        document.scrollingElement.scrollLeft = 600;
        document.body.style.paddingRight = '1px';
        true
        """)

        let end = try await settled(web)
        try #require(end.width == 1600, "the body's padding changed the layout")
        #expect(end.x == 400)
        #expect(end.nativeX == end.x)
    }

    @Test func aPageOnAnEarlierScreenStaysThereWhenTheLayoutGrows() async throws {
        let (web, loaded) = await load()
        defer { withExtendedLifetime(loaded) {} }
        let start = try await settled(web)
        try #require(start.x == 0)

        // He is on the first screen; columns arrive after his page. He stays on it.
        _ = try await web.evaluateJavaScript("""
        for (var i = 0; i < 3; i++) { var c = document.createElement('div'); c.className = 'col'; document.body.appendChild(c); }
        true
        """)

        let end = try await settled(web)
        #expect(end.width == 1600)
        #expect(end.x == 0)
        #expect(end.nativeX == 0)
    }
}
