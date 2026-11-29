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
}
