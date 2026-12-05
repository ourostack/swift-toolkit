//
//  Copyright 2026 Readium Foundation. All rights reserved.
//  Use of this source code is governed by the BSD-style license
//  available in the top-level LICENSE file of the project.
//

import UIKit
import WebKit

/// A web view made ahead of any navigator, whose page process starts as it is made, for the first spread of the next
/// navigator to load in (`EPUBNavigatorViewController.prewarmWebView()`).
///
/// WebKit starts a new page process for every new web view, and a navigator's first spread waited on its own before it
/// even asked for its resource: on Gatefold's CI simulators about 1.5 s to launch it, then 3.4 to 4.2 s before it
/// handled its first message (gatefold#1063). Made while the app is quiet, that start is paid before the book opens.
///
/// Only one is kept, and it is let go on a memory warning and when the app goes to the background.
@MainActor
enum WarmWebView {
    /// The scheme every navigator's server answers (`EPUBNavigatorViewModel`).
    static let scheme = "readium"

    private(set) static var kept: WebView?

    /// The web view kept, made now if none is.
    static func make() -> WebView {
        if let kept { return kept }
        letsGoWhenTheAppNeedsIt()
        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(WebViewSchemeSlot(), forURLScheme: scheme)
        config.mediaTypesRequiringUserActionForPlayback = .all
        if #available(iOS 18.0, *) {
            config.writingToolsBehavior = .none
        }
        let webView = WebView(editingActions: nil, configuration: config)
        kept = webView
        return webView
    }

    /// The web view kept, for a spread of the navigator whose model is `viewModel`; it goes to this caller only. Its
    /// requests then go to that navigator's server, and its menu to that navigator's editing actions.
    static func take(for viewModel: EPUBNavigatorViewModel) -> WebView? {
        guard let webView = kept, viewModel.server.scheme == scheme,
              let slot = webView.configuration.urlSchemeHandler(forURLScheme: scheme) as? WebViewSchemeSlot
        else {
            return nil
        }
        kept = nil
        slot.server = viewModel.server
        webView.editingActions = viewModel.editingActions
        return webView
    }

    /// Lets go of the web view kept.
    static func release() {
        kept = nil
    }

    private static var observers: [NSObjectProtocol] = []

    /// Once: a memory warning, or the app going to the background, lets go of the web view kept, and its page process
    /// with it.
    private static func letsGoWhenTheAppNeedsIt() {
        guard observers.isEmpty else { return }
        observers = [UIApplication.didReceiveMemoryWarningNotification, UIApplication.didEnterBackgroundNotification].map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { _ in
                MainActor.assumeIsolated { release() }
            }
        }
    }
}

/// The scheme handler of a web view made before its navigator (`WarmWebView`): it hands each request to the server of
/// the navigator that took the web view, set when it is taken.
@MainActor
final class WebViewSchemeSlot: NSObject, WKURLSchemeHandler {
    weak var server: WebViewServer?

    func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        guard let server else {
            urlSchemeTask.didFailWithError(URLError(.cancelled))
            return
        }
        server.webView(webView, start: urlSchemeTask)
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {
        server?.webView(webView, stop: urlSchemeTask)
    }
}
