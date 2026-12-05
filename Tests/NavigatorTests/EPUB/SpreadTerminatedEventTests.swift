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

/// WebKit ends a spread's web content process (under memory pressure on a device, or when it crashes): the spread says
/// so as a load event (`spreadLoadChanged`), before the navigator loads its spreads again, so an app waiting on the
/// page's scripts can stop waiting and build its page again at once (gatefold#1037), rather than learn it only from a
/// script that never comes back.
@MainActor struct SpreadTerminatedEventTests {
    private let publication = Publication(
        manifest: Manifest(
            metadata: Metadata(title: "Reflowable"),
            readingOrder: [Link(href: "chapter1.html")]
        )
    )

    private func spreadView(telling events: @escaping (EPUBNavigatorViewController.SpreadLoadEvent) -> Void) throws -> (EPUBNavigatorViewController, EPUBSpreadView) {
        let navigator = try EPUBNavigatorViewController(publication: publication, initialLocation: nil)
        navigator.spreadLoadChanged = { _, event in events(event) }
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
        return (navigator, spreadView)
    }

    @Test func aSpreadWhoseProcessEndsSaysSo() throws {
        var events: [EPUBNavigatorViewController.SpreadLoadEvent] = []
        let made = try spreadView { events.append($0) }
        // As WebKit tells its navigation delegate, the spread itself.
        made.1.webViewWebContentProcessDidTerminate(made.1.webView)
        #expect(events.first == .terminated, "the spread's process ending told \(events)")
        _ = made.0
    }

    @Test func aNavigatorReloadsItsSpreadsWhenAProcessEnds() throws {
        let made = try spreadView { _ in }
        made.1.webViewWebContentProcessDidTerminate(made.1.webView)
        #expect(made.0.processEndReloads == 1, "the navigator asked for \(made.0.processEndReloads) reloads")
    }

    /// An app that builds its page again on `.terminated` tells the navigator not to reload too: the page is loaded once.
    @Test func aNavigatorToldNotToReloadLeavesItToTheApp() throws {
        var events: [EPUBNavigatorViewController.SpreadLoadEvent] = []
        let made = try spreadView { events.append($0) }
        made.0.reloadsSpreadsOnProcessEnd = false
        made.1.webViewWebContentProcessDidTerminate(made.1.webView)
        #expect(events.first == .terminated, "the spread's process ending told \(events)")
        #expect(made.0.processEndReloads == 0, "the navigator asked for \(made.0.processEndReloads) reloads, though the app builds its page again")
    }

    @Test func aClearedSpreadWhoseProcessEndsSaysNothing() throws {
        var events: [EPUBNavigatorViewController.SpreadLoadEvent] = []
        let made = try spreadView { events.append($0) }
        made.1.clear()
        events.removeAll()
        made.1.webViewWebContentProcessDidTerminate(made.1.webView)
        #expect(!events.contains(.terminated), "a cleared spread told \(events)")
        _ = made.0
    }
}
