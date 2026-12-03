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

/// The end hold's last put, when its limit runs out with the page short of the end, must leave the page there: in its
/// script as well as in the scroll view. Gatefold run 47171417565 (job 144519103271), a turn back into a chapter whose
/// paragraphs come late: the content grew to 37152 pt, the hold's limit ran out with the page at the old end, 19264,
/// and the hold put the scroll view at 35776 and stopped. The page's script still had 19264 ("the page, on answering,
/// at [19264,37152]"), and 0.9 s later the scroll view was back at 19264: he was left mid-chapter.
///
/// The seam is `EndPut.afterNativePut`: in the same turn as the scroll view's put, before the page has heard of it,
/// the page snaps its own offset as Readium's `snapCurrentPosition` does when its ResizeObserver fires on a late
/// layout. A put that left the page's script where it was loses to that write.
///
/// The web view is set up as `EndSnapTests` sets its up, in a window.
@MainActor @Suite(.serialized) final class EndPutTests {
    private final class Loaded: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        var done: CheckedContinuation<Void, Never>?

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            done?.resume()
            done = nil
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {}
    }

    /// Columns 200 pt wide, two to a 400 pt screen; each block fills one column. Four columns: two screens.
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

    /// What Readium's `snapCurrentPosition` writes: the page's own offset, snapped to a screen.
    private static let snapOfItsOwn = """
    (function () {
      var value = window.scrollX + 2;
      document.scrollingElement.scrollLeft = value - (value % window.innerWidth);
      return true;
    })()
    """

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

    /// He turned back into the resource and its first layout's end is where he is: 400 of 800 pt. Then its late
    /// paragraphs come: 1600 pt, its last screen at 1200, and the page still at the old end.
    private func atTheOldEndOfAGrownLayout() async throws -> (WKWebView, Loaded) {
        let (web, loaded) = await load()
        _ = try await settled(web)
        _ = try await web.evaluateJavaScript("document.scrollingElement.scrollLeft = 400; true")
        let first = try await settled(web)
        try #require(first.x == 400 && first.width == 800 && first.nativeX == 400)
        _ = try await web.evaluateJavaScript("""
        for (var i = 0; i < 4; i++) { var c = document.createElement('div'); c.className = 'col'; document.body.appendChild(c); }
        true
        """)
        let grown = try await settled(web)
        try #require(grown.x == 400 && grown.width == 1600 && grown.nativeX == 400, "the page moved as the layout grew: \(grown)")
        return (web, loaded)
    }

    @Test func aPutIsDoneOnceThePagesScriptHasTheEnd() async throws {
        let (web, loaded) = try await atTheOldEndOfAGrownLayout()
        defer { withExtendedLifetime(loaded) {} }

        let outcome = await EndPut(webView: web, rtl: false).put(at: 1200)

        #expect(outcome.followed, "the put came back with \(outcome.description)")
        let x = try await number(web, "window.scrollX")
        #expect(x == 1200, "the put came back with the page's script at \(x)")
        #expect(web.scrollView.contentOffset.x == 1200)
    }

    @Test func aSnapOfThePagesOwnAsThePutLandsDoesNotTakeThePageBack() async throws {
        let (web, loaded) = try await atTheOldEndOfAGrownLayout()
        defer { withExtendedLifetime(loaded) {} }

        let outcome = await EndPut(webView: web, rtl: false, afterNativePut: {
            web.evaluateJavaScript(Self.snapOfItsOwn, completionHandler: nil)
        }).put(at: 1200)

        let end = try await settled(web)
        #expect(end.x == 1200, "the page's script is at \(end.x) of \(end.width) pt, not at its last screen (put: \(outcome.description))")
        #expect(end.nativeX == 1200, "the scroll view went back to \(end.nativeX) (put: \(outcome.description))")
        #expect(outcome.followed, "the put came back with \(outcome.description)")
    }

    @Test func followedNeedsBothOnTheSameLayoutsLastScreen() {
        func outcome(_ page: (CGFloat, CGFloat), _ native: (CGFloat, CGFloat), rtl: Bool = false) -> EndPut.Outcome {
            EndPut.Outcome(tries: 1, pageWidth: page.0, pageX: page.1, innerWidth: 400, nativeWidth: native.0, nativeX: native.1, viewWidth: 400, rtl: rtl)
        }
        #expect(outcome((1600, 1200), (1600, 1200)).followed)
        // The page's script still at the old end, as in gatefold run 47171417565 (19264 of 37152).
        #expect(!outcome((1600, 400), (1600, 1200)).followed)
        // The script still on the old layout.
        #expect(!outcome((800, 400), (1600, 1200)).followed)
        // The scroll view taken back.
        #expect(!outcome((1600, 1200), (1600, 400)).followed)
        // Right to left the end is the scroll view's 0, and the script's most negative offset.
        #expect(outcome((1600, -1200), (1600, 0), rtl: true).followed)
        #expect(!outcome((1600, -400), (1600, 0), rtl: true).followed)
        // An unread page is not followed.
        #expect(!outcome((-1, -1), (1600, 1200)).followed)
    }
}
