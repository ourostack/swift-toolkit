//
//  Copyright 2026 Readium Foundation. All rights reserved.
//  Use of this source code is governed by the BSD-style license
//  available in the top-level LICENSE file of the project.
//

import WebKit
import os
let reloadTrace = Logger(subsystem: "bot.ouro.gatefold", category: "reader")

/// A spread's document loaded again, followed by the reload's own navigation (gatefold#858). Until that navigation
/// commits, the page in the web view is still the first load's, and a load message is the first load's: the first load
/// finished after all, so the reload is stopped before it can replace the page. Once it has committed, a load message
/// can only be the reload's own document's.
///
/// On CI a first load finished 251 ms after its reload, its message was counted as the reload's, and the web view went
/// on loading for the next two minutes (gatefold#880).
///
/// A reload is stopped only once its provisional navigation has started, or refused at its policy decision. Stopped
/// in between, after its go-ahead and before it started, WebKit leaves the web view loading for good with no
/// navigation left to end it.
@MainActor
final class SpreadReloader {
    typealias State = EPUBNavigatorViewController.SpreadReload

    /// Where the last reload stands; nil before any.
    private(set) var state: State?
    /// The reload's navigation, until it commits or fails.
    private var navigation: WKNavigation?
    /// Its provisional navigation has started: stopping it now ends it.
    private var started = false

    /// Loads `webView`'s document again. False when there is nothing to load again (its first load never began).
    func reload(_ webView: WKWebView) -> Bool {
        guard let navigation = webView.reload() else { return false }
        self.navigation = navigation
        started = false
        state = .provisional
        reloadTrace.notice("RTRACE reload issued, isLoading \(webView.isLoading, privacy: .public)")
        return true
    }

    /// Whether a navigation `action` may go ahead: not a reload this stopped before it started.
    func allows(_ action: WKNavigationAction) -> Bool {
        reloadTrace.notice("RTRACE policy type \(action.navigationType.rawValue, privacy: .public) state \(String(describing: self.state), privacy: .public) started \(self.started, privacy: .public) pending \(self.navigation != nil, privacy: .public)")
        return !(action.navigationType == .reload && state == .stopped && navigation != nil && !started)
    }

    func didStartProvisional(_ navigation: WKNavigation, in webView: WKWebView) {
        reloadTrace.notice("RTRACE provisional start, ours \(navigation === self.navigation, privacy: .public) state \(String(describing: self.state), privacy: .public)")
        guard navigation === self.navigation else { return }
        started = true
        if state == .stopped { reloadTrace.notice("RTRACE stopLoading at provisional start"); webView.stopLoading() }
    }

    func didCommit(_ navigation: WKNavigation) {
        reloadTrace.notice("RTRACE commit, ours \(navigation === self.navigation, privacy: .public) state \(String(describing: self.state), privacy: .public)")
        guard navigation === self.navigation else { return }
        self.navigation = nil
        // Even one stopped too late: the page is the reload's now, and so is its next load message.
        state = .committed
    }

    /// A navigation failed: true when it was the reload's, and not because it was stopped here.
    func didFail(_ navigation: WKNavigation) -> Bool {
        reloadTrace.notice("RTRACE fail, ours \(navigation === self.navigation, privacy: .public) state \(String(describing: self.state), privacy: .public)")
        guard navigation === self.navigation else { return false }
        self.navigation = nil
        return state != .stopped
    }

    /// A load message came from `webView`'s page: true when it is the first load's, which stops a reload that has not
    /// committed, so the page that loaded stays.
    func pageLoaded(in webView: WKWebView) -> Bool {
        reloadTrace.notice("RTRACE load message, state \(String(describing: self.state), privacy: .public) started \(self.started, privacy: .public) isLoading \(webView.isLoading, privacy: .public)")
        guard state == .provisional else { return false }
        state = .stopped
        if started { reloadTrace.notice("RTRACE stopLoading at load message (started)"); webView.stopLoading() }
        Task { @MainActor [weak webView] in
            for s in [1, 5, 20] {
                try? await Task.sleep(nanoseconds: UInt64(s) * 1_000_000_000)
                reloadTrace.notice("RTRACE \(s, privacy: .public) s after stop: isLoading \(webView?.isLoading ?? false, privacy: .public) state \(String(describing: self.state), privacy: .public) started \(self.started, privacy: .public) pending \(self.navigation != nil, privacy: .public)")
            }
        }
        reloadTrace.notice("RTRACE stopped, started \(self.started, privacy: .public), isLoading now \(webView.isLoading, privacy: .public)")
        return true
    }
}
