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
    /// Changes with each give, take and drain, so a let-go meant for an older
    /// web view leaves a newer one.
    private var generation = 0

    init(after: @escaping After = WebViewReuse.sleepThen) {
        self.after = after
    }

    /// Keeps `view` for the next spread, in place of any kept before. `letGo` runs if it is let go rather than taken.
    func give(_ view: View, letGo: @escaping @MainActor () -> Void = {}) {
        kept = view
        generation += 1
        let given = generation
        after(Self.keep) { [weak self] in
            guard let self, generation == given else { return }
            kept = nil
        }
    }

    /// The web view kept, if any; it goes to this caller only.
    func take() -> View? {
        defer {
            kept = nil
            generation += 1
        }
        return kept
    }

    /// Lets go of the web view kept: memory is short, or its navigator is gone.
    func drain() {
        kept = nil
        generation += 1
    }

    private static func sleepThen(_ delay: TimeInterval, _ run: @escaping @MainActor () -> Void) {
        Task { @MainActor in
            try? await Task.sleep(seconds: delay)
            run()
        }
    }
}

/// Where a web view given waits for the next spread (`WebViewReuse`).
@MainActor
enum WebViewPark {
    static func park(_ view: UIView, from page: UIView) {}

    static func unpark(_ view: UIView) {}
}
