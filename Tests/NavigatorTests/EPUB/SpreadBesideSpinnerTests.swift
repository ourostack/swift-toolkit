//
//  Copyright 2026 Readium Foundation. All rights reserved.
//  Use of this source code is governed by the BSD-style license
//  available in the top-level LICENSE file of the project.
//

@testable import ReadiumNavigator
import ReadiumShared
import Testing
import UIKit

/// A spread loaded beside the one in view is off screen, so its spinner is paused while it loads. It still starts and
/// stops with the load (`isAnimating`), but it draws no frame. Before this, the chapter Gatefold keeps loaded beside
/// the page turned its spinner unseen for the whole of its load: 7.5 s on CI in main run 47898273044, where the
/// chapter's document request took 6.7 s to reach the navigator's server. A spread that comes into view still loading
/// turns its spinner again.
@MainActor struct SpreadBesideSpinnerTests {
    private let publication = Publication(
        manifest: Manifest(
            metadata: Metadata(title: "Reflowable"),
            readingOrder: [Link(href: "chapter1.html")]
        )
    )

    private func spreadView() throws -> EPUBSpreadView {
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
        return EPUBReflowableSpreadView(viewModel: viewModel, spread: spread, scripts: [], animatedLoad: false)
    }

    @Test func aSpreadBesideThePageKeepsItsSpinnerStillWhileItLoads() throws {
        let spreadView = try spreadView()
        let spinner = try #require(spreadView.activityIndicatorView, "a loading spread has a spinner")
        #expect(spinner.isAnimating, "it is loading")
        #expect(spinner.layer.speed == 1, "in view, its spinner turns")

        spreadView.setInView(false)
        #expect(spinner.isAnimating, "beside the page it still says it is loading")
        #expect(spinner.layer.speed == 0, "but its spinner draws no frame off screen")

        spreadView.setInView(true)
        #expect(spinner.layer.speed == 1, "brought into view still loading, its spinner turns again")
    }

    @Test func aSpreadBesideThePageStaysStillWhicheverWayTheAppAsks() throws {
        let spreadView = try spreadView()
        let spinner = try #require(spreadView.activityIndicatorView)
        spreadView.setInView(false)
        spreadView.animatesLoadingIndicator = true
        #expect(spinner.layer.speed == 0, "the app's asking for spinners to turn doesn't turn one off screen")
        spreadView.setInView(true)
        spreadView.animatesLoadingIndicator = false
        #expect(spinner.layer.speed == 0, "and in view, the app's pause still holds")
    }
}
