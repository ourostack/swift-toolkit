//
//  Copyright 2026 Readium Foundation. All rights reserved.
//  Use of this source code is governed by the BSD-style license
//  available in the top-level LICENSE file of the project.
//

import Foundation
import WebKit

/// A custom web view which:
///  - Forwards copy: menu action to an EditingActionsController.
final class WebView: WKWebView {
    /// The navigator's editing actions; none for a web view made before its navigator (`WarmWebView`), until a
    /// spread takes it.
    var editingActions: EditingActionsController?

    convenience init(editingActions: EditingActionsController) {
        self.init(editingActions: editingActions, configuration: WKWebViewConfiguration())
    }

    init(editingActions: EditingActionsController?, configuration: WKWebViewConfiguration) {
        self.editingActions = editingActions

        super.init(frame: .zero, configuration: configuration)

        #if DEBUG && swift(>=5.8)
            if #available(macOS 13.3, iOS 16.4, *) {
                isInspectable = true
            }
        #endif
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// A tap on the page doesn't make the web view first responder. WebKit's tap (`-[WKContentView
    /// _singleTapRecognized:]`) asks for it on every tap, and the take sets the keyboard up for the page on the main
    /// thread: in Gatefold's CI it held main 1.0 to 1.6 s after a tap that only brought up the controls. The page holds
    /// nothing a key needs until its words are selected, and a long press, which selects them, may still take it.
    override func becomeFirstResponder() -> Bool {
        guard !isTapped else { return false }
        return super.becomeFirstResponder()
    }

    /// Whether a one-finger tap on the page has just been recognized: one of the content view's one-tap, one-finger
    /// recognizers has ended, as WebKit's has while its action runs.
    private var isTapped: Bool {
        guard let content = scrollView.subviews.first(where: { NSStringFromClass(type(of: $0)).hasSuffix("WKContentView") }) else {
            return false
        }
        return (content.gestureRecognizers ?? []).contains { recognizer in
            guard let tap = recognizer as? UITapGestureRecognizer else { return false }
            return tap.numberOfTapsRequired == 1 && tap.numberOfTouchesRequired == 1 && tap.state == .ended
        }
    }

    func clearSelection() {
        evaluateJavaScript("window.getSelection().removeAllRanges()")
    }

    override func buildMenu(with builder: any UIMenuBuilder) {
        editingActions?.buildMenu(with: builder)

        // Don't call super as it is the only way to remove the
        // "Copy Link with Highlight" menu item.
        // See https://github.com/readium/swift-toolkit/issues/509
//        super.buildMenu(with: builder)
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        super.canPerformAction(action, withSender: sender)
            && editingActions?.canPerformAction(action) == true
    }

    override func copy(_ sender: Any?) {
        Task {
            await editingActions?.copy()
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        setupDragAndDrop()
    }

    private func setupDragAndDrop() {
        if let editingActions, !editingActions.canCopy {
            guard
                let webScrollView = subviews.first(where: { $0 is UIScrollView }),
                let contentView = webScrollView.subviews.first(where: { $0.interactions.count > 1 }),
                let dragInteraction = contentView.interactions.first(where: { $0 is UIDragInteraction })
            else {
                return
            }
            contentView.removeInteraction(dragInteraction)
        }
    }
}
