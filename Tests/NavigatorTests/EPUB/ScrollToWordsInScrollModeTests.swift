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

/// In scroll mode, a jump to words or to an anchor puts them at the start of the screen, whichever way the text runs.
/// Vertical text scrolls sideways, and the jump set only the page's top: the page stayed where it was while the call
/// said it had scrolled (ourostack/anyhoo#1709).
@MainActor @Suite(.serialized) final class ScrollToWordsInScrollModeTests {
    private final class Loaded: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        var done: CheckedContinuation<Void, Never>?

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            done?.resume()
            done = nil
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {}
    }

    enum Text: String, CaseIterable {
        case verticalFromTheRight = "vertical-rl"
        case verticalFromTheLeft = "vertical-lr"
        case horizontal = "horizontal-tb"

        /// Where the page is with the words at the start of the screen.
        var start: [Int] {
            switch self {
            case .verticalFromTheRight: return [-1000, 0]
            case .verticalFromTheLeft: return [1000, 0]
            case .horizontal: return [0, 1000]
            }
        }
    }

    /// Ten blocks of 200 pt along the text's way, the sixth holding the anchor and its words, so they start 1000 pt in.
    private static func page(writingMode: String) -> String {
        let blocks = (0 ..< 10).map { $0 == 5 ? "<div id=\"there\">Netherfield is let at last.</div>" : "<div></div>" }
        return """
        <!doctype html><html style="--USER__view: readium-scroll-on"><head>
        <meta name="viewport" content="width=device-width, height=device-height, initial-scale=1.0"/>
        <style>
        :root { writing-mode: \(writingMode); }
        body { margin: 0; }
        div { block-size: 200px; }
        </style></head><body>\(blocks.joined())</body></html>
        """
    }

    private static let handlers = [
        "decorationActivated", "keyEventReceived", "log", "logError", "pointerEventReceived", "progressionChanged",
        "selectionChanged", "spreadLoadStarted", "spreadLoaded", "tap",
    ]

    /// A guard against a hang on a crowded runner, not a measure.
    private static let sizeLimit: TimeInterval = 120

    private func load(writingMode: String) async -> (WKWebView, Loaded) {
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
        web.navigationDelegate = loaded
        await withCheckedContinuation { continuation in
            loaded.done = continuation
            web.loadHTMLString(Self.page(writingMode: writingMode), baseURL: nil)
        }
        return (web, loaded)
    }

    private func place(_ web: WKWebView) async throws -> [Int] {
        try #require(try await web.evaluateJavaScript(
            "[Math.round(window.scrollX), Math.round(window.scrollY)]"
        ) as? [NSNumber]).map(\.intValue)
    }

    private static let toWords =
        "readium.scrollToLocator({href: 'page.html', type: 'text/html', locations: {}, text: {highlight: 'Netherfield is let'}}, false)"
    private static let toAnchor = "readium.scrollToId('there', false)"

    @Test(arguments: Text.allCases, [toWords, toAnchor])
    func theWordsStartTheScreen(text: Text, jump: String) async throws {
        let (web, loaded) = await load(writingMode: text.rawValue)
        defer { withExtendedLifetime(loaded) {} }
        let vertically = text == .horizontal
        let sized = await NativeSizeSettle.wait(for: web, vertically: vertically, limit: Self.sizeLimit)
        try #require(sized, "the scroll view never took the page's size")
        try #require(try await place(web) == [0, 0], "the page didn't load at its start")

        _ = try await web.evaluateJavaScript("\(jump); true")
        let landed = try await place(web)
        #expect(landed == text.start, "landed at \(landed), not where the words start")

        // From past the words, back to them.
        _ = try await web.evaluateJavaScript("window.scrollBy(\(text.start[0] / 2), \(text.start[1] / 2)); \(jump); true")
        let back = try await place(web)
        #expect(back == text.start, "went back to \(back), not where the words start")
    }
}
