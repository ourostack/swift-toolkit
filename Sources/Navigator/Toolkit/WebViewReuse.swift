//
//  Copyright 2026 Readium Foundation. All rights reserved.
//  Use of this source code is governed by the BSD-style license
//  available in the top-level LICENSE file of the project.
//

import UIKit

/// Keeps the web view of a spread view just taken down, for the next spread
/// view to load its resource into.
///
/// WebKit starts a new page process for every new web view and keeps none for
/// reuse. A far jump takes down the spread on screen and makes the target's:
/// with a web view of its own, the target waited on a cold process before it
/// even asked for its resource (on Gatefold's CI simulators, 0.9 to 1 s to
/// launch it, then 2.9 to 4.9 s more). Loaded into the web view just let go,
/// the resource is a navigation within the same site, in a process already
/// running.
///
/// Only the newest web view given is kept, and only for `keep`: it holds no
/// more than the one page process the spread taken down already had.
@MainActor
final class WebViewReuse<View: AnyObject> {
    typealias After = @MainActor (TimeInterval, @escaping @MainActor () -> Void) -> Void

    /// How long a web view given waits to be taken before it is let go.
    static var keep: TimeInterval {
        2
    }

    private let after: After
    private var kept: View?
    /// What the giver of `kept` does with it if it is let go.
    private var keptLetGo: (@MainActor () -> Void)?
    /// Changes with each give, take and drain, so a let-go meant for an older
    /// web view leaves a newer one.
    private var generation = 0

    init(after: @escaping After = WebViewReuse.sleepThen) {
        self.after = after
    }

    /// Keeps `view` for the next spread, in place of any kept before. `letGo` runs if it is let go rather than taken.
    func give(_ view: View, letGo: @escaping @MainActor () -> Void = {}) {
        letKeptGo()
        kept = view
        keptLetGo = letGo
        generation += 1
        let given = generation
        after(Self.keep) { [weak self] in
            guard let self, generation == given else { return }
            letKeptGo()
        }
    }

    /// The web view kept, if any; it goes to this caller only.
    func take() -> View? {
        defer {
            kept = nil
            keptLetGo = nil
            generation += 1
        }
        return kept
    }

    /// Lets go of the web view kept: memory is short, or its navigator is gone.
    func drain() {
        letKeptGo()
        generation += 1
    }

    private func letKeptGo() {
        let letGo = keptLetGo
        kept = nil
        keptLetGo = nil
        letGo?()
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
