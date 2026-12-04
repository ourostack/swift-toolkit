//
//  Copyright 2026 Readium Foundation. All rights reserved.
//  Use of this source code is governed by the BSD-style license
//  available in the top-level LICENSE file of the project.
//

import Foundation
import ReadiumShared
@testable import ReadiumNavigator
import Testing

/// The navigator refuses a jump while a go, a turn or a load is under way, and says when it is idle again, so an app
/// can send a refused jump once more without polling (gatefold: a reader's jump refused while another go was out did
/// nothing at all).
@Suite struct NavigationStateTests {
    typealias State = EPUBNavigatorViewController.State
    let here = Locator(href: AnyURL(string: "chapter1.html")!, mediaType: .html)
    let there = Locator(href: AnyURL(string: "chapter2.html")!, mediaType: .html)

    @Test func aJumpWhileAnotherIsUnderWayIsRefusedAndItsEndIsTheNavigatorBecomingIdle() {
        var state = State.idle
        let firstTaken = state.transition(.jump(here))
        #expect(firstTaken)
        let jumping = state
        let secondTaken = state.transition(.jump(there))
        #expect(!secondTaken, "a second jump is taken while the first is under way")
        #expect(state == jumping, "the refused jump changed the state")
        let firstEnded = state.transition(.jumped)
        #expect(firstEnded)
        #expect(state.becameIdle(from: jumping), "the first jump's end isn't the navigator becoming idle")
    }

    @Test func aJumpDuringATurnIsRefusedAndTheTurnsEndIsTheNavigatorBecomingIdle() {
        var state = State.idle
        let turnTaken = state.transition(.move(.right))
        #expect(turnTaken)
        let moving = state
        let jumpTaken = state.transition(.jump(there))
        #expect(!jumpTaken, "a jump is taken during a turn")
        let turnEnded = state.transition(.moved)
        #expect(turnEnded)
        #expect(state.becameIdle(from: moving), "the turn's end isn't the navigator becoming idle")
    }

    @Test func aLoadOfTheSpreadsEndsWithTheNavigatorIdle() {
        var state = State.jumping(pendingLocator: here)
        let loadTaken = state.transition(.load(here))
        #expect(loadTaken, "a load is refused during a jump")
        let loading = state
        let loadEnded = state.transition(.loaded)
        #expect(loadEnded)
        #expect(state.becameIdle(from: loading), "the load's end isn't the navigator becoming idle")
    }

    @Test func staysIdleIsNotBecomingIdle() {
        #expect(!State.idle.becameIdle(from: .idle))
        #expect(!State.jumping(pendingLocator: here).becameIdle(from: .idle))
        #expect(!State.moving(direction: .right).becameIdle(from: .idle))
    }
}
