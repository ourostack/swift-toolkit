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

/// A turn within a chapter ends on its page. On a busy device an animated turn ended before it had moved, the next one
/// started between two pages, and one of the two was lost (anyhoo#1551).
///
/// An XCTest case, as the other tests that wait on WebKit are (`WarmWebViewPageTests`).
@MainActor
final class AnimatedTurnTests: XCTestCase {
    private final class Delegate: EPUBNavigatorDelegate {
        var opened = false
        func navigator(_ navigator: Navigator, locationDidChange locator: Locator) {
            opened = true
        }

        func navigator(_ navigator: Navigator, presentError error: NavigatorError) {}
    }

    private var window: UIWindow?
    private let delegate = Delegate()

    override func setUp() {
        super.setUp()
        WebKitWarmth.warm()
    }

    override func tearDown() {
        window?.isHidden = true
        window = nil
        super.tearDown()
    }

    /// Spins the main run loop until `done`, at most `seconds`.
    private func wait(_ seconds: TimeInterval, until done: () -> Bool) {
        let end = Date().addingTimeInterval(seconds)
        while !done(), Date() < end {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
    }

    private func script(_ source: String, in web: WKWebView) -> Any? {
        var answer: Any?
        var answered = false
        web.evaluateJavaScript(source) { value, _ in
            answer = value
            answered = true
        }
        wait(30) { answered }
        return answer
    }

    private func spread(in view: UIView) -> EPUBReflowableSpreadView? {
        (view as? EPUBReflowableSpreadView) ?? view.subviews.lazy.compactMap { self.spread(in: $0) }.first
    }

    private func spreads(in view: UIView) -> [EPUBReflowableSpreadView] {
        (view as? EPUBReflowableSpreadView).map { [$0] } ?? view.subviews.flatMap { spreads(in: $0) }
    }

    /// A chapter many screens long, open on its first.
    private func open(language: String? = nil, reads: ReadiumShared.ReadingProgression = .ltr) throws -> (EPUBNavigatorViewController, EPUBReflowableSpreadView) {
        let navigator = try show(paragraphs: 400, language: language, reads: reads)
        wait(120) { delegate.opened && !navigator.isNavigating }
        let spread = try XCTUnwrap(spread(in: navigator.view), "no chapter on screen")
        wait(120) { spread.scrollView.contentSize.width > 20 * spread.scrollView.bounds.width }
        XCTAssertGreaterThan(spread.scrollView.contentSize.width, 20 * spread.scrollView.bounds.width, "the chapter has too few pages")
        wait(1) { false }
        return (navigator, spread)
    }

    /// The chapters beside the one in view load too if the book has positions.
    private func show(paragraphs: Int..., positions: Bool = false, at location: Locator? = nil, language: String? = nil, reads: ReadiumShared.ReadingProgression = .ltr) throws -> EPUBNavigatorViewController {
        let chapters = paragraphs.enumerated().map { index, count in
            let words = (0 ..< count).map { "<p>Paragraph \($0) of a chapter long enough to turn through.</p>" }.joined()
            return (href: "chapter\(index).html", page: "<!DOCTYPE html><html xmlns=\"http://www.w3.org/1999/xhtml\"><head><title>Chapter</title></head><body>\(words)</body></html>")
        }
        let publication = Publication(
            manifest: Manifest(
                metadata: Metadata(title: "Reflowable", languages: language.map { [$0] } ?? [], readingProgression: reads),
                readingOrder: chapters.map { Link(href: $0.href, mediaType: .xhtml) }
            ),
            container: CompositeContainer(chapters.map {
                SingleResourceContainer(resource: DataResource(string: $0.page), at: AnyURL(string: $0.href)!)
            }),
            servicesBuilder: .init(positions: !positions ? nil : InMemoryPositionsService.makeFactory(
                positionsByReadingOrder: chapters.map { [Locator(href: AnyURL(string: $0.href)!, mediaType: .xhtml)] }
            ))
        )
        let navigator = try EPUBNavigatorViewController(
            publication: publication,
            initialLocation: location,
            config: .init(preferences: EPUBPreferences(scroll: false, verticalText: false))
        )
        navigator.delegate = delegate
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 400, height: 600))
        window.rootViewController = navigator
        window.isHidden = false
        self.window = window
        return navigator
    }

    /// The end of an earlier scroll's reports comes while the turn is under way.
    func testAnEarlierScrollsLastReportDoesNotEndATurn() throws {
        let (navigator, spread) = try open()
        let scrollView = spread.scrollView
        // Reports of the page elsewhere, each a change, so their end always counts as one.
        _ = script("""
        var reports = 0;
        setInterval(() => {
          reports = (reports + 1) % 1000;
          webkit.messageHandlers.progressionChanged.postMessage({ first: reports / 1000, last: reports / 1000 });
        }, 5); true
        """, in: spread.webView)

        var endedAt: CGFloat?
        Task { @MainActor in
            _ = await navigator.goForward(options: .animated)
            endedAt = scrollView.contentOffset.x
        }
        wait(30) {
            spread.perform(NSSelectorFromString("notifyPagesDidChange"))
            return endedAt != nil
        }
        XCTAssertEqual(try XCTUnwrap(endedAt), scrollView.bounds.width, accuracy: 1, "the turn ended before its page was there")
    }

    /// A touch can stop the scroll and leave the page where it was: here the page takes no animated scroll at all.
    func testATurnStoppedOnItsWayStillReachesItsPage() throws {
        let (navigator, spread) = try open()
        let scrollView = spread.scrollView
        _ = script("""
        for (const name of ["scrollTo", "scrollBy"]) {
          const scroll = window[name].bind(window);
          window[name] = (options) => { if (options.behavior !== "smooth") { scroll(options); } };
        }
        true
        """, in: spread.webView)

        var ended = false
        Task { @MainActor in
            _ = await navigator.goForward(options: .animated)
            ended = true
        }
        wait(30) { ended }
        XCTAssertEqual(scrollView.contentOffset.x, scrollView.bounds.width, accuracy: 1)
    }

    /// The scroll view hears of a move a moment after the page has made it.
    func testATurnRightAfterAMoveCountsFromWhereItWent() throws {
        let (navigator, spread) = try open()
        let scrollView = spread.scrollView
        let width = scrollView.bounds.width
        var ended = false
        Task { @MainActor in
            for _ in 0 ..< 3 {
                _ = await navigator.goForward(options: .none)
            }
            await spread.evaluateScript("window.scrollBy({ left: \(5 * width), behavior: 'instant' });")
            _ = await spread.go(to: .right, options: .none)
            ended = true
        }
        wait(30) { ended }
        wait(1) { false }
        XCTAssertEqual(scrollView.contentOffset.x, 9 * width, accuracy: 1)
    }

    /// The same, whichever way the book reads and however the page turns: the turn before the move leaves nothing behind
    /// that takes the page back (anyhoo#1679).
    func testAMoveRightAfterATurnIsKeptWhicheverWayTheBookReads() throws {
        for (language, reads) in [("en", ReadiumShared.ReadingProgression.ltr), ("he", .rtl), ("ja", .rtl)] {
            delegate.opened = false
            let (navigator, spread) = try open(language: language, reads: reads)
            let scrollView = spread.scrollView
            let width = scrollView.bounds.width
            // The way the pages are laid out from the chapter's start.
            let onward: CGFloat = language == "he" ? -1 : 1
            let direction: EPUBSpreadView.Direction = language == "he" ? .left : .right
            for animated in [false, true] {
                let from = scrollView.contentOffset.x
                let options = NavigatorGoOptions(animated: animated)
                var ended = false
                Task { @MainActor in
                    _ = await spread.go(to: direction, options: options)
                    await spread.evaluateScript("window.scrollBy({ left: \(onward * 3 * width), behavior: 'instant' });")
                    _ = await spread.go(to: direction, options: options)
                    ended = true
                }
                wait(30) { ended }
                wait(1) { false }
                XCTAssertEqual(scrollView.contentOffset.x, from + onward * 5 * width, accuracy: 1, "\(language), animated \(animated)")
            }
            withExtendedLifetime(navigator) {}
            window?.isHidden = true
        }
    }

    /// A move back to the page the turn left is newer than the turn, even one made before the turn has returned.
    func testAMoveBackMadeAsATurnReachesItsPageWins() throws {
        for (language, reads) in [("en", ReadiumShared.ReadingProgression.ltr), ("he", .rtl), ("ja", .rtl)] {
            delegate.opened = false
            let (navigator, spread) = try open(language: language, reads: reads)
            let scrollView = spread.scrollView
            let width = scrollView.bounds.width
            let onward: CGFloat = language == "he" ? -1 : 1
            for animated in [false, true] {
                let from = scrollView.contentOffset.x
                var ended = false
                var movedBack = false
                let watch = scrollView.observe(\.contentOffset) { _, _ in
                    MainActor.assumeIsolated {
                        guard !movedBack, abs(scrollView.contentOffset.x - from - onward * width) < 1 else { return }
                        movedBack = true
                        Task { @MainActor in
                            await spread.evaluateScript("window.scrollBy({ left: \(-onward * width), behavior: 'instant' });")
                        }
                    }
                }
                Task { @MainActor in
                    _ = await spread.go(to: language == "he" ? .left : .right, options: NavigatorGoOptions(animated: animated))
                    ended = true
                }
                wait(30) { ended && movedBack }
                wait(1) { false }
                watch.invalidate()
                XCTAssertTrue(movedBack, "\(language), animated \(animated)")
                XCTAssertEqual(scrollView.contentOffset.x, from, accuracy: 1, "\(language), animated \(animated)")
            }
            withExtendedLifetime(navigator) {}
            window?.isHidden = true
        }
    }

    /// A jump made while a turn is on its way is newer than the turn.
    func testAJumpMadeDuringAnAnimatedTurnWins() throws {
        for (language, reads) in [("en", ReadiumShared.ReadingProgression.ltr), ("he", .rtl)] {
            delegate.opened = false
            let (navigator, spread) = try open(language: language, reads: reads)
            let scrollView = spread.scrollView
            let from = scrollView.contentOffset.x
            let middle = PageLocation.locator(Locator(href: AnyURL(string: "chapter0.html")!, mediaType: .xhtml, locations: .init(progression: 0.6)))
            var ended = false
            Task { @MainActor in
                await spread.go(to: middle, animated: false)
                ended = true
            }
            wait(30) { ended }
            wait(1) { false }
            let there = scrollView.contentOffset.x
            XCTAssertGreaterThan(abs(there - from), 2 * scrollView.bounds.width, language)
            ended = false
            Task { @MainActor in
                await spread.go(to: .start, animated: false)
                ended = true
            }
            wait(30) { ended }
            wait(1) { false }

            ended = false
            var jumped = false
            let watch = scrollView.observe(\.contentOffset) { _, _ in
                MainActor.assumeIsolated {
                    guard !jumped, abs(scrollView.contentOffset.x - from) >= 1 else { return }
                    jumped = true
                    Task { @MainActor in await spread.go(to: middle, animated: false) }
                }
            }
            Task { @MainActor in
                _ = await spread.go(to: language == "he" ? .left : .right, options: .animated)
                ended = true
            }
            wait(30) { ended && jumped }
            // Longer than the turn keeps after its page.
            wait(3) { false }
            watch.invalidate()
            XCTAssertTrue(jumped, language)
            XCTAssertEqual(scrollView.contentOffset.x, there, accuracy: 1, language)
            withExtendedLifetime(navigator) {}
            window?.isHidden = true
        }
    }

    /// A jump made as soon as a turn is asked for, before the page has moved, is newer than the turn too.
    func testAJumpMadeAsATurnIsSentWins() throws {
        for (language, reads) in [("en", ReadiumShared.ReadingProgression.ltr), ("he", .rtl)] {
            delegate.opened = false
            let (navigator, spread) = try open(language: language, reads: reads)
            let scrollView = spread.scrollView
            let middle = PageLocation.locator(Locator(href: AnyURL(string: "chapter0.html")!, mediaType: .xhtml, locations: .init(progression: 0.6)))
            func jump(to location: PageLocation) {
                var ended = false
                Task { @MainActor in
                    await spread.go(to: location, animated: false)
                    ended = true
                }
                wait(30) { ended }
            }
            jump(to: middle)
            wait(1) { false }
            let there = scrollView.contentOffset.x
            // Before the turn has asked where the page is, as it asks, and once its script is on its way.
            for delay in [0, 0.002, 0.005, 0.01, 0.02] {
                jump(to: .start)
                wait(1) { false }
                XCTAssertGreaterThan(abs(there - scrollView.contentOffset.x), 2 * scrollView.bounds.width, language)
                var ended = false
                Task { @MainActor in
                    _ = await spread.go(to: language == "he" ? .left : .right, options: .animated)
                    ended = true
                }
                RunLoop.main.run(until: Date().addingTimeInterval(delay))
                jump(to: middle)
                wait(30) { ended }
                wait(3) { false }
                XCTAssertEqual(scrollView.contentOffset.x, there, accuracy: 1, "\(language), \(delay) s after the turn")
            }
            withExtendedLifetime(navigator) {}
            window?.isHidden = true
        }
    }

    /// Makes the scroll view say a finger is on it, or that a swipe still settles, while `isOn` says so.
    private func pretend(_ name: String, of scrollView: UIScrollView, while isOn: @escaping () -> Bool) throws {
        let kind: AnyClass = try XCTUnwrap(object_getClass(scrollView))
        let pretender: AnyClass = try XCTUnwrap(objc_allocateClassPair(kind, "Pretender\(UUID().uuidString)", 0))
        let answer: @convention(block) (AnyObject) -> Bool = { _ in isOn() }
        XCTAssertTrue(class_addMethod(pretender, NSSelectorFromString(name), imp_implementationWithBlock(answer), "B@:"))
        objc_registerClassPair(pretender)
        object_setClass(scrollView, pretender)
    }

    /// A thumb resting on the page moves nothing: a turn right after a move still counts from where the move went.
    func testAFingerRestingOnThePageLosesNoTurn() throws {
        let (navigator, spread) = try open()
        let scrollView = spread.scrollView
        let width = scrollView.bounds.width
        try pretend("isTracking", of: scrollView) { true }
        try pretend("isDragging", of: scrollView) { true }
        XCTAssertTrue(scrollView.isTracking && scrollView.isDragging)
        for _ in 0 ..< 5 {
            let from = scrollView.contentOffset.x
            var ended = false
            Task { @MainActor in
                _ = await navigator.goForward(options: .none)
                await spread.evaluateScript("window.scrollBy({ left: \(2 * width), behavior: 'instant' });")
                _ = await navigator.goForward(options: .none)
                ended = true
            }
            wait(30) { ended }
            wait(1) { false }
            XCTAssertEqual(scrollView.contentOffset.x, from + 4 * width, accuracy: 1)
        }
    }

    /// A turn made while a swipe settles counts from the page the swipe goes to.
    func testATurnAsASwipeSettlesCountsFromItsPage() throws {
        let (navigator, spread) = try open()
        let scrollView = spread.scrollView
        let width = scrollView.bounds.width
        var settles = true
        try pretend("isDecelerating", of: scrollView) { settles }
        scrollView.contentOffset.x = 0.3 * width
        wait(0.1) { false }
        var ended = false
        Task { @MainActor in
            _ = await navigator.goForward(options: .none)
            ended = true
        }
        wait(0.2) { false }
        scrollView.contentOffset.x = width
        settles = false
        wait(30) { ended }
        wait(1) { false }
        XCTAssertEqual(scrollView.contentOffset.x, 2 * width, accuracy: 1)
    }

    /// A chapter gone back into is kept at its end while its layout grows, until the reader turns.
    func testATurnMadeAsALateLayoutGrowsIsKept() throws {
        for delay in [0.05, 0.1, 0.15, 0.2] {
            delegate.opened = false
            let navigator = try show(paragraphs: 400, 400, at: Locator(href: AnyURL(string: "chapter1.html")!, mediaType: .xhtml))
            wait(120) { delegate.opened && !navigator.isNavigating }
            var back = false
            Task { @MainActor in
                _ = await navigator.goBackward(options: .none)
                back = true
            }
            wait(30) { back }
            let spread = try XCTUnwrap(spreads(in: navigator.view).first { $0.spread.first.link.href == "chapter0.html" })
            let scrollView = spread.scrollView
            wait(10) { scrollView.contentOffset.x > 10 * scrollView.bounds.width }
            XCTAssertGreaterThan(scrollView.contentOffset.x, 10 * scrollView.bounds.width)
            _ = script("""
            for (let i = 0; i < 100; i++) { document.body.append(Object.assign(document.createElement("p"), { textContent: "Late words " + i })); } true
            """, in: spread.webView)
            wait(delay) { false }
            let width = scrollView.bounds.width
            let from = scrollView.contentOffset.x
            var ended = false
            Task { @MainActor in
                _ = await navigator.goBackward(options: .none)
                ended = true
            }
            wait(30) { ended }
            wait(0.5) { false }
            let turnedTo = scrollView.contentOffset.x
            wait(2) { false }
            let end = scrollView.contentSize.width - width
            // One page back from where the turn found it: the old end, or the new one if it had been sent there already.
            XCTAssertTrue(
                [from, end].contains { abs(turnedTo - ($0 - width)) <= 1 },
                "at \(turnedTo), from \(from), the end now at \(end), \(delay) s after the layout grew"
            )
            XCTAssertEqual(scrollView.contentOffset.x, turnedTo, accuracy: 1, "\(delay) s after the layout grew")
            window?.isHidden = true
        }
    }

    /// A jump right after a jump is kept, and the turn after them counts from it.
    func testATurnRightAfterTwoJumpsCountsFromTheSecond() throws {
        for (language, reads) in [("en", ReadiumShared.ReadingProgression.ltr), ("he", .rtl)] {
            delegate.opened = false
            let (navigator, spread) = try open(language: language, reads: reads)
            let scrollView = spread.scrollView
            func place(_ progression: Double) -> PageLocation {
                .locator(Locator(href: AnyURL(string: "chapter0.html")!, mediaType: .xhtml, locations: .init(progression: progression)))
            }
            var ended = false
            Task { @MainActor in
                await spread.go(to: place(0.6), animated: false)
                ended = true
            }
            wait(30) { ended }
            wait(1) { false }
            let second = scrollView.contentOffset.x
            // The fault it guards against shows in most tries, not in all.
            for attempt in 0 ..< 3 {
                ended = false
                Task { @MainActor in
                    await spread.go(to: .start, animated: false)
                    await spread.go(to: place(0.3), animated: false)
                    await spread.go(to: place(0.6), animated: false)
                    _ = await spread.go(to: language == "he" ? .left : .right, options: .none)
                    ended = true
                }
                wait(30) { ended }
                wait(1) { false }
                XCTAssertEqual(scrollView.contentOffset.x, second + (language == "he" ? -1 : 1) * scrollView.bounds.width, accuracy: 1, "\(language), try \(attempt)")
            }
            withExtendedLifetime(navigator) {}
            window?.isHidden = true
        }
    }

    /// A jump waits for the one before it to land. A turn asked for meanwhile counts from where the jump goes.
    func testATurnAskedForWhileAJumpWaitsCountsFromTheJump() throws {
        for (language, reads) in [("en", ReadiumShared.ReadingProgression.ltr), ("he", .rtl)] {
            delegate.opened = false
            let (navigator, spread) = try open(language: language, reads: reads)
            let scrollView = spread.scrollView
            func place(_ progression: Double) -> PageLocation {
                .locator(Locator(href: AnyURL(string: "chapter0.html")!, mediaType: .xhtml, locations: .init(progression: progression)))
            }
            var ended = 0
            Task { @MainActor in
                await spread.go(to: place(0.6), animated: false)
                ended = 1
            }
            wait(30) { ended == 1 }
            wait(1) { false }
            let second = scrollView.contentOffset.x
            for animated in [false, true] {
                ended = 0
                Task { @MainActor in
                    await spread.go(to: place(0.3), animated: false)
                    Task { @MainActor in
                        await spread.go(to: place(0.6), animated: false)
                        ended += 1
                    }
                    Task { @MainActor in
                        _ = await spread.go(to: language == "he" ? .left : .right, options: .init(animated: animated))
                        ended += 1
                    }
                }
                wait(30) { ended == 2 }
                wait(1) { false }
                XCTAssertEqual(scrollView.contentOffset.x, second + (language == "he" ? -1 : 1) * scrollView.bounds.width, accuracy: 1, "\(language), animated: \(animated)")
            }
            withExtendedLifetime(navigator) {}
            window?.isHidden = true
        }
    }

    /// The app covers slides with a view of its own, so the next chapter is in view before it has been put at its start
    /// or end. A turn made right then counts from there.
    func testTwoTurnsInARowAcrossAChapterEdgeAreBothMade() throws {
        for (language, reads) in [("en", ReadiumShared.ReadingProgression.ltr), ("he", .rtl)] {
            for forward in [true, false] {
                delegate.opened = false
                let start = forward ? "chapter0.html" : "chapter1.html"
                let next = forward ? "chapter1.html" : "chapter0.html"
                let navigator = try show(
                    paragraphs: 400, 400,
                    positions: true,
                    at: Locator(href: AnyURL(string: start)!, mediaType: .xhtml, locations: .init(progression: forward ? 1 : 0)),
                    language: language, reads: reads
                )
                navigator.appCoversSlides = true
                wait(120) { delegate.opened && !navigator.isNavigating }
                func isLaidOut(_ spread: EPUBReflowableSpreadView) -> Bool {
                    spread.isSpreadLoaded && spread.scrollView.contentSize.width > 10 * spread.scrollView.bounds.width
                }
                func neighbour() -> EPUBReflowableSpreadView? {
                    spreads(in: navigator.view).first { $0.spread.first.link.href == next }
                }
                wait(60) { neighbour().map(isLaidOut) == true }
                XCTAssertEqual(neighbour().map(isLaidOut), true, "the next chapter isn't loaded, so this proves nothing")
                wait(1) { false }
                XCTAssertEqual(shownSpread(in: navigator.view)?.spread.first.link.href, start)

                var answers: [Bool] = []
                Task { @MainActor in
                    for _ in 0 ..< 2 {
                        await answers.append(forward ? navigator.goForward(options: .none) : navigator.goBackward(options: .none))
                    }
                }
                wait(30) { answers.count == 2 }
                wait(1.5) { false }
                let what = "\(language), \(forward ? "forward" : "back")"
                XCTAssertEqual(answers, [true, true], what)
                let shown = try XCTUnwrap(shownSpread(in: navigator.view))
                XCTAssertEqual(shown.spread.first.link.href, next, what)
                let scrollView = shown.scrollView
                let width = scrollView.bounds.width
                let end = scrollView.contentSize.width - width
                // Pages from the edge the turn came in by.
                let fromLeft = scrollView.contentOffset.x
                let pages = (forward == (language == "en") ? fromLeft : end - fromLeft) / width
                XCTAssertEqual(pages, 1, accuracy: 0.01, what)
                window?.isHidden = true
            }
        }
    }

    /// A script's move asked for before a turn is made before it, even one that waits for the page to land.
    func testATurnAskedForRightAfterAScriptsMoveCountsFromIt() throws {
        for (language, reads) in [("en", ReadiumShared.ReadingProgression.ltr), ("he", .rtl)] {
            delegate.opened = false
            let (navigator, spread) = try open(language: language, reads: reads)
            let scrollView = spread.scrollView
            let width = scrollView.bounds.width
            let onward: CGFloat = language == "he" ? -1 : 1
            let direction: EPUBSpreadView.Direction = language == "he" ? .left : .right
            for afterSwipe in [true, false] {
                let from = scrollView.contentOffset.x
                var ended = 0
                Task { @MainActor in
                    if afterSwipe {
                        scrollView.contentOffset.x = from + onward * width
                    } else {
                        _ = await spread.go(to: direction, options: .none)
                    }
                    Task { @MainActor in
                        await spread.evaluateScript("window.scrollBy({ left: \(onward * 3 * width), behavior: 'instant' });")
                        ended += 1
                    }
                    Task { @MainActor in
                        _ = await spread.go(to: direction, options: .none)
                        ended += 1
                    }
                }
                wait(30) { ended == 2 }
                wait(1) { false }
                XCTAssertEqual(scrollView.contentOffset.x, from + onward * 5 * width, accuracy: 1, "\(language), after a \(afterSwipe ? "swipe" : "turn")")
            }
            withExtendedLifetime(navigator) {}
            window?.isHidden = true
        }
    }

    /// A jump right after a script's move is kept, and the turn after it counts from it.
    func testAJumpRightAfterAScriptsMoveIsKept() throws {
        for (language, reads) in [("en", ReadiumShared.ReadingProgression.ltr), ("he", .rtl)] {
            delegate.opened = false
            let (navigator, spread) = try open(language: language, reads: reads)
            let scrollView = spread.scrollView
            let width = scrollView.bounds.width
            let onward: CGFloat = language == "he" ? -1 : 1
            let middle = PageLocation.locator(Locator(href: AnyURL(string: "chapter0.html")!, mediaType: .xhtml, locations: .init(progression: 0.6)))
            func jump(to location: PageLocation) {
                var ended = false
                Task { @MainActor in
                    await spread.go(to: location, animated: false)
                    ended = true
                }
                wait(30) { ended }
                wait(1) { false }
            }
            jump(to: middle)
            let there = scrollView.contentOffset.x
            for attempt in 0 ..< 3 {
                jump(to: .start)
                var ended = false
                Task { @MainActor in
                    await spread.evaluateScript("window.scrollBy({ left: \(onward * 5 * width), behavior: 'instant' });")
                    await spread.go(to: middle, animated: false)
                    _ = await spread.go(to: language == "he" ? .left : .right, options: .none)
                    ended = true
                }
                wait(30) { ended }
                wait(1) { false }
                XCTAssertEqual(scrollView.contentOffset.x, there + onward * width, accuracy: 1, "\(language), try \(attempt)")
            }
            withExtendedLifetime(navigator) {}
            window?.isHidden = true
        }
    }

    /// None of the moves waits for the one before it: the page makes them in the order they were asked for.
    func testScriptsAndTurnsAskedForRightAfterAJumpCountFromIt() throws {
        for (language, reads) in [("en", ReadiumShared.ReadingProgression.ltr), ("he", .rtl)] {
            delegate.opened = false
            let (navigator, spread) = try open(language: language, reads: reads)
            let scrollView = spread.scrollView
            let width = scrollView.bounds.width
            let onward: CGFloat = language == "he" ? -1 : 1
            let middle = PageLocation.locator(Locator(href: AnyURL(string: "chapter0.html")!, mediaType: .xhtml, locations: .init(progression: 0.6)))
            var ended = 0
            func ask(_ move: @escaping @MainActor () async -> Void) {
                Task { @MainActor in
                    await move()
                    ended += 1
                }
            }
            func finish(_ asked: Int) {
                wait(30) { ended == asked }
                ended = 0
                // More than a second: the next jump isn't one right after another.
                wait(1.5) { false }
            }
            func jump(to location: PageLocation) {
                ask { await spread.go(to: location, animated: false) }
            }
            func scrollByScript() {
                ask { await spread.evaluateScript("window.scrollBy({ left: \(onward * 3 * width), behavior: 'instant' });") }
            }
            jump(to: middle)
            finish(1)
            let there = scrollView.contentOffset.x
            for (name, turns, afterAnother) in [("at rest", false, false), ("after another jump", false, true), ("with a turn", true, false)] {
                jump(to: .start)
                if !afterAnother { finish(1) }
                jump(to: middle)
                if turns {
                    ask { _ = await spread.go(to: language == "he" ? .left : .right, options: .none) }
                }
                scrollByScript()
                finish(afterAnother || turns ? 3 : 2)
                XCTAssertEqual(scrollView.contentOffset.x, there + onward * (turns ? 4 : 3) * width, accuracy: 1, "\(language), \(name)")
            }
            withExtendedLifetime(navigator) {}
            window?.isHidden = true
        }
    }

    /// A book opened partway is put there once its page answers. A turn made before that counts from there, however long
    /// the page is busy.
    func testATurnInABookStillGoingToItsPlaceCountsFromThere() throws {
        let place = Locator(href: AnyURL(string: "chapter0.html")!, mediaType: .xhtml, locations: .init(progression: 0.6))
        let quiet = try show(paragraphs: 400, at: place)
        wait(120) { delegate.opened && !quiet.isNavigating }
        wait(1) { false }
        let there = try XCTUnwrap(spread(in: quiet.view)).scrollView.contentOffset.x
        window?.isHidden = true

        delegate.opened = false
        let navigator = try show(paragraphs: 400, at: place)
        wait(120) { self.spread(in: navigator.view)?.isSpreadLoaded == true }
        let spread = try XCTUnwrap(spread(in: navigator.view))
        let scrollView = spread.scrollView
        let width = scrollView.bounds.width
        XCTAssertGreaterThan(there, 5 * width)
        XCTAssertLessThan(scrollView.contentOffset.x, there - 1, "already at its place, so this proves nothing")
        spread.webView.evaluateJavaScript("for (const end = Date.now() + 3000; Date.now() < end;) {} true")
        var turned: Bool?
        Task { @MainActor in turned = await spread.go(to: .right, options: .none) }
        wait(30) { turned != nil }
        wait(1) { false }
        XCTAssertEqual(turned, true)
        XCTAssertEqual(scrollView.contentOffset.x, there + width, accuracy: 1)
    }

    /// A key held down asks for turns faster than they end: each one taken turns one page.
    func testEveryTurnTakenWhileAKeyIsHeldTurnsAPage() throws {
        let (navigator, spread) = try open()
        let scrollView = spread.scrollView
        var asked = 0
        var taken = 0
        var ended = 0
        while asked < 15 {
            asked += 1
            Task { @MainActor in
                if await navigator.goForward(options: .none) { taken += 1 }
                ended += 1
            }
            wait(0.035) { false }
        }
        wait(30) { ended == asked }
        wait(1) { false }
        // How many are taken depends on the machine.
        XCTAssertGreaterThan(taken, 0)
        XCTAssertEqual(scrollView.contentOffset.x, CGFloat(taken) * scrollView.bounds.width, accuracy: 1)
    }

    /// Hebrew is laid out right to left; Japanese across the page reads right to left but is laid out left to right.
    func testTurnsGoOnAndBackWhicheverWayTheBookReads() throws {
        for language in ["he", "ja"] {
            delegate.opened = false
            let (navigator, spread) = try open(language: language, reads: .rtl)
            let scrollView = spread.scrollView
            let width = scrollView.bounds.width
            // From the middle, so there are pages both ways.
            let start = scrollView.contentOffset.x
            _ = script("window.scrollBy({ left: \(language == "he" ? -10 * width : 10 * width), behavior: 'instant' }); true", in: spread.webView)
            wait(30) { abs(scrollView.contentOffset.x - start) > 9 * width }
            XCTAssertEqual(abs(scrollView.contentOffset.x - start), 10 * width, accuracy: 1, language)
            wait(1) { false }
            for (direction, animated) in [(EPUBSpreadView.Direction.left, true), (.right, true), (.left, false), (.right, false)] {
                let from = scrollView.contentOffset.x
                var turned: Bool?
                Task { @MainActor in turned = await spread.go(to: direction, options: NavigatorGoOptions(animated: animated)) }
                wait(30) { turned != nil }
                wait(1) { false }
                XCTAssertEqual(turned, true, language)
                XCTAssertEqual(scrollView.contentOffset.x, from + (direction == .left ? -width : width), accuracy: 1, "\(language) \(direction) animated \(animated)")
            }
            withExtendedLifetime(navigator) {}
            window?.isHidden = true
        }
    }

    /// Taken away while the turn's script runs, the turn is over: nothing will move that page again.
    func testATurnOnAClearedPageEndsAtOnce() throws {
        let (navigator, spread) = try open()
        var ended = false
        let began = Date()
        Task { @MainActor in
            _ = await spread.go(to: .right, options: .animated)
            ended = true
        }
        // The script has been sent, and its answer can't come before the main thread is free.
        RunLoop.main.run(until: Date())
        spread.clear()
        wait(30) { ended }
        XCTAssertTrue(ended)
        XCTAssertLessThan(Date().timeIntervalSince(began), 2, "the turn waited for a page that was gone")
        withExtendedLifetime(navigator) {}
    }

    /// The reader can go on past a chapter that never loads.
    func testATurnPastAChapterStillLoadingDoesNotWaitForIt() throws {
        EPUBNavigatorViewController.losesSpreadLoadMessages = { _, _ in true }
        defer { EPUBNavigatorViewController.losesSpreadLoadMessages = nil }
        let navigator = try show(paragraphs: 1)
        wait(120) { self.spread(in: navigator.view) != nil }
        let spread = try XCTUnwrap(spread(in: navigator.view), "no chapter on screen")
        wait(3) { false }
        XCTAssertFalse(spread.isSpreadLoaded)

        var turned: Bool?
        Task { @MainActor in turned = await spread.go(to: .right, options: .animated) }
        wait(10) { turned != nil }
        XCTAssertEqual(turned, false, "the turn waited for the chapter to load")
    }

    /// A chapter whose load failed can have a scroll view many screens wide, its own or the page's before it in that web
    /// view. The turn waited for its script for good, and the navigator took no turn after it (anyhoo#1663).
    func testATurnLeavesAChapterWhoseLoadFailed() throws {
        for forward in [true, false] {
            delegate.opened = false
            let navigator = try show(paragraphs: 1, 400, 1)
            // The navigator of the pass before can still report its place to the same delegate, and the scroll view of a
            // chapter just loaded can still be wider than its one page.
            wait(120) {
                guard delegate.opened, !navigator.isNavigating, let first = shownSpread(in: navigator.view) else { return false }
                return first.isSpreadLoaded && first.scrollView.contentSize.width == first.scrollView.bounds.width
            }
            XCTAssertEqual(shownSpread(in: navigator.view)?.spread.first.link.href, "chapter0.html")
            EPUBNavigatorViewController.losesSpreadLoadMessages = { _, _ in true }
            defer { EPUBNavigatorViewController.losesSpreadLoadMessages = nil }
            XCTAssertEqual(turn(navigator, forward: true), true)

            let failed = try XCTUnwrap(shownSpread(in: navigator.view), "no chapter on screen")
            XCTAssertEqual(failed.spread.first.link.href, "chapter1.html")
            let width = failed.scrollView.bounds.width
            wait(120) { failed.scrollView.contentSize.width > 20 * width }
            XCTAssertGreaterThan(failed.scrollView.contentSize.width, 20 * width, "the chapter has too few pages, so this proves nothing")
            // Off its first page, so there are pages both ways.
            failed.scrollView.setContentOffset(CGPoint(x: 2 * width, y: 0), animated: false)
            XCTAssertFalse(failed.isSpreadLoaded)
            try failed.webView(failed.webView, didFailProvisionalNavigation: XCTUnwrap(failed.ownLoad), withError: URLError(.cancelled))

            XCTAssertEqual(turn(navigator, forward: forward), true, "the turn waited for a chapter whose load failed")
            XCTAssertFalse(navigator.isNavigating)
            XCTAssertEqual(shownSpread(in: navigator.view)?.spread.first.link.href, forward ? "chapter2.html" : "chapter0.html")
            window?.isHidden = true
        }
    }

    /// What the turn answered, nil if it hadn't in 10 s.
    private func turn(_ navigator: EPUBNavigatorViewController, forward: Bool) -> Bool? {
        var turned: Bool?
        Task { @MainActor in
            turned = forward ? await navigator.goForward(options: .animated) : await navigator.goBackward(options: .animated)
        }
        wait(10) { turned != nil }
        return turned
    }

    /// The spread in the middle of the navigator, whichever are loaded beside it.
    private func shownSpread(in view: UIView) -> EPUBReflowableSpreadView? {
        let middle = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
        func find(_ under: UIView) -> EPUBReflowableSpreadView? {
            if let spread = under as? EPUBReflowableSpreadView {
                return spread.convert(spread.bounds, to: view).contains(middle) ? spread : nil
            }
            return under.subviews.lazy.compactMap(find).first
        }
        return find(view)
    }

    func testATurnFromBetweenTwoPagesLandsOnAWholeOne() throws {
        let (navigator, spread) = try open()
        let scrollView = spread.scrollView
        let width = scrollView.bounds.width
        for animated in [false, true] {
            let from = 1.06 * width
            scrollView.setContentOffset(CGPoint(x: from, y: 0), animated: false)
            wait(30) { ((script("window.scrollX", in: spread.webView) as? NSNumber)?.doubleValue).map { abs($0 - from) < 1 } == true }
            var ended = false
            Task { @MainActor in
                _ = await navigator.goForward(options: NavigatorGoOptions(animated: animated))
                ended = true
            }
            wait(30) { ended }
            wait(1) { false }
            XCTAssertEqual(scrollView.contentOffset.x, 2 * width, accuracy: 1, animated ? "animated" : "not animated")
        }
    }
}

final class TurnTargetTests: XCTestCase {
    private func x(_ from: CGFloat, toTheRight: Bool, contentWidth: CGFloat = 1000, rtl: Bool = false) -> CGFloat? {
        TurnTarget(from: from, toTheRight: toTheRight, contentWidth: contentWidth, width: 100, rtl: rtl)?.x
    }

    func testATurnGoesToTheNextWholePage() {
        XCTAssertEqual(x(300, toTheRight: true), 400)
        XCTAssertEqual(x(300, toTheRight: false), 200)
        XCTAssertEqual(x(306, toTheRight: true), 400)
        XCTAssertEqual(x(294, toTheRight: false), 200)
    }

    func testNoTurnLeavesTheChapter() {
        XCTAssertNil(x(0, toTheRight: false))
        XCTAssertNil(x(900, toTheRight: true))
        XCTAssertNil(x(0, toTheRight: true, rtl: true))
        XCTAssertNil(x(-900, toTheRight: false, rtl: true))
        XCTAssertNil(x(0, toTheRight: true, contentWidth: 100))
    }

    /// The scroll view goes no further than its end, and the page before a narrow last screen is a whole one.
    func testALastScreenNarrowerThanAPageIsAPage() {
        XCTAssertEqual(x(800, toTheRight: true, contentWidth: 930), 830)
        XCTAssertNil(x(830, toTheRight: true, contentWidth: 930))
        XCTAssertEqual(x(830, toTheRight: false, contentWidth: 930), 800)
    }

    /// Right to left, pages are counted from the right edge.
    func testRightToLeftKeepsToThePagesFromTheRight() {
        XCTAssertEqual(x(0, toTheRight: false, contentWidth: 980, rtl: true), 780)
        XCTAssertEqual(x(-100, toTheRight: true, contentWidth: 980, rtl: true), 880)
        XCTAssertEqual(x(-800, toTheRight: false, contentWidth: 980, rtl: true), 0)
        XCTAssertEqual(TurnTarget(from: 0, toTheRight: false, contentWidth: 980, width: 100, rtl: true)?.scriptX, -100)
    }
}
