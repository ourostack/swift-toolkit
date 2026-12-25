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

    /// Loaded in no window, set up as `EPUBSpreadView` and `EPUBReflowableSpreadView` set theirs up, paginated.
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

    /// Probe (gatefold#1348): where the page and the native scroll view stand after one scroll, over time.
    @Test(arguments: [false, true], [false, true]) func probeLostScroll(inWindow: Bool, waits: Bool) async throws {
        var lost = 0
        for round in 1 ... 100 {
            let (web, loaded) = await load(inWindow: inWindow)
            defer { withExtendedLifetime(loaded) {} }
            let began = Date()
            let settled = waits ? await NativeSizeSettle.wait(for: web, vertically: false) : false
            if waits { print("PROBEWAIT window=\(inWindow) settled=\(settled) ms=\(Int(Date().timeIntervalSince(began) * 1000))") }
            let before = "\(Int(web.scrollView.contentOffset.x))/\(Int(web.scrollView.contentSize.width))"
            _ = try await web.evaluateJavaScript("""
            window.seen = []; window.t0 = performance.now();
            window.addEventListener('scroll', () => window.seen.push(Math.round(performance.now() - window.t0) + ':' + window.scrollX));
            true
            """)
            _ = try await web.evaluateJavaScript("readium.scrollToId('there', false); window.seen.push('asked:' + window.scrollX); true")
            var looks: [String] = []
            var last = -1
            for wait in [0, 20, 50, 200, 500] {
                if wait > 0 { try await Task.sleep(nanoseconds: UInt64(wait) * 1_000_000) }
                last = (try await web.evaluateJavaScript("window.scrollX") as? NSNumber)?.intValue ?? -1
                looks.append("\(last)|\(Int(web.scrollView.contentOffset.x))/\(Int(web.scrollView.contentSize.width))")
            }
            let seen = try await web.evaluateJavaScript("window.seen.join(' ')") as? String ?? "?"
            if last != 800 || looks.contains(where: { !$0.hasPrefix("800|") }) {
                lost += 1
                print("PROBE window=\(inWindow) waits=\(waits) round=\(round) native before \(before) looks \(looks) events \(seen)")
            } else if round <= 3 {
                print("PROBE ok window=\(inWindow) waits=\(waits) round=\(round) native before \(before) looks \(looks) events \(seen)")
            }
            web.window?.isHidden = true
            web.removeFromSuperview()
        }
        print("PROBE window=\(inWindow) waits=\(waits) lost \(lost) of 100")
    }
}
