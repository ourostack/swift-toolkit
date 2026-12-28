//
//  Copyright 2026 Readium Foundation. All rights reserved.
//  Use of this source code is governed by the BSD-style license
//  available in the top-level LICENSE file of the project.
//

@testable import ReadiumNavigator
import ReadiumShared
import UIKit
import WebKit
import XCTest

/// A turn within a chapter ends on its page. On a busy device an animated turn ended before it had moved, the next one
/// started between two pages, and one of the two was lost (anyhoo#1551).
///
/// An XCTest case, as the other tests that wait on WebKit are (`WarmWebViewPageTests`).
@MainActor
final class AnimatedTurnTests: XCTestCase {
    private final class Delegate: EPUBNavigatorDelegate {
        var opened = false
        func navigator(_ navigator: Navigator, locationDidChange locator: Locator) { opened = true }
        func navigator(_ navigator: Navigator, presentError error: NavigatorError) {}
    }

    private var window: UIWindow?
    private let delegate = Delegate()

    override func setUp() {
        super.setUp()
        WebKitWarmth.warm()
    }

    override func tearDown() {
        window?.isHidden = true
        window = nil
        super.tearDown()
    }

    /// Spins the main run loop until `done`, at most `seconds`.
    private func wait(_ seconds: TimeInterval, until done: () -> Bool) {
        let end = Date().addingTimeInterval(seconds)
        while !done(), Date() < end {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
    }

    private func script(_ source: String, in web: WKWebView) -> Any? {
        var answer: Any?
        var answered = false
        web.evaluateJavaScript(source) { value, _ in
            answer = value
            answered = true
        }
        wait(30) { answered }
        return answer
    }

    private func spread(in view: UIView) -> EPUBReflowableSpreadView? {
        (view as? EPUBReflowableSpreadView) ?? view.subviews.lazy.compactMap { self.spread(in: $0) }.first
    }

    /// A chapter many screens long, open on its first.
    private func open() throws -> (EPUBNavigatorViewController, EPUBReflowableSpreadView) {
        let words = (0 ..< 400).map { "<p>Paragraph \($0) of a chapter long enough to turn through.</p>" }.joined()
        let page = "<!DOCTYPE html><html xmlns=\"http://www.w3.org/1999/xhtml\"><head><title>Chapter</title></head><body>\(words)</body></html>"
        let publication = Publication(
            manifest: Manifest(
                metadata: Metadata(title: "Reflowable"),
                readingOrder: [Link(href: "chapter.html", mediaType: .xhtml)]
            ),
            container: SingleResourceContainer(resource: DataResource(string: page), at: AnyURL(string: "chapter.html")!)
        )
        let navigator = try EPUBNavigatorViewController(publication: publication, initialLocation: nil)
        navigator.delegate = delegate
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 400, height: 600))
        window.rootViewController = navigator
        window.isHidden = false
        self.window = window
        wait(120) { delegate.opened && !navigator.isNavigating }
        let spread = try XCTUnwrap(spread(in: navigator.view), "no chapter on screen")
        wait(120) { spread.scrollView.contentSize.width > 20 * spread.scrollView.bounds.width }
        XCTAssertGreaterThan(spread.scrollView.contentSize.width, 20 * spread.scrollView.bounds.width, "the chapter has too few pages")
        wait(1) { false }
        return (navigator, spread)
    }

    /// The end of an earlier scroll's reports comes while the turn is under way.
    func testAnEarlierScrollsLastReportDoesNotEndATurn() throws {
        let (navigator, spread) = try open()
        let scrollView = spread.scrollView
        // Reports of the page elsewhere, each a change, so their end always counts as one.
        _ = script("""
        var reports = 0;
        setInterval(() => {
          reports = (reports + 1) % 1000;
          webkit.messageHandlers.progressionChanged.postMessage({ first: reports / 1000, last: reports / 1000 });
        }, 5); true
        """, in: spread.webView)

        var endedAt: CGFloat?
        Task { @MainActor in
            _ = await navigator.goForward(options: .animated)
            endedAt = scrollView.contentOffset.x
        }
        wait(30) {
            spread.perform(NSSelectorFromString("notifyPagesDidChange"))
            return endedAt != nil
        }
        XCTAssertEqual(try XCTUnwrap(endedAt), scrollView.bounds.width, accuracy: 1, "the turn ended before its page was there")
    }

    /// A touch can stop the scroll and leave the page where it was.
    func testATurnStoppedOnItsWayStillReachesItsPage() throws {
        let (navigator, spread) = try open()
        let scrollView = spread.scrollView
        let width = scrollView.bounds.width
        var stopped = false
        for turn in 1 ... 10 where !stopped {
            let from = scrollView.contentOffset.x
            var ended = false
            Task { @MainActor in
                _ = await navigator.goForward(options: .animated)
                ended = true
            }
            wait(30) { ended || scrollView.contentOffset.x > from + 1 }
            if scrollView.contentOffset.x < from + width - 1 {
                stopped = true
                scrollView.setContentOffset(CGPoint(x: from, y: 0), animated: false)
            }
            wait(30) { ended }
            XCTAssertEqual(scrollView.contentOffset.x, CGFloat(turn) * width, accuracy: 1, "turn \(turn), stopped \(stopped)")
        }
        XCTAssertTrue(stopped, "no turn was stopped on its way, so this proves nothing")
    }

    func testATurnFromBetweenTwoPagesLandsOnAWholeOne() throws {
        let (navigator, spread) = try open()
        let scrollView = spread.scrollView
        let width = scrollView.bounds.width
        for animated in [false, true] {
            let from = 1.06 * width
            scrollView.setContentOffset(CGPoint(x: from, y: 0), animated: false)
            wait(30) { ((script("window.scrollX", in: spread.webView) as? NSNumber)?.doubleValue).map { abs($0 - from) < 1 } == true }
            var ended = false
            Task { @MainActor in
                _ = await navigator.goForward(options: NavigatorGoOptions(animated: animated))
                ended = true
            }
            wait(30) { ended }
            wait(1) { false }
            XCTAssertEqual(scrollView.contentOffset.x, 2 * width, accuracy: 1, animated ? "animated" : "not animated")
        }
    }
}
