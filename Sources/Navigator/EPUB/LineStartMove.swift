//
//  Copyright 2026 Readium Foundation. All rights reserved.
//  Use of this source code is governed by the BSD-style license
//  available in the top-level LICENSE file of the project.
//

import Foundation
import UIKit
import WebKit

/// Where a jump's first line starts in vertical text, in the scroll view's own coordinates, and the move that shows it.
///
/// The page's script finds the line, and the scroll view is moved from here: the script can't put the page above its
/// top or below its end, where the scroll view's insets let it rest, so a line at the top of the page would stay under
/// whatever covers the top of the screen (ourostack/anyhoo#1709).
@MainActor struct LineStartMove {
    /// The scroll view's place with the line at the side the page is read from.
    let x: CGFloat
    /// The first few points of the line, top and bottom.
    let top, bottom: CGFloat
    /// The line runs up from its start.
    let isUpwards: Bool
    let pageSize: CGSize
    /// The page's `scrollX` counts from here.
    let originX: CGFloat

    /// Runs `jump`, a call to `readium.scrollToId` or `readium.scrollToLocator`. In vertical text it answers where the
    /// line starts, and the page is moved to it. True when the target was found.
    static func run(_ jump: String, in webView: WKWebView, animated: Bool, evaluate: (String) async -> Any?) async -> Bool {
        var answer = await evaluate(jump)
        if let move = LineStartMove(answer), !move.isPageSize(of: webView.scrollView) {
            // WebKit sends the page's new size later than the script sees it.
            await NativeSizeSettle.wait(for: webView, scroll: true)
            answer = await evaluate(jump)
        }
        guard let move = LineStartMove(answer) else {
            return (answer as? Bool) ?? false
        }
        await move.show(in: webView, animated: animated)
        return true
    }

    init?(_ answer: Any?) {
        guard
            let answer = answer as? [String: Any],
            let x = answer["x"] as? NSNumber,
            let top = answer["top"] as? NSNumber,
            let bottom = answer["bottom"] as? NSNumber,
            let upwards = answer["upwards"] as? Bool,
            let originX = answer["originX"] as? NSNumber,
            let width = answer["width"] as? NSNumber,
            let height = answer["height"] as? NSNumber
        else {
            return nil
        }
        self.x = CGFloat(x.doubleValue)
        self.top = CGFloat(top.doubleValue)
        self.bottom = CGFloat(bottom.doubleValue)
        isUpwards = upwards
        self.originX = CGFloat(originX.doubleValue)
        pageSize = CGSize(width: width.doubleValue, height: height.doubleValue)
    }

    private func isPageSize(of scrollView: UIScrollView) -> Bool {
        abs(scrollView.contentSize.width - pageSize.width) < 1.5
    }

    /// The page moves up or down only when the line's start is off the screen or covered.
    func offset(from offset: CGPoint, in size: CGSize, insets: UIEdgeInsets) -> CGPoint {
        var y = offset.y
        if top < y + insets.top - 1 || bottom > y + size.height - insets.bottom + 1 {
            y = isUpwards ? bottom - size.height + insets.bottom : top - insets.top
        }
        let end = CGPoint(
            x: max(0, pageSize.width - size.width),
            y: max(-insets.top, pageSize.height - size.height + insets.bottom)
        )
        return CGPoint(x: min(max(x, 0), end.x), y: min(max(y, -insets.top), end.y))
    }

    private func show(in webView: WKWebView, animated: Bool) async {
        let scrollView = webView.scrollView
        let target = offset(from: scrollView.contentOffset, in: scrollView.bounds.size, insets: scrollView.contentInset)
        scrollView.setContentOffset(target, animated: animated)
        guard !animated else { return }

        // Whoever asked for the jump may ask the page where it is next, and the page learns of the move a moment later.
        let limit = Date().addingTimeInterval(0.5)
        while !Task.isCancelled, Date() < limit, abs(scrollView.contentOffset.x - target.x) < 1 {
            guard let x = await (try? webView.evaluateJavaScript("window.scrollX")) as? NSNumber else { return }
            if abs(CGFloat(x.doubleValue) + originX - target.x) < 1.5 { return }
            try? await Task.sleep(nanoseconds: 16_000_000)
        }
    }
}
