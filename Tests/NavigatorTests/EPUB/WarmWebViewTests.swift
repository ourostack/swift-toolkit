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

/// A web view made ahead (`EPUBNavigatorViewController.prewarmWebView()`) is the one the next navigator's first spread
/// loads in, its requests served by that navigator's server, so the book's first page waits on no new page process
/// (gatefold#1063). Each test leaves no warm web view behind.
@MainActor struct WarmWebViewTests {
    private let publication = Publication(
        manifest: Manifest(
            metadata: Metadata(title: "Reflowable"),
            readingOrder: [Link(href: "chapter1.html"), Link(href: "chapter2.html")]
        )
    )

    private func viewModel() -> EPUBNavigatorViewModel {
        EPUBNavigatorViewModel(publication: publication, readingOrder: publication.readingOrder, config: .init())
    }

    private func spreadView(_ viewModel: EPUBNavigatorViewModel, _ index: Int = 0) throws -> EPUBSpreadView {
        let spreads = EPUBSpread.makeSpreads(
            for: publication,
            readingOrder: publication.readingOrder,
            readingProgression: .ltr,
            spread: false
        )
        return EPUBReflowableSpreadView(viewModel: viewModel, spread: spreads[index], scripts: [], animatedLoad: false)
    }

    @Test func aNavigatorsFirstSpreadLoadsInTheWarmWebView() throws {
        defer { WarmWebView.release() }
        let warm = EPUBNavigatorViewController.prewarmWebView()
        let spread = try spreadView(viewModel())
        #expect(spread.webView === warm, "the first spread made its own web view")
    }

    @Test func itsRequestsGoToTheServerOfTheNavigatorThatTookIt() throws {
        defer { WarmWebView.release() }
        let warm = EPUBNavigatorViewController.prewarmWebView()
        let model = viewModel()
        let spread = try spreadView(model)
        let handler = spread.webView.configuration.urlSchemeHandler(forURLScheme: model.server.scheme)
        #expect(spread.webView === warm)
        #expect((handler as? WebViewSchemeSlot)?.server === model.server, "its readium scheme goes to \(String(describing: handler))")
    }

    @Test func itTakesTheNavigatorsEditingActions() throws {
        defer { WarmWebView.release() }
        let warm = EPUBNavigatorViewController.prewarmWebView()
        let model = viewModel()
        let spread = try spreadView(model)
        #expect(spread.webView === warm)
        #expect(spread.webView.editingActions === model.editingActions)
    }

    @Test func itGoesToOneSpreadOnly() throws {
        defer { WarmWebView.release() }
        let warm = EPUBNavigatorViewController.prewarmWebView()
        let model = viewModel()
        let first = try spreadView(model, 0)
        #expect(!EPUBNavigatorViewController.hasWarmWebView, "it is still kept after a spread took it")
        let second = try spreadView(model, 1)
        #expect(first.webView === warm)
        #expect(second.webView !== warm, "a second spread took the same web view")
    }

    /// An app may have put it in its window, faint and untouchable, for a moment: the spread shows it as its own.
    @Test func theSpreadThatTakesItShowsIt() throws {
        defer { WarmWebView.release() }
        let warm = EPUBNavigatorViewController.prewarmWebView()
        let holder = UIView()
        holder.addSubview(warm)
        warm.frame = CGRect(x: 0, y: 0, width: 1, height: 1)
        warm.alpha = 0.01
        warm.isUserInteractionEnabled = false
        warm.accessibilityElementsHidden = true
        warm.accessibilityElements = []
        let spread = try spreadView(viewModel())
        #expect(spread.webView === warm)
        #expect(warm.superview === spread)
        #expect(warm.alpha == 1)
        #expect(warm.isUserInteractionEnabled)
        #expect(!warm.accessibilityElementsHidden)
        #expect(warm.accessibilityElements == nil)
    }

    @Test func madeAgainItIsTheSameWebView() {
        defer { WarmWebView.release() }
        #expect(EPUBNavigatorViewController.prewarmWebView() === EPUBNavigatorViewController.prewarmWebView())
    }

    @Test func aMemoryWarningLetsItGo() {
        defer { WarmWebView.release() }
        _ = EPUBNavigatorViewController.prewarmWebView()
        NotificationCenter.default.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        #expect(!EPUBNavigatorViewController.hasWarmWebView)
    }

    @Test func goingToTheBackgroundLetsItGo() {
        defer { WarmWebView.release() }
        _ = EPUBNavigatorViewController.prewarmWebView()
        NotificationCenter.default.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        #expect(!EPUBNavigatorViewController.hasWarmWebView)
    }

    /// With no warm web view, a spread makes its own, as before.
    @Test func withNoneASpreadMakesItsOwn() throws {
        WarmWebView.release()
        let model = viewModel()
        let spread = try spreadView(model)
        #expect(spread.webView.configuration.urlSchemeHandler(forURLScheme: model.server.scheme) === model.server)
    }
}
