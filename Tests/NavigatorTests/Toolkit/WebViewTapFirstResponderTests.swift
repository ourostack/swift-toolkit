//
//  Copyright 2026 Readium Foundation. All rights reserved.
//  Use of this source code is governed by the BSD-style license
//  available in the top-level LICENSE file of the project.
//

@testable import ReadiumNavigator
import ReadiumShared
import Testing
import UIKit
import UIKit.UIGestureRecognizerSubclass
import WebKit

/// A tap on the page doesn't make its web view first responder. WebKit's tap (`-[WKContentView _singleTapRecognized:]`)
/// asks for it on every tap, and the take sets the keyboard up for the page on the main thread: in Gatefold's CI it
/// held main 1.0 to 1.6 s after a tap that only brought up the controls, in each of four runs. A page holds nothing a
/// key needs until its words are selected, which a long press does, and it may still take first responder then.
@MainActor @Suite(.serialized) struct WebViewTapFirstResponderTests {
    /// A one-finger tap the test says has just been recognized (or not), as WebKit's is while its action runs.
    final class Tap: UITapGestureRecognizer {
        var recognized = false
        override var state: UIGestureRecognizer.State {
            get { recognized ? .ended : .possible }
            set {}
        }
    }

    /// A long press the test says has just begun.
    final class Press: UILongPressGestureRecognizer {
        override var state: UIGestureRecognizer.State {
            get { .began }
            set {}
        }
    }

    /// A web view in a key window, and its content view, where WebKit's own recognizers sit.
    private func webView() -> (UIWindow, WebView, UIView) {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 300, height: 400))
        let publication = Publication(manifest: Manifest(metadata: Metadata(title: "Test"), links: [], readingOrder: []))
        let view = WebView(editingActions: EditingActionsController(actions: [.copy], publication: publication))
        view.frame = window.bounds
        window.addSubview(view)
        window.makeKeyAndVisible()
        let content = view.scrollView.subviews.first { NSStringFromClass(type(of: $0)).hasSuffix("WKContentView") }
        #expect(content != nil, "the web view has a content view")
        return (window, view, content ?? view)
    }

    /// Whether the page holds first responder: WebKit gives it to the web view's content view.
    private func holds(_ view: WebView, _ content: UIView) -> Bool {
        view.isFirstResponder || content.isFirstResponder
    }

    @Test func aTapDoesntMakeThePageFirstResponder() {
        let (window, view, content) = webView()
        defer { window.isHidden = true }
        let tap = Tap()
        content.addGestureRecognizer(tap)
        tap.recognized = true
        #expect(!view.becomeFirstResponder(), "a tap made the page first responder")
        #expect(!holds(view, content))
    }

    @Test func withNoTapThePageMayBecomeFirstResponder() {
        let (window, view, content) = webView()
        defer { window.isHidden = true }
        content.addGestureRecognizer(Tap())
        #expect(view.becomeFirstResponder())
        #expect(holds(view, content))
    }

    @Test func aLongPressMayMakeThePageFirstResponder() {
        let (window, view, content) = webView()
        defer { window.isHidden = true }
        content.addGestureRecognizer(Press())
        #expect(view.becomeFirstResponder())
        #expect(holds(view, content))
    }

    @Test func aTwoFingerTapIsNotThePagesTap() {
        let (window, view, content) = webView()
        defer { window.isHidden = true }
        let tap = Tap()
        tap.numberOfTouchesRequired = 2
        content.addGestureRecognizer(tap)
        tap.recognized = true
        #expect(view.becomeFirstResponder())
    }
}
