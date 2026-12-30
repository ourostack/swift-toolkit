//
//  Copyright 2026 Readium Foundation. All rights reserved.
//  Use of this source code is governed by the BSD-style license
//  available in the top-level LICENSE file of the project.
//

import Foundation

/// The page a turn within a reflowable resource goes to, in the layout the turn began in.
struct TurnTarget: Equatable {
    /// The scroll view's offset at that page, and the script's (`window.scrollX`, negative right to left).
    let x: CGFloat
    let scriptX: CGFloat
    let contentWidth: CGFloat
    let width: CGFloat

    /// Nil when the turn leaves the resource. `scriptX` is where the page is now, and `rtl` how it is laid out, both as
    /// its script says. `toTheRight` is a side of the screen, whichever way the book reads.
    init?(from scriptX: CGFloat, toTheRight: Bool, contentWidth: CGFloat, width: CGFloat, rtl: Bool) {
        guard width > 0 else { return nil }
        // Distances from the resource's start, its right edge right to left. The last screen can be narrower than a
        // page.
        let end = max(0, contentWidth - width)
        let distance = abs(scriptX)
        let page = distance >= end - 1 ? ((end - 1) / width).rounded(.up) : (distance / width).rounded()
        let target = min(max((page + (toTheRight != rtl ? 1 : -1)) * width, 0), end)
        guard abs(target - distance) >= 1 else { return nil }

        x = rtl ? end - target : target
        self.scriptX = rtl ? -target : target
        self.contentWidth = contentWidth
        self.width = width
    }

    /// The script's offset where the scroll view's is `x`, in this layout.
    func scriptX(at x: CGFloat) -> CGFloat {
        x - self.x + scriptX
    }

    /// Sends the page there, unless its script runs only after `deadline`.
    func script(animated: Bool, before deadline: Date? = nil) -> String {
        let move = "window.scrollTo({ left: \(scriptX), behavior: '\(animated ? "smooth" : "instant")' });"
        guard let deadline else { return move }
        return "if (Date.now() < \(Int(deadline.timeIntervalSince1970 * 1000))) { \(move) }"
    }
}
