//
//  Copyright 2026 Readium Foundation. All rights reserved.
//  Use of this source code is governed by the BSD-style license
//  available in the top-level LICENSE file of the project.
//

import CoreGraphics
@testable import ReadiumNavigator
import Testing

struct EndHoldMoveTests {
    /// gatefold's iPad: a chapter 37152 pt wide in a view 1376 pt wide ends at 35776.
    private func moved(_ offset: CGFloat, _ x: CGFloat, rtl: Bool = false) -> Bool {
        EndHoldMove.isSomeoneElses(from: offset, to: x, contentWidth: 37152, viewWidth: 1376, rtl: rtl)
    }

    @Test func theHoldsOwnScrollArrivingAtTheEndIsNotSomeoneElses() {
        #expect(!moved(0, 35776), "the hold's own scroll to the end, heard late, stopped it")
        #expect(!moved(35776, 35776))
    }

    @Test func aMoveAnywhereButTheEndIsSomeoneElses() {
        #expect(moved(35776, 0))
        #expect(moved(0, 1376))
        #expect(moved(35776, 34400))
    }

    @Test func rightToLeftTheEndIsAtZero() {
        #expect(!moved(35776, 0, rtl: true))
        #expect(moved(0, 35776, rtl: true))
    }

    private func needsTheEnd(_ x: CGFloat, rtl: Bool = false) -> Bool {
        EndHoldMove.needsTheEnd(at: x, contentWidth: 37152, viewWidth: 1376, rtl: rtl)
    }

    @Test func aPageLeftAtTheOldEndStillNeedsTheEnd() {
        // gatefold run 46317221335: the content grew from 20640 to 37152 pt, and the page stayed at the old end.
        #expect(needsTheEnd(19264), "a page left at the old end")
        // The same run: the chapter laid out from one page to 37152 pt, and the page stayed at 0.
        #expect(needsTheEnd(0), "a page left at the start")
    }

    @Test func aPageAtTheEndNeedsNothing() {
        #expect(!needsTheEnd(35776))
        #expect(!needsTheEnd(35776.5), "within a point of the end")
    }

    @Test func rightToLeftTheEndIsAtZeroForTheEndToo() {
        #expect(!needsTheEnd(0, rtl: true))
        #expect(needsTheEnd(19264, rtl: true))
    }
}
