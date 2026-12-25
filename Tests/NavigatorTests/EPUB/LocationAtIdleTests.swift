//
//  Copyright 2026 Readium Foundation. All rights reserved.
//  Use of this source code is governed by the BSD-style license
//  available in the top-level LICENSE file of the project.
//

@testable import ReadiumNavigator
import ReadiumShared
import UIKit
import XCTest

/// A location that changes during a jump is told as soon as the jump ends. The navigator used to look again every
/// 100 ms, so an app heard of its new place up to that much late (gatefold#1179).
///
/// An XCTest case, as the other tests that wait on WebKit are (`WarmWebViewPageTests`).
@MainActor
final class LocationAtIdleTests: XCTestCase {
    private final class Delegate: EPUBNavigatorDelegate {
        var owedAtIdle: [Bool] = []
        var locations: [String] = []

        func navigatorDidBecomeIdle(_ navigator: EPUBNavigatorViewController) {
            owedAtIdle.append(navigator.owesLocationUpdate)
        }

        func navigator(_ navigator: Navigator, locationDidChange locator: Locator) {
            locations.append(locator.href.string)
        }

        func navigator(_ navigator: Navigator, presentError error: NavigatorError) {}
    }

    override func setUp() {
        super.setUp()
        WebKitWarmth.warm()
    }

    /// Spins the main run loop until `done`, at most `seconds`.
    private func wait(_ seconds: TimeInterval, until done: () -> Bool) {
        let end = Date().addingTimeInterval(seconds)
        while !done(), Date() < end {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
    }

    func testAJumpsLocationIsNoLongerOwedOnceTheJumpEnds() throws {
        let chapters = ["chapter1.html", "chapter2.html", "chapter3.html", "chapter4.html"]
        let page = "<!DOCTYPE html><html xmlns=\"http://www.w3.org/1999/xhtml\"><head><title>Chapter</title></head><body><p>Words</p></body></html>"
        let publication = Publication(
            manifest: Manifest(
                metadata: Metadata(title: "Reflowable"),
                readingOrder: chapters.map { Link(href: $0, mediaType: .xhtml) }
            ),
            container: CompositeContainer(chapters.map {
                SingleResourceContainer(resource: DataResource(string: page), at: AnyURL(string: $0)!)
            })
        )
        let navigator = try EPUBNavigatorViewController(publication: publication, initialLocation: nil)
        let delegate = Delegate()
        navigator.delegate = delegate
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 400, height: 600))
        window.rootViewController = navigator
        window.isHidden = false
        defer { window.isHidden = true }
        wait(120) { delegate.locations.last == chapters[0] && !navigator.isNavigating }
        XCTAssertEqual(delegate.locations.last, chapters[0], "the book never opened")
        delegate.owedAtIdle.removeAll()

        var owedAfter: Bool?
        Task { @MainActor in
            // The chapter beside this one, slid to, so the jump lasts a few frames.
            _ = await navigator.go(to: Link(href: chapters[1], mediaType: .xhtml), options: .animated)
            owedAfter = navigator.owesLocationUpdate
        }
        wait(30) { navigator.isNavigating }
        // The page's change, told here by the test: when WebKit tells it depends on how fast the chapter loads.
        navigator.paginationViewDidUpdateViews(PaginationView(
            frame: .zero,
            preloadPreviousPositionCount: 0,
            preloadNextPositionCount: 0,
            isScrollEnabled: true
        ))
        XCTAssertTrue(navigator.owesLocationUpdate, "the jump was over before the page's change, so this proves nothing")
        wait(120) { owedAfter != nil }
        XCTAssertEqual(delegate.owedAtIdle, [true], "the location was told or forgotten before the jump ended")
        XCTAssertEqual(owedAfter, false, "the jump ended with its location still to be told")
        wait(30) { delegate.locations.last == chapters[1] }
        XCTAssertEqual(delegate.locations.last, chapters[1], "the jump's location was never told")
    }
}
