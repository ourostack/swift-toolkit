//
//  Copyright 2026 Readium Foundation. All rights reserved.
//  Use of this source code is governed by the BSD-style license
//  available in the top-level LICENSE file of the project.
//

import Foundation
@testable import ReadiumNavigator
import Testing

@MainActor struct LoadingIndicatorTimeoutTests {
    /// Holds what the timeout scheduled, so a test runs it as if its delay had passed.
    final class Clock {
        var items: [(TimeInterval, DispatchWorkItem)] = []

        func schedule(_ delay: TimeInterval, _ item: DispatchWorkItem) {
            items.append((delay, item))
        }

        func pass() {
            items.forEach { $0.1.perform() }
        }
    }

    @Test func aSpreadStillLoadingPastTheDelayKeepsItsSpinner() {
        // A slow device: the spread began loading, and it isn't shown 2 s after its web view finished.
        let clock = Clock()
        var stopped = false
        let timeout = LoadingIndicatorTimeout(schedule: clock.schedule, stop: { stopped = true })
        timeout.loadDidStart()
        timeout.navigationDidFinish()
        clock.pass()
        #expect(!stopped, "the spinner stopped over a spread still loading: its page hidden, and nothing on it")
    }

    @Test func aSpreadThatNeverBeganLoadingStopsItsSpinnerAfterTheDelay() {
        let clock = Clock()
        var stopped = false
        let timeout = LoadingIndicatorTimeout(schedule: clock.schedule, stop: { stopped = true })
        timeout.navigationDidFinish()
        #expect(clock.items.map(\.0) == [LoadingIndicatorTimeout.delay])
        #expect(!stopped)
        clock.pass()
        #expect(stopped)
    }

    @Test func aSpreadShownBeforeTheDelayLeavesNothingToStop() {
        let clock = Clock()
        var stopped = false
        let timeout = LoadingIndicatorTimeout(schedule: clock.schedule, stop: { stopped = true })
        timeout.navigationDidFinish()
        timeout.spreadDidShow()
        clock.pass()
        #expect(!stopped)
    }

    @Test func aSecondNavigationSchedulesNoSecondStop() {
        let clock = Clock()
        let timeout = LoadingIndicatorTimeout(schedule: clock.schedule, stop: {})
        timeout.navigationDidFinish()
        timeout.navigationDidFinish()
        #expect(clock.items.count == 1)
    }
}
