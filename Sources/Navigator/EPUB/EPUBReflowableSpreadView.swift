//
//  Copyright 2026 Readium Foundation. All rights reserved.
//  Use of this source code is governed by the BSD-style license
//  available in the top-level LICENSE file of the project.
//

import Foundation
import ReadiumInternal
import ReadiumShared
import UIKit
import WebKit

/// A view rendering a spread of resources with a reflowable layout.
final class EPUBReflowableSpreadView: EPUBSpreadView {
    private var topConstraint: NSLayoutConstraint!
    private var bottomConstraint: NSLayoutConstraint!

    /// Also run in the page of the web view made ahead (`WarmWebView`).
    static let reflowableScript = loadScript(named: "readium-reflowable")

    required init(
        viewModel: EPUBNavigatorViewModel,
        spread: EPUBSpread,
        scripts: [WKUserScript]
    ) {
        super.init(
            viewModel: viewModel,
            spread: spread,
            scripts: [
                WKUserScript(source: Self.reflowableScript, injectionTime: .atDocumentStart, forMainFrameOnly: false),
            ]
        )
    }

    /// A reflowable spread loads its resource with a navigation of its own, so
    /// it can load in a web view another let go.
    override class var reusesWebView: Bool {
        true
    }

    override func clear() {
        super.clear()
        endHold(stop: "cleared")
        contentSizeObservation?.invalidate()
        contentSizeObservation = nil

        // Clean up go to continuations.
        for continuation in goToContinuations {
            continuation.resume()
        }
        goToContinuations.removeAll()

        scrollDidEnd()
    }

    override func setupWebView() {
        super.setupWebView()

        scrollView.bounces = false
        // Since iOS 16, the default value of alwaysBounceX seems to be true
        // for web views.
        scrollView.alwaysBounceVertical = false
        scrollView.alwaysBounceHorizontal = false

        scrollView.isPagingEnabled = !viewModel.scroll

        webView.translatesAutoresizingMaskIntoConstraints = false
        topConstraint = webView.topAnchor.constraint(equalTo: topAnchor)
        topConstraint.priority = .defaultHigh
        bottomConstraint = webView.bottomAnchor.constraint(equalTo: bottomAnchor)
        bottomConstraint.priority = .defaultHigh
        NSLayoutConstraint.activate([
            topConstraint, bottomConstraint,
            webView.leadingAnchor.constraint(equalTo: leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
    }

    override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        updateContentInset()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        updateContentInset()
    }

    override func loadSpread() {
        guard spread.readingOrderIndices.count == 1 else {
            log(.error, "Only one document at a time can be displayed in a reflowable spread")
            return
        }
        let url = viewModel.url(to: spread.first.link)
        watchNativeScroll()
        viewModel.server.expectDocument(
            url.url,
            in: webView,
            answered: { [weak self] in self?.loadDid(.answered) },
            reached: { [weak self] in self?.loadDid(.requested) }
        )
        ownLoad = webView.load(URLRequest(url: url.url))
    }

    override func applySettings() {
        super.applySettings()

        // Disables paginated mode if scroll is on.
        scrollView.isPagingEnabled = !viewModel.scroll

        updateContentInset()
    }

    private func updateContentInset() {
        let contentInset = delegate?.spreadViewContentInset(self) ?? .zero

        if viewModel.scroll {
            topConstraint.constant = 0
            bottomConstraint.constant = 0
            scrollView.contentInset = contentInset

        } else {
            topConstraint.constant = contentInset.top
            bottomConstraint.constant = -contentInset.bottom
            scrollView.contentInset = .zero
        }
    }

    override func convertPointToNavigatorSpace(_ point: CGPoint) -> CGPoint {
        var point = point
        if viewModel.scroll {
            if scrollView.contentOffset.x < 0 {
                point.x += abs(scrollView.contentOffset.x)
            }
            if scrollView.contentOffset.y < 0 {
                point.y += abs(scrollView.contentOffset.y)
            }
        }
        point.x += webView.frame.minX
        point.y += webView.frame.minY
        return point
    }

    override func convertRectToNavigatorSpace(_ rect: CGRect) -> CGRect {
        var rect = rect
        rect.origin = convertPointToNavigatorSpace(rect.origin)
        return rect
    }

    // MARK: - Location and progression

    override func progression(in index: ReadingOrder.Index) -> ClosedRange<Double> {
        guard
            spread.first.index == index,
            let progression = progression
        else {
            return 0 ... 0
        }
        return progression
    }

    override func spreadDidLoad() async {
        let link = spread.first.link
        if let linkJSON = try? link.jsonString() {
            await evaluateNow("readium.link = \(linkJSON);")
        }

        // TODO: Better solution for delaying scrolling to pending location
        // This delay is used to wait for the web view pagination to settle and give the CSS and webview time to layout
        // correctly before attempting to scroll to the target progression, otherwise we might end up at the wrong spot.
        // 0.2 seconds seems like a good value for it to work on an iPhone 5s.
        try? await Task.sleep(seconds: 0.2)

        // WebKit's first layout can be stale, and the next change to the body would move the words under the place
        // gone to: it is laid out again first (`LayoutSettle`).
        await evaluateNow(LayoutSettle.script)

        // A move made before the scroll view has the page's size is undone as the size comes (`NativeSizeSettle`). The
        // start has nowhere to be sent back from.
        if !pendingLocation.location.isStart {
            let settled = await NativeSizeSettle.wait(for: webView, vertically: viewModel.scroll)
            if !settled {
                log(.info, "the load's move goes before the scroll view has the page's size, in \(spread.first.link.href)")
            }
        }

        // Tests only (`EPUBNavigatorViewController.reportsMoveAfterLoad`): where the move below goes.
        if
            let report = EPUBNavigatorViewController.reportsMoveAfterLoad,
            let navigator = delegate as? EPUBNavigatorViewController
        {
            report(navigator, spread.first.link.href, pendingLocation.location.testDescription)
        }

        let location = pendingLocation
        await go(to: location.location, animated: location.animated, named: "the load's move to \(location.location.testDescription)")
        if case .end = location.location { holdEndThroughLateLayout() }
        nativeScroll.loadEnded(at: Date())

        // The rendering is sometimes very slow. So in case we don't show the first page of the resource, we add
        // a generous delay before showing the spread again.
        let delayed = !location.location.isStart
        try? await Task.sleep(seconds: delayed ? 0.3 : 0)
    }

    override func go(to direction: EPUBSpreadView.Direction, options: NavigatorGoOptions) async -> Bool {
        endHold(stop: "a turn")
        let jumpsBefore = jumps
        guard !viewModel.scroll else {
            return await super.go(to: direction, options: options)
        }

        // A chapter still loading, with no pages yet, has none to wait for: the
        // turn goes on past it. So does a turn off one whose load failed: the
        // width in its scroll view may be the page's before it in this web
        // view, and its script never answers.
        if !isSpreadLoaded {
            guard !ownLoadFailed, target(of: direction, from: placeInScrollView) != nil else { return false }
        }
        guard let from = await placeOnceLanded() else {
            // The view was cleared: there is no page left to turn.
            return true
        }
        // A jump made meanwhile is newer than the turn.
        guard jumps == jumpsBefore else { return true }
        guard let target = target(of: direction, from: from) else {
            return false
        }

        // We use JavaScript instead of `UIScrollView.setContentOffset()` to
        // prevent glitches when turning pages without animation.
        // See https://github.com/readium/swift-toolkit/issues/737#issuecomment-4090386881
        //
        // The page is sent to a place, not moved by a width: it may have been
        // left between two screens.
        let turn = "a turn \(direction == .left ? "left" : "right")"
        nativeScroll.moveStarted(turn)
        defer { nativeScroll.moveEnded(turn, at: Date()) }
        if !options.animated { landMove() }
        await evaluateNow(target.script(animated: options.animated))

        if options.animated {
            guard jumps == jumpsBefore else { return true }
            await waitForScroll(to: target)
            landMove()
        }

        return true
    }

    /// `window.scrollX`, negative right to left, and whether the page is laid
    /// out right to left.
    private typealias Place = (scriptX: CGFloat, rtl: Bool)

    private func target(of direction: EPUBSpreadView.Direction, from place: Place) -> TurnTarget? {
        TurnTarget(
            from: place.scriptX,
            toTheRight: direction == .right,
            contentWidth: scrollView.contentSize.width,
            width: scrollView.bounds.width,
            rtl: place.rtl
        )
    }

    /// Where the scroll view has the page, for when its script can't say.
    private var placeInScrollView: Place {
        let rtl = viewModel.settings.cssLayout.stylesheets.htmlDir.isRTL ?? (viewModel.readingProgression == .rtl)
        let end = max(0, scrollView.contentSize.width - scrollView.bounds.width)
        return (scrollView.contentOffset.x - (rtl ? end : 0), rtl)
    }

    /// Where the page's script has the page, and whether it is laid out right
    /// to left, once its last move has landed. Nil if the view is cleared
    /// meanwhile.
    ///
    /// The scroll view follows the page's script a moment late, and then tells
    /// the page where it is. A turn counted before that would be lost, and a
    /// page moved before that goes back (anyhoo#1679). A swipe lands once its
    /// page has settled. At most 1 s, and 0.3 s under a moving finger or out of
    /// a window, where the scroll view doesn't follow.
    ///
    /// The page says how it is laid out: a horizontal Japanese book reads right
    /// to left, but its columns go left to right.
    private func placeOnceLanded() async -> Place? {
        let began = Date()
        while true {
            let result = await evaluateNow("""
            (function () {
              const style = window.getComputedStyle(document.documentElement);
              return [window.scrollX, style.direction === "rtl" || style.writingMode === "vertical-rl" ? 1 : 0];
            })();
            """)
            guard !isCleared else { return nil }
            guard let seen = (try? result.get()) as? [NSNumber], seen.count == 2 else {
                return placeInScrollView
            }
            let end = max(0, scrollView.contentSize.width - scrollView.bounds.width)
            let place = (scriptX: CGFloat(seen[0].doubleValue), rtl: seen[1].boolValue)
            guard Date().timeIntervalSince(began) < (window == nil || isDragged ? 0.3 : 1) else {
                return place
            }
            if scrollView.isDecelerating || abs(place.scriptX + (place.rtl ? end : 0) - scrollView.contentOffset.x) >= 1 {
                try? await Task.sleep(seconds: 0.005)
            } else if toldScrolls < scrolls {
                // Then the page is asked again: it hears its place before the question.
                await tellPage()
            } else {
                return place
            }
        }
    }

    /// A finger is moving the page.
    private var isDragged: Bool {
        scrollView.isDragging && !scrollView.isDecelerating
    }

    /// The scroll view's moves so far, and how many of them the page is sure to have been told of.
    private var scrolls = 0
    private var toldScrolls = 0

    /// Waits for the run loop's next commit. WebKit tells the page where the scroll view is as that commit is made.
    private func tellPage() async {
        let told = scrolls
        defer { toldScrolls = max(toldScrolls, told) }
        await withCheckedContinuation { continuation in
            // Core Animation commits in an observer of its own, of order 2,000,000.
            let observer = CFRunLoopObserverCreateWithHandler(
                nil,
                CFRunLoopActivity.beforeWaiting.rawValue | CFRunLoopActivity.exit.rawValue,
                false,
                2_000_001
            ) { _, _ in continuation.resume() }
            CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        }
    }

    // MARK: - Scripts right after a move

    /// The jumps to a location so far.
    private var jumps = 0
    /// The page's moves so far, and the last one known to have landed.
    private var moves = 0
    private var landedMoves = 0
    /// The scripts asked for while a move lands, oldest first, each with the move it waits for.
    private var scriptsWaiting: [(move: Int, continuation: CheckedContinuation<Void, Never>)] = []

    /// Lets the move just made land, and the scripts that wait for it run. A script can move the page too.
    private func landMove() {
        guard !viewModel.scroll else { return }
        moves += 1
        let move = moves
        Task { @MainActor in
            _ = await placeOnceLanded()
            landedMoves = max(landedMoves, move)
            let ready = scriptsWaiting.filter { $0.move <= move }
            scriptsWaiting.removeAll { $0.move <= move }
            for script in ready {
                script.continuation.resume()
            }
        }
    }

    /// An animated turn is on its way: a script then has no landed page to wait for.
    private var isBetweenPages: Bool {
        guard let target = pendingScrollAnimation?.target else { return false }
        return abs(scrollView.contentOffset.x - target.x) >= 1
    }

    /// Waits until the page's last move has landed. The user's own scroll has no landing to wait for.
    private func waitForLastMove() async {
        if landedMoves == moves, toldScrolls < scrolls, isSpreadLoaded, !isBetweenPages, !scrollView.isDragging, !scrollView.isDecelerating {
            landMove()
        }
        if landedMoves < moves {
            await withCheckedContinuation { scriptsWaiting.append((moves, $0)) }
        }
    }

    @discardableResult
    override func evaluateScript(_ script: String, inHREF href: AnyURL? = nil) async -> Result<Any, any Error> {
        await waitForLastMove()
        return await super.evaluateScript(script, inHREF: href)
    }

    /// Runs a script that doesn't wait for the page's last move to land: the move's own, or one that watches it.
    @discardableResult
    private func evaluateNow(_ script: String) async -> Result<Any, any Error> {
        await super.evaluateScript(script)
    }

    override func userDidInteract() {
        endHold(stop: "the user")
    }

    // MARK: - Holding the end through a late layout

    /// The longest a load that went to the end of the resource is kept there while its layout still grows.
    static let endHoldLimit: TimeInterval = 4
    private static let endHoldPoll: TimeInterval = 0.1

    private var endHolding: Task<Void, Never>?
    /// When the running hold started, and how many times it went to the end again: for the log line that says why
    /// it stopped.
    private var endHoldStarted: Date?
    private var endHoldCount = 0

    /// A load sent to the end of the resource (navigating backward across resources) scrolls there once, a fixed
    /// 0.2 s after the load (`spreadDidLoad`). On a slow device the columns can still be laying out then, and the end
    /// is the first page: the user turned back into the previous resource and landed on its start. While the content
    /// keeps changing size and nothing else has moved the page, this goes to the end again. It gives way at once to
    /// the user (a touch, a drag, a key, a pointer event), to any turn or move, to a change of the view's size (a
    /// rotation's relayout is someone else's), and stops after `endHoldLimit` whatever the layout does.
    private func holdEndThroughLateLayout() {
        if endHolding != nil {
            nativeScroll.moveEnded("the end hold", at: Date())
        }
        endHolding?.cancel()
        // Cleared while its load went to the end: its web view may be another spread's by now.
        guard !viewModel.scroll, !isCleared else {
            endHolding = nil
            return
        }
        let started = Date()
        endHoldStarted = started
        endHoldCount = 0
        nativeScroll.moveStarted("the end hold")
        log(.info, "end hold: started in \(spread.first.link.href) at \(Int(scrollView.contentOffset.x)) of \(Int(scrollView.contentSize.width)) pt, \(Int(bounds.width)) pt wide")
        endHolding = Task { @MainActor [weak self] in
            guard let self else { return }
            let size = bounds.size
            var step = EndHoldStep(width: scrollView.contentSize.width, offset: scrollView.contentOffset.x)
            var held = 0
            while !Task.isCancelled {
                try? await Task.sleep(seconds: Self.endHoldPoll)
                guard !Task.isCancelled else { return }
                guard isSpreadLoaded else { return endHold(stop: "the spread unloading") }
                guard bounds.size == size else { return endHold(stop: "the view changed size") }
                if scrollView.isTracking || scrollView.isDragging || scrollView.isDecelerating {
                    return endHold(stop: "the user")
                }
                let x = scrollView.contentOffset.x
                let w = scrollView.contentSize.width
                switch step.next(
                    x: x,
                    contentWidth: w,
                    viewWidth: scrollView.bounds.width,
                    rtl: viewModel.readingProgression == .rtl,
                    elapsed: Date().timeIntervalSince(started),
                    limit: Self.endHoldLimit
                ) {
                case .wait:
                    break
                case .scrollToTheEnd:
                    // What ends the hold while it waits is newer than its scroll.
                    await waitForLastMove()
                    guard !Task.isCancelled else { return }
                    held += 1
                    endHoldCount = held
                    log(.info, "end hold: the content laid out to \(Int(w)) pt after the load went to the end; to the end again (\(held))")
                    let name = "the end hold's scroll to the end (\(held))"
                    nativeScroll.moveStarted(name)
                    await evaluateNow(scriptScrolling(toProgression: 1, animated: false))
                    nativeScroll.moveEnded(name, at: Date())
                    guard !Task.isCancelled else { return }
                    await logPageWidths("after its scroll to the end (\(held))")
                case let .putAtTheEnd(end):
                    // Its scroll to the end settled short of it: the page stayed where the old end was (gatefold's
                    // CI, 7 of 28 runs). Put there by the scroll view, which knows the content's new width.
                    held += 1
                    endHoldCount = held
                    log(.info, "end hold: the page stayed at \(Int(x)) of \(Int(w)) pt, short of the end; put at \(Int(end)) (\(held))")
                    // Once: the hold's next polls see whether it took.
                    let outcome = await putAtTheEnd(end, tries: 1)
                    guard !Task.isCancelled else { return }
                    log(.info, "end hold: after it was put at the end (\(held)): \(outcome.description)")
                case let .stop(reason):
                    return endHold(stop: reason)
                case let .putAtTheEndAndStop(end, reason):
                    held += 1
                    endHoldCount = held
                    log(.info, "end hold: the limit ran out with the page at \(Int(x)) of \(Int(w)) pt, short of the end; put at \(Int(end)) (\(held))")
                    // No poll follows this put: it puts again until the page's script and the scroll view agree
                    // (gatefold run 47171417565, where the scroll view went back to the script's old end once the
                    // hold had stopped).
                    let outcome = await putAtTheEnd(end, tries: EndPut.limitTries)
                    guard !Task.isCancelled else { return }
                    if outcome.followed {
                        log(.info, "end hold: the page followed the put at the end, \(outcome.tries) of \(EndPut.limitTries) puts: \(outcome.description)")
                    } else {
                        log(.info, "end hold: the page didn't follow the put at the end after \(outcome.tries) puts: \(outcome.description)")
                    }
                    return endHold(stop: reason)
                }
            }
        }
    }

    /// Puts the page at the end, in its script and in the scroll view (`EndPut`).
    private func putAtTheEnd(_ end: CGFloat, tries: Int) async -> EndPut.Outcome {
        let name = "the end hold's put at \(Int(end))"
        nativeScroll.moveStarted(name)
        defer { nativeScroll.moveEnded(name, at: Date()) }
        return await EndPut(webView: webView, rtl: viewModel.readingProgression == .rtl, tries: tries).put(at: end)
    }

    /// The page's width and offset as its script sees them, beside the scroll view's: whether a scroll to the end
    /// that didn't take went to a layout the script hadn't caught up with, or was put back by WebKit.
    private func logPageWidths(_ when: String) async {
        let seen = await evaluateScript("JSON.stringify([document.scrollingElement.scrollWidth, window.scrollX, window.innerWidth])")
        let script = (try? seen.get()).map { "\($0)" } ?? "unread"
        log(.info, "end hold: \(when): the script sees [width, offset, view] \(script); the scroll view \(Int(scrollView.contentSize.width)), \(Int(scrollView.contentOffset.x)), \(Int(scrollView.bounds.width)) pt")
    }

    /// Stops the running hold, if any, and logs why, with where the page is and how long it held.
    private func endHold(stop reason: String) {
        guard let holding = endHolding else { return }
        endHolding = nil
        holding.cancel()
        nativeScroll.moveEnded("the end hold", at: Date())
        let held = endHoldStarted.map { Int(Date().timeIntervalSince($0) * 1000) } ?? -1
        log(.info, "end hold: stopped by \(reason) after \(held) ms in \(spread.first.link.href), at \(Int(scrollView.contentOffset.x)) of \(Int(scrollView.contentSize.width)) pt, having gone to the end again \(endHoldCount) times")
        endHoldStarted = nil
    }

    private struct PendingLocation {
        var location: PageLocation
        var animated: Bool
    }

    /// Location to scroll to in the resource once the page is loaded.
    private var pendingLocation: PendingLocation = .init(location: .start, animated: false)

    override func go(to location: PageLocation, animated: Bool) async {
        await go(to: location, animated: animated, named: "a move to \(location.testDescription)")
    }

    /// `go(to:animated:)`, with the name `reportsNativeScroll` gives the move.
    private func go(to location: PageLocation, animated: Bool, named name: String) async {
        if endHolding != nil { endHold(stop: "a move") }
        guard isSpreadLoaded else {
            // Delays moving to the location until the document is loaded.
            pendingLocation = PendingLocation(location: location, animated: animated)

            await waitGoToCompletion()
            return
        }

        // A turn on its way gives way to a newer move.
        jumps += 1
        scrollDidEnd()
        nativeScroll.moveStarted(name)
        switch location {
        case let .locator(locator):
            await go(to: locator, animated: animated)
        case .start:
            await scroll(toProgression: 0, animated: animated)
        case .end:
            await scroll(toProgression: 1, animated: animated)
        }
        nativeScroll.moveEnded(name, at: Date())
        landMove()

        didCompleteGoTo()
    }

    private func waitGoToCompletion() async {
        await withCheckedContinuation { continuation in
            goToContinuations.append(continuation)
        }
    }

    private func didCompleteGoTo() {
        for cont in goToContinuations {
            cont.resume()
        }
        goToContinuations.removeAll()
    }

    private var goToContinuations: [CheckedContinuation<Void, Never>] = []

    private var pendingScrollAnimation: ScrollAnimationRequest?

    /// How long an animated turn has to reach its page, after the 0.8 s it is
    /// left alone, before it is put there without animation.
    private static let lateScrollLimit: TimeInterval = 1.2

    /// Represents an in-flight animated page turn, waiting for the scroll
    /// animation to settle before completing.
    private class ScrollAnimationRequest {
        let target: TurnTarget
        /// The page has been at the target: what moves it from there is newer than the turn.
        var hasArrived = false

        private var continuation: CheckedContinuation<Void, Never>?

        init(target: TurnTarget, _ continuation: CheckedContinuation<Void, Never>) {
            self.target = target
            self.continuation = continuation
        }

        /// Resumes the continuation. Safe to call multiple times; only the
        /// first call has any effect.
        func resume() {
            continuation?.resume()
            continuation = nil
        }
    }

    /// Waits until an animated turn has reached its page. The end of the page's
    /// reports isn't enough: a report left over from the turn before ended the
    /// next one before it had moved, and the turn after that started between
    /// two pages (anyhoo#1551).
    private func waitForScroll(to target: TurnTarget) async {
        // Cleared while the script ran: the web view may be another spread's.
        guard !isCleared else { return }

        await withCheckedContinuation { continuation in
            let request = ScrollAnimationRequest(target: target, continuation)
            pendingScrollAnimation?.resume()
            pendingScrollAnimation = request

            // Safety net in case the end of the scroll is never reported.
            Task { @MainActor in
                try? await Task.sleep(seconds: 0.8)
                await waitUntilOver(request, limit: Self.lateScrollLimit)
                // A touch can stop the animation short of its page. The script
                // isn't awaited: a page too busy to run it doesn't hold the turn,
                // and it doesn't move the page once the turn is over.
                for _ in 0 ..< 2 where !isOver(request) && !isLaidOutAgain(since: request) {
                    let script = target.script(animated: false, before: Date().addingTimeInterval(0.5))
                    Task { await evaluateNow(script) }
                    await waitUntilOver(request, limit: 0.5)
                }
                scrollDidEnd(for: request)
            }
        }
    }

    /// Waits until the turn has nothing left to wait for, or in a layout other
    /// than its own, until the page is still.
    private func waitUntilOver(_ request: ScrollAnimationRequest, limit: TimeInterval) async {
        let end = Date().addingTimeInterval(limit)
        var lastX = scrollView.contentOffset.x
        var stillSince = Date()
        while !isOver(request), Date() < end {
            try? await Task.sleep(seconds: 0.02)
            if scrollView.contentOffset.x != lastX {
                lastX = scrollView.contentOffset.x
                stillSince = Date()
            }
            if isLaidOutAgain(since: request), Date().timeIntervalSince(stillSince) > 0.1 {
                scrollDidEnd(for: request)
            }
        }
    }

    /// Whether the turn has reached its page, ended, or given way to the user's
    /// finger.
    private func isOver(_ request: ScrollAnimationRequest) -> Bool {
        pendingScrollAnimation !== request
            || request.hasArrived
            || abs(scrollView.contentOffset.x - request.target.x) < 1
            || scrollView.isDragging
    }

    /// In another layout, the turn's target is no page of its own.
    private func isLaidOutAgain(since request: ScrollAnimationRequest) -> Bool {
        abs(scrollView.contentSize.width - request.target.contentWidth) > 1
            || abs(scrollView.bounds.width - request.target.width) > 1
    }

    /// Ends the turn under way, or only `request` if it is still that one.
    private func scrollDidEnd(for request: ScrollAnimationRequest? = nil) {
        guard request == nil || pendingScrollAnimation === request else {
            return
        }
        pendingScrollAnimation?.resume()
        pendingScrollAnimation = nil
    }

    @discardableResult
    private func go(to locator: Locator, animated: Bool) async -> Bool {
        if !["", "#"].contains(locator.href.string) {
            guard
                let index = viewModel.readingOrder.firstIndexWithHREF(locator.href),
                spread.contains(index: index)
            else {
                log(.warning, "The locator's href is not in the spread")
                return false
            }
        }

        if locator.text.highlight != nil {
            return await scroll(toLocator: locator, animated: animated)
            // TODO: find the first fragment matching a tag ID (need a regex)
        } else if let id = locator.locations.fragments.first, !id.isEmpty {
            return await scroll(toTagID: id, animated: animated)
        } else {
            let progression = locator.locations.progression ?? 0
            return await scroll(toProgression: progression, animated: animated)
        }
    }

    /// Scrolls at given progression (from 0.0 to 1.0)
    @discardableResult
    private func scroll(toProgression progression: Double, animated: Bool) async -> Bool {
        guard progression >= 0, progression <= 1 else {
            log(.warning, "Scrolling to invalid progression \(progression)")
            return false
        }

        // Note: The JS layer does not take into account the scroll view's content inset. So it can't be used to reliably scroll to the top or the bottom of the page in scroll mode.
        if viewModel.scroll, !viewModel.verticalText, [0, 1].contains(progression) {
            var contentOffset = scrollView.contentOffset
            contentOffset.y = (progression == 0)
                ? -scrollView.contentInset.top
                : (scrollView.contentSize.height - scrollView.bounds.height + scrollView.contentInset.bottom)
            scrollView.contentOffset = contentOffset
            return true
        } else {
            await evaluateScript(scriptScrolling(toProgression: progression, animated: animated))
            return true
        }
    }

    private func scriptScrolling(toProgression progression: Double, animated: Bool) -> String {
        "readium.scrollToPosition('\(progression)', '\(viewModel.readingProgression.rawValue)', \(animated))"
    }

    /// Scrolls at the tag with ID `tagID`.
    @discardableResult
    private func scroll(toTagID tagID: String, animated: Bool) async -> Bool {
        let result = await evaluateScript("readium.scrollToId(\'\(tagID)\', \(animated));")
        switch result {
        case let .success(value):
            return (value as? Bool) ?? false
        case let .failure(error):
            log(.error, error)
            return false
        }
    }

    /// Scrolls at the snippet matching the given text context.
    @discardableResult
    private func scroll(toLocator locator: Locator, animated: Bool) async -> Bool {
        guard let json = try? locator.jsonString() else {
            return false
        }
        let result = await evaluateScript("readium.scrollToLocator(\(json), \(animated));")
        switch result {
        case let .success(value):
            return (value as? Bool) ?? false
        case let .failure(error):
            log(.error, error)
            return false
        }
    }

    // MARK: - Progression

    /// The page's reports of where it is, and whether they changed the pages when they stop.
    private var progressionWindow = ProgressionWindow()
    /// Current progression range in the page.
    private var progression: ClosedRange<Double>? {
        progressionWindow.progression
    }

    /// Called by the javascript code to notify that scrolling ended.
    private func progressionDidChange(_ body: Any) {
        guard
            isSpreadLoaded,
            let body = body as? [String: Any],
            var firstProgression = body["first"] as? Double,
            var lastProgression = body["last"] as? Double
        else {
            return
        }
        precondition(firstProgression <= lastProgression)
        firstProgression = min(max(firstProgression, 0.0), 1.0)
        lastProgression = min(max(lastProgression, 0.0), 1.0)

        progressionWindow.report(firstProgression ... lastProgression)

        setNeedsNotifyPagesDidChange()
    }

    private func setNeedsNotifyPagesDidChange() {
        // Makes sure we always receive the "ending scroll" event.
        // ie. https://stackoverflow.com/a/1857162/1474476
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(notifyPagesDidChange), object: nil)
        perform(#selector(notifyPagesDidChange), with: nil, afterDelay: 0.3)
    }

    @objc private func notifyPagesDidChange() {
        guard progressionWindow.end() else {
            return
        }

        if let request = pendingScrollAnimation, isOver(request) {
            scrollDidEnd(for: request)
        }
        delegate?.spreadViewPagesDidChange(self)
    }

    // MARK: - Scripts

    override func registerJSMessages() {
        super.registerJSMessages()
        registerJSMessage(named: "progressionChanged") { [weak self] in self?.progressionDidChange($0) }
    }

    // MARK: - WKNavigationDelegate

    override func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        super.webView(webView, didFinish: navigation)

        // Fixes https://github.com/readium/r2-navigator-swift/issues/141 by disabling the native
        // double-tap gesture.
        // It's an acceptable fix because reflowable resources are not supposed to handle double-tap
        // since there's no zooming capabilities. This doesn't prevent JavaScript to handle
        // double-tap manually.
        webView.removeDoubleTapGestureRecognizer()
    }

    // MARK: - UIScrollViewDelegate

    override func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        super.scrollViewWillBeginDragging(scrollView)
        // The page is the user's now.
        scrollDidEnd()
    }

    override func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        super.scrollViewDidEndDragging(scrollView, willDecelerate: decelerate)
        // A drag that began before the turn did.
        scrollDidEnd()
    }

    override func scrollViewDidScroll(_ scrollView: UIScrollView) {
        super.scrollViewDidScroll(scrollView)
        scrolls += 1
        if let request = pendingScrollAnimation, abs(scrollView.contentOffset.x - request.target.x) < 1 {
            request.hasArrived = true
        }
        setNeedsNotifyPagesDidChange()
        noteNativeScroll()
    }

    // MARK: - Reporting the scroll view's changes

    private var nativeScroll = NativeScrollWatch()
    private var contentSizeObservation: NSKeyValueObservation?

    /// For `EPUBNavigatorViewController.reportsNativeScroll`: from this load on, the scroll view's changes are
    /// reported. Nothing is watched while the hook is nil.
    private func watchNativeScroll() {
        guard EPUBNavigatorViewController.reportsNativeScroll != nil else { return }
        nativeScroll.loadStarted(at: Date())
        contentSizeObservation?.invalidate()
        contentSizeObservation = scrollView.observe(\.contentSize) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.noteNativeScroll() }
        }
        noteNativeScroll()
    }

    /// Reports the scroll view's offset and content width if they changed while watched, with where the page's
    /// script sees itself when it answers: the scroll view and the page can disagree for a while (gatefold#790).
    private func noteNativeScroll() {
        guard
            let report = EPUBNavigatorViewController.reportsNativeScroll,
            let navigator = delegate as? EPUBNavigatorViewController,
            !isCleared,
            let line = nativeScroll.changed(
                to: NativeScrollWatch.Place(x: scrollView.contentOffset.x, width: scrollView.contentSize.width),
                touch: NativeScrollWatch.Touch(
                    tracking: scrollView.isTracking,
                    dragging: scrollView.isDragging,
                    decelerating: scrollView.isDecelerating
                ),
                at: Date()
            )
        else {
            return
        }
        let href = spread.first.link.href
        Task { @MainActor [weak self] in
            guard let self else { return }
            let seen = await evaluateNow("JSON.stringify([window.scrollX, document.scrollingElement.scrollWidth])")
            let page = (try? seen.get()).map { "the page, on answering, at [offset, width] \($0)" } ?? "the page unread"
            report(navigator, href, "\(line); \(page)")
        }
    }
}

private extension PageLocation {
    /// For `EPUBNavigatorViewController.reportsMoveAfterLoad`: where a spread's move after its load goes.
    var testDescription: String {
        switch self {
        case .start:
            return "start"
        case .end:
            return "end"
        case let .locator(locator):
            return "\(locator.href.string) @\(locator.locations.progression.map { String($0) } ?? "none")"
        }
    }
}
