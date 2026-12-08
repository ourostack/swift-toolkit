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

/// A navigator whose book closed hands the web view its last spread let go to the next navigator's first spread
/// (`EPUBNavigatorViewController.handsOnWebViewWhenRemoved`), so the next book waits on no new page process: on
/// Gatefold's CI a later open went from a median 5259 ms to 88 ms (gatefold#1084). Each test leaves no kept web view.
@MainActor struct HandedOnWebViewTests {
    private let publication = Publication(
        manifest: Manifest(
            metadata: Metadata(title: "Reflowable"),
            readingOrder: [Link(href: "chapter1.html"), Link(href: "chapter2.html")]
        )
    )

    private func viewModel(keep: WarmWebView? = nil) -> EPUBNavigatorViewModel {
        let model = EPUBNavigatorViewModel(publication: publication, readingOrder: publication.readingOrder, config: .init())
        if let keep { model.warmWebView = keep }
        return model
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

    /// A navigator in a parent, one of whose spreads has been on screen and was taken down, as a closing book's are when
    /// its pagination view leaves; then `beforeRemoval` runs and the navigator is removed from its parent. Returns the web
    /// view that spread had.
    private func closeABook(handingOn: Bool, in window: UIWindow? = nil, keep: WarmWebView? = nil,
                            beforeRemoval: () -> Void = {}) throws -> WebView
    {
        let parent = UIViewController()
        let navigator = try EPUBNavigatorViewController(publication: publication, initialLocation: nil)
        if let keep { navigator.warmWebView = keep }
        parent.addChild(navigator)
        navigator.didMove(toParent: parent)
        navigator.handsOnWebViewWhenRemoved = handingOn
        let spread = try spreadView(navigator.viewModel)
        let page = UIView()
        window?.addSubview(page)
        page.addSubview(spread)
        spread.removeFromSuperview()
        beforeRemoval()
        navigator.willMove(toParent: nil)
        navigator.removeFromParent()
        return spread.webView
    }

    @Test func aClosedBooksWebViewGoesToTheNextBooksFirstSpread() throws {
        WarmWebView.shared.release()
        defer { WarmWebView.shared.release() }
        let closed = try closeABook(handingOn: true)
        #expect(EPUBNavigatorViewController.hasWarmWebView, "the closed book's navigator kept no web view for the next")
        let next = try spreadView(viewModel())
        #expect(next.webView === closed, "the next book's first spread made its own web view")
    }

    @Test func itsRequestsGoToTheNextBooksServer() throws {
        WarmWebView.shared.release()
        defer { WarmWebView.shared.release() }
        let closed = try closeABook(handingOn: true)
        let model = viewModel()
        let next = try spreadView(model)
        let slot = closed.configuration.urlSchemeHandler(forURLScheme: model.server.scheme) as? WebViewSchemeSlot
        #expect(next.webView === closed)
        #expect(slot?.server === model.server, "its readium scheme goes to \(String(describing: slot?.server))")
    }

    /// Kept, it answers no request of the closed book's: its slot has no server until the next book takes it.
    @Test func keptItServesNoBook() throws {
        WarmWebView.shared.release()
        defer { WarmWebView.shared.release() }
        let closed = try closeABook(handingOn: true)
        let slot = closed.configuration.urlSchemeHandler(forURLScheme: WarmWebView.scheme) as? WebViewSchemeSlot
        #expect(slot != nil, "its requests don't go through a slot")
        #expect(slot?.server == nil, "it still serves the closed book")
    }

    @Test func aNavigatorNotToldToHandOnLetsItsWebViewGo() throws {
        WarmWebView.shared.release()
        defer { WarmWebView.shared.release() }
        let closed = try closeABook(handingOn: false)
        #expect(!EPUBNavigatorViewController.hasWarmWebView)
        let next = try spreadView(viewModel())
        #expect(next.webView !== closed)
    }

    /// A web view made ahead while the book was open, and not yet taken, stays: the closed book's goes.
    @Test func aWebViewMadeAheadStaysKept() throws {
        WarmWebView.shared.release()
        defer { WarmWebView.shared.release() }
        var ahead: UIView?
        let closed = try closeABook(handingOn: true) { ahead = EPUBNavigatorViewController.prewarmWebView() }
        let next = try spreadView(viewModel())
        #expect(next.webView === ahead)
        #expect(next.webView !== closed)
    }

    /// A closed book's web view that isn't handed on, because one made ahead is kept, leaves the window it waited in
    /// (`WebViewPark`): left there, it would keep its page process running for good.
    @Test func aClosedBooksWebViewNotHandedOnLeavesTheWindow() throws {
        WarmWebView.shared.release()
        defer { WarmWebView.shared.release() }
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 300, height: 400))
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        let closed = try closeABook(handingOn: true, in: window) { _ = EPUBNavigatorViewController.prewarmWebView() }
        #expect(closed.superview == nil, "the closed book's web view still waits in \(String(describing: closed.superview))")
    }

    /// A navigator given a keep of its own (`EPUBNavigatorViewController.warmWebView`) hands its closed book's web view on
    /// into that keep, never the app's: a navigator on the app's keep makes its own web view, and only one on that keep
    /// takes it. So tests running beside one another each with a keep of their own never take each other's.
    @Test func aNavigatorWithAKeepOfItsOwnHandsOnIntoItAlone() throws {
        let keep = WarmWebView()
        defer { keep.release() }
        let appKeptBefore = EPUBNavigatorViewController.hasWarmWebView
        let closed = try closeABook(handingOn: true, keep: keep)
        #expect(keep.isKept, "the navigator's own keep kept no web view")
        #expect(EPUBNavigatorViewController.hasWarmWebView == appKeptBefore, "the closed book's web view went to the app's keep")
        let onTheAppsKeep = try spreadView(viewModel())
        #expect(onTheAppsKeep.webView !== closed, "a navigator on the app's keep took the web view of another keep")
        let onItsKeep = try spreadView(viewModel(keep: keep))
        #expect(onItsKeep.webView === closed, "the next navigator on the same keep made its own web view")
        #expect(!keep.isKept)
    }

    /// A keep of its own lets its web view go on a memory warning too.
    @Test func aMemoryWarningLetsAKeepOfItsOwnGo() throws {
        let keep = WarmWebView()
        defer { keep.release() }
        _ = try closeABook(handingOn: true, keep: keep)
        #expect(keep.isKept)
        NotificationCenter.default.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        #expect(!keep.isKept, "a memory warning left the keep's web view kept")
    }

    /// A keep given a notification center of its own hears only what is posted there: a test that posts the app's
    /// memory warning doesn't empty the keep of a test running beside it.
    @Test func aKeepOnACenterOfItsOwnHearsOnlyThatCenter() throws {
        let center = NotificationCenter()
        let keep = WarmWebView(notifications: center)
        defer { keep.release() }
        _ = try closeABook(handingOn: true, keep: keep)
        #expect(keep.isKept)
        NotificationCenter.default.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        NotificationCenter.default.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        #expect(keep.isKept, "the app's notifications reached a keep on a center of its own")
        center.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        #expect(!keep.isKept, "a memory warning on its own center left the keep's web view kept")
    }

    @Test func aMemoryWarningLetsItGo() throws {
        WarmWebView.shared.release()
        defer { WarmWebView.shared.release() }
        _ = try closeABook(handingOn: true)
        #expect(EPUBNavigatorViewController.hasWarmWebView)
        NotificationCenter.default.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        #expect(!EPUBNavigatorViewController.hasWarmWebView, "a memory warning left the closed book's web view kept")
    }

    @Test func goingToTheBackgroundLetsItGo() throws {
        WarmWebView.shared.release()
        defer { WarmWebView.shared.release() }
        _ = try closeABook(handingOn: true)
        #expect(EPUBNavigatorViewController.hasWarmWebView)
        NotificationCenter.default.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        #expect(!EPUBNavigatorViewController.hasWarmWebView, "going to the background left the closed book's web view kept")
    }

    /// Nothing the closed book set on it stays before the warm page loads: its scripts and script message handlers.
    @Test func itKeepsNoneOfTheClosedBooksScriptsOrHandlers() throws {
        WarmWebView.shared.release()
        defer { WarmWebView.shared.release() }
        let parent = UIViewController()
        let navigator = try EPUBNavigatorViewController(publication: publication, initialLocation: nil)
        parent.addChild(navigator)
        navigator.didMove(toParent: parent)
        navigator.handsOnWebViewWhenRemoved = true
        let spread = try spreadView(navigator.viewModel)
        let content = spread.webView.configuration.userContentController
        content.addUserScript(WKUserScript(source: "window.closedBook = true", injectionTime: .atDocumentStart, forMainFrameOnly: true))
        let page = UIView()
        page.addSubview(spread)
        spread.removeFromSuperview()
        navigator.willMove(toParent: nil)
        navigator.removeFromParent()
        #expect(WarmWebView.shared.kept === spread.webView)
        let sources = content.userScripts.map(\.source)
        #expect(sources == [EPUBReflowableSpreadView.reflowableScript], "it kept \(sources.count) scripts, the closed book's among them")
    }

    /// Each navigator says where its first spread's web view came from, so an app can count it.
    @Test func aNavigatorSaysWhereItsFirstSpreadsWebViewCameFrom() throws {
        WarmWebView.shared.release()
        defer { WarmWebView.shared.release() }
        let made = try EPUBNavigatorViewController(publication: publication, initialLocation: nil)
        #expect(made.firstSpreadWebView == nil)
        _ = try spreadView(made.viewModel)
        #expect(made.firstSpreadWebView == .new)

        _ = EPUBNavigatorViewController.prewarmWebView()
        let ahead = try EPUBNavigatorViewController(publication: publication, initialLocation: nil)
        _ = try spreadView(ahead.viewModel)
        #expect(ahead.firstSpreadWebView == .madeAhead)

        _ = try closeABook(handingOn: true)
        let handed = try EPUBNavigatorViewController(publication: publication, initialLocation: nil)
        _ = try spreadView(handed.viewModel)
        #expect(handed.firstSpreadWebView == .handedOn)
        // Its second spread doesn't change it.
        _ = try spreadView(handed.viewModel, 1)
        #expect(handed.firstSpreadWebView == .handedOn)
    }
}
