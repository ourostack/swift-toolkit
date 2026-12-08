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
    /// Where the page was when the reports began.
    private var start: ClosedRange<Double>?

    /// The page reported where it is.
    mutating func report(_ range: ClosedRange<Double>) {
        if start == nil {
            start = progression
        }
        progression = range
    }

    /// The reports stopped: whether the pages changed since they began.
    mutating func end() -> Bool {
        guard start != progression else {
            return false
        }
        start = nil
        return true
    }
}
