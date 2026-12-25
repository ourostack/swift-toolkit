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

/// A page the script measured while WebKit showed it zoomed out keeps its own width once it is back at full size.
/// `window.innerWidth` is in zoomed pixels: four times the page's width at a quarter zoom, which WebKit can show for a
/// moment as a chapter loads. The script kept that width, and zooming back in resizes nothing it watches, so every
/// later scroll snapped to a screen four pages wide and a one-page chapter got a blank column (anyhoo#1347).
@MainActor @Suite(.serialized) final class PageWidthWhileZoomedOutTests {
    private final class Loaded: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        var done: CheckedContinuation<Void, Never>?

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            done?.resume()
            done = nil
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {}
    }

    private static let handlers = [
        "decorationActivated", "keyEventReceived", "log", "logError", "pointerEventReceived", "progressionChanged",
        "selectionChanged", "spreadLoadStarted", "spreadLoaded", "tap",
    ]

    /// `columns` columns 200 pt wide, two to a 400 pt screen. WebKit zooms out no further than the content's edges, so
    /// the content is at least as wide (eight columns) and as tall as the view is at a quarter zoom, 1600 by 1200 pt.
    private static func page(columns: Int) -> String {
        """
        <!doctype html><html><head>
        <meta name="viewport" content="width=device-width, height=device-height, initial-scale=1.0, minimum-scale=0.25"/>
        <style>
        :root { height: 100vh; column-count: 2; column-gap: 0; column-fill: auto; overflow: hidden; }
        body { margin: 0; }
        .col { height: 100vh; }
        </style></head><body>
        \(String(repeating: "<div class=\"col\"></div>", count: columns))
        <div style="position: absolute; top: 1199px; left: 0; width: 1px; height: 1px"></div>
        </body></html>
        """
    }

    private let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 400, height: 300))
    private let loaded = Loaded()

    /// A page loaded in a window, measured by the script at a quarter zoom, then put back at full size; and how many of
    /// the frames it was measured in had a blank column.
    private func measuredZoomedOut(columns: Int) async throws -> (web: WKWebView, blankFrames: Int) {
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
        web.scrollView.contentInsetAdjustmentBehavior = .never
        web.navigationDelegate = loaded
        window.addSubview(web)
        window.isHidden = false
        await withCheckedContinuation { continuation in
            loaded.done = continuation
            web.loadHTMLString(Self.page(columns: columns), baseURL: nil)
        }

        try await zoom(web, to: 0.25, innerWidth: 1600)
        // The body changes size, as it does while a chapter loads: the script measures the page in the next frames.
        let blankFrames = try #require(try await web.callAsyncJavaScript("""
        document.body.style.width = "199px";
        let blank = 0;
        for (let i = 0; i < 6; i++) {
          await new Promise(requestAnimationFrame);
          if (document.getElementById("readium-virtual-page")) { blank++; }
        }
        return blank;
        """, contentWorld: .page) as? Int)
        try await look(web, "zoomed out")
        try await zoom(web, to: 1, innerWidth: 400)
        try await look(web, "zoomed in")
        return (web, blankFrames)
    }

    /// Zooms, and waits until the page sees it. A page that never does fails here, so it can't pass for the claim.
    private func zoom(_ web: WKWebView, to scale: CGFloat, innerWidth: Int) async throws {
        var width = 0
        for _ in 0 ..< 100 where width != innerWidth {
            // Each time: WebKit's first layout of the page sets its own zoom.
            web.scrollView.setZoomScale(scale, animated: false)
            try await Task.sleep(nanoseconds: 50_000_000)
            width = try await number(web, "window.innerWidth")
        }
        try #require(width == innerWidth, "the page is \(width) pt wide to its script at zoom \(scale)")
    }

    private func look(_ web: WKWebView, _ at: String) async throws {
        let js = try await web.evaluateJavaScript("JSON.stringify({client: document.scrollingElement.clientWidth, inner: innerWidth, outerVV: visualViewport.width, vvScale: visualViewport.scale, scrollW: document.scrollingElement.scrollWidth, x: scrollX, body: document.body.getBoundingClientRect().width, col1: document.querySelectorAll('.col')[1].getBoundingClientRect().left, blank: !!document.getElementById('readium-virtual-page')})")
        print("PROBE", at, js as Any, web.scrollView.contentOffset, web.scrollView.contentSize, web.scrollView.zoomScale)
    }

    private func number(_ web: WKWebView, _ script: String) async throws -> Int {
        try #require(try await web.evaluateJavaScript(script) as? NSNumber).intValue
    }

    /// Half of the four screens' 1600 pt is 800, where the third one starts.
    @Test func aScrollLandsOnItsScreen() async throws {
        let (web, _) = try await measuredZoomedOut(columns: 8)
        _ = try await web.evaluateJavaScript("readium.scrollToPosition(0.5, 'ltr', false); true")
        let landed = try await number(web, "window.scrollX")
        for i in 0 ..< 5 { try await look(web, "after scroll \(i)"); try await Task.sleep(nanoseconds: 200_000_000) }
        #expect(landed == 800, "landed at \(landed), not on the third screen at 800")
    }

    /// Ten columns fill five screens: no blank one is needed.
    @Test func fullScreensGetNoBlankColumn() async throws {
        let (_, blankFrames) = try await measuredZoomedOut(columns: 10)
        #expect(blankFrames == 0, "five full screens had a blank column in \(blankFrames) of 6 frames")
    }
}
