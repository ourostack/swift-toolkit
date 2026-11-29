//
//  Copyright 2026 Readium Foundation. All rights reserved.
//  Use of this source code is governed by the BSD-style license
//  available in the top-level LICENSE file of the project.
//

import Foundation

/// When a spread's loading spinner gives up.
///
/// A spread's web view stays transparent until the spread is shown, and its spinner turns until then. If the
/// spread never begins loading (its script never sends `spreadLoadStarted`), it likely hit an error, and the
/// spinner stops `delay` seconds after the web view finished navigating.
@MainActor final class LoadingIndicatorTimeout {
    /// The seconds after the web view finished navigating before the spinner of a spread that never began
    /// loading stops.
    static let delay: TimeInterval = 2

    private let schedule: (TimeInterval, DispatchWorkItem) -> Void
    private let stop: () -> Void
    private var pending: DispatchWorkItem?
    /// The spread's script said it began loading: its spinner turns until the spread is shown, however long
    /// that takes on a slow device. Stopped earlier, it left the page hidden with nothing on it.
    private var loadStarted = false

    /// `schedule` runs a work item after a delay (the main queue in the app). `stop` stops the spinner.
    init(
        schedule: @escaping (TimeInterval, DispatchWorkItem) -> Void = { DispatchQueue.main.asyncAfter(deadline: .now() + $0, execute: $1) },
        stop: @escaping () -> Void
    ) {
        self.schedule = schedule
        self.stop = stop
    }

    /// The spread's script began loading it (`spreadLoadStarted`).
    func loadDidStart() {
        loadStarted = true
        pending?.cancel()
    }

    /// The web view finished navigating to the spread's page.
    func navigationDidFinish() {
        guard pending == nil, !loadStarted else {
            return
        }
        let item = DispatchWorkItem { [weak self] in
            guard let self, let pending = self.pending, !pending.isCancelled, !self.loadStarted else {
                return
            }
            self.pending = nil
            self.stop()
        }
        pending = item
        schedule(Self.delay, item)
    }

    /// The spread is shown: its spinner has stopped, and nothing is left to stop.
    func spreadDidShow() {
        pending?.cancel()
    }
}
