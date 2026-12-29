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

/// A chapter says it has loaded a moment before its load moves to the place it was opened at. A jump made in between
/// went first, and the load's move then took the reader back to the earlier place (anyhoo#1608).
///
/// An XCTest case, as the other tests that wait on WebKit are (`WarmWebViewPageTests`).
@MainActor
final class JumpDuringLoadTests: XCTestCase {
    private var window: UIWindow?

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

    private func spread(in view: UIView) -> EPUBReflowableSpreadView? {
        (view as? EPUBReflowableSpreadView) ?? view.subviews.lazy.compactMap { self.spread(in: $0) }.first
    }

    private func place(_ progression: Double) -> Locator {
        Locator(href: AnyURL(string: "chapter.html")!, mediaType: .xhtml, locations: .init(progression: progression))
    }

    func testAJumpAsAChapterLoadsIsWhereItEnds() throws {
        let words = (0 ..< 400).map { "<p>Paragraph \($0) of a chapter long enough to jump in.</p>" }.joined()
        let page = "<!DOCTYPE html><html xmlns=\"http://www.w3.org/1999/xhtml\"><head><title>Chapter</title></head><body>\(words)</body></html>"
        let publication = Publication(
            manifest: Manifest(
                metadata: Metadata(title: "Reflowable"),
                readingOrder: [Link(href: "chapter.html", mediaType: .xhtml)]
            ),
            container: SingleResourceContainer(resource: DataResource(string: page), at: AnyURL(string: "chapter.html")!)
        )
        let navigator = try EPUBNavigatorViewController(
            publication: publication,
            initialLocation: place(0.2),
            config: .init(preferences: EPUBPreferences(scroll: false, verticalText: false))
        )
        var jumped = false, went: Bool?, shown = false
        navigator.spreadLoadChanged = { [weak navigator] _, event in
            if event == .shown { shown = true }
            guard event == .loaded, !jumped, let navigator else { return }
            jumped = true
            Task { @MainActor in went = await navigator.go(to: self.place(0.8), options: .none) }
        }
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 400, height: 600))
        window.rootViewController = navigator
        window.isHidden = false
        self.window = window

        wait(120) { went != nil && shown }
        XCTAssertEqual(went, true, "the jump was never taken")
        XCTAssertTrue(shown, "the chapter never showed")
        wait(1) { false }

        let scrollView = try XCTUnwrap(spread(in: navigator.view), "no chapter on screen").scrollView
        let width = scrollView.bounds.width, target = 0.8 * scrollView.contentSize.width
        XCTAssertGreaterThan(scrollView.contentSize.width, 20 * width, "the chapter has too few pages")
        XCTAssertLessThan(abs(scrollView.contentOffset.x - target), width + 1,
                          "at \(scrollView.contentOffset.x) of \(scrollView.contentSize.width) pt, not on the jump's page")
    }
}
