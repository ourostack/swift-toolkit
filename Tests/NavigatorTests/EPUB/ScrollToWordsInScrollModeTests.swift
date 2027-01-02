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
    private static let sizeLimit: TimeInterval = 30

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

    /// WebKit can round a place by a point.
    private func isAt(_ place: [Int], _ there: [Int]) -> Bool {
        zip(place, there).allSatisfy { abs($0 - $1) <= 1 }
    }

    private func go(_ jump: String, in web: WKWebView) async -> Bool {
        await LineStartMove.run(jump, in: web, animated: false) { try? await web.evaluateJavaScript($0) } ?? false
    }

    private nonisolated static let toWords =
        "readium.scrollToLocator({href: 'page.html', type: 'text/html', locations: {}, text: {highlight: 'Netherfield is let'}}, false)"
    private nonisolated static let toAnchor = "readium.scrollToId('there', false)"

    @Test(arguments: Text.allCases, [toWords, toAnchor])
    func theWordsStartTheScreen(text: Text, jump: String) async throws {
        let (web, loaded) = await load(writingMode: text.rawValue)
        defer { withExtendedLifetime(loaded) {} }
        let sized = await NativeSizeSettle.wait(for: web, scroll: true, limit: Self.sizeLimit)
        try #require(sized, "the scroll view never took the page's size")
        try #require(try await place(web) == [0, 0], "the page didn't load at its start")

        let found = await go(jump, in: web)
        #expect(found)
        try await until { try await self.isAt(self.place(web), text.start) }
        let landed = try await place(web)
        #expect(isAt(landed, text.start), "landed at \(landed), not where the words start")

        // From past the words, back to them.
        _ = try await web.evaluateJavaScript("window.scrollBy(\(text.start[0] / 2), \(text.start[1] / 2)); true")
        try await until {
            guard try await self.follows(web) else { return false }
            return try await !self.isAt(self.place(web), text.start)
        }
        _ = await go(jump, in: web)
        try await until { try await self.isAt(self.place(web), text.start) }
        let back = try await place(web)
        #expect(isAt(back, text.start), "went back to \(back), not where the words start")
    }

    /// Time for a move that shouldn't come to come.
    private func settle(_ web: WKWebView) async {
        try? await Task.sleep(nanoseconds: 300_000_000)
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

        var isFromTheRight: Bool {
            self == .fromTheRight || self == .fromTheRightUpwards
        }

        var isUpwards: Bool {
            self == .fromTheRightUpwards || self == .fromTheLeftUpwards
        }
    }

    /// Vertical text with lines of 800 pt on a screen 300 pt high: the page also scrolls up and down. `low` starts 500 pt
    /// along its line, `near` 220 pt, `mark` is an anchor with nothing in it, and `gone` isn't displayed.
    private static func longLines(_ text: Vertical) -> String {
        let blocks = (0 ..< 10).map { block -> String in
            switch block {
            case 3: return "<div><a id=\"mark\"></a><i id=\"beside\">\(text.isUpwards ? "א" : "x")</i><span id=\"gone\" style=\"display: none\">hidden words</span></div>"
            case 5: return "<div id=\"there\">Netherfield is let at last.</div>"
            case 7: return "<div><p style=\"margin: 0; padding-inline-start: 500px\">Low <b id=\"low\">Longbourn</b></p></div>"
            case 8: return "<div><p style=\"margin: 0; padding-inline-start: 220px\"><b id=\"near\">Meryton</b></p></div>"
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

    /// Where each target starts in the page, across to the side that starts it and down, read before the page has moved: the
    /// jump's own sums aren't used to judge it.
    private func starts(_ text: Vertical, in web: WKWebView) async throws -> [String: CGPoint] {
        try #require(try await place(web) == [0, 0], "the page didn't load at its start")
        let found = try #require(try await web.evaluateJavaScript("""
        (() => {
          const e = document.scrollingElement, found = {};
          const x = \(text.isFromTheRight) ? e.scrollWidth - e.clientWidth : 0;
          const y = \(text.isUpwards) ? e.scrollHeight - e.clientHeight : 0;
          for (const id of ["there", "low", "near", "beside"]) {
            const b = document.getElementById(id).getBoundingClientRect();
            found[id] = [x + (\(text.isFromTheRight) ? b.right : b.left), y + (\(text.isUpwards) ? b.bottom : b.top)];
          }
          return found;
        })()
        """) as? [String: [NSNumber]])
        return found.mapValues { CGPoint(x: $0[0].doubleValue, y: $0[1].doubleValue) }
    }

    /// Where a target's start is on the screen, by the scroll view's own place: across from the side the page is read
    /// from, and down from the top of the screen.
    private func onScreen(_ start: CGPoint, _ text: Vertical, _ scroll: UIScrollView) -> CGPoint {
        let x = start.x * scroll.zoomScale - scroll.contentOffset.x
        return CGPoint(
            x: text.isFromTheRight ? scroll.bounds.width - x : x,
            y: start.y * scroll.zoomScale - scroll.contentOffset.y
        )
    }

    private static let jumps = [
        ("there", "readium.scrollToId('there', false)"), ("there", toWords("Netherfield is let at last.")),
        ("low", "readium.scrollToId('low', false)"), ("low", toWords("Longbourn")),
        ("near", "readium.scrollToId('near', false)"), ("near", toWords("Meryton")),
        // An anchor with nothing in it: the text beside it is what he came for.
        ("beside", "readium.scrollToId('mark', false)"),
    ]

    /// The first line goes to the side the page is read from, and its start is on the screen where nothing covers it,
    /// wherever the page was: a line at the very top of the page too, which clears what covers the screen only with the
    /// page below its own top.
    @Test(arguments: Vertical.allCases, [0, 44] as [CGFloat])
    func aLineLongerThanTheScreenShowsItsStart(text: Vertical, covered: CGFloat) async throws {
        try await showsItsStart(text, covered: covered, zoom: 1)
    }

    /// WebKit lets a page taller than the screen be zoomed out. The page's script lets none be zoomed in.
    @Test(arguments: Vertical.allCases)
    func aZoomedPageShowsTheStartOfItsLine(text: Vertical) async throws {
        try await showsItsStart(text, covered: 0, zoom: 0.5)
        try await showsItsStart(text, covered: 44, zoom: 0.5)
    }

    private func showsItsStart(_ text: Vertical, covered: CGFloat, zoom: CGFloat) async throws {
        let (web, loaded) = await load(html: Self.longLines(text))
        defer { withExtendedLifetime(loaded) {} }
        let sized = await NativeSizeSettle.wait(for: web, scroll: true, limit: Self.sizeLimit)
        try #require(sized, "the scroll view never took the page's size")
        let starts = try await starts(text, in: web)
        let scroll = web.scrollView
        if zoom != 1 {
            scroll.setZoomScale(zoom, animated: false)
            let zoomed = await NativeSizeSettle.wait(for: web, scroll: true, limit: Self.sizeLimit)
            try #require(zoomed && abs(scroll.zoomScale - zoom) < 0.01, "the page is at zoom \(scroll.zoomScale)")
        }
        scroll.contentInset = UIEdgeInsets(top: covered, left: 0, bottom: covered, right: 0)

        let height = scroll.bounds.height
        let first = text.isUpwards ? scroll.contentSize.height - height : 0
        let along: CGFloat = text.isUpwards ? -1 : 1
        func isClear(_ y: CGFloat, _ length: CGFloat) -> Bool {
            (text.isUpwards ? y - length : y) >= covered - 1.5 && (text.isUpwards ? y : y + length) <= height - covered + 1.5
        }
        // Along the line from its start: before it, at it, just past it, and well past it.
        for panned in zoom == 1 ? Set([-covered, 0, 5, 400]).sorted() : [-covered, 400] {
            // Words and anchors differ only in how the page finds them.
            for (id, jump) in Self.jumps where panned == 400 || jump.hasPrefix("readium.scrollToId") {
                let target = try #require(starts[id])
                scroll.contentOffset = CGPoint(x: scroll.contentOffset.x, y: first + panned * along)
                try await Task.sleep(nanoseconds: 50_000_000)
                let before = onScreen(target, text, scroll).y
                let found = await go(jump, in: web)
                #expect(found)
                // The page can hear of each move seconds later here, so that is asked from one place.
                let asksThePage = zoom == 1 && panned == 400
                if asksThePage { try await until { try await self.follows(web) } }
                try await Task.sleep(nanoseconds: 50_000_000)

                let start = onScreen(target, text, scroll)
                // The page's end can come before the line reaches the side.
                let edge = target.x * zoom
                let into = text.isFromTheRight ? scroll.contentSize.width - edge : edge
                let short = max(0, into - (scroll.contentSize.width - scroll.bounds.width))
                #expect(abs(start.x - short) <= 2 * max(1, zoom), "\(jump) from \(panned): \(start.x) pt from the side the page is read from, not \(short)")
                #expect(isClear(start.y, 6 * zoom), "\(jump) from \(panned): starts at \(start.y), off the screen or covered")
                if isClear(before, 30 * zoom) {
                    #expect(abs(start.y - before) <= 1.5, "\(jump) from \(panned): moved from \(before) to \(start.y), though it was clear")
                }
                if asksThePage {
                    let follows = try await follows(web)
                    #expect(follows, "\(jump) from \(panned): the page isn't where its scroll view is")
                }
            }
        }
        #expect(abs(scroll.zoomScale - zoom) < 0.01, "the page's zoom became \(scroll.zoomScale)")
    }

    /// Whether the page and its scroll view agree where it is. Resting past its top or its end, the page can say it is at it.
    private func follows(_ web: WKWebView) async throws -> Bool {
        let at = try #require(try await web.evaluateJavaScript("""
        (() => {
          const e = document.scrollingElement, style = window.getComputedStyle(document.documentElement);
          const right = style.writingMode == "vertical-rl";
          const up = style.writingMode.startsWith("vertical") && style.direction == "rtl";
          return [
            window.scrollX + (right ? e.scrollWidth - e.clientWidth : 0),
            window.scrollY + (up ? e.scrollHeight - e.clientHeight : 0),
          ];
        })()
        """) as? [NSNumber]).map { CGFloat($0.doubleValue) }
        let scroll = web.scrollView, offset = scroll.contentOffset
        let end = max(0, scroll.contentSize.height - scroll.bounds.height)
        return abs(at[0] - offset.x) < 1.5 && abs(min(max(at[1], 0), end) - min(max(offset.y, 0), end)) < 1.5
    }

    private func until(_ done: () async throws -> Bool) async throws {
        let limit = Date().addingTimeInterval(Self.sizeLimit)
        while try await !done(), Date() < limit {
            try await Task.sleep(nanoseconds: 16_000_000)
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
        _ = try await web.evaluateJavaScript("window.scrollTo(\(there), 0); true")
        try await until { try await self.follows(web) }
        let from = web.scrollView.contentOffset
        for _ in 0 ..< 3 {
            let found = await go("readium.scrollToId('gone', false)", in: web)
            #expect(found)
            await settle(web)
            let stayed = try await place(web)
            #expect(isAt(stayed, [there, 0]), "went to \(stayed)")
            #expect(web.scrollView.contentOffset == from)
        }
    }

    /// A jump made while the scroll view still has its size from before the page was laid out waits for the page's.
    @Test(arguments: Vertical.allCases)
    func aJumpWaitsForTheScrollViewToTakeThePagesSize(text: Vertical) async throws {
        let (web, loaded) = await load(html: Self.longLines(text))
        defer { withExtendedLifetime(loaded) {} }
        let sized = await NativeSizeSettle.wait(for: web, scroll: true, limit: Self.sizeLimit)
        try #require(sized, "the scroll view never took the page's size")
        let there = try #require(try await starts(text, in: web)["there"])

        let limit = NativeSizeSettle.limit
        let scroll = web.scrollView
        let held = HeldSize(scroll, scroll.bounds.size)
        // Where the page is as the jump begins to wait, and as its size comes: nil until then.
        var from: CGPoint?, asTheSizeCame: CGPoint?
        NativeSizeSettle.limit = Self.sizeLimit
        NativeSizeSettle.began = { waiting in
            guard waiting === web else { return }
            from = scroll.contentOffset
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 200_000_000)
                asTheSizeCame = scroll.contentOffset
                held.release()
            }
        }
        defer {
            NativeSizeSettle.limit = limit
            NativeSizeSettle.began = nil
        }
        let found = await go(Self.toAnchor, in: web)
        #expect(found)
        #expect(asTheSizeCame != nil, "the jump didn't wait")
        #expect(asTheSizeCame == from, "the page moved before its size came")
        try await until { try await self.follows(web) }
        await settle(web)
        let agrees = try await follows(web)
        #expect(agrees, "the page isn't where its scroll view is: \(scroll.contentOffset) of \(scroll.contentSize)")
        let start = onScreen(there, text, scroll)
        #expect(abs(start.x) <= 2, "\(start.x) pt from the side the page is read from")
    }

    /// A scroll view doesn't animate here, without an app, so this reads where it is asked to go.
    @Test(arguments: Vertical.allCases)
    func anAnimatedJumpIsSentToTheWords(text: Vertical) async throws {
        let (web, loaded) = await load(html: Self.longLines(text))
        defer { withExtendedLifetime(loaded) {} }
        let sized = await NativeSizeSettle.wait(for: web, scroll: true, limit: Self.sizeLimit)
        try #require(sized, "the scroll view never took the page's size")
        let there = try #require(try await starts(text, in: web)["there"])
        var sent: (to: CGPoint, animated: Bool)?
        let found = await LineStartMove.run(
            Self.toAnchor, in: web, animated: true, scrollTo: { sent = ($1, $2) }
        ) { try? await web.evaluateJavaScript($0) }
        #expect(found == true)
        let move = try #require(sent, "the page wasn't asked to move")
        #expect(move.animated)
        let edge = text.isFromTheRight ? there.x - web.scrollView.bounds.width : there.x
        #expect(abs(move.to.x - edge) <= 2, "sent to \(move.to.x), not \(edge)")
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
    func aPageOfOneScreenIsNotWaitedFor(text: Text) async {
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
