//
//  Copyright 2026 Readium Foundation. All rights reserved.
//  Use of this source code is governed by the BSD-style license
//  available in the top-level LICENSE file of the project.
//

@testable import ReadiumNavigator
import Testing

/// The navigator hears of a reflowable spread's page once its reports stop, unless the page ended where they began.
/// A freshly loaded spread's first two reports of one place, less than 0.3 s apart, were taken for a scroll that came
/// back, so the navigator never heard of the place: after Gatefold's reopen it kept naming the chapter's start while
/// the page showed his place (gatefold#1167's red on main, probe run 47987185836).
struct ProgressionWindowTests {
    @Test func aNewPagesFirstPlaceReportedTwiceAtOnceIsTold() {
        var window = ProgressionWindow()
        var told: Bool
        window.report(0.5 ... 0.53)
        window.report(0.5 ... 0.53)
        told = window.end()
        #expect(told)
        #expect(window.progression == 0.5 ... 0.53)
    }

    @Test func aNewPagesFirstPlaceIsTold() {
        var window = ProgressionWindow()
        var told: Bool
        window.report(0.5 ... 0.53)
        told = window.end()
        #expect(told)
    }

    @Test func aScrollThatComesBackToWhereItBeganIsNotTold() {
        var window = ProgressionWindow()
        var told: Bool
        window.report(0.2 ... 0.23)
        told = window.end()
        #expect(told)
        window.report(0.4 ... 0.43)
        window.report(0.2 ... 0.23)
        told = window.end()
        #expect(!told)
    }

    @Test func aMoveAfterAScrollThatCameBackIsTold() {
        var window = ProgressionWindow()
        var told: Bool
        window.report(0.2 ... 0.23)
        told = window.end()
        #expect(told)
        window.report(0.4 ... 0.43)
        window.report(0.2 ... 0.23)
        told = window.end()
        #expect(!told)
        window.report(0.6 ... 0.63)
        told = window.end()
        #expect(told)
    }

    @Test func aPlaceToldIsNotToldAgain() {
        var window = ProgressionWindow()
        var told: Bool
        window.report(0.5 ... 0.53)
        told = window.end()
        #expect(told)
        window.report(0.5 ... 0.53)
        told = window.end()
        #expect(!told)
    }

    /// A native scroll also ends a window, with no report from the page: the navigator hears of it, as before.
    @Test func aScrollWithNoReportIsTold() {
        var window = ProgressionWindow()
        var told: Bool
        window.report(0.5 ... 0.53)
        told = window.end()
        #expect(told)
        told = window.end()
        #expect(told)
    }
}
