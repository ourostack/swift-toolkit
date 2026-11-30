//
//  Copyright 2026 Readium Foundation. All rights reserved.
//  Use of this source code is governed by the BSD-style license
//  available in the top-level LICENSE file of the project.
//

import CoreGraphics
import Foundation

struct NativeScrollWatch {
    struct Place: Equatable {
        var x: CGFloat
        var width: CGFloat
    }

    struct Touch: Equatable {
        var tracking: Bool
        var dragging: Bool
        var decelerating: Bool
    }

    static let after: TimeInterval = 3

    mutating func loadStarted(at now: Date) {}
    mutating func loadEnded(at now: Date) {}
    mutating func moveStarted(_ name: String) {}
    mutating func moveEnded(_ name: String, at now: Date) {}
    mutating func changed(to place: Place, touch: Touch, at now: Date) -> String? { nil }
}
