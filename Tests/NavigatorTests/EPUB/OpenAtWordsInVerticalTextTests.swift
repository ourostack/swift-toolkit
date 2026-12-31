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

/// A book in vertical text opened at words or at an anchor opens there and stays there, though its scroll view is late to
/// take the chapter's width (ourostack/anyhoo#1709). The load's move waited for the height, which vertical text fills
/// at once.
///
/// An XCTest case, as the other tests that wait on WebKit are (`WarmWebViewPageTests`).
@MainActor
final class OpenAtWordsInVerticalTextTests: XCTestCase {
    private final class Delegate: EPUBNavigatorDelegate {
        func navigator(_ navigator: Navigator, presentError error: NavigatorError) {}
    }

    private let limit = NativeSizeSettle.limit

    override func setUp() {
        super.setUp()
        WebKitWarmth.warm()
    }

    override func tearDown() {
        EPUBNavigatorViewController.reportsMoveAfterLoad = nil
        NativeSizeSettle.began = nil
        NativeSizeSettle.limit = limit
        super.tearDown()
    }

    private func wait(_ seconds: TimeInterval, until done: () -> Bool) {
        let end = Date().addingTimeInterval(seconds)
        while !done(), Date() < end {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
    }

    private func webView(in view: UIView) -> WKWebView? {
        (view as? WKWebView) ?? view.subviews.lazy.compactMap { self.webView(in: $0) }.first
    }

    private func evaluate(_ script: String, in web: WKWebView) -> Any? {
        var answer: Any?
        var answered = false
        web.evaluateJavaScript(script) { value, _ in
            answer = value
            answered = true
        }
        wait(60) { answered }
        return answer
    }

    func testOpensAtWords() throws {
        try opens(at: Locator(href: AnyURL(string: "chapter.html")!, mediaType: .xhtml, text: .init(highlight: "Netherfield is let")))
    }

    func testOpensAtAnAnchor() throws {
        try opens(at: Locator(href: AnyURL(string: "chapter.html")!, mediaType: .xhtml, locations: .init(fragments: ["there"])))
    }

    private func opens(at locator: Locator) throws {
        let blocks = (0 ..< 20).map { $0 == 10 ? "<p id=\"there\">Netherfield is let at last.</p>" : "<p>Words</p>" }.joined()
        let page = "<!DOCTYPE html><html xmlns=\"http://www.w3.org/1999/xhtml\"><head><title>Chapter</title>"
            + "<style>p { block-size: 200px; margin: 0; }</style></head><body>\(blocks)</body></html>"
        let publication = Publication(
            manifest: Manifest(
                metadata: Metadata(title: "Vertical", languages: ["ja"], readingProgression: .rtl),
                readingOrder: [Link(href: "chapter.html", mediaType: .xhtml)]
            ),
            container: SingleResourceContainer(resource: DataResource(string: page), at: AnyURL(string: "chapter.html")!)
        )
        let navigator = try EPUBNavigatorViewController(publication: publication, initialLocation: locator)
        let delegate = Delegate()
        navigator.delegate = delegate

        var held: HeldSize?
        var widthAtTheMove: CGFloat?
        // Long enough for a crowded runner: the move goes once the width comes, not because the wait gave up.
        NativeSizeSettle.limit = 60
        NativeSizeSettle.began = { web in
            guard held == nil else { return }
            held = HeldSize(web.scrollView, web.scrollView.bounds.size)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                MainActor.assumeIsolated { held?.release() }
            }
        }
        EPUBNavigatorViewController.reportsMoveAfterLoad = { moved, _, _ in
            guard moved === navigator, let web = self.webView(in: navigator.view) else { return }
            widthAtTheMove = web.scrollView.contentSize.width
        }

        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 400, height: 600))
        window.rootViewController = navigator
        window.isHidden = false
        defer { window.isHidden = true }

        wait(120) { widthAtTheMove != nil && !navigator.isNavigating }
        XCTAssertNotNil(held, "the scroll view was never held, so this proves nothing")
        XCTAssertTrue(navigator.settings.verticalText, "the book isn't in vertical text, so this proves nothing")
        XCTAssertGreaterThan(try XCTUnwrap(widthAtTheMove), 2000, "the move went before the scroll view had the chapter's width")

        // Long enough for a late size to have sent the page elsewhere.
        wait(1.5) { false }
        let web = try XCTUnwrap(webView(in: navigator.view))
        let place = try XCTUnwrap(evaluate("""
        (() => {
          const e = document.scrollingElement, b = document.getElementById("there").getBoundingClientRect();
          return [e.clientWidth - b.right, b.top - document.documentElement.getBoundingClientRect().top, window.scrollX + e.scrollWidth - e.clientWidth];
        })()
        """, in: web) as? [NSNumber]).map(\.doubleValue)
        XCTAssertEqual(place[0], 0, accuracy: 30, "the words aren't at the side the page is read from")
        let scroll = web.scrollView, top = place[1] - scroll.contentOffset.y
        XCTAssertTrue(
            top >= scroll.contentInset.top - 2 && top < scroll.bounds.height - scroll.contentInset.bottom - 6,
            "the words start at \(top), off the screen or covered"
        )
        XCTAssertEqual(web.scrollView.contentOffset.x, place[2], accuracy: 2, "the scroll view isn't where the page is")
    }
}
