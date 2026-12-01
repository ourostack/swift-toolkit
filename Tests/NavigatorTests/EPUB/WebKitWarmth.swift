//
//  Copyright 2026 Readium Foundation. All rights reserved.
//  Use of this source code is governed by the BSD-style license
//  available in the top-level LICENSE file of the project.
//

import UIKit
import WebKit

/// WebKit's first page in a process, warmed once for every test that loads pages.
///
/// The first web view after CI's simulator boots took 9.5 to 56 s to load its page: WebKit's page, GPU and networking
/// processes each took 11 to 15 s to launch, and the scheme handler was asked for the page only after them (runs
/// 46360160297 and 46361844438; 60 s was not enough in run 46356949492, nor 10 s in run 46355433066). In run
/// 46556874064 the warm page didn't load in 120 s, and the next test's page didn't load in the 60 s after it either.
/// So the warm page is waited for as long as WebKit takes, up to 300 s, and each test's own pages load in a warm
/// WebKit.
@MainActor enum WebKitWarmth {
    private final class Server: NSObject, WKURLSchemeHandler {
        func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
            let html = Data("<!DOCTYPE html><html><body><p>warm</p></body></html>".utf8)
            task.didReceive(URLResponse(url: task.request.url!, mimeType: "text/html", expectedContentLength: html.count, textEncodingName: "utf-8"))
            task.didReceive(html)
            task.didFinish()
        }

        func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {}
    }

    private final class Navigation: NSObject, WKNavigationDelegate {
        var finished = false

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            finished = true
        }
    }

    private static var warmed = false

    /// Loads one throwaway page, the first time it is called in the process.
    static func warm() {
        guard !warmed else { return }
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 400, height: 600))
        let server = Server()
        let navigation = Navigation()
        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(server, forURLScheme: "warm")
        let webView = WKWebView(frame: window.bounds, configuration: config)
        webView.navigationDelegate = navigation
        window.addSubview(webView)
        webView.load(URLRequest(url: URL(string: "warm://book/warm.html")!))
        let end = Date().addingTimeInterval(300)
        while !navigation.finished, Date() < end {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        webView.removeFromSuperview()
        warmed = navigation.finished
    }
}
