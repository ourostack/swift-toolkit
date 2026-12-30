//
//  Copyright 2026 Readium Foundation. All rights reserved.
//  Use of this source code is governed by the BSD-style license
//  available in the top-level LICENSE file of the project.
//

import ReadiumShared
import UIKit

enum PageLocation: Equatable {
    case start
    case end
    case locator(Locator)

    init(_ locator: Locator?) {
        self = locator.map { .locator($0) }
            ?? .start
    }

    var isStart: Bool {
        switch self {
        case .start:
            return true
        case let .locator(locator):
            // A heading or words are named without a progression, and can be anywhere.
            return locator.locations.progression ?? 0 == 0
                && locator.locations.fragments.allSatisfy(\.isEmpty)
                && locator.text.highlight == nil
        default:
            return false
        }
    }
}

protocol PageView {
    /// Moves the page to the given internal location.
    func go(to location: PageLocation, animated: Bool) async

    /// Whether this page is the one in view (`PaginationView.currentIndex`) or one loaded beside it, told as it is
    /// laid out and each time the page in view changes. A page beside it is out of sight: nothing in it should move.
    func setInView(_ inView: Bool)
}

extension PageView {
    func setInView(_ inView: Bool) {}
}

protocol PaginationViewDelegate: AnyObject {
    /// Creates the page view for the page at given index.
    func paginationView(_ paginationView: PaginationView, pageViewAtIndex index: Int) -> (UIView & PageView)?

    /// Called when the page views were updated.
    func paginationViewDidUpdateViews(_ paginationView: PaginationView)

    /// Returns the number of positions (as in `Publication.positionList`) in the page view at given index.
    func paginationView(_ paginationView: PaginationView, positionCountAtIndex index: Int) -> Int
}

final class PaginationView: UIView, Loggable {
    weak var delegate: PaginationViewDelegate?

    /// Total number of page views to be paginated.
    private(set) var pageCount: Int = 0

    /// Index of the page currently being displayed.
    private(set) var currentIndex: Int = 0

    /// Direction for the reading progression.
    private(set) var readingProgression: ReadingProgression = .ltr

    /// Pre-loaded page views, indexed by their position.
    private(set) var loadedViews: [Int: UIView & PageView] = [:]

    /// Number of positions (as in `Publication.positionList`) to preload before and after the
    /// current page.
    private var preloadPreviousPositionCount: Int
    private var preloadNextPositionCount: Int

    /// Whether the app asked for neighbours after the open (`setPreload`): a turn into the resource beside then keeps
    /// the one it left as its neighbour (`setCurrentIndex`).
    private var neighboursAskedFor = false

    /// Changes how many positions load beside the page in view, from now on: the neighbours now inside them load after
    /// whatever is loading, and a page view outside them is taken down. A page in view is always reported before its
    /// neighbours load (`loadNextPage`), so neighbours asked for once the page shows never hold it. Asked again for
    /// the counts it has, it does nothing.
    func setPreload(previous: Int, next: Int) {
        guard !neighboursAskedFor || previous != preloadPreviousPositionCount || next != preloadNextPositionCount else {
            return
        }
        neighboursAskedFor = previous + next > 0
        preloadPreviousPositionCount = previous
        preloadNextPositionCount = next
        guard !isEmpty else {
            return
        }
        let lastIndex = scheduleLoadPages(from: currentIndex, upToPositionCount: next, direction: .forward, location: .start)
        let firstIndex = scheduleLoadPages(from: currentIndex, upToPositionCount: previous, direction: .backward, location: .end)
        flushViews(outside: firstIndex ... lastIndex)
        if !loadingPages {
            loadPages()
        }
    }

    private func flushViews(outside kept: ClosedRange<Int>) {
        for (i, view) in loadedViews where !kept.contains(i) {
            view.removeFromSuperview()
            loadedViews.removeValue(forKey: i)
        }
        loadingIndexQueue.removeAll { !kept.contains($0.index) }
    }

    /// Queue of page index to be loaded next.
    private var loadingIndexQueue: [(index: Int, location: PageLocation)] = []

    /// Returns whether the page views are loaded.
    var isEmpty: Bool {
        loadedViews.isEmpty
    }

    /// Return the currently presented page view from the Views array.
    var currentView: (UIView & PageView)? {
        loadedViews[currentIndex]
    }

    /// Loaded page views in reading order.
    private var orderedViews: [UIView & PageView] {
        var orderedViews = loadedViews
            .sorted { $0.key < $1.key }
            .map(\.value)

        if readingProgression == .rtl {
            orderedViews.reverse()
        }

        return orderedViews
    }

    private let scrollView = UIScrollView()

    /// Set while a transition animation is in progress to prevent
    /// `layoutSubviews` from resetting `contentOffset` and interrupting the
    /// animation.
    private var isAnimatingContentOffset = false

    /// Keeps touches from the page views while the navigator moves. Shutting
    /// off `isUserInteractionEnabled` would do it too, but it also takes first
    /// responder from the page's web view, and turning it back on hands it
    /// back: each change reloads the keyboard's input views on the main
    /// thread. Here no touch reaches the pages, and first responder stays put.
    var blocksTouches = false

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        blocksTouches ? nil : super.hitTest(point, with: event)
    }

    /// Allows the scroll view to scroll.
    var isScrollEnabled: Bool {
        didSet { scrollView.isScrollEnabled = isScrollEnabled }
    }

    init(
        frame: CGRect,
        preloadPreviousPositionCount: Int,
        preloadNextPositionCount: Int,
        isScrollEnabled: Bool
    ) {
        self.preloadPreviousPositionCount = preloadPreviousPositionCount
        self.preloadNextPositionCount = preloadNextPositionCount
        self.isScrollEnabled = isScrollEnabled

        super.init(frame: frame)

        scrollView.delegate = self
        scrollView.frame = bounds
        scrollView.autoresizingMask = [.flexibleHeight, .flexibleWidth]
        scrollView.isPagingEnabled = true
        scrollView.bounces = false
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.isScrollEnabled = isScrollEnabled
        addSubview(scrollView)

        // Adds an empty view before the scroll view to have a consistent behavior on all iOS
        // versions, regarding to the content inset adjustements. Even if
        // `automaticallyAdjustsScrollViewInsets` is not set to false on the navigator's parent
        // view controller, the scroll view insets won't be adjusted if the scroll view is not the
        // first child in the subviews hierarchy.
        insertSubview(UIView(frame: .zero), at: 0)
        // Prevents the content from jumping down when the status bar is toggled
        scrollView.contentInsetAdjustmentBehavior = .never
    }

    @available(*, unavailable)
    required init?(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        guard !loadedViews.isEmpty else {
            scrollView.contentSize = bounds.size
            return
        }

        let size = scrollView.bounds.size
        scrollView.contentSize = CGSize(width: size.width * CGFloat(pageCount), height: size.height)

        placeViews()

        if !isAnimatingContentOffset {
            scrollView.contentOffset.x = xOffsetForIndex(currentIndex)
        }
    }

    /// Whether a neighbour waits beneath the page in view (`EPUBNavigatorViewController.neighboursWaitBeneath`).
    var neighboursWaitBeneath = false {
        didSet {
            if neighboursWaitBeneath != oldValue { setNeedsLayout() }
        }
    }

    /// Each page view at its index, side by side; with `neighboursWaitBeneath`, the neighbours beneath the page in view,
    /// all but transparent, as in `WebViewPark`, and out of reach of accessibility.
    private func placeViews() {
        for (index, view) in loadedViews {
            let beneath = neighboursWaitBeneath && index != currentIndex
            view.frame = CGRect(origin: CGPoint(x: xOffsetForIndex(beneath ? currentIndex : index), y: 0), size: scrollView.bounds.size)
            view.alpha = beneath ? 0.01 : 1
            view.accessibilityElementsHidden = beneath
            // The flag alone doesn't reach a web view's page, whose elements come from its own process (gatefold#357).
            view.accessibilityElements = beneath ? [] : nil
            if beneath {
                scrollView.sendSubviewToBack(view)
            }
        }
    }

    override func willMove(toSuperview newSuperview: UIView?) {
        super.willMove(toSuperview: newSuperview)

        // Taken out, it makes no more pages: this is the only place that lets go of them, so one made later (a jump still
        // finding its place as the app takes the navigator down) would keep its web view for good (Gatefold's anyhoo#116).
        isDetached = newSuperview == nil

        if newSuperview == nil {
            // Remove all spread views to break retain cycles
            for (_, view) in loadedViews {
                view.removeFromSuperview()
            }
            loadedViews.removeAll()
        }
    }

    /// Set once the view is taken out of its superview, until it is put in one again.
    private var isDetached = false

    override func didMoveToWindow() {
        super.didMoveToWindow()

        if window == nil {
            loadPagesTask.cancel()
        } else {
            loadPages()
        }
    }

    /// Returns the x offset to the page view with given index in the scroll view.
    private func xOffsetForIndex(_ index: Int) -> CGFloat {
        (readingProgression == .rtl)
            ? scrollView.contentSize.width - (CGFloat(index + 1) * scrollView.bounds.width)
            : scrollView.bounds.width * CGFloat(index)
    }

    /// Reloads the pagination with the given total number of pages and current index.
    ///
    /// - Parameters:
    ///   - index: Index of the page to be displayed after reloading the pagination.
    ///   - location: Location to be displayed in the page.
    ///   - pageCount: Total number of pages in the pagination view.
    ///   - readingProgression: Direction of reading progression.
    func reloadAtIndex(_ index: Int, location: PageLocation, pageCount: Int, readingProgression: ReadingProgression) {
        precondition(pageCount >= 1)
        precondition(0 ..< pageCount ~= index)

        self.pageCount = pageCount
        self.readingProgression = readingProgression

        for (_, view) in loadedViews {
            view.removeFromSuperview()
        }
        loadedViews.removeAll()
        loadingIndexQueue.removeAll()

        setCurrentIndex(index, location: location)
    }

    /// Updates the current and pre-loaded views.
    private func setCurrentIndex(_ index: Int, location: PageLocation? = nil) {
        guard isEmpty || index != currentIndex else {
            return
        }

        // If no explicit location is given, we'll load either the beginning or the end of the
        // resource depending on the last index. This allows to navigate backward across resources,
        // starting from the end of each previous resource.
        let movingBackward = (currentIndex - 1 == index)
        let location = location ?? (movingBackward ? .end : .start)

        // Neighbours asked for after the open: a turn into the resource beside keeps the one it left as its neighbour,
        // and loads none. Just across a resource's start, a turn back is the likelier next crossing, and the one ahead
        // loaded now, during the turn, would be dropped as soon as the app asked for the one left again (Gatefold's
        // iPad probe 47772607054).
        if neighboursAskedFor, !isEmpty, abs(index - currentIndex) == 1, loadedViews[currentIndex] != nil {
            (preloadPreviousPositionCount, preloadNextPositionCount) = index > currentIndex ? (1, 0) : (0, 1)
        }

        currentIndex = index
        for (i, view) in loadedViews {
            view.setInView(i == index)
        }
        placeViews()

        // To make sure that the views the most likely to be visible are loaded first, we first load
        // the current one, then the next ones and to finish the previous ones.
        // The current one goes first, ahead of neighbours still queued from the page before.
        loadingIndexQueue.removeAll { $0.index == index }
        loadingIndexQueue.insert((index: index, location: location), at: 0)
        let lastIndex = scheduleLoadPages(from: index, upToPositionCount: preloadNextPositionCount, direction: .forward, location: .start)
        let firstIndex = scheduleLoadPages(from: index, upToPositionCount: preloadPreviousPositionCount, direction: .backward, location: .end)

        // Flushes the views that are not needed anymore, and the loads queued for them.
        flushViews(outside: firstIndex ... lastIndex)

        loadPages()
    }

    private func loadPages() {
        loadingPages = true
        loadPagesTask.replace { @MainActor in
            await loadNextPage(reportsAfter: true)
            guard !Task.isCancelled else {
                return
            }
            loadingPages = false
            delegate?.paginationViewDidUpdateViews(self)
        }
    }

    private var loadPagesTask: Task<Void, Never>?
    /// A run through the queue is under way: neighbours asked for (`setPreload`) join its queue, after its page.
    private var loadingPages = false

    /// Loads the queued page views in turn. `reportsAfter`: the first one, the page in view, is reported as soon as it
    /// has loaded when neighbours are still queued behind it, so they never hold it. A run replaced (`loadPages`) loads
    /// nothing more once its page is done: the run that replaced it goes through the queue, one page at a time.
    private func loadNextPage(reportsAfter: Bool = false) async {
        guard !Task.isCancelled, !isDetached, let (index, location) = loadingIndexQueue.popFirst() else {
            return
        }

        if
            loadedViews[index] == nil,
            let view = delegate?.paginationView(self, pageViewAtIndex: index)
        {
            loadedViews[index] = view
            view.setInView(index == currentIndex)
            scrollView.addSubview(view)
            setNeedsLayout()
        }

        guard let view = loadedViews[index] else {
            return
        }

        await view.go(to: location, animated: false)
        if reportsAfter, !loadingIndexQueue.isEmpty {
            delegate?.paginationViewDidUpdateViews(self)
        }
        await loadNextPage()
    }

    /// Queue views to be loaded until reaching the given number of pre-loaded positions.
    ///
    /// - Parameters:
    ///   - positionCount: Number of positions to pre-load before stopping.
    ///   - sourceIndex: Starting page index from which to pre-load the views.
    ///   - direction: The direction in which to load the views from the sourceIndex.
    /// - Returns: The last page index to be loaded after reaching the requested number of positions.
    private func scheduleLoadPages(from sourceIndex: Int, upToPositionCount positionCount: Int, direction: PageIndexDirection, location: PageLocation) -> Int {
        let index = sourceIndex + direction.rawValue
        guard
            positionCount > 0,
            scheduleLoadPage(at: index, location: location),
            let indexPositionCount = delegate?.paginationView(self, positionCountAtIndex: index)
        else {
            return sourceIndex
        }

        return scheduleLoadPages(
            from: index,
            upToPositionCount: positionCount - indexPositionCount,
            direction: direction,
            location: location
        )
    }

    /// Queue a page to be loaded at the given index, if it's not already loaded.
    ///
    /// - Returns: Whether page is or will be loaded.
    @discardableResult
    private func scheduleLoadPage(at index: Int, location: PageLocation) -> Bool {
        guard 0 ..< pageCount ~= index else {
            return false
        }

        loadingIndexQueue.removeAll { $0.index == index }
        loadingIndexQueue.append((index: index, location: location))
        return true
    }

    private enum PageIndexDirection: Int {
        case forward = 1
        case backward = -1
    }

    // MARK: - Navigation

    /// Go to the page view with given index.
    ///
    /// - Parameters:
    ///   - index: The index to move to.
    ///   - location: The location to move the future current page view to.
    /// - Returns: Whether the move is possible.
    func goToIndex(_ index: Int, location: PageLocation, options: NavigatorGoOptions) async -> Bool {
        guard 0 ..< pageCount ~= index else {
            return false
        }

        let shouldAnimate = options.animated && !UIAccessibility.isReduceMotionEnabled

        if currentIndex == index {
            await scrollToView(at: index, location: location, animated: shouldAnimate)
        } else if abs(currentIndex - index) == 1 {
            await slideToView(at: index, location: location, animated: shouldAnimate)
        } else {
            await fadeToView(at: index, location: location, animated: shouldAnimate)
        }
        return true
    }

    /// Snapshots taken to cover a slide (`slideToView`), for tests.
    private(set) var slideSnapshotsTaken = 0

    /// The app covers a slide to the resource beside with its own view (`EPUBNavigatorViewController.appCoversSlides`).
    var appCoversSlides = false

    private func slideToView(at index: Int, location: PageLocation, animated: Bool) async {
        let fromOffset = scrollView.contentOffset
        let targetOffset = CGPoint(x: xOffsetForIndex(index), y: fromOffset.y)
        let translationX = fromOffset.x - targetOffset.x

        // We use a snapshot of the current view for two reasons:
        //
        // 1. The current view might get flushed when calling
        //    `setCurrentIndex()`, but we want to keep it on the screen during
        //    the animation.
        // 2. A workaround for visual glitches, see https://github.com/readium/swift-toolkit/issues/737#issuecomment-4090386881
        //
        // A view that shows nothing in its window (a navigator laid out off screen) has nothing to cover, and the
        // snapshot waits on the render server on the main thread, 393 to 1252 ms on CI's simulator.
        // An app that covers the slide itself (`appCoversSlides`) needs neither the snapshot nor the wait behind it.
        let covered = showsInWindow && !appCoversSlides
        var snapshot: UIView?
        if covered {
            slideSnapshotsTaken += 1
            snapshot = snapshotView(afterScreenUpdates: false)
            if let snapshot {
                snapshot.frame = bounds
                addSubview(snapshot)
            } else {
                log(.warning, "Could not take a snapshot before sliding to view at index \(index); page transition may flash")
            }
        }

        isAnimatingContentOffset = true
        scrollView.isScrollEnabled = false

        defer {
            snapshot?.removeFromSuperview()
            isAnimatingContentOffset = false
            scrollView.isScrollEnabled = isScrollEnabled
        }

        print("RACE slides to \(index)")
        setCurrentIndex(index, location: location)

        scrollView.contentOffset = fromOffset

        if animated {
            await animate(duration: 0.3) {
                snapshot?.transform = CGAffineTransform(translationX: translationX, y: 0)
                self.scrollView.contentOffset = targetOffset
            }
        } else {
            scrollView.contentOffset = targetOffset
        }

        // There are visual glitches when scrolling web views into view.
        // To prevent these, we wait a few ms before removing the snapshot.
        // See https://github.com/readium/swift-toolkit/issues/737#issuecomment-4090386881
        if !animated, covered {
            try? await Task.sleep(seconds: 0.1)
        }
    }

    /// Whether any of this view shows in its window.
    var showsInWindow: Bool {
        guard let window, !isHidden, alpha > 0 else {
            return false
        }
        return convert(bounds, to: window).intersects(window.bounds)
    }

    private func fadeToView(at index: Int, location: PageLocation, animated: Bool) async {
        func fade(to alpha: CGFloat) async {
            await animate(duration: animated ? 0.15 : 0) {
                self.alpha = alpha
            }
        }

        await fade(to: 0)
        await scrollToView(at: index, location: location, animated: false)
        await fade(to: 1)
    }

    private func scrollToView(at index: Int, location: PageLocation, animated: Bool) async {
        guard currentIndex != index else {
            if let view = currentView {
                await view.go(to: location, animated: animated)
            }
            return
        }

        scrollView.isScrollEnabled = isScrollEnabled
        setCurrentIndex(index, location: location)

        scrollView.scrollRectToVisible(CGRect(
            origin: CGPoint(
                x: xOffsetForIndex(index),
                y: scrollView.contentOffset.y
            ),
            size: scrollView.frame.size
        ), animated: animated)
    }

    private func animate(duration: TimeInterval, animations: @escaping () -> Void) async {
        if duration > 0 {
            await withCheckedContinuation { continuation in
                UIView.animate(
                    withDuration: duration,
                    animations: animations,
                    completion: { _ in
                        continuation.resume()
                    }
                )
            }
        } else {
            animations()
        }
    }
}

extension PaginationView: UIScrollViewDelegate {
    // We disable the scroll once the user releases the drag to prevent scrolling through more than 1 resource at a
    // time. Otherwise, because the pagination view's scroll view would have the focus during the scroll gesture, the
    // scrollable content of the resources would be skipped.
    // Note: using this approach might provide a better experience:
    // https://oleb.net/blog/2014/05/scrollviews-inside-scrollviews/

    func scrollViewWillEndDragging(_ scrollView: UIScrollView, withVelocity velocity: CGPoint, targetContentOffset: UnsafeMutablePointer<CGPoint>) {
        scrollView.isScrollEnabled = false
    }

    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
        scrollView.isScrollEnabled = isScrollEnabled
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate {
            scrollView.isScrollEnabled = isScrollEnabled
        }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        // A programmatic slide animation sets isScrollEnabled = false and drives the
        // content offset directly. If a delegate callback fires during or just after
        // that window it could call setCurrentIndex with a stale offset, so we bail out.
        guard !isAnimatingContentOffset else { return }

        scrollView.isScrollEnabled = isScrollEnabled

        let currentOffset = (readingProgression == .rtl)
            ? scrollView.contentSize.width - (scrollView.contentOffset.x + scrollView.frame.width)
            : scrollView.contentOffset.x

        let newIndex = Int(round(currentOffset / scrollView.frame.width))
        setCurrentIndex(newIndex)
    }
}
