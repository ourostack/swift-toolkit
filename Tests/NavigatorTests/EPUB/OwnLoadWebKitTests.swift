//
//  Copyright 2026 Readium Foundation. All rights reserved.
//  Use of this source code is governed by the BSD-style license
//  available in the top-level LICENSE file of the project.
//

@testable import ReadiumNavigator
import ReadiumShared
import UIKit
import WebKit
import XCTest

/// A chapter's load that stands still after its document was answered, with the page a spinner (gatefold#858): an app
/// is told whether the spread's own navigation had committed, which the logs of those stalls couldn't say. In a local
/// run a cover's navigation went 6.6 s without committing after its document was answered (gatefold#880). Here the
/// server holds the document, so its navigation can't commit until it is let go.
@MainActor
final class OwnLoadWebKitTests: XCTestCase {
    private final class Page: NSObject, WKNavigationDelegate {
        let own = OwnLoad()
        var commits = 0
        var finished = 0

        func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
            commits += 1
            own.didCommit(navigation)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            finished += 1
        }
    }

    private let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 400, height: 600))

    override func setUp() {
        super.setUp()
        WebKitWarmth.warm()
    }

    private func wait(_ seconds: TimeInterval, until done: () -> Bool = { false }) {
        let end = Date().addingTimeInterval(seconds)
        while !done(), Date() < end {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
    }

    /// A web view whose server holds `held` documents until `release` is called.
    private func page(holding held: String) -> (Page, WKWebView, AbsoluteURL, () -> Void) {
        let page = Page()
        var holding = true
        let server = WebViewServer(scheme: "readium", formatSniffer: DefaultFormatSniffer())
        let base = server.serve(at: UUID().uuidString) { href in
            if href.string.hasSuffix(held) {
                while holding {
                    try? await Task.sleep(nanoseconds: 10_000_000)
                }
            }
            return (DataResource(string: "<!DOCTYPE html><html><body><p>Chapter</p></body></html>"), .html)
        }
        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(server, forURLScheme: "readium")
        let webView = WKWebView(frame: window.bounds, configuration: config)
        webView.navigationDelegate = page
        window.addSubview(webView)
        addTeardownBlock {
            holding = false
            webView.removeFromSuperview()
        }
        return (page, webView, base, { holding = false })
    }

    private func url(_ file: String, _ base: AbsoluteURL) -> URL {
        Link(href: "OEBPS/\(file)").url(relativeTo: base).url
    }

    /// Held at the server, the load hasn't committed; let go, it commits and loads.
    func testALoadCommitsOnlyOnceItsDocumentIsTakenIn() {
        let (page, webView, base, release) = page(holding: "chapter.html")
        page.own.began(webView.load(URLRequest(url: url("chapter.html", base))))
        wait(2)
        XCTAssertEqual(page.commits, 0)
        XCTAssertFalse(page.own.committed, "its document is held at the server")
        release()
        wait(30) { page.finished == 1 }
        XCTAssertEqual(page.finished, 1)
        XCTAssertTrue(page.own.committed)
    }

    /// The page the web view showed before committing is not the spread's own load committing.
    func testAnotherPagesCommitIsNotTheLoads() {
        let (page, webView, base, release) = page(holding: "chapter.html")
        _ = webView.load(URLRequest(url: url("before.html", base)))
        wait(30) { page.finished == 1 }
        XCTAssertEqual(page.commits, 1, "the page before committed")
        page.own.began(webView.load(URLRequest(url: url("chapter.html", base))))
        wait(2)
        XCTAssertFalse(page.own.committed, "its own document is still held")
        release()
        wait(30) { page.finished == 2 }
        XCTAssertTrue(page.own.committed)
    }
}
