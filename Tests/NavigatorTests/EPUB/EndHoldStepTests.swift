//
//  Copyright 2026 Readium Foundation. All rights reserved.
//  Use of this source code is governed by the BSD-style license
//  available in the top-level LICENSE file of the project.
//

import CoreGraphics
@testable import ReadiumNavigator
import Testing

/// gatefold's iPad: a chapter that grows to 37152 pt in a view 1376 pt wide, whose last spread is at 35776.
struct EndHoldStepTests {
    private func step(_ hold: inout EndHoldStep, _ x: CGFloat, width: CGFloat = 37152, at elapsed: Double, rtl: Bool = false) -> EndHoldStep.Action {
        hold.next(x: x, contentWidth: width, viewWidth: 1376, rtl: rtl, elapsed: elapsed, limit: 4)
    }

    @Test func aWidthThatChangesIsScrolledToTheEndAgain() {
        var hold = EndHoldStep(width: 20640, offset: 19264)
        #expect(step(&hold, 19264, width: 36464, at: 2.1) == .scrollToTheEnd)
        #expect(step(&hold, 19264, width: 37152, at: 2.8) == .scrollToTheEnd)
    }

    @Test func aScrollThatSettledShortIsPutAtTheEnd() {
        // gatefold run 46317221335: after the content grew, the page stayed at the old end, 19264.
        var hold = EndHoldStep(width: 20640, offset: 19264)
        _ = step(&hold, 19264, width: 37152, at: 2)
        // The third poll after its scroll, as the hold did before it took its steps from here.
        for t in [2.1, 2.2] {
            #expect(step(&hold, 19264, at: t) == .wait, "still settling at \(t) s")
        }
        #expect(step(&hold, 19264, at: 2.3) == .putAtTheEnd(35776))
    }

    @Test func theLimitRunningOutShortOfTheEndStillPutsThePageThere() {
        // gatefold run 46354781409 (job 141657297562): the content grew to 37152 pt 2.76 s in, the page stood at
        // 34400, two spreads short, and the limit ran out while the hold's scroll was still settling.
        var hold = EndHoldStep(width: 36464, offset: 34400)
        _ = step(&hold, 34400, at: 2.76)
        #expect(step(&hold, 34400, at: 4.18) == .putAtTheEndAndStop(35776, "its limit of 4.0 s"))
    }

    @Test func theLimitRunningOutAtTheEndStops() {
        var hold = EndHoldStep(width: 37152, offset: 35776)
        #expect(step(&hold, 35776, at: 4.01) == .stop("its limit of 4.0 s"))
    }

    @Test func someoneElsesMoveStopsTheHold() {
        var hold = EndHoldStep(width: 37152, offset: 35776)
        #expect(step(&hold, 34400, at: 1) == .stop("the page moving from 35776 to 34400 pt"))
    }

    @Test func someoneElsesMoveAtTheLimitIsNotUndone() {
        var hold = EndHoldStep(width: 37152, offset: 35776)
        #expect(step(&hold, 34400, at: 4.2) == .stop("the page moving from 35776 to 34400 pt"))
    }

    @Test func rightToLeftTheEndIsAtZero() {
        var hold = EndHoldStep(width: 37152, offset: 1376)
        _ = step(&hold, 1376, width: 36464, at: 2, rtl: true)
        #expect(step(&hold, 1376, at: 4.1, rtl: true) == .putAtTheEndAndStop(0, "its limit of 4.0 s"))
    }
}
