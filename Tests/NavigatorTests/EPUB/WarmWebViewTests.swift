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
    /// How many times the warm web view said its page was up.
    private final class Ups {
        var count = 0
    }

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
        defer { WarmWebView.shared.release() }
        let warm = EPUBNavigatorViewController.prewarmWebView()
        let spread = try spreadView(viewModel())
        #expect(spread.webView === warm, "the first spread made its own web view")
    }

    @Test func itsRequestsGoToTheServerOfTheNavigatorThatTookIt() throws {
        defer { WarmWebView.shared.release() }
        let warm = EPUBNavigatorViewController.prewarmWebView()
        let model = viewModel()
        let spread = try spreadView(model)
        let handler = spread.webView.configuration.urlSchemeHandler(forURLScheme: model.server.scheme)
        #expect(spread.webView === warm)
        #expect((handler as? WebViewSchemeSlot)?.server === model.server, "its readium scheme goes to \(String(describing: handler))")
    }

    @Test func itTakesTheNavigatorsEditingActions() throws {
        defer { WarmWebView.shared.release() }
        let warm = EPUBNavigatorViewController.prewarmWebView()
        let model = viewModel()
        let spread = try spreadView(model)
        #expect(spread.webView === warm)
        #expect(spread.webView.editingActions === model.editingActions)
    }

    @Test func itGoesToOneSpreadOnly() throws {
        defer { WarmWebView.shared.release() }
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
        defer { WarmWebView.shared.release() }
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
        defer { WarmWebView.shared.release() }
        #expect(EPUBNavigatorViewController.prewarmWebView() === EPUBNavigatorViewController.prewarmWebView())
    }

    @Test func aMemoryWarningLetsItGo() {
        defer { WarmWebView.shared.release() }
        _ = EPUBNavigatorViewController.prewarmWebView()
        NotificationCenter.default.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        #expect(!EPUBNavigatorViewController.hasWarmWebView)
    }

    @Test func goingToTheBackgroundLetsItGo() {
        defer { WarmWebView.shared.release() }
        _ = EPUBNavigatorViewController.prewarmWebView()
        NotificationCenter.default.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        #expect(!EPUBNavigatorViewController.hasWarmWebView)
    }

    /// Taken before its page is up, it says so then, once: whoever waits on it never waits for nothing.
    @Test func takenBeforeItsPageIsUpItSaysSoOnce() throws {
        defer { WarmWebView.shared.release() }
        let ups = Ups()
        let warm = EPUBNavigatorViewController.prewarmWebView { ups.count += 1 }
        let spread = try spreadView(viewModel())
        #expect(spread.webView === warm)
        #expect(ups.count == 1)
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        #expect(ups.count == 1)
    }

    @Test func letGoBeforeItsPageIsUpItSaysSoOnce() {
        defer { WarmWebView.shared.release() }
        let ups = Ups()
        _ = EPUBNavigatorViewController.prewarmWebView { ups.count += 1 }
        WarmWebView.shared.release()
        WarmWebView.shared.release()
        #expect(ups.count == 1)
    }

    /// The spread that takes it ignores the warm page's messages until its own load commits, as one that reuses a web
    /// view does.
    @Test func itsSpreadAwaitsItsOwnCommit() throws {
        defer { WarmWebView.shared.release() }
        let warm = EPUBNavigatorViewController.prewarmWebView()
        let spread = try spreadView(viewModel())
        #expect(spread.webView === warm)
        #expect(spread.awaitsOwnCommit)
    }

    /// A fixed-layout spread loads no resource with a navigation of its own, so it can't tell the warm page's
    /// messages from its own: it makes its own web view and leaves the warm one for the next reflowable spread.
    @Test func aFixedSpreadLeavesIt() {
        defer { WarmWebView.shared.release() }
        let warm = EPUBNavigatorViewController.prewarmWebView()
        let spreads = EPUBSpread.makeSpreads(
            for: publication,
            readingOrder: publication.readingOrder,
            readingProgression: .ltr,
            spread: false
        )
        let fixed = EPUBFixedSpreadView(viewModel: viewModel(), spread: spreads[0], scripts: [], animatedLoad: false)
        #expect(fixed.webView !== warm)
        #expect(EPUBNavigatorViewController.hasWarmWebView)
    }

    /// With no warm web view, a spread makes its own, as before.
    @Test func withNoneASpreadMakesItsOwn() throws {
        WarmWebView.shared.release()
        let model = viewModel()
        let spread = try spreadView(model)
        // Through a slot, as a web view made ahead's requests go, so it can be handed on (`WarmWebView.adopt`).
        let slot = spread.webView.configuration.urlSchemeHandler(forURLScheme: model.server.scheme) as? WebViewSchemeSlot
        #expect(slot?.server === model.server)
    }
}
