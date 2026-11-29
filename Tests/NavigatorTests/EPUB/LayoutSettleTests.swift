//
//  Copyright 2026 Readium Foundation. All rights reserved.
//  Use of this source code is governed by the BSD-style license
//  available in the top-level LICENSE file of the project.
//

import Foundation
@testable import ReadiumNavigator
import Testing
import UIKit
import WebKit

@MainActor struct LayoutSettleTests {
    private final class Loaded: NSObject, WKNavigationDelegate {
        var done: CheckedContinuation<Void, Never>?

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            done?.resume()
            done = nil
        }
    }

    private static let page = """
    <!doctype html><html><head><style>
    :root { height: 100vh; column-width: 100vw; column-gap: 0; column-fill: auto; overflow: hidden; }
    body { margin: 0; }
    </style></head><body><p>One</p><table><tr><td>London<br/>George Allen.</td></tr></table><p>Two</p></body></html>
    """

    /// Counts the elements added to and taken from the body, from the moment it is called.
    private static let watch = """
    (function () {
      window.added = 0; window.removed = 0;
      new MutationObserver(function (records) {
        records.forEach(function (r) {
          if (r.target === document.body) { window.added += r.addedNodes.length; window.removed += r.removedNodes.length; }
        });
      }).observe(document.body, { childList: true });
      return true;
    })()
    """

    private func load() async -> (WKWebView, Loaded) {
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 300, height: 200))
        let loaded = Loaded()
        web.navigationDelegate = loaded
        await withCheckedContinuation { continuation in
            loaded.done = continuation
            web.loadHTMLString(Self.page, baseURL: nil)
        }
        return (web, loaded)
    }

    @Test func theResourceIsLaidOutAgainAndLeftAsItWas() async throws {
        // The delegate is held here: a web view holds its navigation delegate weakly.
        let (web, loaded) = await load()
        defer { withExtendedLifetime(loaded) {} }
        _ = try await web.evaluateJavaScript(Self.watch)
        let before = try await web.evaluateJavaScript("document.body.innerHTML") as? String

        let done = try await web.evaluateJavaScript(LayoutSettle.script) as? Bool
        // Mutation records arrive after the script that made them returns.
        let added = try await web.evaluateJavaScript("window.added") as? Int
        let removed = try await web.evaluateJavaScript("window.removed") as? Int
        let after = try await web.evaluateJavaScript("document.body.innerHTML") as? String

        #expect(done == true)
        #expect(added == 1, "the body was never changed, so nothing laid the resource out again")
        #expect(removed == 1, "the element added to lay the resource out again was left in the body")
        #expect(after == before, "the body isn't as it was")
    }

}
