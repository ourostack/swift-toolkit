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
/// Made, it loads a small page from the readium scheme with the reader's script (`page`), so its process does its
/// start-up work, and the script's first parse, before the book opens. That work is the process's own, on its main
/// thread, before it handles any message: on CI it was the accessibility runtime loading its bundles, 3.4 to 4.2 s, and
/// a process whose web view had left the window was suspended 0.9 s into it (gatefold#1063, run 47582360936). The page
/// can only finish once the process is through it, so its finish says the process is ready (`make(up:)`): an app that
/// parked the web view in its window keeps it there until then.
///
/// Only one is kept, and it is let go on a memory warning and when the app goes to the background.
@MainActor
enum WarmWebView {
    /// The scheme every navigator's server answers (`EPUBNavigatorViewModel`).
    static let scheme = "readium"

    /// The small page it loads, answered by its scheme slot (`WebViewSchemeSlot`), never by a navigator's server.
    static let page = URL(string: "\(scheme)://warm/index.xhtml")!

    private(set) static var kept: WebView?

    /// Where the kept web view came from: made ahead (`make(up:)`) or handed on (`adopt(_:)`); nil when none is kept.
    static var keptOrigin: EPUBNavigatorViewController.WebViewOrigin? {
        kept == nil ? nil : (keptIsHandedOn ? .handedOn : .madeAhead)
    }

    private static var keptIsHandedOn = false

    /// Whether the kept web view's page is up, or it can no longer come up (failed, or its process ended).
    private static var isUp = false

    /// Those waiting for the kept web view's page to be up.
    private static var waiting: [@MainActor () -> Void] = []

    private static let watcher = WarmPageWatcher()

    /// The web view kept, made now if none is. `up` is called once: when its page is up, failed to load or its
    /// process ended, or when it is taken or let go before that; at once if that has already happened.
    static func make(up: @escaping @MainActor () -> Void = {}) -> WebView {
        if let kept {
            if isUp { up() } else { waiting.append(up) }
            return kept
        }
        letsGoWhenTheAppNeedsIt()
        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(WebViewSchemeSlot(), forURLScheme: scheme)
        config.mediaTypesRequiringUserActionForPlayback = .all
        if #available(iOS 18.0, *) {
            config.writingToolsBehavior = .none
        }
        config.userContentController.addUserScript(
            WKUserScript(source: EPUBReflowableSpreadView.reflowableScript, injectionTime: .atDocumentStart, forMainFrameOnly: false)
        )
        let webView = WebView(editingActions: nil, configuration: config)
        kept = webView
        keptIsHandedOn = false
        isUp = false
        waiting = [up]
        webView.navigationDelegate = watcher
        webView.load(URLRequest(url: page))
        return webView
    }

    /// The kept web view's page is up, or can no longer come up: each waiting caller hears it once.
    fileprivate static func sayUp(_ webView: WKWebView) {
        guard webView === kept else { return }
        isUp = true
        let callers = waiting
        waiting = []
        for up in callers {
            up()
        }
    }

    /// The web view kept, for a spread of the navigator whose model is `viewModel`; it goes to this caller only. Its
    /// requests then go to that navigator's server, and its menu to that navigator's editing actions.
    static func take(for viewModel: EPUBNavigatorViewModel) -> WebView? {
        guard let webView = kept, viewModel.server.scheme == scheme,
              let slot = webView.configuration.urlSchemeHandler(forURLScheme: scheme) as? WebViewSchemeSlot
        else {
            return nil
        }
        sayUp(webView)
        kept = nil
        webView.navigationDelegate = nil
        slot.server = viewModel.server
        webView.editingActions = viewModel.editingActions
        return webView
    }

    /// Keeps `webView`, let go by a navigator whose book closed (`EPUBNavigatorViewController.handsOnWebViewWhenRemoved`),
    /// for the next navigator's first spread, when none is kept. Its page process is through its first page, so that
    /// spread's load waits on no new process (gatefold#1084). Nothing of the closed book stays: its scripts, script
    /// message handlers, delegates, editing actions and find panel go now, and it loads the warm page in place of the
    /// book's, which resets the page's globals and selection. It is up once that page is. Returns whether it was kept:
    /// not when one is kept already, nor when its requests don't go through a slot.
    @discardableResult
    static func adopt(_ webView: WebView) -> Bool {
        guard kept == nil,
              let slot = webView.configuration.urlSchemeHandler(forURLScheme: scheme) as? WebViewSchemeSlot
        else {
            return false
        }
        letsGoWhenTheAppNeedsIt()
        webView.stopLoading()
        slot.server = nil
        webView.removeFromSuperview()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        webView.scrollView.delegate = nil
        webView.editingActions = nil
        if #available(iOS 16.0, *) {
            webView.findInteraction?.dismissFindNavigator()
        }
        let content = webView.configuration.userContentController
        content.removeAllUserScripts()
        content.removeAllScriptMessageHandlers()
        content.addUserScript(
            WKUserScript(source: EPUBReflowableSpreadView.reflowableScript, injectionTime: .atDocumentStart, forMainFrameOnly: false)
        )
        kept = webView
        keptIsHandedOn = true
        isUp = false
        waiting = []
        webView.navigationDelegate = watcher
        webView.load(URLRequest(url: page))
        return true
    }

    /// Lets go of the web view kept.
    static func release() {
        if let kept {
            sayUp(kept)
        }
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

/// The scheme handler of a web view made before its navigator (`WarmWebView`): it answers the warm page itself, and
/// hands every other request to the server of the navigator that took the web view, set when it is taken.
@MainActor
final class WebViewSchemeSlot: NSObject, WKURLSchemeHandler {
    weak var server: WebViewServer?

    /// The server each request in progress was handed to, so WebKit's stop of it reaches that server even once the slot
    /// has let go of it (`WarmWebView.adopt`) or has the next navigator's (`WarmWebView.take`). WebKit throws when a
    /// stopped request is answered, which ends the app. Neither the request nor its server is held: an entry goes
    /// with either.
    private let startedBy = NSMapTable<AnyObject, WebViewServer>(
        keyOptions: [.weakMemory, .objectPointerPersonality],
        valueOptions: .weakMemory
    )

    func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        if urlSchemeTask.request.url == WarmWebView.page {
            // XHTML, as a book's chapters go out: WebKit on iOS checks each main document that isn't text/html or
            // text/plain against QuickLook's previewable types, and the first check in a process loads QuickLook, 2.6
            // to 3.1 s in the page process on CI with accessibility off (gatefold#1070). Here it is paid before the tap.
            let page = Data("<?xml version=\"1.0\" encoding=\"utf-8\"?><!DOCTYPE html><html xmlns=\"http://www.w3.org/1999/xhtml\"><head><meta charset=\"utf-8\"/></head><body></body></html>".utf8)
            urlSchemeTask.didReceive(URLResponse(url: WarmWebView.page, mimeType: "application/xhtml+xml", expectedContentLength: page.count, textEncodingName: "utf-8"))
            urlSchemeTask.didReceive(page)
            urlSchemeTask.didFinish()
            return
        }
        guard let server else {
            urlSchemeTask.didFailWithError(URLError(.cancelled))
            return
        }
        startedBy.setObject(server, forKey: urlSchemeTask)
        server.webView(webView, start: urlSchemeTask)
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {
        let server = startedBy.object(forKey: urlSchemeTask)
        startedBy.removeObject(forKey: urlSchemeTask)
        server?.webView(webView, stop: urlSchemeTask)
    }
}

/// Tells `WarmWebView` when the kept web view's page is up, failed, or its process ended.
@MainActor
private final class WarmPageWatcher: NSObject, WKNavigationDelegate {
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        WarmWebView.sayUp(webView)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        WarmWebView.sayUp(webView)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        WarmWebView.sayUp(webView)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        WarmWebView.sayUp(webView)
    }
}
