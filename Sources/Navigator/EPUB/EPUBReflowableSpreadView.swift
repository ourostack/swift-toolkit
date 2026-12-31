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
        endMoves(movesUnderWay)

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
        // A document can load again in its view (a script of its own can reload it). What moved it before gives way.
        moveRun += 1
        let run = moveRun
        isMoving = true
        isLoadingAgain = false
        waitedForNativeSize = false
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

        guard let location = await goToWaitingLocations(afterLoad: true, run: run) else { return }
        if case .end = location { holdEndThroughLateLayout() }
        nativeScroll.loadEnded(at: Date())

        // The rendering is sometimes very slow. So in case we don't show the first page of the resource, we add
        // a generous delay before showing the spread again.
        let delayed = !location.isStart
        try? await Task.sleep(seconds: delayed ? 0.3 : 0)
    }

    override func go(to direction: EPUBSpreadView.Direction, options: NavigatorGoOptions) async -> Bool {
        endHold(stop: "a turn")
        // What was asked for before the turn. A chapter just come to is still to be put at its start or end.
        let jumpsBefore = jumps + (isArriving ? 1 : 0)
        let scriptsBefore = scriptsAsked
        placeChanges += 1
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
        // From here, a script asked for waits until the turn has landed. In a chapter just come to, the jump still to be
        // asked for goes first.
        var move = isArriving ? nil : beginMove()
        await spreadLoaded()
        await waitForJumpsUnderWay(upTo: jumpsBefore)
        await waitForScripts(upTo: scriptsBefore, jumps: jumpsBefore)
        move = move ?? beginMove()
        guard let from = await placeOnceLanded() else {
            // The view was cleared: there is no page left to turn.
            endMove(move)
            return true
        }
        // A jump made meanwhile is newer than the turn.
        guard jumps <= jumpsBefore else {
            endMove(move)
            return true
        }
        // The load may have begun to hold the end while the turn waited for it.
        endHold(stop: "a turn")
        guard let target = target(of: direction, from: from) else {
            endMove(move)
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
        if !options.animated { landMove(move) }
        await evaluateNow(target.script(animated: options.animated))

        if options.animated {
            endMove(move)
            guard jumps <= jumpsBefore else { return true }
            await waitForScroll(to: target)
            landMove(beginMove())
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
              return [window.scrollX, window.scrollY, style.direction === "rtl" || style.writingMode === "vertical-rl" ? 1 : 0];
            })();
            """)
            guard !isCleared else { return nil }
            guard let seen = (try? result.get()) as? [NSNumber], seen.count == 3 else {
                return placeInScrollView
            }
            let end = max(0, scrollView.contentSize.width - scrollView.bounds.width)
            let place = (scriptX: CGFloat(seen[0].doubleValue), rtl: seen[2].boolValue)
            guard Date().timeIntervalSince(began) < (window == nil || isDragged ? 0.3 : 1) else {
                return place
            }
            let agree = abs(place.scriptX + (place.rtl ? end : 0) - scrollView.contentOffset.x) < 1
                && (!viewModel.scroll || agrees(scriptY: CGFloat(seen[1].doubleValue)))
            if scrollView.isDecelerating || !agree {
                try? await Task.sleep(seconds: 0.005)
            } else if toldScrolls < scrolls {
                // Then the page is asked again: it hears its place before the question.
                await tellPage()
            } else {
                return place
            }
        }
    }

    /// At an edge the scroll view goes on into its inset, which the script doesn't count.
    private func agrees(scriptY: CGFloat) -> Bool {
        let y = scrollView.contentOffset.y
        let bottom = scrollView.contentSize.height - scrollView.bounds.height
        return abs(y - scriptY) < 1 || (y < 0 && scriptY < 1) || (y > bottom && scriptY > bottom - 1)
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
    /// The page's moves so far, numbered as they are asked for, and those not known to have landed.
    private var moves = 0
    private var movesUnderWay: Set<Int> = []
    /// What waits for the moves up to one to land, oldest first.
    private var waitingForMoves: [(move: Int, continuation: CheckedContinuation<Void, Never>)] = []
    /// The scripts asked for so far, and those of them not yet sent to the page.
    private var scriptsAsked = 0
    private var scriptsHeld: Set<Int> = []
    /// When a script was last sent or answered, and the scroll view's moves before the first since the last jump. A
    /// script can move the page too.
    private var lastScript: (at: Date, scrollsBefore: Int)?

    /// Has the scripts asked for from now on wait until `endMove`. Nil in scroll mode, where none waits.
    private func beginMove() -> Int? {
        guard !viewModel.scroll else { return nil }
        moves += 1
        movesUnderWay.insert(moves)
        return moves
    }

    private func endMove(_ move: Int?) {
        guard let move else { return }
        endMoves([move])
    }

    private func endMoves(_ ended: Set<Int>) {
        movesUnderWay.subtract(ended)
        let first = movesUnderWay.min() ?? .max
        let ready = waitingForMoves.filter { $0.move < first }
        waitingForMoves.removeAll { $0.move < first }
        for waiting in ready {
            waiting.continuation.resume()
        }
    }

    /// Lets a move just made land, and then the scripts that wait for it run.
    private func landMove(_ move: Int?) {
        guard let move else { return }
        landMoves([move])
    }

    private func landMoves(_ landing: Set<Int>) {
        guard !landing.isEmpty else { return }
        Task { @MainActor in
            _ = await placeOnceLanded()
            endMoves(landing)
        }
    }

    /// An animated turn is on its way: a script then has no landed page to wait for.
    private var isBetweenPages: Bool {
        guard let target = pendingScrollAnimation?.target else { return false }
        return abs(scrollView.contentOffset.x - target.x) >= 1
    }

    /// Whether the page may not have been told yet where the scroll view is. The user's own scroll has no landing to wait
    /// for.
    private var isLandingUnheard: Bool {
        !viewModel.scroll && toldScrolls < scrolls && isSpreadLoaded && !isBetweenPages && !scrollView.isDragging && !scrollView.isDecelerating
    }

    /// Waits until the page's last move has landed.
    private func waitForLastMove() async {
        if movesUnderWay.isEmpty, isLandingUnheard {
            landMove(beginMove())
        }
        await waitForMoves(upTo: moves)
    }

    private func waitForMoves(upTo move: Int) async {
        guard movesUnderWay.contains(where: { $0 <= move }) else { return }
        await withCheckedContinuation { waitingForMoves.append((move, $0)) }
    }

    @discardableResult
    override func evaluateScript(_ script: String, inHREF href: AnyURL? = nil) async -> Result<Any, any Error> {
        scriptsAsked += 1
        let order = scriptsAsked
        scriptsHeld.insert(order)
        await waitForLastMove()
        await spreadLoaded()
        scriptsHeld.remove(order)
        noteScript()
        // Loaded, the spread sends it before anything else runs.
        let result = await super.evaluateScript(script, inHREF: href)
        noteScript()
        return result
    }

    private func noteScript() {
        lastScript = (Date(), lastScript?.scrollsBefore ?? scrolls)
    }

    /// Waits until the scripts asked for up to `order` have been sent, at most 2 s, or until a jump newer than
    /// `lastJump` is asked for.
    private func waitForScripts(upTo order: Int, jumps lastJump: Int) async {
        let limit = Date().addingTimeInterval(2)
        while jumps <= lastJump, scriptsHeld.contains(where: { $0 <= order }), !isCleared, !Task.isCancelled, Date() < limit {
            try? await Task.sleep(seconds: 0.005)
        }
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
                    await scrollByScript(toProgression: 1, animated: false)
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
        /// Its place among the locations asked for.
        let order: Int
        var location: PageLocation
        var animated: Bool
        /// Its place among the page's moves (`beginMove`).
        var move: Int?
    }

    /// The last location found in the resource, or its start: where a load goes when no location waits.
    private var lastLocation: PageLocation = .start

    /// The locations asked for while the document loads or another move is under way, oldest first. The last wins, and
    /// one that isn't in the resource leaves the one before it to win.
    private var waitingLocations: [PendingLocation] = []

    private func addWaiting(_ location: PageLocation, animated: Bool) {
        locationsAsked += 1
        waitingLocations.append(PendingLocation(order: locationsAsked, location: location, animated: animated, move: beginMove()))
    }

    private var locationsAsked = 0

    /// Whether the document stopped partway, as it loaded again. What it lacks may come with another load.
    private var isPartway = false

    /// The locations the page gave no answer about, its document may be going, to load again, or that a document
    /// stopped partway lacks. A newer one gone to since drops them.
    private var unansweredLocations: [PendingLocation] = []

    /// Whether the document has begun to load again and hasn't said it has loaded.
    private var isLoadingAgain = false

    /// The locations asked for from now on, and one whose move was cut short, wait for the new load.
    override func spreadWillLoadAgain() {
        dropLoad()
        isPartway = false
        endHold(stop: "a new load")
        moveRun += 1
        isMoving = true
        lastJumpEnded = nil
        lastScript = nil
        isLoadingAgain = true
        waitingLocations = (unansweredLocations + waitingLocations).sorted { $0.order < $1.order }
        unansweredLocations.removeAll()
    }

    override func spreadDidFailToLoad() {
        guard isLoadingAgain, !isCleared else { return }
        isPartway = true
        loadStoppedPartway()
    }

    /// Whether `goToWaitingLocations` is under way, or about to be, in a document just loaded.
    private var isMoving = false

    /// The run of `goToWaitingLocations` that owns the locations waiting. A load starts one of its own, and the one
    /// before stops there.
    private var moveRun = 0

    /// Whether the spread has come into view and hasn't been sent anywhere since.
    private var isArriving = false

    override func setInView(_ inView: Bool) {
        if inView, !isInView { isArriving = true }
        super.setInView(inView)
    }

    /// Whether a move has waited for the scroll view to have the page's size since the load.
    private var waitedForNativeSize = false

    override func go(to location: PageLocation, animated: Bool) async {
        // Its web view may be another spread's by now, and nothing would end the wait below.
        guard !isCleared else { return }
        if endHolding != nil { endHold(stop: "a move") }
        // A turn on its way gives way to a newer move.
        jumps += 1
        scrollDidEnd()

        // Loaded beside the page, it was put at a place nobody asked for, such as its end. Come to for a location that
        // isn't in it, it shows its start.
        if isArriving {
            isArriving = false
            addWaiting(.start, animated: false)
        }
        addWaiting(location, animated: animated)
        // Moving waits until the document is loaded and laid out. Made at once in a loaded document whose load hasn't
        // moved yet, this move would be undone by the load's, to an earlier place (anyhoo#1608).
        guard isSpreadLoaded, !isMoving else {
            await waitGoToCompletion()
            return
        }
        isMoving = true
        // The document loaded again meanwhile: the location still waits, and its load goes there.
        if await goToWaitingLocations(afterLoad: false, run: moveRun) == nil, isMoving, !isCleared {
            await waitGoToCompletion()
        }
    }

    /// Goes to the last location waiting, until none asked for meanwhile is left, and answers where that was, or nil if
    /// a load has started a run of its own. After a load with none waiting, or none that is in the resource, it goes to
    /// `lastLocation`.
    private func goToWaitingLocations(afterLoad: Bool, run: Int) async -> PageLocation? {
        while run == moveRun, !isCleared {
            let waiting = waitingLocations.last
            guard let next = waiting ?? (afterLoad ? PendingLocation(order: 0, location: lastLocation, animated: false) : nil) else {
                break
            }

            // A move made before the scroll view has the page's size is undone as the size comes (`NativeSizeSettle`).
            // The start has nowhere to be sent back from.
            if !waitedForNativeSize, !next.location.isStart {
                let settled = await NativeSizeSettle.wait(for: webView, vertically: viewModel.scroll)
                guard run == moveRun else { break }
                waitedForNativeSize = true
                if !settled {
                    log(.info, "a move goes before the scroll view has the page's size, in \(spread.first.link.href)")
                }
                guard waitingLocations.last?.order == waiting?.order else { continue }
            }

            // The scroll view hears of the page's scroll late, and tells the page that place: a move made in between is
            // undone, back to the one before it. A move the scroll view makes itself has its own wait
            // (`waitForScriptScroll`).
            if !isMadeByScrollView(next.location) {
                await waitBeforeJump(from: waitingLocations.compactMap(\.move).min())
                guard run == moveRun else { break }
                guard waitingLocations.last?.order == waiting?.order else { continue }
            }

            let place = next.location.testDescription
            // Tests only (`EPUBNavigatorViewController.reportsMoveAfterLoad`): where the move below goes.
            if
                afterLoad,
                let report = EPUBNavigatorViewController.reportsMoveAfterLoad,
                let navigator = delegate as? EPUBNavigatorViewController
            {
                report(navigator, spread.first.link.href, place)
            }

            let number = waiting == nil ? beginMove() : nil
            let found = await move(to: next.location, animated: next.animated, named: afterLoad ? "the load's move to \(place)" : "a move to \(place)")
            guard run == moveRun else {
                endMove(number)
                break
            }
            lastJumpEnded = Date()
            // Found, it takes the place of those asked for before it.
            let made = waitingLocations.filter { found == true ? $0.order <= next.order : $0.order == next.order }
            landMoves(Set((made.map(\.move) + [number]).compactMap { $0 }))
            if found == true {
                lastLocation = next.location
                unansweredLocations.removeAll { $0.order < next.order }
            }
            if waitingLocations.last?.order == waiting?.order, found == true || waiting == nil { break }
            if found != true, let waiting {
                if found == nil || isPartway { unansweredLocations.append(waiting) }
                waitingLocations.removeAll { $0.order == waiting.order }
            }
        }

        guard run == moveRun else { return nil }
        waitingLocations.removeAll()
        isMoving = false
        didCompleteGoTo()
        return lastLocation
    }

    /// When the page's last move to a location ended. Nil once the wait for it is over.
    private var lastJumpEnded: Date?

    /// Waits until the page's last move has landed. After another jump, or a script that moved the page, also until the
    /// page has drawn a few frames: what it was told of the first can still be on its way. At most 1 s: a busy page
    /// couldn't make the next move either.
    ///
    /// `first` is the first move of those the jump takes the place of, itself among them: only what was asked for before
    /// it is waited for. Nil for a load's own move, which nothing goes before.
    private func waitBeforeJump(from first: Int?) async {
        let isAfterJump = lastJumpEnded.map { Date().timeIntervalSince($0) < 1 } ?? false
        lastJumpEnded = nil
        let run = moveRun
        var isOver = false
        let landing = Task { @MainActor in
            await waitForMoves(upTo: (first ?? 0) - 1)
            let isUnheard = isLandingUnheard
            let script = lastScript.flatMap { !viewModel.scroll && Date().timeIntervalSince($0.at) < 1 ? $0 : nil }
            lastScript = nil
            if isAfterJump || isUnheard || script != nil, !isCleared, !Task.isCancelled {
                _ = await placeOnceLanded()
                if isAfterJump || script.map({ $0.scrollsBefore != scrolls }) ?? false {
                    await drawFrames()
                }
            }
            isOver = true
        }
        let limit = Date().addingTimeInterval(1)
        while !isOver, run == moveRun, !isCleared, !Task.isCancelled, Date() < limit {
            try? await Task.sleep(seconds: 0.005)
        }
        landing.cancel()
    }

    /// Waits until the moves asked for before a turn have been made, however long the page takes: the turn counts from
    /// there. One still to be asked for, in a chapter just come to, is waited for at most 2 s. A document that loads
    /// again may take long, and isn't waited for. A jump newer than `lastJump` ends the wait: the turn gives way to it.
    private func waitForJumpsUnderWay(upTo lastJump: Int) async {
        let limit = Date().addingTimeInterval(2)
        while jumps <= lastJump, isMoving && !isLoadingAgain || isArriving && Date() < limit, !isCleared, !Task.isCancelled {
            try? await Task.sleep(seconds: 0.005)
        }
    }

    /// Waits until the page has drawn a few frames, at most `EndPut.frameBound`. Out of a window it draws none, and
    /// this doesn't wait.
    private func drawFrames() async {
        guard !isCleared, !Task.isCancelled, webView.window != nil else { return }
        _ = try? await webView.callAsyncJavaScript(
            """
            const bound = new Promise((over) => setTimeout(over, \(EndPut.frameBound)));
            const drawn = (async () => {
              for (let i = 0; i < \(EndPut.frames); i++) { await new Promise((next) => requestAnimationFrame(next)); }
            })();
            await Promise.race([drawn, bound]);
            """,
            contentWorld: .page
        )
    }

    /// Moves the loaded page, with the name `reportsNativeScroll` gives the move. False if the location isn't in it,
    /// nil if the page didn't say.
    private func move(to location: PageLocation, animated: Bool, named name: String) async -> Bool? {
        if endHolding != nil { endHold(stop: "a move") }
        placeChanges += 1
        nativeScroll.moveStarted(name)
        defer { nativeScroll.moveEnded(name, at: Date()) }
        switch location {
        case let .locator(locator):
            return await go(to: locator, animated: animated)
        case .start:
            return await scroll(toProgression: 0, animated: animated)
        case .end:
            return await scroll(toProgression: 1, animated: animated)
        }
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
    private func go(to locator: Locator, animated: Bool) async -> Bool? {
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
        if isMadeByScrollView(progression) {
            let run = moveRun
            let arrival = await waitForScriptScroll()
            // Cleared meanwhile, the scroll view may be another spread's by now. Loading again, it is the new load's.
            guard !isCleared, run == moveRun else { return false }
            putScrollView(atTheEnd: progression == 1)
            if let arrival {
                // The page hasn't answered. The script's scroll can still come once it does, over this one.
                let changes = placeChanges
                Task { @MainActor in
                    await arrival.value
                    // The two can agree on this edge before the script's scroll has come.
                    await drawFrames()
                    guard !isCleared, run == moveRun, changes == placeChanges else { return }
                    putScrollView(atTheEnd: progression == 1)
                }
            }
            return true
        } else {
            await scrollByScript(toProgression: progression, animated: animated)
            return true
        }
    }

    private func scrollByScript(toProgression progression: Double, animated: Bool) async {
        scriptScrolled = true
        await evaluateNow("readium.scrollToPosition('\(progression)', '\(viewModel.readingProgression.rawValue)', \(animated))")
    }

    /// Whether the scroll view goes there itself, beside the page's script.
    private func isMadeByScrollView(_ progression: Double) -> Bool {
        viewModel.scroll && !viewModel.verticalText && [0, 1].contains(progression)
    }

    private func isMadeByScrollView(_ location: PageLocation) -> Bool {
        switch location {
        case .start, .end:
            return isMadeByScrollView(0)
        case let .locator(locator):
            return locator.text.highlight == nil
                && (locator.locations.fragments.first ?? "").isEmpty
                && isMadeByScrollView(locator.locations.progression ?? 0)
        }
    }

    private func putScrollView(atTheEnd: Bool) {
        var contentOffset = scrollView.contentOffset
        contentOffset.y = atTheEnd
            ? scrollView.contentSize.height - scrollView.bounds.height + scrollView.contentInset.bottom
            : -scrollView.contentInset.top
        scrollView.contentOffset = contentOffset
    }

    /// Counts the moves, the turns and the user's drags.
    private var placeChanges = 0

    /// Whether the page's script has scrolled since the scroll view was last seen to agree with it.
    private var scriptScrolled = false

    /// The script's scroll reaches the scroll view after the script has answered. Set before it arrives, the scroll
    /// view's offset would be undone by it. Waits at most 0.3 s, and answers the wait still to be over if the page is
    /// too busy to say.
    private func waitForScriptScroll() async -> Task<Void, Never>? {
        guard scriptScrolled else { return nil }
        var isOver = false
        let arrival = Task { @MainActor in
            await scriptScrollArrives()
            isOver = true
        }
        let limit = Date().addingTimeInterval(0.3)
        while !isOver, !isCleared, !Task.isCancelled, Date() < limit {
            try? await Task.sleep(seconds: 0.005)
        }
        return isOver ? nil : arrival
    }

    /// Waits until the scroll view is where the page's script says it is, at most 0.3 s from its first answer.
    private func scriptScrollArrives() async {
        var limit: Date?
        while !isCleared {
            guard let y = await (try? evaluateScript("window.scrollY").get()) as? NSNumber else { return }
            let distance = scrollView.contentOffset.y - CGFloat(y.doubleValue)
            // Only at the start is the scroll view in its inset. Further on, that far apart is a scroll still to come.
            if abs(distance) < 1 || (y.doubleValue < 1 && abs(distance + scrollView.contentInset.top) < 1) { break }
            let end = limit ?? Date().addingTimeInterval(0.3)
            limit = end
            guard Date() < end else { break }
            try? await Task.sleep(seconds: 0.01)
        }
        scriptScrolled = false
    }

    /// Scrolls at the tag with ID `tagID`.
    @discardableResult
    private func scroll(toTagID tagID: String, animated: Bool) async -> Bool? {
        scriptScrolled = true
        let result = await evaluateNow("readium.scrollToId(\'\(tagID)\', \(animated));")
        switch result {
        case let .success(value):
            return (value as? Bool) ?? false
        case let .failure(error):
            log(.error, error)
            return nil
        }
    }

    /// Scrolls at the snippet matching the given text context.
    @discardableResult
    private func scroll(toLocator locator: Locator, animated: Bool) async -> Bool? {
        guard let json = try? locator.jsonString() else {
            return false
        }
        scriptScrolled = true
        let result = await evaluateNow("readium.scrollToLocator(\(json), \(animated));")
        switch result {
        case let .success(value):
            return (value as? Bool) ?? false
        case let .failure(error):
            log(.error, error)
            return nil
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
        placeChanges += 1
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
