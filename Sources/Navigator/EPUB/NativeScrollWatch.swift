//
//  Copyright 2026 Readium Foundation. All rights reserved.
//  Use of this source code is governed by the BSD-style license
//  available in the top-level LICENSE file of the project.
//

import CoreGraphics
import Foundation

/// For `EPUBNavigatorViewController.reportsNativeScroll`: which changes to a reflowable spread's scroll view (its
/// offset and its content's width) are reported, and the line for each. A change is reported while the spread loads,
/// while one of the navigator's moves runs, and for `after` seconds after the last one ended. The line says where the
/// scroll view was before, which moves were running or how long after one it came, and whether the user was touching.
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

    /// How long after a move or a load changes are still reported.
    static let after: TimeInterval = 3

    private var started: Date?
    private var loading = false
    private var running: [String] = []
    private var lastEnded: (name: String, at: Date)?
    private var until: Date = .distantPast
    private var last: Place?

    mutating func loadStarted(at now: Date) {
        started = now
        loading = true
        lastEnded = nil
        last = nil
    }

    mutating func loadEnded(at now: Date) {
        loading = false
        until = max(until, now.addingTimeInterval(Self.after))
    }

    mutating func moveStarted(_ name: String) {
        running.append(name)
    }

    mutating func moveEnded(_ name: String, at now: Date) {
        if let index = running.firstIndex(of: name) {
            running.remove(at: index)
        }
        lastEnded = (name, now)
        until = max(until, now.addingTimeInterval(Self.after))
    }

    /// The line to report for the scroll view now at `place`, or nil when it hasn't changed or nothing is watched.
    mutating func changed(to place: Place, touch: Touch, at now: Date) -> String? {
        let before = last
        last = place
        guard place != before, loading || !running.isEmpty || now < until else {
            return nil
        }
        let start = started ?? now
        started = start
        let was = before.map { "\(Int($0.x)) of \(Int($0.width))" } ?? "unknown"
        return "+\(Self.ms(now.timeIntervalSince(start))) ms: \(Int(place.x)) of \(Int(place.width)) pt, was \(was); \(context(at: now)); \(Self.describe(touch))"
    }

    private func context(at now: Date) -> String {
        if !running.isEmpty {
            return "during " + running.joined(separator: " and ")
        }
        if let lastEnded {
            return "\(Self.ms(now.timeIntervalSince(lastEnded.at))) ms after \(lastEnded.name)"
        }
        return loading ? "during the load" : "after the load"
    }

    private static func ms(_ seconds: TimeInterval) -> Int {
        Int((seconds * 1000).rounded())
    }

    private static func describe(_ touch: Touch) -> String {
        let states = [
            touch.tracking ? "tracking" : nil,
            touch.dragging ? "dragging" : nil,
            touch.decelerating ? "decelerating" : nil,
        ].compactMap { $0 }
        return states.isEmpty ? "not touching" : "touching (\(states.joined(separator: ", ")))"
    }
}
