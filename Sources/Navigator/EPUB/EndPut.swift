//
//  Copyright 2026 Readium Foundation. All rights reserved.
//  Use of this source code is governed by the BSD-style license
//  available in the top-level LICENSE file of the project.
//

import UIKit
import WebKit

/// The end hold's put (`EPUBReflowableSpreadView`): the page goes to the resource's end, and the put says where the
/// page's script and the scroll view have it afterwards.
@MainActor struct EndPut {
    /// Where the page stands after a put, as the page's script and the scroll view each see it.
    struct Outcome: Equatable {
        /// How many times it was put.
        var tries: Int
        /// The page's width and offset as its script sees them (`window.scrollX`, negative right to left).
        var pageWidth: CGFloat
        var pageX: CGFloat
        var innerWidth: CGFloat
        /// The scroll view's content width and offset.
        var nativeWidth: CGFloat
        var nativeX: CGFloat
        var viewWidth: CGFloat
        var rtl: Bool

        /// Both have the page on the same layout's last screen.
        var followed: Bool {
            abs(pageWidth - nativeWidth) <= 1
                && abs(abs(pageX) - max(0, pageWidth - innerWidth)) <= 1
                && !EndHoldMove.needsTheEnd(at: nativeX, contentWidth: nativeWidth, viewWidth: viewWidth, rtl: rtl)
        }

        var description: String {
            "the script sees [width, offset, view] [\(Int(pageWidth)),\(Int(pageX)),\(Int(innerWidth))]; the scroll view \(Int(nativeWidth)), \(Int(nativeX)), \(Int(viewWidth)) pt"
        }
    }

    let webView: WKWebView
    let rtl: Bool
    /// Runs after each put of the scroll view, in the same turn: a test's seam for a write of the page's own that
    /// lands before the page has heard of the put.
    var afterNativePut: () -> Void = {}

    init(webView: WKWebView, rtl: Bool, afterNativePut: @escaping () -> Void = {}) {
        self.webView = webView
        self.rtl = rtl
        self.afterNativePut = afterNativePut
    }

    /// Puts the page at `end`, the scroll view's offset of the resource's last screen.
    func put(at end: CGFloat) async -> Outcome {
        let scrollView = webView.scrollView
        scrollView.setContentOffset(CGPoint(x: end, y: scrollView.contentOffset.y), animated: false)
        afterNativePut()
        return await read(tries: 1)
    }

    private func read(tries: Int) async -> Outcome {
        let seen = try? await webView.evaluateJavaScript("[document.scrollingElement.scrollWidth, window.scrollX, window.innerWidth]")
        let numbers = (seen as? [NSNumber])?.map { CGFloat($0.doubleValue) } ?? []
        let scrollView = webView.scrollView
        return Outcome(
            tries: tries,
            pageWidth: numbers.count == 3 ? numbers[0] : -1,
            pageX: numbers.count == 3 ? numbers[1] : -1,
            innerWidth: numbers.count == 3 ? numbers[2] : -1,
            nativeWidth: scrollView.contentSize.width,
            nativeX: scrollView.contentOffset.x,
            viewWidth: scrollView.bounds.width,
            rtl: rtl
        )
    }
}
