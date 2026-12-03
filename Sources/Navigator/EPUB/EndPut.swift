//
//  Copyright 2026 Readium Foundation. All rights reserved.
//  Use of this source code is governed by the BSD-style license
//  available in the top-level LICENSE file of the project.
//

import UIKit
import WebKit

/// The end hold's put (`EPUBReflowableSpreadView`): the page goes to the resource's end, in its script as well as in
/// the scroll view, and the put says where both have it afterwards.
///
/// The scroll view alone isn't enough. Its offset reaches the page's script a moment later, and a write of the page's
/// own in that moment (its ResizeObserver's snap to a screen, as a late layout lands) carries the old offset and takes
/// the scroll view back with it. In gatefold run 47171417565 the hold's limit ran out with the page at the old end,
/// 19264 of 37152 pt; the hold put the scroll view at 35776 and stopped, the page's script still had 19264, and 0.9 s
/// later the scroll view was back at 19264: he was left mid-chapter. So the page's own scroll goes first, then the
/// scroll view, and the put reads both once the page has drawn a few frames, putting again while they disagree.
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

    /// The page's frames a put waits for before it reads where the page is. A write the page queued for its next
    /// frame (its ResizeObserver's snap runs in an animation frame after the observation) has run by the third, and
    /// the scroll view has heard of it.
    nonisolated static let frames = 3
    /// The longest a put waits for those frames, in milliseconds: a page out of a window draws none.
    nonisolated static let frameBound = 1000
    /// How many times the hold's last put, when its limit runs out, puts the page while the two disagree.
    nonisolated static let limitTries = 3

    let webView: WKWebView
    let rtl: Bool
    /// How many times it puts the page while the page's script and the scroll view disagree.
    let tries: Int
    /// Runs after each put of the scroll view, in the same turn: a test's seam for a write of the page's own that
    /// lands before the page has heard of the put.
    var afterNativePut: () -> Void = {}

    init(webView: WKWebView, rtl: Bool, tries: Int = limitTries, afterNativePut: @escaping () -> Void = {}) {
        self.webView = webView
        self.rtl = rtl
        self.tries = max(1, tries)
        self.afterNativePut = afterNativePut
    }

    /// Puts the page at `end`, the scroll view's offset of the resource's last screen, until the page's script and
    /// the scroll view both have it at the end of the same layout, or `tries` puts. A cancelled task puts no more.
    func put(at end: CGFloat) async -> Outcome {
        var end = end
        var tried = 1
        var outcome = await putOnce(at: end, tries: tried)
        while !outcome.followed, tried < tries, !Task.isCancelled {
            tried += 1
            // The content may have grown since: the end is the scroll view's end now.
            let scrollView = webView.scrollView
            end = EndHoldStep.end(contentWidth: scrollView.contentSize.width, viewWidth: scrollView.bounds.width, rtl: rtl)
            outcome = await putOnce(at: end, tries: tried)
        }
        return outcome
    }

    private func putOnce(at end: CGFloat, tries: Int) async -> Outcome {
        guard !Task.isCancelled else { return await read(tries: tries - 1) }
        // The page's own scroll first: its script then has the end, and a snap of its own keeps it there.
        _ = try? await webView.evaluateJavaScript(pageToTheEnd(end))
        guard !Task.isCancelled else { return await read(tries: tries) }
        let scrollView = webView.scrollView
        scrollView.setContentOffset(CGPoint(x: end, y: scrollView.contentOffset.y), animated: false)
        afterNativePut()
        return await readAfterFrames(tries: tries)
    }

    /// Left to right the script's offset is the scroll view's. Right to left the scroll view's end is 0 and the
    /// script's is its most negative offset.
    private func pageToTheEnd(_ end: CGFloat) -> String {
        rtl
            ? "(function () { var r = document.scrollingElement; r.scrollLeft = -Math.max(0, r.scrollWidth - window.innerWidth); return true; })()"
            : "(function () { document.scrollingElement.scrollLeft = \(Int(end)); return true; })()"
    }

    private func readAfterFrames(tries: Int) async -> Outcome {
        let script = """
        return await new Promise((resolve) => {
          const read = () => resolve([document.scrollingElement.scrollWidth, window.scrollX, window.innerWidth]);
          const bound = setTimeout(read, \(Self.frameBound));
          let left = \(Self.frames);
          const frame = () => { left -= 1; if (left > 0) { requestAnimationFrame(frame); } else { clearTimeout(bound); read(); } };
          requestAnimationFrame(frame);
        });
        """
        let seen = try? await webView.callAsyncJavaScript(script, contentWorld: .page)
        return outcome(seen, tries: tries)
    }

    private func read(tries: Int) async -> Outcome {
        let seen = try? await webView.evaluateJavaScript("[document.scrollingElement.scrollWidth, window.scrollX, window.innerWidth]")
        return outcome(seen, tries: tries)
    }

    private func outcome(_ seen: Any?, tries: Int) -> Outcome {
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
