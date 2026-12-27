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

/// A scroll asked of a paginated page that has loaded but drawn no animation frame yet lands where it was asked.
/// `scrollToId`, `scrollToLocator` and `scrollToPosition` snap their offset to a screen by the page's width, which the
/// script learned only in an animation frame after its load. Before that frame the width was 0, the snap `x - x % 0`
/// was NaN, and a scroll to NaN goes to 0: the page stayed on its first screen while the call said it had scrolled
/// (gatefold#950: a chapter shown hidden, just loaded, its anchor's box at 956 pt, scrolled to 0).
///
/// The web view is in no window, so it never draws a frame (as `ScrollToTheEndTests` found): the state the page is in
/// between its load and its first frame, held still.
@MainActor @Suite(.serialized) final class SnapBeforeAFrameTests {
    private final class Loaded: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        var done: CheckedContinuation<Void, Never>?
        var window: UIWindow?

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            done?.resume()
            done = nil
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {}
    }

    /// Six columns 200 pt wide, two to a 400 pt screen: three screens. The fifth column, on the third screen (800 pt),
    /// holds the anchor and its words.
    private static let page = """
    <!doctype html><html><head>
    <meta name="viewport" content="width=device-width, height=device-height, initial-scale=1.0"/>
    <style>
    :root { height: 100vh; column-count: 2; column-gap: 0; column-fill: auto; overflow: hidden; }
    body { margin: 0; }
    .col { height: 100vh; }
    </style></head><body>
    <div class="col"></div><div class="col"></div><div class="col"></div><div class="col"></div>
    <div class="col" id="there">Netherfield is let at last.</div><div class="col"></div>
    </body></html>
    """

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

    /// A guard against a hang, not a measure: the navigator's own 1 s ran out on a crowded CI runner, whose first web view
    /// took minutes to load (runs 51844707828 and 52052855801).
    private static let sizeLimit: TimeInterval = 120

    /// Loaded in no window unless `inWindow`, set up as `EPUBSpreadView` and `EPUBReflowableSpreadView` set theirs up, paginated.
    private func load(inWindow: Bool = false) async -> (WKWebView, Loaded) {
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
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 400, height: 300), configuration: configuration)
        web.scrollView.contentInset = .zero
        web.scrollView.contentInsetAdjustmentBehavior = .never
        web.scrollView.bounces = false
        web.scrollView.isPagingEnabled = true
        web.navigationDelegate = loaded
        if inWindow {
            let window = UIWindow(frame: web.frame)
            window.addSubview(web)
            window.isHidden = false
            loaded.window = window
        }
        await withCheckedContinuation { continuation in
            loaded.done = continuation
            web.loadHTMLString(Self.page, baseURL: nil)
        }
        return (web, loaded)
    }

    /// Asks the loaded page to scroll by `call`, and returns the offsets it asked the document for and where it landed.
    /// The page must be laid out as three screens of two columns, on its first, so a setup that failed can't pass for
    /// the claim.
    private func scroll(_ call: String) async throws -> (asked: [String], landed: Int) {
        let (web, loaded) = await load()
        // Scrolled before the scroll view has the page's size, it is sent back to the start now and then (gatefold#1348).
        let sized = await NativeSizeSettle.wait(for: web, vertically: false, limit: Self.sizeLimit)
        #expect(sized, "the scroll view never took the page's size")
        defer { withExtendedLifetime(loaded) {} }
        let laidOut = try #require(try await web.evaluateJavaScript(
            "[document.scrollingElement.scrollWidth, window.innerWidth, window.scrollX]"
        ) as? [NSNumber]).map(\.intValue)
        try #require(laidOut == [1200, 400, 0], "the page isn't three 400 pt screens, on its first: \(laidOut)")
        _ = try await web.evaluateJavaScript(Self.watch)

        _ = try await web.evaluateJavaScript("\(call); true")

        let asked = try #require(try await web.evaluateJavaScript("window.asked") as? [String])
        let landed = try #require(try await web.evaluateJavaScript("window.scrollX") as? NSNumber).intValue
        return (asked, landed)
    }

    @Test func aScrollToAnIdLandsOnItsScreen() async throws {
        let (asked, landed) = try await scroll("readium.scrollToId('there', false)")
        #expect(asked == ["800"], "asked for \(asked), not the anchor's screen at 800")
        #expect(landed == 800, "landed at \(landed), not the anchor's screen at 800")
    }

    @Test func aScrollToALocatorsWordsLandsOnTheirScreen() async throws {
        let (asked, landed) = try await scroll(
            "readium.scrollToLocator({href: 'page.html', type: 'text/html', locations: {}, text: {highlight: 'Netherfield is let'}}, false)"
        )
        #expect(asked == ["800"], "asked for \(asked), not the words' screen at 800")
        #expect(landed == 800, "landed at \(landed), not the words' screen at 800")
    }

    /// Half of 1200 pt is 600, inside the second screen: snapped to its start, 400.
    @Test func aScrollToAPositionLandsOnItsScreen() async throws {
        let (asked, landed) = try await scroll("readium.scrollToPosition(0.5, 'ltr', false)")
        #expect(asked == ["400"], "asked for \(asked), not the middle screen at 400")
        #expect(landed == 400, "landed at \(landed), not the middle screen at 400")
    }

    /// A page on screen that scrolls as it finishes loading keeps the place: without the wait, 47 of 100 were sent back to
    /// the start as the scroll view took the page's size (gatefold#1348).
    @Test func aPageOnScreenKeepsItsFirstScroll() async throws {
        for round in 1 ... 10 {
            let (web, loaded) = await load(inWindow: true)
            defer { withExtendedLifetime(loaded) {} }
            let settled = await NativeSizeSettle.wait(for: web, vertically: false, limit: Self.sizeLimit)
            #expect(settled, "round \(round): the scroll view never took the page's size")
            _ = try await web.evaluateJavaScript("readium.scrollToId('there', false); true")
            try await Task.sleep(nanoseconds: 300_000_000)
            let x = try await (web.evaluateJavaScript("window.scrollX") as? NSNumber)?.intValue
            #expect(x == 800, "round \(round): at \(x ?? -1), not the 800 it was sent to")
            web.window?.isHidden = true
            web.removeFromSuperview()
        }
    }
}
