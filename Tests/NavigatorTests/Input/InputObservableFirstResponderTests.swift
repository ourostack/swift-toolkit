//
//  Copyright 2026 Readium Foundation. All rights reserved.
//  Use of this source code is governed by the BSD-style license
//  available in the top-level LICENSE file of the project.
//

@testable import ReadiumNavigator
import Testing
import UIKit

/// A navigator takes first responder as it appears, so that its own key observers hear the keyboard. An app that
/// answers the keys itself, or keeps a navigator loading out of sight under the one on screen, can turn that off:
/// Gatefold's hidden second navigator took first responder from the reader whenever it appeared, and answered every key
/// with no observer of its own, so no key turned the page on screen.
@MainActor struct InputObservableFirstResponderTests {
    /// The app's own responder, which answers the keys.
    final class Host: UIViewController {
        override var canBecomeFirstResponder: Bool {
            true
        }
    }

    private func shown(_ navigator: InputObservableViewController) -> (UIWindow, Host) {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 300, height: 400))
        let host = Host()
        window.rootViewController = host
        window.makeKeyAndVisible()
        #expect(host.becomeFirstResponder())
        host.addChild(navigator)
        host.view.addSubview(navigator.view)
        navigator.didMove(toParent: host)
        appear(navigator)
        return (window, host)
    }

    private func appear(_ navigator: UIViewController) {
        navigator.beginAppearanceTransition(true, animated: false)
        navigator.endAppearanceTransition()
    }

    private func disappear(_ navigator: UIViewController) {
        navigator.beginAppearanceTransition(false, animated: false)
        navigator.endAppearanceTransition()
    }

    @Test func aNavigatorTakesFirstResponderAsItAppears() {
        let navigator = InputObservableViewController()
        let (window, _) = shown(navigator)
        defer { window.isHidden = true }
        #expect(navigator.isFirstResponder)
    }

    @Test func aNavigatorToldNotToLeavesFirstResponderWhereItIs() {
        let navigator = InputObservableViewController()
        navigator.becomesFirstResponderOnAppear = false
        let (window, host) = shown(navigator)
        defer { window.isHidden = true }
        #expect(!navigator.isFirstResponder)
        #expect(host.isFirstResponder)
    }

    @Test func aNavigatorThatAppearsAgainStillLeavesIt() {
        let navigator = InputObservableViewController()
        navigator.becomesFirstResponderOnAppear = false
        let (window, host) = shown(navigator)
        defer { window.isHidden = true }
        for _ in 0 ..< 3 {
            disappear(navigator)
            appear(navigator)
        }
        #expect(!navigator.isFirstResponder)
        #expect(host.isFirstResponder)
    }
}
