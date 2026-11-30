//
//  Copyright 2026 Readium Foundation. All rights reserved.
//  Use of this source code is governed by the BSD-style license
//  available in the top-level LICENSE file of the project.
//

@testable import ReadiumNavigator
import Testing
import UIKit

/// While the navigator moves (loading, jumping, moving), its pages take no touches. They used to be shut off with
/// `isUserInteractionEnabled`, which also made the page's web view give up first responder, and turning it back on
/// made the web view take it again. Each change reloads the keyboard's input views: in Gatefold's iPad profile of six
/// page turns, the two together held the main thread for 788 ms of 1208 ms spent in `becomeFirstResponder`.
@MainActor struct PaginationViewTouchesTests {
    /// Stands in for a page's web view, which takes first responder for the keyboard.
    final class Page: UIView {
        override var canBecomeFirstResponder: Bool {
            true
        }
    }

    private func pagination() -> (UIWindow, PaginationView, Page) {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 300, height: 400))
        let view = PaginationView(frame: window.bounds, preloadPreviousPositionCount: 0, preloadNextPositionCount: 0, isScrollEnabled: true)
        let page = Page(frame: view.bounds)
        view.addSubview(page)
        window.addSubview(view)
        window.makeKeyAndVisible()
        return (window, view, page)
    }

    @Test func aMoveKeepsThePagesFirstResponder() {
        let (window, view, page) = pagination()
        defer { window.isHidden = true }
        #expect(page.becomeFirstResponder())
        view.blocksTouches = true
        #expect(page.isFirstResponder, "the page gave up first responder as the move began")
        view.blocksTouches = false
        #expect(page.isFirstResponder)
    }

    @Test func noTouchReachesThePagesDuringAMove() {
        let (window, view, page) = pagination()
        defer { window.isHidden = true }
        let middle = CGPoint(x: 150, y: 200)
        #expect(view.hitTest(middle, with: nil) === page)
        view.blocksTouches = true
        #expect(view.hitTest(middle, with: nil) == nil)
        view.blocksTouches = false
        #expect(view.hitTest(middle, with: nil) === page)
    }
}
