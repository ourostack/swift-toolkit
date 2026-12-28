//
//  Copyright 2026 Readium Foundation. All rights reserved.
//  Use of this source code is governed by the BSD-style license
//  available in the top-level LICENSE file of the project.
//

import CoreGraphics

/// The page a turn within a reflowable resource goes to, in the layout the turn began in.
struct TurnTarget: Equatable {
    /// The scroll view's offset at that page.
    let x: CGFloat
    let contentWidth: CGFloat
    let width: CGFloat

    /// Nil when the turn leaves the resource. `toTheRight` is a side of the screen, whichever way the book reads; `rtl`
    /// is how the page is laid out.
    init?(from offset: CGFloat, toTheRight: Bool, contentWidth: CGFloat, width: CGFloat, rtl: Bool) {
        guard width > 0 else { return nil }
        let end = max(0, contentWidth - width)
        // Pages are counted from the resource's start, which is its right edge right to left.
        let start = rtl ? end : 0
        let page = ((offset - start) / width).rounded() + (toTheRight ? 1 : -1)
        let x = start + page * width
        guard x > -1, x < contentWidth - 1 else { return nil }
        // The last screen can be narrower than a page. On it already, there is none after it.
        self.x = min(max(x, 0), end)
        guard abs(self.x - offset) >= 1 else { return nil }
        self.contentWidth = contentWidth
        self.width = width
    }

    /// Sends the page there. A page laid out right to left counts its script's offsets back from 0 at its right edge.
    /// The page says which it is: a horizontal Japanese book reads right to left and is laid out left to right.
    func script(animated: Bool) -> String {
        """
        (function () {
          const style = window.getComputedStyle(document.documentElement);
          const rtl = style.direction === "rtl" || style.writingMode === "vertical-rl";
          window.scrollTo({ left: rtl ? \(x - max(0, contentWidth - width)) : \(x), behavior: "\(animated ? "smooth" : "instant")" });
        })();
        """
    }
}
