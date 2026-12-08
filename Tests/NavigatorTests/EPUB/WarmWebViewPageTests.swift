//
//  Copyright 2026 Readium Foundation. All rights reserved.
//  Use of this source code is governed by the BSD-style license
//  available in the top-level LICENSE file of the project.
//

@testable import ReadiumNavigator
import UIKit
import WebKit
import XCTest

/// The web view made ahead (`EPUBNavigatorViewController.prewarmWebView()`) does its page process's start-up work before
/// the tap, not after it: it loads a small page from the readium scheme with the reader's script, and says when that
/// page is up. On CI the start-up was 3.4 to 4.2 s of the accessibility runtime loading its bundles, and a process taken
/// out of the window was suspended 0.9 s into it (gatefold#1063, run 47582360936).
///
/// An XCTest case, as the other tests that wait on WebKit are: a Swift Testing test runs on the main actor inside a
/// main queue block, where spinning the run loop never drains the main queue, so its page never came up there in 120 s
/// (runs 47587983932 and 47589745727).
@MainActor
final class WarmWebViewPageTests: XCTestCase {
    override func setUp() {
        super.setUp()
        WebKitWarmth.warm()
        WarmWebView.shared.release()
    }

    override func tearDown() {
        WarmWebView.shared.release()
        super.tearDown()
    }

    /// Spins the main run loop until `done`, at most `seconds`.
    private func wait(_ seconds: TimeInterval, until done: () -> Bool) {
        let end = Date().addingTimeInterval(seconds)
        while !done(), Date() < end {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
    }

    func testItLoadsAPageFromTheReadiumSchemeWithTheReaderScriptAndSaysWhenItIsUp() throws {
        var ups = 0
        let warm = try XCTUnwrap(EPUBNavigatorViewController.prewarmWebView { ups += 1 } as? WKWebView)
        // Parked in a window, as an app parks it.
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 400, height: 600))
        warm.frame = CGRect(x: 0, y: 0, width: 1, height: 1)
        window.addSubview(warm)
        wait(120) { ups > 0 }
        XCTAssertEqual(ups, 1, "its page never said it was up: loading \(warm.isLoading), progress \(warm.estimatedProgress)")
        XCTAssertEqual(warm.url, WarmWebView.page)
        XCTAssertFalse(warm.isLoading, "it said it was up before its page loaded")
        var reflowable: Any?
        var answered = false
        warm.evaluateJavaScript("window.readium && window.readium.isReflowable === true") { value, _ in
            reflowable = value
            answered = true
        }
        wait(60) { answered }
        XCTAssertEqual(reflowable as? Bool, true, "the reader's script didn't run in its page")
        wait(0.5) { false }
        XCTAssertEqual(ups, 1, "it said it was up more than once")
        warm.removeFromSuperview()
    }

    /// Its page goes out as a book's chapters do, `application/xhtml+xml`. WebKit on iOS checks each main document that
    /// isn't `text/html` or `text/plain` against QuickLook's previewable types, once in each process, and the first check
    /// in a process loads QuickLook: with accessibility off on CI, 2.6 to 3.1 s in the page process before it asked for
    /// the chapter's policy (gatefold#1070, run 47599134352). Served as XHTML, the warm page pays that before the tap.
    func testItsPageGoesOutAsXHTMLAsABooksChaptersDo() throws {
        var ups = 0
        let warm = try XCTUnwrap(EPUBNavigatorViewController.prewarmWebView { ups += 1 } as? WKWebView)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 400, height: 600))
        warm.frame = CGRect(x: 0, y: 0, width: 1, height: 1)
        window.addSubview(warm)
        wait(120) { ups > 0 }
        XCTAssertEqual(ups, 1, "its page never said it was up: loading \(warm.isLoading), progress \(warm.estimatedProgress)")
        var type: Any?
        var answered = false
        warm.evaluateJavaScript("document.contentType") { value, _ in
            type = value
            answered = true
        }
        wait(60) { answered }
        XCTAssertEqual(type as? String, "application/xhtml+xml", "its page went out as another type")
        warm.removeFromSuperview()
    }
}
