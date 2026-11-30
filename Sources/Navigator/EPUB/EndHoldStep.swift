//
//  Copyright 2026 Readium Foundation. All rights reserved.
//  Use of this source code is governed by the BSD-style license
//  available in the top-level LICENSE file of the project.
//

import CoreGraphics
import Foundation

/// What the end hold (`EPUBReflowableSpreadView`) does at each of its polls, read from the page's offset and width.
/// The hold acts on it: it scrolls, puts the page, stops, or waits for the next poll.
struct EndHoldStep {
    enum Action: Equatable {
        /// Nothing to do until the next poll.
        case wait
        /// The content changed width: its script scrolls to the end again.
        case scrollToTheEnd
        /// The hold's scroll settled short of the end: the scroll view puts the page there.
        case putAtTheEnd(CGFloat)
        /// Someone else moved the page, or the limit ran out with the page at the end.
        case stop(String)
        /// The limit ran out with the page short of the end: put there, then stopped.
        case putAtTheEndAndStop(CGFloat, String)
    }

    /// The content width the hold last went to the end for.
    var width: CGFloat
    /// The page's offset at the last poll.
    var offset: CGFloat
    /// Polls left after a scroll of the hold's own, during which the page may still be moving there.
    var settling = 0

    init(width: CGFloat, offset: CGFloat) {
        self.width = width
        self.offset = offset
    }

    /// The step at a poll that finds the page at `x` in content `contentWidth` wide, `elapsed` seconds into a hold
    /// limited to `limit` seconds.
    mutating func next(x: CGFloat, contentWidth: CGFloat, viewWidth: CGFloat, rtl: Bool, elapsed: TimeInterval, limit: TimeInterval) -> Action {
        if settling > 0 {
            settling -= 1
        } else if EndHoldMove.isSomeoneElses(from: offset, to: x, contentWidth: contentWidth, viewWidth: viewWidth, rtl: rtl) {
            return .stop("the page moving from \(Int(offset)) to \(Int(x)) pt")
        }
        offset = x
        if elapsed >= limit {
            // Even while its own scroll is settling: one that clamped to a layout the page's script hadn't caught up
            // with would otherwise be left there (gatefold run 46354781409, 34400 of 37152).
            guard EndHoldMove.needsTheEnd(at: x, contentWidth: contentWidth, viewWidth: viewWidth, rtl: rtl) else {
                return .stop("its limit of \(limit) s")
            }
            return .putAtTheEndAndStop(Self.end(contentWidth: contentWidth, viewWidth: viewWidth, rtl: rtl), "its limit of \(limit) s")
        }
        if contentWidth != width {
            width = contentWidth
            settling = 3
            return .scrollToTheEnd
        }
        if settling == 0, EndHoldMove.needsTheEnd(at: x, contentWidth: contentWidth, viewWidth: viewWidth, rtl: rtl) {
            settling = 3
            return .putAtTheEnd(Self.end(contentWidth: contentWidth, viewWidth: viewWidth, rtl: rtl))
        }
        return .wait
    }

    static func end(contentWidth: CGFloat, viewWidth: CGFloat, rtl: Bool) -> CGFloat {
        rtl ? 0 : max(0, contentWidth - viewWidth)
    }
}
