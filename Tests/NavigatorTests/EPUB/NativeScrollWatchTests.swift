//
//  Copyright 2026 Readium Foundation. All rights reserved.
//  Use of this source code is governed by the BSD-style license
//  available in the top-level LICENSE file of the project.
//

import CoreGraphics
import Foundation
@testable import ReadiumNavigator
import Testing

/// gatefold#780 and #790: a page that ends somewhere other than where it was sent. The watch says, for each change to
/// the scroll view's offset or content width, what the scroll view was at before, which of the navigator's moves was
/// running or had just ended, and whether the user was touching it.
struct NativeScrollWatchTests {
    private let t0 = Date(timeIntervalSinceReferenceDate: 0)
    private func at(_ seconds: Double) -> Date {
        t0.addingTimeInterval(seconds)
    }

    private let still = NativeScrollWatch.Touch(tracking: false, dragging: false, decelerating: false)

    private func place(_ x: CGFloat, of width: CGFloat) -> NativeScrollWatch.Place {
        NativeScrollWatch.Place(x: x, width: width)
    }

    @Test func nothingIsReportedOutsideALoadOrAMove() {
        var watch = NativeScrollWatch()
        #expect(watch.changed(to: place(0, of: 1400), touch: still, at: at(0)) == nil)
        #expect(watch.changed(to: place(400, of: 1400), touch: still, at: at(1)) == nil)
    }

    @Test func aChangeDuringALoadSaysWhereTheScrollViewWasBefore() {
        var watch = NativeScrollWatch()
        watch.loadStarted(at: at(0))
        #expect(watch.changed(to: place(0, of: 800), touch: still, at: at(0.25)) == "+250 ms: 0 of 800 pt, was unknown; during the load; not touching")
        #expect(watch.changed(to: place(0, of: 1400), touch: still, at: at(0.5)) == "+500 ms: 0 of 1400 pt, was 0 of 800; during the load; not touching")
    }

    @Test func theSamePlaceAgainIsNotReported() {
        var watch = NativeScrollWatch()
        watch.loadStarted(at: at(0))
        _ = watch.changed(to: place(0, of: 1400), touch: still, at: at(0.1))
        #expect(watch.changed(to: place(0, of: 1400), touch: still, at: at(0.2)) == nil)
    }

    @Test func aMoveRunningIsNamed() {
        // gatefold run 46460535318: the load's scroll to the end of a 1400 pt layout, clamped short of it.
        var watch = NativeScrollWatch()
        watch.loadStarted(at: at(0))
        _ = watch.changed(to: place(0, of: 1400), touch: still, at: at(0.1))
        watch.moveStarted("the load's move to end")
        #expect(watch.changed(to: place(1000, of: 1400), touch: still, at: at(0.3)) == "+300 ms: 1000 of 1400 pt, was 0 of 1400; during the load's move to end; not touching")
    }

    @Test func aChangeAfterAMoveSaysHowLongAfter() {
        var watch = NativeScrollWatch()
        watch.loadStarted(at: at(0))
        watch.moveStarted("the load's move to end")
        _ = watch.changed(to: place(1000, of: 1400), touch: still, at: at(0.3))
        watch.moveEnded("the load's move to end", at: at(0.4))
        #expect(watch.changed(to: place(800, of: 1600), touch: still, at: at(0.45)) == "+450 ms: 800 of 1600 pt, was 1000 of 1400; 50 ms after the load's move to end; not touching")
    }

    @Test func watchingStopsAFewSecondsAfterTheLastMove() {
        var watch = NativeScrollWatch()
        watch.moveStarted("a turn right")
        watch.moveEnded("a turn right", at: at(1))
        #expect(watch.changed(to: place(400, of: 1600), touch: still, at: at(1 + NativeScrollWatch.after - 0.01)) != nil)
        #expect(watch.changed(to: place(800, of: 1600), touch: still, at: at(1 + NativeScrollWatch.after)) == nil)
    }

    @Test func twoMovesRunningAreBothNamed() {
        var watch = NativeScrollWatch()
        watch.moveStarted("the end hold")
        watch.moveStarted("the end hold's put at 1200")
        #expect(watch.changed(to: place(1200, of: 1600), touch: still, at: at(0)) == "+0 ms: 1200 of 1600 pt, was unknown; during the end hold and the end hold's put at 1200; not touching")
        watch.moveEnded("the end hold's put at 1200", at: at(0.1))
        #expect(watch.changed(to: place(800, of: 1600), touch: still, at: at(0.2)) == "+200 ms: 800 of 1600 pt, was 1200 of 1600; during the end hold; not touching")
    }

    @Test func theUsersTouchIsSaid() {
        var watch = NativeScrollWatch()
        watch.moveStarted("a turn right")
        let touch = NativeScrollWatch.Touch(tracking: true, dragging: true, decelerating: false)
        #expect(watch.changed(to: place(200, of: 1600), touch: touch, at: at(0)) == "+0 ms: 200 of 1600 pt, was unknown; during a turn right; touching (tracking, dragging)")
    }

    @Test func aNewLoadStartsTheClockAndForgetsThePlace() {
        var watch = NativeScrollWatch()
        watch.loadStarted(at: at(0))
        _ = watch.changed(to: place(1200, of: 1600), touch: still, at: at(1))
        watch.loadEnded(at: at(1))
        watch.loadStarted(at: at(10))
        #expect(watch.changed(to: place(1200, of: 1600), touch: still, at: at(10.1)) == "+100 ms: 1200 of 1600 pt, was unknown; during the load; not touching")
    }
}
