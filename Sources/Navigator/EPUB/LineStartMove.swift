//
//  Copyright 2026 Readium Foundation. All rights reserved.
//  Use of this source code is governed by the BSD-style license
//  available in the top-level LICENSE file of the project.
//

import Foundation
import UIKit
import WebKit

/// Where a jump's first line starts in vertical text, in the page's own points from its top left corner, and the move of
/// the scroll view that shows it.
///
/// The page's script finds the line, and the scroll view is moved from here: the script can't put the page above its
/// top or below its end, where the scroll view's insets let it rest, so a line at the top of the page would stay under
/// whatever covers the top of the screen (ourostack/anyhoo#1709).
@MainActor struct LineStartMove {
    /// The side of the line that starts it, which goes to the side the page is read from.
    let edge: CGFloat
    let isFromTheRight: Bool
    /// The first few points of the line, top and bottom.
    let top, bottom: CGFloat
    /// The line runs up from its start.
    let isUpwards: Bool
    let pageSize: CGSize
    /// The page's `scrollX` counts from here.
    let originX: CGFloat

    /// Runs `jump`, a call to `readium.scrollToId` or `readium.scrollToLocator`. In vertical text it answers where the
    /// line starts, and the page is moved to it, if `isWanted` still says so. True when the target was found, nil if the
    /// page didn't say (`evaluate` answers nil) or the move isn't wanted any more. Only tests give `scrollTo`.
    static func run(
        _ jump: String,
        in webView: WKWebView,
        animated: Bool,
        isWanted: () -> Bool = { true },
        scrollTo: @MainActor (UIScrollView, CGPoint, Bool) -> Void = { $0.setContentOffset($1, animated: $2) },
        evaluate: (String) async -> Any?
    ) async -> Bool? {
        guard var answer = await evaluate(jump) else { return nil }
        if let move = LineStartMove(answer), isWanted(), !move.isPageSize(of: webView.scrollView) {
            // WebKit sends the page's new size later than the script sees it.
            await NativeSizeSettle.wait(for: webView, scroll: true)
            guard isWanted(), let again = await evaluate(jump) else { return nil }
            answer = again
        }
        guard let move = LineStartMove(answer) else {
            return (answer as? Bool) ?? false
        }
        guard isWanted() else { return nil }
        await move.show(in: webView, animated: animated, scrollTo: scrollTo)
        return true
    }

    init?(_ answer: Any?) {
        guard
            let answer = answer as? [String: Any],
            let edge = answer["edge"] as? NSNumber,
            let fromTheRight = answer["fromTheRight"] as? Bool,
            let top = answer["top"] as? NSNumber,
            let bottom = answer["bottom"] as? NSNumber,
            let upwards = answer["upwards"] as? Bool,
            let originX = answer["originX"] as? NSNumber,
            let width = answer["width"] as? NSNumber,
            let height = answer["height"] as? NSNumber
        else {
            return nil
        }
        self.edge = CGFloat(edge.doubleValue)
        isFromTheRight = fromTheRight
        self.top = CGFloat(top.doubleValue)
        self.bottom = CGFloat(bottom.doubleValue)
        isUpwards = upwards
        self.originX = CGFloat(originX.doubleValue)
        pageSize = CGSize(width: width.doubleValue, height: height.doubleValue)
    }

    private func isPageSize(of scrollView: UIScrollView) -> Bool {
        abs(scrollView.contentSize.width - pageSize.width * scrollView.zoomScale) < 1.5
    }

    /// The page moves up or down only when the line's start is off the screen or covered. A zoomed page's offsets are in
    /// zoomed points.
    func offset(from offset: CGPoint, in size: CGSize, insets: UIEdgeInsets, zoom: CGFloat) -> CGPoint {
        let edge = edge * zoom, top = top * zoom, bottom = bottom * zoom
        var y = offset.y
        if top < y + insets.top - 1 || bottom > y + size.height - insets.bottom + 1 {
            y = isUpwards ? bottom - size.height + insets.bottom : top - insets.top
        }
        let end = CGPoint(
            x: max(0, pageSize.width * zoom - size.width),
            y: max(-insets.top, pageSize.height * zoom - size.height + insets.bottom)
        )
        return CGPoint(x: min(max(isFromTheRight ? edge - size.width : edge, 0), end.x), y: min(max(y, -insets.top), end.y))
    }

    private func show(in webView: WKWebView, animated: Bool, scrollTo: @MainActor (UIScrollView, CGPoint, Bool) -> Void) async {
        let scrollView = webView.scrollView
        let zoom = scrollView.zoomScale
        let target = offset(
            from: scrollView.contentOffset, in: scrollView.bounds.size, insets: scrollView.contentInset, zoom: zoom
        )
        scrollTo(scrollView, target, animated)
        guard !animated else { return }

        // Whoever asked for the jump may ask the page where it is next, and the page learns of the move a moment later.
        let limit = Date().addingTimeInterval(0.5)
        while !Task.isCancelled, Date() < limit, abs(scrollView.contentOffset.x - target.x) < 1 {
            guard let x = await (try? webView.evaluateJavaScript("window.scrollX")) as? NSNumber else { return }
            if abs(CGFloat(x.doubleValue) + originX - target.x / zoom) < 1.5 { return }
            try? await Task.sleep(nanoseconds: 16_000_000)
        }
    }
}
