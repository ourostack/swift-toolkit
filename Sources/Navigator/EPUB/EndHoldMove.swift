//
//  Copyright 2026 Readium Foundation. All rights reserved.
//  Use of this source code is governed by the BSD-style license
//  available in the top-level LICENSE file of the project.
//

import CoreGraphics

/// How the end hold (`EPUBReflowableSpreadView`) reads a change of the page's offset. A load sent to the end scrolls
/// there in JavaScript, and UIKit's scroll view hears of it a moment later: in gatefold's CI logs every hold started
/// at offset 0 and saw the page arrive at the end 100 to 333 ms later, and took that for someone else moving the page,
/// so it stopped before any late layout could need it. A move that lands on the end is the hold's own.
enum EndHoldMove {
    /// Whether the page moving from `offset` to `x` is someone else's move: a move anywhere but the resource's end.
    static func isSomeoneElses(from offset: CGFloat, to x: CGFloat, contentWidth: CGFloat, viewWidth: CGFloat, rtl: Bool) -> Bool {
        guard x != offset else { return false }
        let end = rtl ? 0 : max(0, contentWidth - viewWidth)
        return abs(x - end) > 1
    }
}
