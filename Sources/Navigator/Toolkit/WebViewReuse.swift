//
//  Copyright 2026 Readium Foundation. All rights reserved.
//  Use of this source code is governed by the BSD-style license
//  available in the top-level LICENSE file of the project.
//

import UIKit

/// Keeps the web views of spread views just taken down, for the next spread
/// views to load their resources into.
///
/// WebKit starts a new page process for every new web view and keeps none for
/// reuse. A far jump takes down the spread on screen and makes the target's:
/// with a web view of its own, the target waited on a cold process before it
/// even asked for its resource (on Gatefold's CI simulators, 0.9 to 1 s to
/// launch it, then 2.9 to 4.9 s more). Loaded into the web view just let go,
/// the resource is a navigation within the same site, in a process already
/// running.
///
/// The newest `limit` web views given are kept, each only for `keep`: the page
/// and the chapter kept beside it, which a jump takes down together and
/// replaces with two new spreads. Kept, the new neighbour's request reached
/// the server at once; made anew, 4.4 to 7.1 s after it was asked for
/// (gatefold run 47864659471). It holds no more page processes than the
/// spreads taken down already had.
@MainActor
final class WebViewReuse<View: AnyObject> {
    typealias After = @MainActor (TimeInterval, @escaping @MainActor () -> Void) -> Void

    /// How long a web view given waits to be taken before it is let go: long enough for the chapter kept beside the
    /// page, which an app asks for once the new page shows. In gatefold run 47864659471 that came 0.8 to 2.2 s after
    /// the new page began to load, and later still after the take-down.
    static var keep: TimeInterval {
        5
    }

    /// How many web views given are kept at once: the page's and its neighbour's.
    static var limit: Int {
        2
    }

    private struct Kept {
        let view: View
        /// What the giver does with `view` if it is let go.
        let letGo: @MainActor () -> Void
        /// Tells this give apart from every other, so the end of its keep lets go of this web view only.
        let given: Int
    }

    private let after: After
    /// Oldest first.
    private var kept: [Kept] = []
    private var gives = 0

    init(after: @escaping After = WebViewReuse.sleepThen) {
        self.after = after
    }

    /// Keeps `view` for the next spreads, letting go of the oldest kept past `limit`. `letGo` runs if it is let go
    /// rather than taken.
    func give(_ view: View, letGo: @escaping @MainActor () -> Void = {}) {
        gives += 1
        let given = gives
        kept.append(Kept(view: view, letGo: letGo, given: given))
        while kept.count > Self.limit {
            kept.removeFirst().letGo()
        }
        after(Self.keep) { [weak self] in
            guard let self, let index = kept.firstIndex(where: { $0.given == given }) else { return }
            kept.remove(at: index).letGo()
        }
    }

    /// The newest web view kept, if any; it goes to this caller only.
    func take() -> View? {
        kept.popLast()?.view
    }

    /// Lets go of every web view kept: memory is short, or its navigator is gone.
    func drain() {
        let all = kept
        kept = []
        for entry in all {
            entry.letGo()
        }
    }

    private static func sleepThen(_ delay: TimeInterval, _ run: @escaping @MainActor () -> Void) {
        Task { @MainActor in
            try? await Task.sleep(seconds: delay)
            run()
        }
    }
}

/// Where a web view given waits for the next spread (`WebViewReuse`).
///
/// Taken out of the window, a web view's page process loses its visibility, and the next spread's first request waited
/// 591 to 972 ms before reaching the server (gatefold#94). Parked, it stays in the window, as an app parks a web view
/// made ahead (`WarmWebView`): beneath every other view, at its size so its page needs no new layout, all but
/// transparent, never hidden (hidden, its process is no longer visible), out of reach of touches and of accessibility,
/// where a UI test would read its old page. The next spread's `addSubview` takes it from the park, and
/// `prepareForReuse` puts all of that back.
@MainActor
enum WebViewPark {
    /// Moves `view` from `page` to the window `page` is in; out of a window, it leaves it as it is.
    static func park(_ view: UIView, from page: UIView) {
        guard let window = page.window else { return }
        let frame = page.convert(page.bounds, to: window)
        // Moved straight from the page to the window, it never leaves the window: a web view put back into one sets up
        // its interaction and UIKit's focus system looks for something to focus, which held main 27 to 87 ms on an iPad
        // with a keyboard (gatefold run 47852947445).
        view.autoresizingMask = []
        view.frame = frame
        view.alpha = 0.01
        view.isUserInteractionEnabled = false
        view.accessibilityElementsHidden = true
        window.insertSubview(view, at: 0)
    }

    /// Takes `view` out of the park, if it is still there: no spread has taken it.
    static func unpark(_ view: UIView) {
        guard view.superview is UIWindow else { return }
        view.removeFromSuperview()
    }
}
