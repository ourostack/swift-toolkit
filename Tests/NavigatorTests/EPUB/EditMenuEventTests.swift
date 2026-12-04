//
//  Copyright 2026 Readium Foundation. All rights reserved.
//  Use of this source code is governed by the BSD-style license
//  available in the top-level LICENSE file of the project.
//

@testable import ReadiumNavigator
import ReadiumShared
import Testing
import UIKit
import WebKit

/// WebKit's edit menu coming on a page reaches the navigator's delegate (`navigator(_:willPresentEditMenu:)`), from
/// WebKit's own event (`WKUIDelegate.webView(_:willPresentEditMenuWithAnimator:)`), heard by the spread view, its web
/// view's UI delegate. An app then knows a selection got its menu without looking for one on screen (gatefold: a long
/// press whose selection got no menu, which the app could only find by looking).
@MainActor struct EditMenuEventTests {
    @available(iOS 16.4, *)
    final class Delegate: EPUBNavigatorDelegate {
        var menus = 0

        func navigator(_ navigator: any Navigator, presentError error: NavigatorError) {}

        func navigator(_ navigator: EPUBNavigatorViewController, willPresentEditMenu animator: any UIEditMenuInteractionAnimating) {
            menus += 1
        }
    }

    @available(iOS 16.4, *)
    final class Animator: NSObject, UIEditMenuInteractionAnimating {
        func addAnimations(_ animations: @escaping () -> Void) {}
        func addCompletion(_ completion: @escaping () -> Void) {}
    }

    private let publication = Publication(
        manifest: Manifest(
            metadata: Metadata(title: "Reflowable"),
            readingOrder: [Link(href: "chapter1.html")]
        )
    )

    @available(iOS 16.4, *)
    @Test func theSpreadViewTellsWebKitItHearsTheEditMenu() {
        #expect(
            EPUBSpreadView.instancesRespond(to: #selector(WKUIDelegate.webView(_:willPresentEditMenuWithAnimator:))),
            "WebKit asks its UI delegate whether it hears the edit menu, and calls it only if it says so"
        )
    }

    @available(iOS 16.4, *)
    @Test func webKitsEditMenuComingReachesTheNavigatorsDelegate() throws {
        let navigator = try EPUBNavigatorViewController(publication: publication, initialLocation: nil)
        let delegate = Delegate()
        navigator.delegate = delegate
        let viewModel = EPUBNavigatorViewModel(
            publication: publication,
            readingOrder: publication.readingOrder,
            config: .init()
        )
        let spread = try #require(EPUBSpread.makeSpreads(
            for: publication,
            readingOrder: publication.readingOrder,
            readingProgression: .ltr,
            spread: false
        ).first)
        let spreadView = EPUBReflowableSpreadView(viewModel: viewModel, spread: spread, scripts: [], animatedLoad: false)
        spreadView.delegate = navigator

        let uiDelegate: any WKUIDelegate = spreadView
        uiDelegate.webView?(spreadView.webView, willPresentEditMenuWithAnimator: Animator())

        #expect(delegate.menus == 1, "WebKit's edit menu coming didn't reach the navigator's delegate")
    }
}
