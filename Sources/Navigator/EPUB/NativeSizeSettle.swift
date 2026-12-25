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
/// `scrollX` had read the place asked for. In a window that happened to 37 of 100 pages that scrolled as they finished
/// loading (gatefold#1348). So a move is made once the scroll view is as long as the page.
@MainActor enum NativeSizeSettle {
    /// How long a move waits for a scroll view that never comes to the page's size, before it goes anyway.
    static let limit: TimeInterval = 1

    /// Waits until `webView`'s scroll view is as long as its page, across (`vertically`: down). True once it is, or when
    /// the page fits its view and has nowhere to scroll; false when `limit` ran out first or the page didn't answer.
    @discardableResult
    static func wait(for webView: WKWebView, vertically: Bool, limit: TimeInterval = limit) async -> Bool {
        let side = vertically ? "Height" : "Width"
        let script = "(() => { const e = document.scrollingElement; return e ? [e.scroll\(side), e.client\(side)] : null; })()"
        let deadline = Date().addingTimeInterval(limit)
        while !Task.isCancelled {
            guard
                let lengths = await (try? webView.evaluateJavaScript(script)) as? [NSNumber],
                lengths.count == 2
            else {
                return false
            }
            let page = CGFloat(lengths[0].doubleValue), view = CGFloat(lengths[1].doubleValue)
            if page <= view { return true }
            let size = webView.scrollView.contentSize
            if abs((vertically ? size.height : size.width) - page * webView.scrollView.zoomScale) < 1.5 { return true }
            guard Date() < deadline else { return false }
            try? await Task.sleep(nanoseconds: 16_000_000)
        }
        return false
    }
}
