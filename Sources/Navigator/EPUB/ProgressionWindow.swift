//
//  Copyright 2026 Readium Foundation. All rights reserved.
//  Use of this source code is governed by the BSD-style license
//  available in the top-level LICENSE file of the project.
//

import Foundation

/// A reflowable spread's reports of where its page is (`progressionChanged`), gathered while they come less than 0.3 s
/// apart. When they stop, the navigator hears that the pages changed, unless the page ended where the reports began:
/// a scroll that came back.
struct ProgressionWindow {
    /// Where the page is, from its last report.
    private(set) var progression: ClosedRange<Double>?
    /// Where the page was when the reports began: nil on a new page, which has reported nothing yet.
    private var start: ClosedRange<Double>?
    /// Whether reports have come since the pages last changed. A new page's start is nil, so nil can't mean closed.
    private var opened = false

    /// The page reported where it is.
    mutating func report(_ range: ClosedRange<Double>) {
        if !opened {
            start = progression
            opened = true
        }
        progression = range
    }

    /// The reports stopped, or the page scrolled: whether the pages changed since the window began. A window that
    /// ends where it began stays open, so the next reports are still measured from its start.
    mutating func end() -> Bool {
        guard opened else {
            return progression != nil
        }
        guard start != progression else {
            return false
        }
        start = nil
        opened = false
        return true
    }
}
