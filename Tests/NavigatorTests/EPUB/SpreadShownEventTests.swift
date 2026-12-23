//
//  Copyright 2026 Readium Foundation. All rights reserved.
//  Use of this source code is governed by the BSD-style license
//  available in the top-level LICENSE file of the project.
//

@testable import ReadiumNavigator
import ReadiumShared
import Testing
import UIKit

/// What a spread shows changes in two ways besides its load's own steps: the spread is shown (its spinner stops and its
/// page shows), or its spinner gives up on a spread that never began loading, leaving the page with nothing on it.
/// Both are told as load events (`spreadLoadChanged`), so an app can follow what the page shows by events rather than
/// looking at its views again and again (gatefold#1000: a loading sign kept by a 100 ms look loop).
@MainActor struct SpreadShownEventTests {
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
        let spreadView = EPUBReflowableSpreadView(viewModel: viewModel, spread: spread, scripts: [])
        spreadView.delegate = navigator
        return (navigator, spreadView)
    }

    @Test func aSpreadShownSaysSoWithItsPageAlreadyShowing() throws {
        var events: [EPUBNavigatorViewController.SpreadLoadEvent] = []
        var alphaWhenTold: CGFloat?
        var spreadView: EPUBSpreadView?
        let made = try self.spreadView { event in
            events.append(event)
            if event == .shown { alphaWhenTold = spreadView?.scrollView.alpha }
        }
        spreadView = made.1
        #expect(made.1.scrollView.alpha == 0, "a spread not yet shown is transparent")
        made.1.showSpread()
        #expect(events == [.shown], "showing the spread told \(events)")
        #expect(alphaWhenTold == 1, "the spread said it was shown before its page was shown: an app reading it then sees nothing")
        #expect(made.1.scrollView.layer.animationKeys() == nil,
                "showing the spread added animations \(made.1.scrollView.layer.animationKeys() ?? []): UIKit waits on them, unseen beside the page")
        _ = made.0
    }

    @Test func aSpinnerThatGivesUpSaysSo() throws {
        var events: [EPUBNavigatorViewController.SpreadLoadEvent] = []
        let made = try spreadView { events.append($0) }
        made.1.spinnerGaveUp()
        #expect(events == [.spinnerStopped], "the spinner giving up told \(events)")
        _ = made.0
    }

    @Test func aClearedSpreadShownSaysNothing() throws {
        var events: [EPUBNavigatorViewController.SpreadLoadEvent] = []
        let made = try spreadView { events.append($0) }
        made.1.clear()
        events.removeAll()
        made.1.showSpread()
        made.1.spinnerGaveUp()
        #expect(events.isEmpty, "a cleared spread told \(events)")
        _ = made.0
    }
}
