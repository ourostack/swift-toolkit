//
//  Copyright 2026 Readium Foundation. All rights reserved.
//  Use of this source code is governed by the BSD-style license
//  available in the top-level LICENSE file of the project.
//

import Foundation
import WebKit

/// A loaded page scrolls at once in its own process, and the scroll view, in the app's, learns of it later. While the
/// scroll view still has its size from before the page was laid out (WebKit's 980 pt start), the scroll is lost: as the
/// size comes, the scroll view sends its own offset back, 0, and the page goes to its start and stays there, though
/// `scrollX` had read the place asked for. In a window that happened to 47 of 100 pages that scrolled as they finished
/// loading (gatefold#1348). So a move is made once the scroll view has been as long as the page for a few looks: moved at
/// the first, 1 of 100 still lost its place to the offset the scroll view sends with its new size.
@MainActor enum NativeSizeSettle {
    /// How long a move waits for a scroll view that never comes to the page's size, before it goes anyway. Only tests
    /// change it.
    static var limit: TimeInterval = 1
    /// How many looks in a row, a frame apart, must find it at the page's size.
    static let looks = 3
    /// Tests only: a wait begins.
    static var began: ((WKWebView) -> Void)?

    /// Waits until `webView`'s scroll view is as long as its page, the way the page scrolls: across in screens, and with
    /// `scroll` down, or across again in vertical text. True once it is, or when the page fits its view and has nowhere to
    /// scroll; false when `limit` ran out first or the page didn't answer.
    @discardableResult
    static func wait(for webView: WKWebView, scroll: Bool, limit: TimeInterval? = nil) async -> Bool {
        let script = """
        (() => {
          const e = document.scrollingElement;
          if (!e) { return null; }
          const mode = window.getComputedStyle(document.documentElement).getPropertyValue("writing-mode");
          const down = \(scroll) && !mode.startsWith("vertical");
          return down ? [e.scrollHeight, e.clientHeight, 1] : [e.scrollWidth, e.clientWidth, 0];
        })()
        """
        began?(webView)
        let deadline = Date().addingTimeInterval(limit ?? Self.limit)
        var matched = 0
        while !Task.isCancelled {
            guard
                let lengths = await (try? webView.evaluateJavaScript(script)) as? [NSNumber],
                lengths.count == 3
            else {
                return false
            }
            let page = CGFloat(lengths[0].doubleValue), view = CGFloat(lengths[1].doubleValue)
            if page <= view { return true }
            let size = webView.scrollView.contentSize, down = lengths[2].boolValue
            if abs((down ? size.height : size.width) - page * webView.scrollView.zoomScale) < 1.5 {
                matched += 1
                if matched >= looks { return true }
            } else {
                matched = 0
            }
            guard Date() < deadline else { return false }
            try? await Task.sleep(nanoseconds: 16_000_000)
        }
        return false
    }
}
