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

    private func load(html: String) async -> (WKWebView, Loaded) {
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
            web.loadHTMLString(html, baseURL: nil)
        }
        return (web, loaded)
    }

    private func load(writingMode: String) async -> (WKWebView, Loaded) {
        await load(html: Self.page(writingMode: writingMode))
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
        let sized = await NativeSizeSettle.wait(for: web, scroll: true, limit: Self.sizeLimit)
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

    enum Vertical: CaseIterable {
        case fromTheRight, fromTheRightUpwards, fromTheLeft, fromTheLeftUpwards

        var css: String {
            switch self {
            case .fromTheRight: return "writing-mode: vertical-rl; direction: ltr"
            case .fromTheRightUpwards: return "writing-mode: vertical-rl; direction: rtl"
            case .fromTheLeft: return "writing-mode: vertical-lr; direction: ltr"
            case .fromTheLeftUpwards: return "writing-mode: vertical-lr; direction: rtl"
            }
        }

        var isFromTheRight: Bool { self == .fromTheRight || self == .fromTheRightUpwards }
        var isUpwards: Bool { self == .fromTheRightUpwards || self == .fromTheLeftUpwards }
    }

    /// Vertical text with lines of 800 pt on a screen 300 pt high: the page also scrolls up and down. `low` starts 500 pt
    /// along its line, `mark` is an anchor with nothing in it, and `gone` isn't displayed.
    private static func longLines(_ text: Vertical) -> String {
        let blocks = (0 ..< 10).map { block -> String in
            switch block {
            case 3: return "<div>x<a id=\"mark\"></a><span id=\"gone\" style=\"display: none\">hidden words</span></div>"
            case 5: return "<div id=\"there\">Netherfield is let at last.</div>"
            case 7: return "<div><p style=\"margin: 0; padding-inline-start: 500px\">Low <b id=\"low\">Longbourn</b></p></div>"
            default: return "<div></div>"
            }
        }
        return """
        <!doctype html><html style="--USER__view: readium-scroll-on"><head>
        <meta name="viewport" content="width=device-width, height=device-height, initial-scale=1.0"/>
        <style>
        :root { \(text.css); }
        body { margin: 0; inline-size: 800px; }
        div { block-size: 200px; }
        </style></head><body>\(blocks.joined())</body></html>
        """
    }

    private static func toWords(_ words: String) -> String {
        "readium.scrollToLocator({href: 'page.html', type: 'text/html', locations: {}, text: {highlight: '\(words)'}}, false)"
    }

    private struct Box: Decodable {
        let left, right, top, bottom, width, height: CGFloat
    }

    private func box(_ id: String, in web: WKWebView) async throws -> Box {
        let json = try #require(try await web.evaluateJavaScript("""
        (() => {
          const b = document.getElementById("\(id)").getBoundingClientRect();
          return JSON.stringify({left: b.left, right: b.right, top: b.top, bottom: b.bottom,
                                 width: window.innerWidth, height: window.innerHeight});
        })()
        """) as? String)
        return try JSONDecoder().decode(Box.self, from: Data(json.utf8))
    }

    /// The first line goes to the side the page is read from, and its start is on the screen, wherever the page was.
    @Test(arguments: Vertical.allCases)
    func aLineLongerThanTheScreenShowsItsStart(text: Vertical) async throws {
        let (web, loaded) = await load(html: Self.longLines(text))
        defer { withExtendedLifetime(loaded) {} }
        let sized = await NativeSizeSettle.wait(for: web, scroll: true, limit: Self.sizeLimit)
        try #require(sized, "the scroll view never took the page's size")

        // Along the line from its start: past it, just past it, and at it.
        let along: CGFloat = text.isUpwards ? -1 : 1
        for panned in [0, 5, 400] as [CGFloat] {
            for (id, jump) in [
                ("there", "readium.scrollToId('there', false)"), ("there", Self.toWords("Netherfield is let")),
                ("low", "readium.scrollToId('low', false)"), ("low", Self.toWords("Longbourn")),
                ("mark", "readium.scrollToId('mark', false)"),
            ] {
                _ = try await web.evaluateJavaScript("window.scrollTo(0, 0); window.scrollBy(0, \(panned * along)); \(jump); true")
                let box = try await box(id, in: web)
                let side = text.isFromTheRight ? box.right - box.width : box.left
                #expect(abs(side) <= 1.5, "\(jump) from \(panned): \(side) pt from the side the page is read from")
                let start = text.isUpwards ? box.bottom : box.top
                #expect(start >= -1.5 && start <= box.height + 1.5, "\(jump) from \(panned): starts at \(start), off the screen")
            }
        }
    }

    /// A target that isn't displayed is nowhere, so the page stays where he was.
    @Test(arguments: Vertical.allCases)
    func aTargetThatIsNotDisplayedMovesNothing(text: Vertical) async throws {
        let (web, loaded) = await load(html: Self.longLines(text))
        defer { withExtendedLifetime(loaded) {} }
        let sized = await NativeSizeSettle.wait(for: web, scroll: true, limit: Self.sizeLimit)
        try #require(sized, "the scroll view never took the page's size")
        let there = text.isFromTheRight ? -600 : 600
        _ = try await web.evaluateJavaScript("window.scrollTo(\(there), 0); readium.scrollToId('gone', false); true")
        #expect(try await place(web) == [there, 0])
    }

    /// The load's move waits for the scroll view's size the way the page scrolls: across, in vertical text.
    @Test(arguments: Text.allCases)
    func theWaitIsForTheLengthThePageScrolls(text: Text) async throws {
        let (web, loaded) = await load(writingMode: text.rawValue)
        defer { withExtendedLifetime(loaded) {} }
        let sized = await NativeSizeSettle.wait(for: web, scroll: true, limit: Self.sizeLimit)
        try #require(sized, "the scroll view never took the page's size")

        let held = HeldSize(web.scrollView, CGSize(width: 400, height: 300))
        let early = await NativeSizeSettle.wait(for: web, scroll: true, limit: 0.5)
        #expect(!early, "a scroll view one screen long was taken for the whole page's")
        held.release()
        let late = await NativeSizeSettle.wait(for: web, scroll: true, limit: Self.sizeLimit)
        #expect(late, "the wait never ended")
    }

    @Test(arguments: Text.allCases)
    func aPageOfOneScreenIsNotWaitedFor(text: Text) async throws {
        let html = "<!doctype html><html><head><meta name=\"viewport\" content=\"width=device-width, initial-scale=1.0\"/>"
            + "<style>:root { writing-mode: \(text.rawValue); } body { margin: 0; }</style></head><body>Words</body></html>"
        let (web, loaded) = await load(html: html)
        defer { withExtendedLifetime(loaded) {} }
        // Held at a size that never matches, so only the page's own length can end the wait.
        let held = HeldSize(web.scrollView, CGSize(width: 10, height: 10))
        defer { held.release() }
        let settled = await NativeSizeSettle.wait(for: web, scroll: true, limit: 0)
        #expect(settled)
    }
}

/// Keeps a scroll view at `size`, as while WebKit has yet to give it the page's, until `release` gives it the last size
/// WebKit asked for.
@MainActor final class HeldSize {
    private let scrollView: UIScrollView
    private var asked: CGSize
    private var observation: NSKeyValueObservation?

    init(_ scrollView: UIScrollView, _ size: CGSize) {
        self.scrollView = scrollView
        asked = scrollView.contentSize
        scrollView.contentSize = size
        observation = scrollView.observe(\.contentSize) { [weak self] scrollView, _ in
            MainActor.assumeIsolated {
                guard let self, self.observation != nil, scrollView.contentSize != size else { return }
                self.asked = scrollView.contentSize
                scrollView.contentSize = size
            }
        }
    }

    func release() {
        observation?.invalidate()
        observation = nil
        scrollView.contentSize = asked
    }
}
