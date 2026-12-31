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

/// Holds a chapter back until it is open.
@MainActor
private final class Gate {
    var isOpen: Bool
    /// Whether what it holds back is missing once it opens.
    var isMissing = false
    init(isOpen: Bool) { self.isOpen = isOpen }
    func open() { isOpen = true }
}

/// A file read afresh each time it is served: `DataResource` keeps what it read first.
private struct FreshResource: Resource {
    let sourceURL: AbsoluteURL? = nil
    let makeData: () async throws -> Data

    func estimatedLength() async -> ReadResult<UInt64?> {
        .success(nil)
    }

    func properties() async -> ReadResult<ResourceProperties> {
        .success(ResourceProperties())
    }

    func stream(range: Range<UInt64>?, consume: @escaping (Data) -> Void) async -> ReadResult<Void> {
        do {
            let data = try await makeData()
            if let range = range?.clamped(to: 0 ..< UInt64(data.count)) {
                consume(data.subdata(in: Int(range.lowerBound) ..< Int(range.upperBound)))
            } else {
                consume(data)
            }
            return .success(())
        } catch {
            return .failure(.decoding(error))
        }
    }
}

/// A chapter says it has loaded a moment before its load moves to the place it was opened at. A jump made in between
/// went first, and the load's move then took the reader back to the earlier place (anyhoo#1608).
///
/// An XCTest case, as the other tests that wait on WebKit are (`WarmWebViewPageTests`).
@MainActor
final class JumpDuringLoadTests: XCTestCase {
    private var window: UIWindow?

    override func setUp() {
        super.setUp()
        WebKitWarmth.warm()
    }

    override func tearDown() {
        EPUBNavigatorViewController.reportsMoveAfterLoad = nil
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

    private func spreads(in view: UIView) -> [EPUBReflowableSpreadView] {
        (view as? EPUBReflowableSpreadView).map { [$0] } ?? view.subviews.flatMap { spreads(in: $0) }
    }

    private func spread(in view: UIView) -> EPUBReflowableSpreadView? {
        spreads(in: view).first
    }

    private func place(_ progression: Double, in chapter: Int = 0) -> Locator {
        Locator(href: AnyURL(string: "chapter\(chapter).html")!, mediaType: .xhtml, locations: .init(progression: progression))
    }

    private func anchor(_ id: String) -> Locator {
        Locator(href: AnyURL(string: "chapter0.html")!, mediaType: .xhtml, locations: .init(fragments: [id]))
    }

    private func words(_ text: String) -> Locator {
        Locator(href: AnyURL(string: "chapter0.html")!, mediaType: .xhtml, text: .init(highlight: text))
    }

    /// Opens a book of long chapters, whose paragraphs have the ids `p0` to `p399`, and a page to embed, `frame.html`.
    /// `serves` is awaited before a chapter is served, which fails if it throws. With `held`, a chapter reloaded by `reloadHeld` is read in to `p200`
    /// and stops there until the gate opens. `isHeldAtOnce`: so is the chapter as it is opened.
    private func open(
        at location: Locator,
        scroll: Bool = false,
        chapters: Int = 1,
        held: Gate? = nil,
        isHeldAtOnce: Bool = false,
        isFixed: Bool = false,
        serves: @escaping (AnyURL) async throws -> Void = { _ in }
    ) throws -> EPUBNavigatorViewController {
        // A script is waited for where it stands. The base makes the reloaded page's another file, so none is cached.
        let hold = """
        <script>if (window.name === "again") {
          const base = document.querySelector("base") || document.head.appendChild(document.createElement("base"));
          base.href = "again/";
        }</script><script src="held.js"></script>
        """
        let text = (0 ..< 400).map { (held != nil && $0 == 201 ? hold : "") + "<p id=\"p\($0)\">Paragraph number \($0). of a chapter long enough to jump in.</p>" }.joined()
        let page = "<!DOCTYPE html><html xmlns=\"http://www.w3.org/1999/xhtml\"><head><title>Chapter</title></head><body>\(text)</body></html>"
        let urls = (0 ..< chapters).map { AnyURL(string: "chapter\($0).html")! }
        let frame = SingleResourceContainer(
            resource: DataResource(string: "<!DOCTYPE html><html xmlns=\"http://www.w3.org/1999/xhtml\"><head><title>Frame</title></head><body><p>Embedded</p></body></html>"),
            at: AnyURL(string: "frame.html")!
        )
        let scripts = ["held.js", "again/held.js"].map { path in
            SingleResourceContainer(resource: DataResource {
                while isHeldAtOnce || path != "held.js", await held?.isOpen == false { try? await Task.sleep(nanoseconds: 10_000_000) }
                return .success(Data("true;".utf8))
            }, at: AnyURL(string: path)!)
        }
        let publication = Publication(
            manifest: Manifest(
                metadata: Metadata(title: "Book", layout: isFixed ? .fixed : nil),
                readingOrder: urls.map { Link(href: $0.string, mediaType: .xhtml) },
                resources: [Link(href: "frame.html", mediaType: .xhtml)]
                    + ["held.js", "again/held.js"].map { Link(href: $0, mediaType: .javascript) }
            ),
            container: CompositeContainer(urls.map { url in
                SingleResourceContainer(resource: FreshResource {
                    try await serves(url)
                    return Data(page.utf8)
                }, at: url)
            } + [frame] + scripts)
        )
        return try EPUBNavigatorViewController(
            publication: publication,
            initialLocation: location,
            config: .init(preferences: EPUBPreferences(scroll: scroll, verticalText: false))
        )
    }

    private func show(_ navigator: EPUBNavigatorViewController) {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 400, height: 600))
        window.rootViewController = navigator
        window.isHidden = false
        self.window = window
    }

    /// Opens a chapter at 0.2, or `opening`, makes `jumps` as it says it has loaded, and answers once all are over. They
    /// go to the chapter's view: the navigator refuses a jump made during another.
    private func jump(_ jumps: [Locator], from opening: Double = 0.2) throws -> EPUBNavigatorViewController {
        let navigator = try open(at: place(opening))
        var jumped = false, over = 0, shown = false
        navigator.spreadLoadChanged = { [weak navigator] _, event in
            if event == .shown { shown = true }
            guard event == .loaded, !jumped, let navigator, let chapter = self.spread(in: navigator.view) else { return }
            jumped = true
            for jump in jumps {
                Task { @MainActor in
                    await chapter.go(to: .locator(jump), animated: false)
                    over += 1
                }
            }
        }
        show(navigator)
        wait(120) { over == jumps.count && shown }
        XCTAssertEqual(over, jumps.count, "a jump never returned")
        XCTAssertTrue(shown, "the chapter never showed")
        wait(1) { false }
        return navigator
    }

    private func assertPage(
        of progression: Double,
        in navigator: EPUBNavigatorViewController,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        let scrollView = try XCTUnwrap(spread(in: navigator.view), "no chapter on screen", file: file, line: line).scrollView
        let width = scrollView.bounds.width, target = progression * scrollView.contentSize.width
        XCTAssertGreaterThan(scrollView.contentSize.width, 20 * width, "the chapter has too few pages", file: file, line: line)
        XCTAssertLessThan(abs(scrollView.contentOffset.x - target), width + 1,
                          "at \(scrollView.contentOffset.x) of \(scrollView.contentSize.width) pt, not on the page of \(progression)",
                          file: file, line: line)
    }

    func testAJumpAsAChapterLoadsIsWhereItEnds() throws {
        try assertPage(of: 0.8, in: jump([place(0.8)]))
    }

    func testTheLastOfTwoJumpsAsAChapterLoadsIsWhereItEnds() throws {
        try assertPage(of: 0.5, in: jump([place(0.8), place(0.5)]))
    }

    func testAJumpToAHeadingAsAChapterLoadsIsWhereItEnds() throws {
        try assertPage(of: 0.8, in: jump([anchor("p320")]))
    }

    func testAJumpToWordsAsAChapterLoadsIsWhereItEnds() throws {
        try assertPage(of: 0.8, in: jump([words("Paragraph number 320.")]))
    }

    func testAJumpToAMissingHeadingAsAChapterLoadsKeepsThePlace() throws {
        try assertPage(of: 0.6, in: jump([anchor("missing")], from: 0.6))
    }

    func testAJumpToMissingWordsAsAChapterLoadsKeepsThePlace() throws {
        try assertPage(of: 0.6, in: jump([words("no such words")], from: 0.6))
    }

    func testAMissingHeadingAfterAJumpAsAChapterLoadsKeepsTheJump() throws {
        try assertPage(of: 0.8, in: jump([place(0.8), anchor("missing")]))
    }

    func testAHeadingIsNotTheStart() {
        XCTAssertFalse(PageLocation.locator(anchor("p320")).isStart)
        XCTAssertFalse(PageLocation.locator(words("Paragraph")).isStart)
        XCTAssertTrue(PageLocation.locator(place(0)).isStart)
    }

    /// The scripts run in a chapter's embedded frames too, and one that loaded late said the chapter had.
    func testAFrameThatLoadsAfterAJumpLeavesThePage() throws {
        let navigator = try jump([])
        var went = false, loads = 0, told: Bool?
        navigator.spreadLoadChanged = { _, event in if event == .loaded { loads += 1 } }
        Task { @MainActor in
            _ = await navigator.go(to: place(0.8), options: .none)
            _ = await navigator.evaluateJavaScript("""
            (function () {
              const frame = document.createElement("iframe");
              frame.style.cssText = "position: fixed; width: 100px; height: 100px; left: 0; top: 0;";
              // What its script does in its first animation frame, which WebKit doesn't run here.
              frame.onload = () => {
                frame.contentWindow.webkit.messageHandlers.spreadLoaded.postMessage({});
                window.embeddedLoaded = true;
              };
              frame.src = "frame.html";
              document.body.appendChild(frame);
              return true;
            })();
            """)
            went = true
        }
        wait(30) { went }
        XCTAssertTrue(went, "the jump never returned")
        wait(3) { false }
        Task { @MainActor in
            let seen = await navigator.evaluateJavaScript("window.embeddedLoaded === true")
            told = (try? seen.get()) as? Bool ?? false
        }
        wait(10) { told != nil }
        XCTAssertEqual(told, true, "the frame never loaded")
        XCTAssertEqual(loads, 0, "the frame's load was taken for the chapter's")
        try assertPage(of: 0.8, in: navigator)
    }

    func testProbeEdge() throws {
        for delay in [0, 0.3, 0.6, 1.5] {
            for edge in [PageLocation.start, .end] {
                let navigator = try open(at: place(0.2), scroll: true)
                var shown = false, went = false
                navigator.spreadLoadChanged = { _, event in if event == .shown { shown = true } }
                show(navigator)
                wait(120) { shown && !navigator.isNavigating }
                let chapter = try XCTUnwrap(spread(in: navigator.view), "no chapter on screen")
                let began = Date()
                let seen = chapter.scrollView.observe(\.contentOffset) { view, _ in
                    print("RACE   \(Int(Date().timeIntervalSince(began) * 1000)) ms native at \(view.contentOffset.y)")
                }
                Task { @MainActor in
                    await chapter.go(to: .locator(place(0.6)), animated: false)
                    print("RACE   \(Int(Date().timeIntervalSince(began) * 1000)) ms first over")
                    chapter.webView.evaluateJavaScript("for (const end = Date.now() + 4000; Date.now() < end;) {}", completionHandler: nil)
                    if delay > 0 { try? await Task.sleep(nanoseconds: UInt64(delay * 1e9)) }
                    await chapter.go(to: edge, animated: false)
                    print("RACE   \(Int(Date().timeIntervalSince(began) * 1000)) ms edge over")
                    went = true
                }
                wait(30) { went }
                wait(6) { false }
                seen.invalidate()
                let bottom = chapter.scrollView.contentSize.height - chapter.scrollView.bounds.height, y = chapter.scrollView.contentOffset.y
                let good = edge == .end ? y > bottom - 1 : y < 1
                print("RACE edge \(edge) after \(delay) s: \(good ? "kept" : "UNDONE") at \(y) of \(bottom)")
            }
        }
    }

    func testProbePairs() throws {
        let navigator = try jump([])
        let chapter = try XCTUnwrap(spread(in: navigator.view))
        var bad = 0
        let pairs: [(PageLocation, PageLocation, Double)] = [
            (.locator(place(0.2)), .locator(place(0.8)), 0.8), (.locator(place(0.8)), .locator(place(0.2)), 0.2),
            (.end, .start, 0), (.locator(place(0.3)), .locator(place(0.6)), 0.6),
        ]
        for i in 0 ..< 120 {
            let (first, second, at) = pairs[i % 4]
            var over = 0
            Task { @MainActor in await chapter.go(to: first, animated: false); over += 1 }
            Task { @MainActor in await chapter.go(to: second, animated: false); over += 1 }
            wait(20) { over == 2 }
            wait(1.2) { false }
            let s = chapter.scrollView
            if abs(s.contentOffset.x - at * s.contentSize.width) > s.bounds.width + 1 {
                bad += 1
                print("RACE pair \(i) ended at \(s.contentOffset.x) of \(s.contentSize.width), not \(at)")
            }
        }
        print("RACE pairs undone: \(bad) of 120")
    }

    /// The scroll view hears late of a scroll the page's script made, and tells the page that place, undoing a jump made
    /// in between. Here the page tells itself, two frames after the first jump.
    func testAJumpRightAfterAnotherIsNotUndoneByALateReportOfTheFirst() throws {
        let navigator = try jump([])
        let chapter = try XCTUnwrap(spread(in: navigator.view), "no chapter on screen")
        var over = 0
        Task { @MainActor in
            _ = await navigator.evaluateJavaScript("""
            (function () {
              const root = document.scrollingElement, scrollTo = root.scrollTo;
              root.scrollTo = function (options) {
                root.scrollTo = scrollTo;
                scrollTo.call(root, options);
                const x = window.scrollX;
                requestAnimationFrame(() => requestAnimationFrame(() => {
                  window.lateReport = x;
                  window.scrollTo({ left: x, behavior: "instant" });
                }));
              };
              return true;
            })();
            """)
            for jump in [0.8, 0.4] {
                Task { @MainActor in
                    await chapter.go(to: .locator(place(jump)), animated: false)
                    over += 1
                }
            }
        }
        wait(30) { over == 2 }
        XCTAssertEqual(over, 2, "a jump never returned")
        wait(1) { false }
        var reported: Double?
        Task { @MainActor in
            let seen = await navigator.evaluateJavaScript("window.lateReport || 0")
            reported = (try? seen.get()) as? Double ?? 0
        }
        wait(10) { reported != nil }
        XCTAssertGreaterThan(reported ?? 0, 0, "the first jump was never reported late")
        try assertPage(of: 0.4, in: navigator)
    }

    /// In scroll mode a move to the start sets the scroll view itself, beside the page's script. Made as the load's move
    /// was on its way, it went first.
    func testAJumpToTheStartAsTheLoadMovesIsWhereItEndsInScrollMode() throws {
        let navigator = try open(at: place(0.6), scroll: true)
        show(navigator)
        try jumpToTheStart(of: navigator, asTheLoadMovesTo: "chapter0.html @0.6")
        wait(1) { false }
        let scrollView = try XCTUnwrap(spread(in: navigator.view), "no chapter on screen").scrollView
        XCTAssertGreaterThan(scrollView.contentSize.height, 10 * scrollView.bounds.height, "the chapter is too short")
        XCTAssertLessThan(scrollView.contentOffset.y, 1, "not at the chapter's start")
    }

    /// A load that goes to the chapter's end keeps the page there while it is laid out, unless he has moved on.
    func testAJumpToTheStartAsTheLoadMovesToTheEndIsWhereItEnds() throws {
        let gate = Gate(isOpen: false)
        let navigator = try open(at: place(0, in: 1), chapters: 2) { url in
            guard url.string == "chapter0.html" else { return }
            while await !gate.isOpen { try? await Task.sleep(nanoseconds: 10_000_000) }
        }
        show(navigator)
        wait(120) { navigator.spreadLoads.contains(where: \.isLoaded) && !navigator.isNavigating }
        wait(1) { false }
        // The turn asks for the end before the chapter is there. Asked for after the jump, the end would win.
        Task { @MainActor in
            await navigator.goBackward(options: .none)
        }
        wait(60) { self.spreads(in: navigator.view).contains { $0.isInView && $0.spread.first.link.href == "chapter0.html" } }
        wait(0.5) { false }
        gate.isOpen = true
        try jumpToTheStart(of: navigator, asTheLoadMovesTo: "end")
        wait(EPUBReflowableSpreadView.endHoldLimit + 1) { false }
        XCTAssertEqual(navigator.currentLocation?.href.string, "chapter0.html")
        XCTAssertLessThan(navigator.currentLocation?.locations.progression ?? 1, 0.05, "not at the chapter's start")
    }

    /// A jump to the start in scroll mode waits for the page's script to have scrolled, but not for a page too busy to
    /// say. The script's scroll doesn't undo it later either.
    func testAJumpToAnEdgeInScrollModeDoesNotWaitForABusyPage() throws {
        let watch = StallWatch()
        defer { watch.isOver = true }
        for edge in [PageLocation.start, .end] {
            let navigator = try open(at: place(0.2), scroll: true)
            var shown = false, went: TimeInterval?
            navigator.spreadLoadChanged = { _, event in if event == .shown { shown = true } }
            show(navigator)
            wait(120) { shown && !navigator.isNavigating }
            let chapter = try XCTUnwrap(spread(in: navigator.view), "no chapter on screen")
            Task { @MainActor in
                await chapter.go(to: .locator(place(0.6)), animated: false)
                chapter.webView.evaluateJavaScript("for (const end = Date.now() + 4000; Date.now() < end;) {}", completionHandler: nil)
                let started = Date()
                await chapter.go(to: edge, animated: false)
                went = Date().timeIntervalSince(started)
            }
            wait(30) { went != nil }
            XCTAssertLessThan(try XCTUnwrap(went, "the jump never returned"), 2, "the jump waited for the page")
            wait(6) { false }
            let scrollView = chapter.scrollView
            let bottom = scrollView.contentSize.height - scrollView.bounds.height
            XCTAssertGreaterThan(bottom, 10 * scrollView.bounds.height, "the chapter is too short")
            if case .end = edge {
                XCTAssertGreaterThan(scrollView.contentOffset.y, bottom - 1, "not at the chapter's end")
            } else {
                XCTAssertLessThan(scrollView.contentOffset.y, 1, "not at the chapter's start")
            }
        }
    }

    /// The chapter before is loaded beside the page at its end. Come to by a link to a heading it doesn't have, it shows
    /// its start.
    func testABrokenLinkIntoTheChapterBeforeShowsItsStart() throws {
        for isLoaded in [false, true] {
            let gate = Gate(isOpen: isLoaded)
            let navigator = try open(at: place(0, in: 1), chapters: 2) { url in
                guard url.string == "chapter0.html" else { return }
                while await !gate.isOpen { try? await Task.sleep(nanoseconds: 10_000_000) }
            }
            show(navigator)
            func before() -> EPUBReflowableSpreadView? {
                spreads(in: navigator.view).first { $0.spread.first.link.href == "chapter0.html" }
            }
            wait(120) { !navigator.isNavigating && before() != nil && (!isLoaded || before()?.isSpreadLoaded == true) }
            wait(1) { false }
            XCTAssertEqual(try XCTUnwrap(before(), "the chapter before isn't there").isSpreadLoaded, isLoaded)
            var went = false
            Task { @MainActor in
                let isTaken = await navigator.go(to: anchor("missing"), options: .none)
                XCTAssertTrue(isTaken, "the navigator refused the jump")
                went = true
            }
            wait(0.5) { false }
            gate.isOpen = true
            wait(60) { went && before()?.isSpreadLoaded == true }
            XCTAssertTrue(went, "the jump never returned")
            wait(2) { false }
            XCTAssertEqual(navigator.currentLocation?.href.string, "chapter0.html")
            let scrollView = try XCTUnwrap(before()).scrollView
            XCTAssertGreaterThan(scrollView.contentSize.width, 20 * scrollView.bounds.width)
            XCTAssertLessThan(scrollView.contentOffset.x, 1, "not at the chapter's start, loaded first: \(isLoaded)")
        }
    }

    /// A chapter's own script can reload it, before a jump has been answered, after, or before the new document is in.
    func testAJumpAsAChapterReloadsIsWhereItEnds() throws {
        let navigator = try open(at: place(0.2))
        var loads = 0, shown = 0
        navigator.spreadLoadChanged = { _, event in
            if event == .loaded { loads += 1 }
            if event == .shown { shown += 1 }
        }
        show(navigator)
        wait(120) { shown == 1 }
        let chapter = try XCTUnwrap(spread(in: navigator.view), "no chapter on screen")
        let jumps: [(PageLocation, Double)] = [(.locator(anchor("p320")), 0.8), (.locator(words("Paragraph number 320.")), 0.8), (.locator(anchor("missing")), 0.2)]
        for (jump, expected) in jumps {
            for delay in [0, 10, 30, 60, 100, 200] as [UInt64] {
                let before = shown
                var went = false
                Task { @MainActor in
                    await chapter.go(to: .locator(place(0.2)), animated: false)
                    chapter.webView.evaluateJavaScript("location.reload(); true", completionHandler: nil)
                    if delay > 0 { try? await Task.sleep(nanoseconds: delay * 1_000_000) }
                    await chapter.go(to: jump, animated: false)
                    went = true
                }
                wait(30) { went && shown > before }
                XCTAssertTrue(went, "the jump \(delay) ms after the reload never returned")
                XCTAssertGreaterThan(shown, before, "the chapter didn't load again")
                wait(0.5) { false }
                try assertPage(of: expected, in: navigator)
            }
        }
        XCTAssertGreaterThan(loads, jumps.count * 6, "the chapter didn't load again each time")
    }

    /// A load that another overtakes doesn't show the chapter before it is where it goes.
    func testAChapterThatLoadsAgainShowsAtItsPlace() throws {
        let navigator = try open(at: place(0.6))
        var loads = 0, shownAt: CGFloat?
        navigator.spreadLoadChanged = { [weak navigator] load, event in
            if event == .shown, shownAt == nil { shownAt = load.webView.scrollView.contentOffset.x }
            guard event == .loaded, navigator != nil else { return }
            loads += 1
            if loads == 1 {
                load.webView.evaluateJavaScript("webkit.messageHandlers.spreadLoaded.postMessage({}); true", completionHandler: nil)
            }
        }
        show(navigator)
        wait(120) { loads == 2 && shownAt != nil }
        XCTAssertEqual(loads, 2, "the chapter didn't load again")
        XCTAssertGreaterThan(try XCTUnwrap(shownAt, "the chapter never showed"), 1000, "shown before it had moved")
        wait(1) { false }
        try assertPage(of: 0.6, in: navigator)
    }

    /// What the page's script answers.
    private func ask(_ script: String, _ chapter: EPUBReflowableSpreadView) -> Any? {
        var answer: Any?, isAnswered = false
        chapter.webView.evaluateJavaScript(script) { result, _ in
            answer = result
            isAnswered = true
        }
        wait(10) { isAnswered }
        return answer
    }

    private func isOnPage(_ id: String, _ chapter: EPUBReflowableSpreadView) -> Bool {
        ask("(() => { const e = document.getElementById('\(id)'); if (!e) return false; const x = e.getBoundingClientRect().left; return x >= 0 && x < window.innerWidth; })()", chapter) as? Bool == true
    }

    /// Opens a chapter at `progression`, then reloads it: it is read in to `p200` once this returns.
    private func reloadHeld(
        from progression: Double,
        scroll: Bool = false,
        by gate: Gate,
        serves: @escaping (AnyURL) async throws -> Void = { _ in }
    ) throws -> (EPUBNavigatorViewController, EPUBReflowableSpreadView) {
        let navigator = try open(at: place(progression), scroll: scroll, held: gate, serves: serves)
        var isShown = false
        navigator.spreadLoadChanged = { _, event in if event == .shown { isShown = true } }
        show(navigator)
        wait(120) { isShown && !navigator.isNavigating }
        let chapter = try XCTUnwrap(spread(in: navigator.view), "no chapter on screen")
        XCTAssertEqual(ask("document.getElementById('p320') !== null", chapter) as? Bool, true)
        chapter.webView.evaluateJavaScript("window.name = 'again'; location.reload(); true", completionHandler: nil)
        waitUntilPartlyRead(chapter)
        return (navigator, chapter)
    }

    private func waitUntilPartlyRead(_ chapter: EPUBReflowableSpreadView) {
        let end = Date().addingTimeInterval(30)
        while Date() < end, ask("document.getElementById('p200') !== null && document.getElementById('p320') === null", chapter) as? Bool != true {
            wait(0.02) { false }
        }
        XCTAssertLessThan(Date(), end, "the chapter isn't partly read in")
    }

    /// The page says it has loaded and that another load began, and both are heard one right after the other.
    private func sayLoadedThenLoading(_ chapter: EPUBReflowableSpreadView) {
        chapter.webView.evaluateJavaScript(
            "webkit.messageHandlers.spreadLoaded.postMessage({}); webkit.messageHandlers.spreadLoadStarted.postMessage({}); true",
            completionHandler: nil
        )
        Thread.sleep(forTimeInterval: 0.5)
    }

    /// A load that another overtakes at once does nothing: the half-read page isn't shown.
    func testALoadOvertakenAtOnceDoesNotShowTheChapter() throws {
        let gate = Gate(isOpen: false)
        let navigator = try open(at: place(0.6), held: gate, isHeldAtOnce: true)
        var isShown = false
        navigator.spreadLoadChanged = { _, event in if event == .shown { isShown = true } }
        show(navigator)
        wait(60) { self.spread(in: navigator.view) != nil }
        let chapter = try XCTUnwrap(spread(in: navigator.view), "no chapter on screen")
        waitUntilPartlyRead(chapter)
        sayLoadedThenLoading(chapter)
        wait(2) { false }
        XCTAssertFalse(isShown, "shown half read")
        gate.isOpen = true
        wait(60) { isShown && !navigator.isNavigating }
        XCTAssertTrue(isShown, "the chapter never showed")
        wait(1) { false }
        try assertPage(of: 0.6, in: navigator)
    }

    /// Nor does it look for a jump that waits for the new load.
    func testALoadOvertakenAtOnceLeavesTheJumpToTheNext() throws {
        let gate = Gate(isOpen: false)
        let (navigator, chapter) = try reloadHeld(from: 0.2, by: gate)
        var went = false
        Task { @MainActor in
            await chapter.go(to: .locator(anchor("p320")), animated: false)
            went = true
        }
        wait(0.3) { false }
        sayLoadedThenLoading(chapter)
        wait(2) { false }
        XCTAssertFalse(went, "the jump returned before the chapter was read in")
        gate.isOpen = true
        wait(60) { went }
        XCTAssertTrue(went, "the jump never returned")
        wait(1) { false }
        try assertPage(of: 0.8, in: navigator)
    }

    /// Two jumps wait as a reload stops partway, before either's heading. The next load goes to the last one it has.
    func testTheLastOfTwoJumpsAStoppedReloadLacksIsWhereTheNextGoes() throws {
        for (last, expected) in [("p350", 0.875), ("missing", 0.8)] {
            let gate = Gate(isOpen: false)
            let (navigator, chapter) = try reloadHeld(from: 0.2, by: gate)
            var went = 0
            for id in ["p320", last] {
                Task { @MainActor in
                    await chapter.go(to: .locator(anchor(id)), animated: false)
                    went += 1
                }
                wait(0.2) { false }
            }
            chapter.webView.evaluateJavaScript("window.stop(); true", completionHandler: nil)
            wait(30) { went == 2 }
            XCTAssertEqual(went, 2, "a jump never returned")
            wait(1) { false }
            gate.isOpen = true
            var isShown = false
            navigator.spreadLoadChanged = { _, event in if event == .shown { isShown = true } }
            chapter.webView.evaluateJavaScript("location.reload(); true", completionHandler: nil)
            wait(60) { isShown }
            XCTAssertTrue(isShown, "the chapter didn't load again")
            wait(1) { false }
            try assertPage(of: expected, in: navigator)
        }
    }

    /// The new load is slow: the one before doesn't show the chapter at its start meanwhile, whether it had moved or not.
    func testAChapterThatReloadsSlowlyShowsAtItsPlace() throws {
        for hasMoved in [false, true] {
            let gate = Gate(isOpen: false)
            let navigator = try open(at: place(0.6), held: gate)
            var loads = 0, isReloaded = false, shownAt: CGFloat?, loadsWhenShown = 0
            func reload(after delay: TimeInterval) {
                guard !isReloaded, let chapter = self.spread(in: navigator.view) else { return }
                isReloaded = true
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                    chapter.webView.evaluateJavaScript("window.name = 'again'; location.reload(); true", completionHandler: nil)
                }
            }
            navigator.spreadLoadChanged = { load, event in
                if event == .loaded { loads += 1 }
                if event == .loaded, !hasMoved { reload(after: 0) }
                if event == .shown, shownAt == nil {
                    shownAt = load.webView.scrollView.contentOffset.x
                    loadsWhenShown = loads
                }
            }
            EPUBNavigatorViewController.reportsMoveAfterLoad = { _, _, _ in if hasMoved { reload(after: 0.05) } }
            show(navigator)
            wait(120) { isReloaded }
            wait(3) { false }
            XCTAssertNil(shownAt, "shown before the new load, after the first one's move: \(hasMoved)")
            gate.isOpen = true
            wait(60) { loads == 2 && shownAt != nil && !navigator.isNavigating }
            XCTAssertEqual(loadsWhenShown, 2)
            XCTAssertGreaterThan(try XCTUnwrap(shownAt, "the chapter never showed"), 1000, "shown before it had moved")
            wait(1) { false }
            try assertPage(of: 0.6, in: navigator)
        }
    }

    /// The heading or the words aren't read in yet as he jumps: the jump waits for them.
    func testAJumpToWhatAReloadHasNotReadInWaitsForIt() throws {
        for (jump, expected) in [(anchor("p320"), 0.8), (words("Paragraph number 320."), 0.8), (anchor("missing"), 0.2)] {
            let gate = Gate(isOpen: false)
            let (navigator, chapter) = try reloadHeld(from: 0.2, by: gate)
            var went = false
            Task { @MainActor in
                await chapter.go(to: .locator(jump), animated: false)
                went = true
            }
            wait(1) { false }
            gate.isOpen = true
            wait(60) { went }
            XCTAssertTrue(went, "the jump never returned")
            wait(1) { false }
            try assertPage(of: expected, in: navigator)
        }
    }

    /// A page that is going may give no answer. That isn't a missing heading: the new load goes there.
    func testAJumpTheOldPageDidNotAnswerGoesToTheNewLoad() throws {
        let navigator = try open(at: place(0.2))
        var shown = 0
        navigator.spreadLoadChanged = { _, event in if event == .shown { shown += 1 } }
        show(navigator)
        wait(120) { shown == 1 && !navigator.isNavigating }
        let chapter = try XCTUnwrap(spread(in: navigator.view), "no chapter on screen")
        _ = ask("readium.scrollToId = () => { throw new Error('going'); }; true", chapter)
        var went = false
        Task { @MainActor in
            await chapter.go(to: .locator(anchor("p320")), animated: false)
            went = true
        }
        wait(30) { went }
        XCTAssertTrue(went, "the jump never returned")
        chapter.webView.evaluateJavaScript("location.reload(); true", completionHandler: nil)
        wait(60) { shown == 2 }
        XCTAssertEqual(shown, 2, "the chapter didn't load again")
        wait(1) { false }
        try assertPage(of: 0.8, in: navigator)
    }

    /// A reload that stops partway leaves a page to read. A jump that waited goes there at once, and not again later.
    func testAJumpAsAReloadStopsPartwayGoesToWhatThereIs() throws {
        let gate = Gate(isOpen: false)
        let (_, chapter) = try reloadHeld(from: 0.6, by: gate)
        defer { gate.isOpen = true }
        var went = 0
        func go(to location: PageLocation) {
            let before = went
            Task { @MainActor in
                await chapter.go(to: location, animated: false)
                went += 1
            }
            wait(0.5) { false }
            if before == 0 { chapter.webView.evaluateJavaScript("window.stop(); true", completionHandler: nil) }
            wait(30) { went > before }
            XCTAssertEqual(went, before + 1, "the jump never returned")
            wait(1) { false }
        }
        go(to: .locator(anchor("p120")))
        XCTAssertTrue(isOnPage("p120", chapter), "not where he jumped")
        go(to: .locator(anchor("p20")))
        XCTAssertTrue(isOnPage("p20", chapter), "not where he jumped next")
        go(to: .locator(anchor("missing")))
        XCTAssertTrue(isOnPage("p20", chapter), "a missing heading moved him")
    }

    /// A second reload stops the first: the jump goes to the one that ends.
    func testAJumpAsAReloadIsReloadedIsWhereItEnds() throws {
        let gate = Gate(isOpen: false)
        let (navigator, chapter) = try reloadHeld(from: 0.2, by: gate)
        var went = false
        Task { @MainActor in
            await chapter.go(to: .locator(anchor("p320")), animated: false)
            went = true
        }
        wait(0.3) { false }
        chapter.webView.evaluateJavaScript("location.reload(); true", completionHandler: nil)
        wait(1) { false }
        gate.isOpen = true
        wait(60) { went }
        XCTAssertTrue(went, "the jump never returned")
        wait(3) { false }
        try assertPage(of: 0.8, in: navigator)
    }

    /// The next reload is slow to arrive. The page the first one left half read isn't where the jump ends meanwhile, unless
    /// nothing comes.
    func testAJumpAsAReloadIsReloadedWaitsForTheNewDocument() throws {
        for isMissing in [false, true] {
            let gate = Gate(isOpen: false), document = Gate(isOpen: true)
            let (navigator, chapter) = try reloadHeld(from: 0.2, by: gate) { _ in
                while await !document.isOpen { try await Task.sleep(nanoseconds: 10_000_000) }
                if await document.isMissing { throw URLError(.resourceUnavailable) }
            }
            defer { gate.isOpen = true }
            var went = false, events: [EPUBNavigatorViewController.SpreadLoadEvent] = []
            navigator.spreadLoadChanged = { _, event in events.append(event) }
            Task { @MainActor in
                await chapter.go(to: .locator(anchor("p320")), animated: false)
                went = true
            }
            wait(0.3) { false }
            document.isOpen = false
            document.isMissing = isMissing
            chapter.viewModel.server.clearResourceCache { _, _ in true }
            chapter.webView.evaluateJavaScript("location.reload(); true", completionHandler: nil)
            wait(3) { false }
            XCTAssertFalse(went, "the jump returned before the new document arrived")
            XCTAssertFalse(events.contains(.loaded) || events.contains(.shown), "the half-read page was taken for the chapter")
            document.isOpen = true
            if !isMissing { gate.isOpen = true }
            wait(60) { went && events.contains(.shown) }
            XCTAssertTrue(went, "the jump never returned, the new document missing: \(isMissing)")
            XCTAssertTrue(events.contains(.shown), "the chapter never showed, the new document missing: \(isMissing)")
            wait(1) { false }
            if isMissing {
                XCTAssertEqual(ask("document.getElementById('p200') !== null", chapter) as? Bool, true, "what there was of the chapter is gone")
            } else {
                try assertPage(of: 0.8, in: navigator)
            }
        }
    }

    private func isAtTheEnd(_ chapter: EPUBReflowableSpreadView) -> Bool {
        chapter.scrollView.contentOffset.y > chapter.scrollView.contentSize.height - chapter.scrollView.bounds.height - 1
    }

    /// In scroll mode a load's move to the end waits for the page's script. Another load begun meanwhile owns the page.
    func testALoadOvertakenAsItWaitsForThePageLeavesItAlone() throws {
        let gate = Gate(isOpen: false)
        let (_, chapter) = try reloadHeld(from: 0.6, scroll: true, by: gate)
        var isOvertaken = false, went = false
        EPUBNavigatorViewController.reportsMoveAfterLoad = { _, _, place in
            guard place == "end", !isOvertaken else { return }
            isOvertaken = true
            chapter.webView.evaluateJavaScript("webkit.messageHandlers.spreadLoadStarted.postMessage({}); true", completionHandler: nil)
        }
        Task { @MainActor in
            await chapter.go(to: .end, animated: false)
            went = true
        }
        wait(0.3) { false }
        gate.isOpen = true
        wait(60) { isOvertaken }
        XCTAssertTrue(isOvertaken, "the load never went to the end")
        wait(1) { false }
        XCTAssertGreaterThan(chapter.scrollView.contentSize.height, 10 * chapter.scrollView.bounds.height, "the chapter is too short")
        XCTAssertFalse(isAtTheEnd(chapter), "the load before moved the new one's page")
        XCTAssertFalse(went, "the jump returned before the new load")
        chapter.webView.evaluateJavaScript("webkit.messageHandlers.spreadLoaded.postMessage({}); true", completionHandler: nil)
        wait(30) { went }
        XCTAssertTrue(went, "the jump never returned")
        wait(1) { false }
        XCTAssertTrue(isAtTheEnd(chapter), "not at the end, where he jumped")
    }

    /// A jump to the end puts the page there again once a busy page answers, but not a page that loads again by then.
    func testAPageThatAnswersAJumpAsItLoadsAgainIsLeftAlone() throws {
        let navigator = try open(at: place(0.2), scroll: true)
        var isShown = false, went = false
        navigator.spreadLoadChanged = { _, event in if event == .shown { isShown = true } }
        show(navigator)
        wait(120) { isShown && !navigator.isNavigating }
        let chapter = try XCTUnwrap(spread(in: navigator.view), "no chapter on screen")
        Task { @MainActor in
            await chapter.go(to: .locator(place(0.6)), animated: false)
            chapter.webView.evaluateJavaScript(
                "for (const end = Date.now() + 3000; Date.now() < end;) {} webkit.messageHandlers.spreadLoadStarted.postMessage({}); true",
                completionHandler: nil
            )
            await chapter.go(to: .end, animated: false)
            went = true
        }
        wait(30) { went }
        XCTAssertTrue(isAtTheEnd(chapter), "the jump didn't go to the end")
        // Where a new document starts.
        chapter.scrollView.contentOffset.y = 0
        wait(5) { false }
        XCTAssertFalse(isAtTheEnd(chapter), "the jump moved the new load's page")
        chapter.webView.evaluateJavaScript("webkit.messageHandlers.spreadLoaded.postMessage({}); true", completionHandler: nil)
        wait(30) { self.isAtTheEnd(chapter) }
        XCTAssertTrue(isAtTheEnd(chapter), "the new load didn't go where he jumped")
    }

    private func fixedPage(in view: UIView) -> EPUBFixedSpreadView? {
        (view as? EPUBFixedSpreadView) ?? view.subviews.lazy.compactMap { self.fixedPage(in: $0) }.first
    }

    /// A fixed-layout page taken away before it has loaded, or as it says so, ends the jump that waits for it.
    func testAJumpToAFixedPageTakenAwayReturns() throws {
        for hasSaidItLoaded in [false, true] {
            let gate = Gate(isOpen: false), asked = Gate(isOpen: false)
            defer { gate.isOpen = true }
            let navigator = try open(at: place(0), isFixed: true) { _ in
                await asked.open()
                while await !gate.isOpen { try await Task.sleep(nanoseconds: 10_000_000) }
            }
            show(navigator)
            wait(60) { asked.isOpen }
            let page = try XCTUnwrap(fixedPage(in: navigator.view), "no page on screen")
            XCTAssertFalse(page.isSpreadLoaded)
            var went = false
            Task { @MainActor in
                await page.go(to: .start, animated: false)
                went = true
            }
            wait(0.3) { false }
            XCTAssertFalse(went, "the jump didn't wait for the page")
            if hasSaidItLoaded {
                // Both are heard one right after the other.
                page.webView.evaluateJavaScript("webkit.messageHandlers.spreadLoaded.postMessage({}); true") { _, _ in page.clear() }
                Thread.sleep(forTimeInterval: 0.5)
                wait(10) { page.isCleared }
                XCTAssertTrue(page.isCleared)
            } else {
                page.clear()
            }
            wait(5) { went }
            XCTAssertTrue(went, "the jump never returned, the page had said it loaded: \(hasSaidItLoaded)")
        }
    }

    /// A chapter's own script can load it again. The jumps under way then go to the new load, and each returns.
    func testAChapterThatLoadsAgainDuringAJumpGoesToTheJump() throws {
        for (jump, expected) in [(place(0.8), 0.8), (anchor("missing"), 0.6)] {
            let navigator = try open(at: place(0.6))
            var loads = 0, went = false, isAgain = false
            navigator.spreadLoadChanged = { _, event in if event == .loaded { loads += 1 } }
            EPUBNavigatorViewController.reportsMoveAfterLoad = { [weak navigator] _, _, _ in
                guard !isAgain, let navigator, let chapter = self.spread(in: navigator.view) else { return }
                isAgain = true
                chapter.webView.evaluateJavaScript("webkit.messageHandlers.spreadLoaded.postMessage({}); true", completionHandler: nil)
                Task { @MainActor in
                    await chapter.go(to: .locator(jump), animated: false)
                    went = true
                }
            }
            show(navigator)
            wait(120) { went && loads == 2 }
            XCTAssertTrue(went, "the jump never returned")
            XCTAssertEqual(loads, 2, "the chapter didn't load again")
            wait(2) { false }
            try assertPage(of: expected, in: navigator)
        }
    }

    /// Sends the first chapter's view to its start once its load's move has been sent to the page and hasn't been
    /// answered. A load to the end is one of the chapter before, turned back into.
    private func jumpToTheStart(of navigator: EPUBNavigatorViewController, asTheLoadMovesTo expected: String) throws {
        var jumped = false, went = false, shown = false
        EPUBNavigatorViewController.reportsMoveAfterLoad = { [weak navigator] _, href, place in
            guard
                href == "chapter0.html", place == expected, !jumped, let navigator,
                let chapter = self.spreads(in: navigator.view).first(where: { $0.spread.first.link.href == href })
            else { return }
            jumped = true
            Task { @MainActor in
                await chapter.go(to: .start, animated: false)
                went = true
            }
        }
        navigator.spreadLoadChanged = { _, event in
            if event == .shown { shown = true }
        }
        wait(120) { went && shown }
        XCTAssertTrue(went, "the jump never returned")
        XCTAssertTrue(shown, "the chapter never showed")
    }
}

final class StallWatch: @unchecked Sendable {
    var isOver = false
    init() {
        Thread.detachNewThread {
            while !self.isOver {
                let sent = Date()
                let back = DispatchSemaphore(value: 0)
                DispatchQueue.main.async { back.signal() }
                if back.wait(timeout: .now() + 0.4) == .timedOut {
                    FileManager.default.createFile(atPath: "/tmp/stall", contents: nil)
                    back.wait()
                    print("RACE T\(Int(Date().timeIntervalSince1970 * 1000) % 1000000) MAIN STALLED \(Int(Date().timeIntervalSince(sent) * 1000)) ms")
                }
                Thread.sleep(forTimeInterval: 0.02)
            }
        }
    }
}
