//
//  Copyright 2026 Readium Foundation. All rights reserved.
//  Use of this source code is governed by the BSD-style license
//  available in the top-level LICENSE file of the project.
//

import ReadiumShared
@preconcurrency import WebKit

protocol EPUBSpreadViewDelegate: AnyObject {
    /// Returns the content inset the spread view should use.
    func spreadViewContentInset(_ spreadView: EPUBSpreadView) -> UIEdgeInsets

    /// Called when the spread view finished loading.
    func spreadViewDidLoad(_ spreadView: EPUBSpreadView) async

    /// Called when the user tapped on an external link.
    func spreadView(_ spreadView: EPUBSpreadView, didTapOnExternalURL url: URL)

    /// Called when the user tapped on an internal link.
    func spreadView(_ spreadView: EPUBSpreadView, didTapOnInternalLink href: String, clickEvent: ClickEvent?)

    /// Called when the user tapped on a decoration.
    func spreadView(_ spreadView: EPUBSpreadView, didActivateDecoration id: Decoration.Id, inGroup group: DecorationGroup, frame: CGRect?, point: CGPoint?)

    /// Called when the text selection changes.
    func spreadView(_ spreadView: EPUBSpreadView, selectionDidChange text: Locator.Text?, frame: CGRect)

    /// Called when the pages visible in the spread changed.
    func spreadViewPagesDidChange(_ spreadView: EPUBSpreadView)

    /// Called when the spread view needs to present a view controller.
    func spreadView(_ spreadView: EPUBSpreadView, present viewController: UIViewController)

    /// Called when the user triggered an input pointer event.
    func spreadView(_ spreadView: EPUBSpreadView, didReceive event: PointerEvent)

    /// Called when the user triggered an input key event.
    func spreadView(_ spreadView: EPUBSpreadView, didReceive event: KeyEvent)

    /// Called when WKWebview terminates
    func spreadViewDidTerminate()

    /// Called when the spread's load moves on: its document answered, its script's load message, its own navigation
    /// failing, or the spread taken down.
    func spreadView(_ spreadView: EPUBSpreadView, loadDid event: EPUBNavigatorViewController.SpreadLoadEvent)

    /// Called when WebKit's edit menu is about to show on the spread's page.
    @available(iOS 16.4, *)
    func spreadView(_ spreadView: EPUBSpreadView, willPresentEditMenu animator: any UIEditMenuInteractionAnimating)
}

class EPUBSpreadView: UIView, Loggable, PageView {
    weak var delegate: EPUBSpreadViewDelegate?
    let viewModel: EPUBNavigatorViewModel
    let spread: EPUBSpread
    private(set) var focusedResource: ReadingOrder.Index?

    let webView: WebView

    private var lastClick: ClickEvent?

    weak var activityIndicatorView: UIActivityIndicatorView?
    /// Stops the spinner of a spread that never begins loading.
    private lazy var activityIndicatorTimeout = LoadingIndicatorTimeout { [weak self] in
        guard let self else {
            return
        }
        spinnerGaveUp()
    }

    /// The spinner of a spread that never began loading stops (`activityIndicatorTimeout`).
    func spinnerGaveUp() {
        trace("stopping activity indicator because spread \(spread.first.link.href) did not load")
        activityIndicatorView?.stopAnimating()
        loadDid(.spinnerStopped)
    }

    /// Whether the loading spinner turns (`EPUBNavigatorViewController.animatesLoadingIndicator`). Off, it is paused
    /// where it stands: its layer's clock stops, so it draws no frame, but it still starts and stops with the load
    /// and `isAnimating` still says the spread is loading. On again, it turns.
    var animatesLoadingIndicator = true {
        didSet { refreshActivityIndicator() }
    }

    /// Whether this spread is the one in view, not one loaded beside it (`PageView.setInView`). Beside it, off screen,
    /// its spinner is paused the same way, for as long as it loads: the chapter an app keeps loaded beside the page
    /// turned its spinner unseen for the whole of its load, 7.5 s on Gatefold's CI (main run 47898273044). It turns if
    /// the spread comes into view still loading.
    private(set) var isInView = true

    func setInView(_ inView: Bool) {
        guard inView != isInView else { return }
        isInView = inView
        refreshActivityIndicator()
    }

    private func refreshActivityIndicator() {
        activityIndicatorView?.layer.speed = animatesLoadingIndicator && isInView ? 1 : 0
    }

    private(set) var isSpreadLoaded = false

    /// This spread's id, its own for as long as the app runs: an app tells one spread's load from the next by it.
    let loadID = SpreadLoadIDs.next()

    private var spreadLoadTask: Task<Void, Never>?

    /// Whether the spread's script has ever said it had loaded: a document that begins after that is another load.
    /// `isSpreadLoaded` comes later, with the task that takes the load in.
    private var hasSaidItLoaded = false

    required init(
        viewModel: EPUBNavigatorViewModel,
        spread: EPUBSpread,
        scripts: [WKUserScript]
    ) {
        self.viewModel = viewModel
        self.spread = spread

        // A spread that reuses web views loads in the one its predecessor let go, whose page process is running
        // (`WebViewReuse`); a cold process would hold its load for seconds.
        // With none, it loads in the web view made ahead of any navigator (`WarmWebView`), whose process started
        // before the book opened. That web view holds its warm page until this spread's load replaces it, so only a
        // spread that loads with a navigation of its own takes it, and waits for that load's commit as a reused one
        // does.
        let reused = Self.reusesWebView ? viewModel.reusableWebViews.take() : nil
        let warmOrigin = viewModel.warmWebView.keptOrigin
        let warm = reused == nil && Self.reusesWebView ? viewModel.warmWebView.take(for: viewModel) : nil
        webView = (reused ?? warm).map(Self.prepareForReuse) ?? Self.makeWebView(viewModel: viewModel)
        awaitsOwnCommit = reused != nil || warm != nil
        if viewModel.firstSpreadWebView == nil {
            viewModel.firstSpreadWebView = reused != nil ? .reused : warm != nil ? warmOrigin : .new
        }

        super.init(frame: .zero)

        isOpaque = false
        backgroundColor = .clear

        webView.frame = bounds
        webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(webView)
        setupWebView()

        for script in scripts {
            webView.configuration.userContentController.addUserScript(script)
        }
        registerJSMessages()

        NotificationCenter.default.addObserver(self, selector: #selector(voiceOverStatusDidChange), name: UIAccessibility.voiceOverStatusDidChangeNotification, object: nil)

        updateActivityIndicator()
        if WarmPageHold.isComingUp(in: webView) {
            isStillToAsk = true
            warmPageHold = WarmPageHold(in: webView) { [weak self] in
                self?.warmPageHold = nil
                self?.loadSpread()
                self?.isStillToAsk = false
            }
        } else {
            loadSpread()
        }
    }

    /// Set while this spread's load waits for its web view's warm page.
    private(set) var warmPageHold: WarmPageHold?

    /// Whether the spread waits, or was taken down while it waited, to ask for its chapter. Its load then reads as one
    /// still to come (`ownLoadCommitted`, `documentRequest`), so an app waiting on it doesn't take the warm page's end
    /// for its end.
    private var isStillToAsk = false

    /// For tests (`EPUBNavigatorViewController.losesSpreadLoadMessages`): the script's load messages never arrive.
    /// Asked at the first one, once the spread's navigator is its delegate.
    private lazy var losesLoadMessages: Bool = {
        guard let loses = EPUBNavigatorViewController.losesSpreadLoadMessages,
              let navigator = delegate as? EPUBNavigatorViewController
        else {
            return false
        }
        return loses(navigator, spread.first.link.href)
    }()

    deinit {
        NotificationCenter.default.removeObserver(self)
        clear()
    }

    static func makeWebView(viewModel: EPUBNavigatorViewModel) -> WebView {
        let config = WKWebViewConfiguration()
        // Through a slot, as a web view made ahead's requests go (`WebViewSchemeSlot`): once its navigator is done, the
        // web view can go on to the next navigator's server (`WarmWebView.adopt`).
        let slot = WebViewSchemeSlot()
        slot.server = viewModel.server
        config.setURLSchemeHandler(slot, forURLScheme: viewModel.server.scheme)
        config.mediaTypesRequiringUserActionForPlayback = .all
        // A book served by this navigator's scheme loads only its own pages in place (`navigationDecision`), so WebKit's
        // Safe Browsing check guards nothing there, and every navigation waited on it: a median 83 ms, up to 1.4 s as a
        // book opened (Gatefold's probe run 48086690740). A book whose pages come from the web keeps it.
        config.preferences.isFraudulentWebsiteWarningEnabled = viewModel.publication.baseURL != nil

        // Disable the Apple Intelligence Writing tools in the web views.
        // See https://github.com/readium/swift-toolkit/issues/509#issuecomment-2577780749
        if #available(iOS 18.0, *) {
            config.writingToolsBehavior = .none
        }

        return WebView(editingActions: viewModel.editingActions, configuration: config)
    }

    /// Whether this kind of spread gives its web view, once taken down, to the
    /// next spread of its kind, and takes one given. Only for spreads that load
    /// their resource with a navigation of their own.
    class var reusesWebView: Bool {
        false
    }

    /// Clears a web view let go by a spread taken down of everything that spread
    /// set on it, so it starts as a new one would. Its document stays until the
    /// new spread's load replaces it. A web view made ahead (`WarmWebView`) is
    /// cleared the same way of whatever the app set on it.
    private static func prepareForReuse(_ webView: WebView) -> WebView {
        webView.removeFromSuperview()
        let content = webView.configuration.userContentController
        content.removeAllUserScripts()
        content.removeAllScriptMessageHandlers()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        webView.scrollView.delegate = nil
        webView.translatesAutoresizingMaskIntoConstraints = true
        webView.transform = .identity
        webView.alpha = 1
        webView.isHidden = false
        // A web view made ahead may have been parked in a window, faint and untouchable (`WarmWebView`).
        webView.isUserInteractionEnabled = true
        webView.accessibilityElementsHidden = false
        webView.accessibilityElements = nil
        webView.scrollView.contentInset = .zero
        webView.scrollView.setZoomScale(1, animated: false)
        webView.scrollView.setContentOffset(.zero, animated: false)
        return webView
    }

    /// A reused web view still holds the document of the spread before: until
    /// this spread's own load commits, any message is that document's, never
    /// this spread's.
    private(set) var awaitsOwnCommit = false

    /// The navigation that loads this spread's resource, when the spread loads
    /// it with one (`awaitsOwnCommit`).
    var ownLoad: WKNavigation? {
        get { ownLoadState.navigation }
        set { ownLoadState.began(newValue) }
    }

    private let ownLoadState = OwnLoad()

    /// Whether the spread's own load has committed (`OwnLoad`); nil when the
    /// spread loads with no navigation of its own.
    var ownLoadCommitted: Bool? {
        ownLoad == nil && !isStillToAsk ? nil : ownLoadState.committed
    }

    /// Whether the spread's own load failed: unless it loads again, it never will be loaded.
    var ownLoadFailed: Bool {
        ownLoadState.failed
    }

    /// Where the request for this spread's document stands, when the spread
    /// waits on one: whether it reached the navigator's server, and whether
    /// its response finished.
    var documentRequest: DocumentRequests.Request? {
        isStillToAsk
            ? DocumentRequests.Request(reached: false, finished: false)
            : viewModel.server.documentRequest(in: webView)
    }

    /// How far the navigator's server got answering that request, and
    /// whether WebKit stopped it; nil until it reached the server.
    var documentServe: DocumentServe? {
        viewModel.server.documentServe(in: webView)
    }

    /// Whether a new document has been asked for and hasn't begun to arrive.
    private var awaitsNewDocument = false
    private var newDocumentsAsked = 0

    private func newDocumentWasAsked() {
        awaitsNewDocument = true
        newDocumentsAsked += 1
    }

    /// A document stopped loading with an error. WebKit stops one for the next too, and says so just before it says that
    /// the next was asked for. What the page is asked here it answers after both.
    private func documentDidStop() {
        guard !awaitsNewDocument, !isCleared else { return }
        let asked = newDocumentsAsked
        webView.evaluateJavaScript("true") { [weak self] _, _ in
            guard let self, !isCleared, asked == newDocumentsAsked else { return }
            spreadDidFailToLoad()
        }
    }

    /// Called when the spread view is removed from the view hierarchy, to
    /// clear pending operations and retain cycles.
    func clear() {
        // Once only: a second clear, from deinit, would stop the load of the
        // spread that took this web view.
        guard !isCleared else { return }
        isCleared = true
        if let warmPageHold {
            // The warm page goes on loading, for the next spread to wait for in its turn.
            warmPageHold.cancel()
            self.warmPageHold = nil
        } else {
            webView.stopLoading()
        }

        spreadLoadTask?.cancel()
        spreadLoadTask = nil

        // Disable JS messages to break WKUserContentController reference.
        disableJSMessages()

        // The spread will never finish loading now. Resume anyone waiting for
        // it: a waiter's task holds this view, so it would otherwise keep the
        // view and its web view alive forever.
        onSpreadLoadedCallbacks.complete()

        loadDid(.cleared)
    }

    /// Set by `clear()`: the view is being discarded and will not load.
    private(set) var isCleared = false

    func setupWebView() {
        scrollView.alpha = 0

        webView.backgroundColor = UIColor.clear
        scrollView.backgroundColor = UIColor.clear

        webView.allowsBackForwardNavigationGestures = false

        scrollView.showsHorizontalScrollIndicator = false
        scrollView.showsVerticalScrollIndicator = false

        // Prevents the pages from jumping down when the status bar is toggled
        scrollView.contentInsetAdjustmentBehavior = .never

        webView.navigationDelegate = self
        webView.uiDelegate = self
        scrollView.delegate = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    var scrollView: UIScrollView {
        webView.scrollView
    }

    override func willMove(toSuperview newSuperview: UIView?) {
        super.willMove(toSuperview: newSuperview)

        if newSuperview == nil {
            clear()
            giveWebView()
        }
    }

    /// Taken down, a spread that reuses web views gives its own to the next
    /// spread, and lets go of it: nothing it still runs reaches that web view.
    private func giveWebView() {
        guard Self.reusesWebView else { return }
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        scrollView.delegate = nil
        // It waits in the window, so its page process stays visible for the next spread's load (`WebViewPark`).
        let webView = webView
        // Its old document draws nothing from here: laid out again at each size the web view passes through on its way
        // into the next spread, a long chapter in columns held that spread's request 1.6 s (gatefold#1156).
        webView.evaluateJavaScript("document.documentElement.style.display = 'none'")
        WebViewPark.park(webView, from: self)
        viewModel.reusableWebViews.give(webView, letGo: { WebViewPark.unpark(webView) })
    }

    override func didMoveToSuperview() {
        super.didMoveToSuperview()

        if superview != nil {
            enableJSMessages()
            scrollView.delegate = self
        }
    }

    func loadSpread() {
        fatalError("loadSpread() must be implemented in subclasses")
    }

    /// Evaluates the given JavaScript into the resource's HTML page.
    @discardableResult
    func evaluateScript(_ script: String, inHREF href: AnyURL? = nil) async -> Result<Any, Error> {
        await spreadLoaded()
        // Cleared while the script waited: this spread will never load. The
        // same error as when there is no spread to run in, so a caller can run
        // the script again on the spread that replaced this one.
        guard !isCleared else {
            return .failure(EPUBNavigatorViewController.EPUBError.spreadNotLoaded)
        }

        log(.trace, "Evaluate script: \(script)")
        return await withCheckedContinuation { continuation in
            webView.evaluateJavaScript(script) { [weak self] res, error in
                if let error = error {
                    self?.log(.error, error)
                    continuation.resume(returning: .failure(error))
                } else {
                    continuation.resume(returning: .success(res ?? ()))
                }
            }
        }
    }

    /// Called from the JS code when logging a message.
    private func didLog(_ body: Any) {
        guard let body = body as? String else {
            return
        }
        log(.debug, "JavaScript: \(body)")
    }

    /// Called from the JS code when logging an error.
    private func didLogError(_ body: Any) {
        guard let error = body as? [String: Any],
              var message = error["message"] as? String
        else {
            return
        }
        message = "JavaScript: \(message)"

        if let file = error["filename"] as? String, file != "/",
           let line = error["line"] as? Int, line != 0
        {
            log(.error, message, file: file, line: line)
        } else {
            log(.error, message)
        }
    }

    /// Called from the JS code when a tap is detected.
    /// If the JS indicates the tap is being handled within the webview, don't take action,
    /// just save the tap data for use by webView(_ webView:decidePolicyFor:decisionHandler:)
    private func didTap(_ data: Any) {
        userDidInteract()
        guard let clickEvent = ClickEvent(json: data) else {
            return
        }
        lastClick = clickEvent
    }

    /// Called from the JS code when receiving a pointer event.
    private func didReceivePointerEvent(_ data: Any) {
        userDidInteract()
        guard
            let json = data as? [String: Any],
            // FIXME: Really needed?
            let defaultPrevented = json["defaultPrevented"] as? Bool,
            !defaultPrevented,
            // Ignores events on interactive elements
            (json["interactiveElement"] as? String) == nil,
            var event = PointerEvent(json: json)
        else {
            return
        }

        event.location = convertPointToNavigatorSpace(event.location)

        if let targetElement = targetElement(from: json["targetElement"]) {
            event.targetElement = targetElement
        }

        delegate?.spreadView(self, didReceive: event)
    }

    /// Parses the target element JSON produced by `extractTargetElement()` in
    /// gestures.js and builds a `PointerEvent.TargetElement` with coordinates
    /// converted to the spread view's coordinate space.
    private func targetElement(from json: Any?) -> PointerEvent.TargetElement? {
        guard
            let dict = json as? [String: Any],
            let frameDict = dict["frame"] as? [String: Any],
            let x = frameDict["x"] as? Double,
            let y = frameDict["y"] as? Double,
            let width = frameDict["width"] as? Double,
            let height = frameDict["height"] as? Double
        else {
            return nil
        }

        let frame = convertRectToNavigatorSpace(
            CGRect(x: x, y: y, width: width, height: height)
        )

        // In a two-page FXL spread both resources are loaded in separate
        // iframes, so we use `resourceHref` to identify the correct reading
        // order resource.
        let link = (dict["resourceHref"] as? String)
            .flatMap { AnyURL(string: $0) }
            .flatMap { spread.linkWithHREF($0) }
        guard let link else { return nil }

        // Build a locator pointing to the element inside the resource that
        // contains it.
        var locator = Locator(
            href: link.url(),
            mediaType: link.mediaType ?? .xhtml
        )
        if let cssSelector = dict["cssSelector"] as? String {
            locator.locations.cssSelector = cssSelector
        }

        guard let content = contentElement(locator: locator, json: dict) else {
            return nil
        }
        return PointerEvent.TargetElement(frame: frame, content: content)
    }

    private func contentElement(
        locator: Locator,
        json: [String: Any]
    ) -> (any ContentElement)? {
        guard let tag = json["tag"] as? String else {
            return nil
        }

        // Relativize the src URL against the publication base URL so it
        // becomes a publication-relative href. External URLs (http://) or
        // already-relative URLs fall back to the raw value.
        let src: AnyURL? = (json["src"] as? String)
            .flatMap { AnyURL(string: $0) }
            .flatMap { viewModel.publicationBaseURL.relativize($0)?.anyURL ?? $0 }

        // Look up the Link in the publication manifest so the client gets full
        // metadata (media type, etc.). For resources not in the manifest (e.g.
        // external http:// images) we synthesise a plain Link.
        let embeddedLink: Link? = src.flatMap {
            viewModel.publication.linkWithHREF($0) ?? Link(href: $0.string)
        }

        var attributes: [ContentAttribute] = []
        if let label = json["accessibilityLabel"] as? String, !label.isEmpty {
            attributes.append(ContentAttribute(key: .accessibilityLabel, value: label))
        }
        let caption = json["caption"] as? String

        if let embeddedLink {
            switch tag {
            case "img", "svg":
                return ImageContentElement(
                    locator: locator,
                    embeddedLink: embeddedLink,
                    caption: caption,
                    attributes: attributes
                )
            default:
                break
            }
        }

        // Inline SVG fallback.
        if tag == "svg", let html = json["html"] as? String {
            return SVGContentElement(
                locator: locator,
                svg: html,
                caption: caption,
                attributes: attributes
            )
        }

        return nil
    }

    /// Converts the given JavaScript point into a point in the webview's coordinate space.
    func convertPointToNavigatorSpace(_ point: CGPoint) -> CGPoint {
        // To override in subclasses.
        point
    }

    /// Converts the given JavaScript rect into a rect in the webview's coordinate space.
    func convertRectToNavigatorSpace(_ rect: CGRect) -> CGRect {
        // To override in subclasses.
        rect
    }

    // We override the UIResponder touches callbacks to handle taps around the
    // web view.

    override open func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesBegan(touches, with: event)
        userDidInteract()
        on(.down, touches: touches, event: event)
    }

    override open func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesMoved(touches, with: event)
        on(.move, touches: touches, event: event)
    }

    override open func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesCancelled(touches, with: event)
        on(.cancel, touches: touches, event: event)
    }

    override open func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesEnded(touches, with: event)
        on(.up, touches: touches, event: event)
    }

    private func on(_ phase: PointerEvent.Phase, touches: Set<UITouch>, event: UIEvent?) {
        for touch in touches {
            delegate?.spreadView(self, didReceive: PointerEvent(
                pointer: Pointer(touch: touch, event: event),
                phase: phase,
                location: touch.location(in: self),
                modifiers: KeyModifiers(event: event)
            ))
        }
    }

    private func spreadLoadDidStart(_ body: Any) {
        guard !losesLoadMessages else {
            return
        }
        activityIndicatorTimeout.loadDidStart()
    }

    /// Called by the javascript code when the spread contents is fully loaded.
    /// The JS message `spreadLoaded` needs to be emitted by a subclass script, EPUBSpreadView's scripts don't.
    private func spreadDidLoad(_ body: Any) {
        guard !losesLoadMessages else {
            trace("spread \(spread.first.link.href) lost its load messages (losesSpreadLoadMessages)")
            return
        }
        hasSaidItLoaded = true
        spreadLoadTask?.cancel()
        spreadLoadTask = Task { @MainActor in
            // Another load began before this task did.
            guard !Task.isCancelled else { return }
            isSpreadLoaded = true
            loadDid(.loaded)
            applySettings()
            await spreadDidLoad()
            // The document loaded again meanwhile, and that load shows it, once it has moved.
            guard !Task.isCancelled else { return }
            await delegate?.spreadViewDidLoad(self)
            guard !Task.isCancelled else { return }
            onSpreadLoadedCallbacks.complete()
            showSpread()
        }
    }

    /// The load under way doesn't show the spread: a newer one will.
    func dropLoad() {
        spreadLoadTask?.cancel()
    }

    /// The document stopped partway and won't say it has loaded: what there is of it is the spread.
    func loadStoppedPartway() {
        spreadDidLoad([:])
    }

    /// To be overriden to customize the behavior after the spread is loaded.
    func spreadDidLoad() async {}

    /// Called when the document of a loaded spread begins to load again (a script of its own can reload it).
    func spreadWillLoadAgain() {}

    /// Called when the spread's document stopped loading with an error, and no other is on its way.
    func spreadDidFailToLoad() {}

    /// Tells the delegate the spread's load moved on. Nothing more is told once the spread is cleared.
    func loadDid(_ event: EPUBNavigatorViewController.SpreadLoadEvent) {
        guard !isCleared || event == .cleared else { return }
        delegate?.spreadView(self, loadDid: event)
    }

    /// The user touched the spread, dragged it, pressed a key or sent a pointer event: anything the spread does to
    /// the page on its own gives way to him. To be overridden in subclasses.
    func userDidInteract() {}

    private let onSpreadLoadedCallbacks = CompletionList()

    /// Awaits for the spread to be fully loaded.
    func spreadLoaded() async {
        if isSpreadLoaded || isCleared {
            return
        }

        await withCheckedContinuation { continuation in
            whenSpreadLoaded {
                continuation.resume()
            }
        }
    }

    /// Executes the given `callback` when the spread is fully loaded.
    func whenSpreadLoaded(_ callback: @escaping () -> Void) {
        let callback = onSpreadLoadedCallbacks.add(callback)
        if isSpreadLoaded {
            callback()
        }
    }

    func showSpread() {
        activityIndicatorView?.stopAnimating()
        activityIndicatorTimeout.spreadDidShow()
        // Set outright: `UIView.animate` with no duration still adds an opacity animation that UIKit (and XCTest) waits
        // on, run unseen by a spread shown beside the one in view (gatefold's main run 51177000277).
        scrollView.alpha = 1
        // Told after the alpha is set, so an app reading it sees the page.
        loadDid(.shown)
    }

    /// Called by the JavaScript layer when the user selection changed.
    private func selectionDidChange(_ body: Any) {
        if body is NSNull {
            focusedResource = nil
            delegate?.spreadView(self, selectionDidChange: nil, frame: .zero)
            return
        }

        guard
            let selection = body as? [String: Any],
            let hrefString = selection["href"] as? String,
            let href = AnyURL(string: hrefString),
            let text = try? Locator.Text(json: JSONValue(selection["text"])),
            var frame = CGRect(json: selection["rect"])
        else {
            focusedResource = nil
            delegate?.spreadView(self, selectionDidChange: nil, frame: .zero)
            log(.warning, "Invalid body for selectionDidChange: \(body)")
            return
        }

        focusedResource = viewModel.readingOrder.firstIndexWithHREF(href)
        frame.origin = convertPointToNavigatorSpace(frame.origin)
        delegate?.spreadView(self, selectionDidChange: text, frame: frame)
    }

    /// Update webview style to userSettings.
    /// To override in subclasses.
    func applySettings() {
        assert(Thread.isMainThread, "User settings must be updated from the main thread")
    }

    // MARK: - Location and progression.

    /// Current progression in the resource with given href.
    func progression(in index: ReadingOrder.Index) -> ClosedRange<Double> {
        // To be overridden in subclasses if the resource supports a progression.
        0 ... 1
    }

    func go(to location: PageLocation, animated: Bool) async {
        fatalError("go(to:) must be implemented in subclasses")
    }

    enum Direction: CustomStringConvertible {
        case left
        case right

        var description: String {
            switch self {
            case .left: return "left"
            case .right: return "right"
            }
        }
    }

    func go(to direction: Direction, options: NavigatorGoOptions) async -> Bool {
        // The default implementation of a spread view considers that its content is entirely visible on screen.
        false
    }

    func findFirstVisibleElementLocator() async -> Locator? {
        let result = await evaluateScript("readium.findFirstVisibleLocator()")
        do {
            let link = spread.first.link

            guard
                let json = try JSONValue(result.get()),
                let locator = try Locator(json: json)
            else {
                return nil
            }
            return locator.copy(href: link.url(), mediaType: link.mediaType ?? .xhtml)

        } catch {
            log(.error, error)
            return nil
        }
    }

    // MARK: - JS Messages

    private var JSMessages: [String: (Any) -> Void] = [:]
    private var JSMessagesEnabled = false

    /// Register a new JS message handler to be emitted from scripts.
    func registerJSMessage(named name: String, handler: @escaping (Any) -> Void) {
        guard JSMessages[name] == nil else {
            log(.error, "JS message already registered: \(name)")
            return
        }

        JSMessages[name] = handler
        if JSMessagesEnabled {
            webView.configuration.userContentController.add(WeakScriptMessageHandler(self), name: name)
        }
    }

    /// To override in subclasses if needed.
    func registerJSMessages() {
        registerJSMessage(named: "log") { [weak self] in self?.didLog($0) }
        registerJSMessage(named: "logError") { [weak self] in self?.didLogError($0) }
        registerJSMessage(named: "tap") { [weak self] in self?.didTap($0) }
        registerJSMessage(named: "pointerEventReceived") { [weak self] in self?.didReceivePointerEvent($0) }
        registerJSMessage(named: "spreadLoadStarted") { [weak self] in self?.spreadLoadDidStart($0) }
        registerJSMessage(named: "spreadLoaded") { [weak self] in self?.spreadDidLoad($0) }
        registerJSMessage(named: "selectionChanged") { [weak self] in self?.selectionDidChange($0) }
        registerJSMessage(named: "decorationActivated") { [weak self] in self?.decorationDidActivate($0) }
        registerJSMessage(named: "keyEventReceived") { [weak self] in self?.didReceiveKeyEvent($0) }
    }

    /// Add the message handlers for incoming javascript events.
    private func enableJSMessages() {
        guard !JSMessagesEnabled else {
            return
        }
        JSMessagesEnabled = true
        for name in JSMessages.keys {
            webView.configuration.userContentController.add(WeakScriptMessageHandler(self), name: name)
        }
    }

    /// Removes message handlers (preventing strong reference cycle).
    private func disableJSMessages() {
        guard JSMessagesEnabled else {
            return
        }
        JSMessagesEnabled = false
        for name in JSMessages.keys {
            webView.configuration.userContentController.removeScriptMessageHandler(forName: name)
        }
    }

    private func didReceiveKeyEvent(_ event: Any) {
        userDidInteract()
        guard
            let dict = event as? [String: Any],
            let keyEvent = KeyEvent(dict: dict)
        else {
            return
        }

        delegate?.spreadView(self, didReceive: keyEvent)
    }

    // MARK: - Decorator

    /// Called by the JavaScript layer when the user activates a decoration.
    private func decorationDidActivate(_ body: Any) {
        guard
            let decoration = body as? [String: Any],
            let decorationId = decoration["id"] as? Decoration.Id,
            let groupName = decoration["group"] as? String,
            var frame = CGRect(json: decoration["rect"])
        else {
            log(.warning, "Invalid body for decorationDidActivate: \(body)")
            return
        }

        frame = convertRectToNavigatorSpace(frame)
        let point = ClickEvent(json: decoration["click"])
            .map { convertPointToNavigatorSpace($0.point) }
        delegate?.spreadView(self, didActivateDecoration: decorationId, inGroup: groupName, frame: frame, point: point)
    }

    // MARK: - Accessibility

    private var isVoiceOverRunning = UIAccessibility.isVoiceOverRunning

    @objc private func voiceOverStatusDidChange() {
        // Avoids excessive settings refresh when the status didn't change.
        guard isVoiceOverRunning != UIAccessibility.isVoiceOverRunning else {
            return
        }
        isVoiceOverRunning = UIAccessibility.isVoiceOverRunning
        // Scroll mode will be activated if VoiceOver is on
        applySettings()
    }

    // MARK: - Scripts

    class func loadScript(named name: String) -> String {
        Bundle.module.url(forResource: "\(name)", withExtension: "js", subdirectory: "Assets/Static/scripts")
            .flatMap { try? String(contentsOf: $0) }!
    }
}

// MARK: - WKScriptMessageHandler for handling incoming message from the javascript layer.

extension EPUBSpreadView: WKScriptMessageHandler {
    /// Handles incoming calls from JS.
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard !awaitsOwnCommit, let handler = JSMessages[message.name] else {
            return
        }
        // The scripts run in the resource's embedded frames too. One that loads late isn't the spread loading again,
        // which would take the page back to where it was opened.
        if message.name == "spreadLoaded", !message.frameInfo.isMainFrame {
            return
        }
        if message.name == "spreadLoadStarted", message.frameInfo.isMainFrame, hasSaidItLoaded {
            spreadWillLoadAgain()
        }
        handler(message.body)
    }
}

extension EPUBSpreadView: WKNavigationDelegate {
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        log(.error, error)
        didFail(navigation)
    }

    private func didFail(_ navigation: WKNavigation?) {
        // The warm page's, with no load of this spread's yet to have failed.
        guard warmPageHold == nil else { return }
        ownLoadState.didFail(navigation)
        documentDidStop()
        if navigation === ownLoad { loadDid(.failed) }
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        guard warmPageHold == nil else { return }
        newDocumentWasAsked()
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        log(.error, error)
        // The warm page's, with no document of this spread's yet asked for.
        guard warmPageHold == nil else { return }
        awaitsNewDocument = false
        didFail(navigation)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        // Before the spread's own commit, the page that finished is the one its web view came with.
        guard !awaitsOwnCommit else { return }
        activityIndicatorTimeout.navigationDidFinish()
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        guard warmPageHold == nil else { return }
        ownLoadState.didCommit(navigation)
        awaitsNewDocument = false
        if navigation === ownLoad {
            awaitsOwnCommit = false
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let decision = Self.navigationDecision(
            for: navigationAction.request.url,
            tapped: navigationAction.navigationType == .linkActivated,
            base: viewModel.publicationBaseURL,
            localScheme: viewModel.server.scheme,
            bookIsLocal: viewModel.publication.baseURL == nil
        )
        switch decision {
        case .load:
            decisionHandler(.allow)
        case .cancel:
            log(.info, "a navigation away from the book's own pages was turned away (main frame \(navigationAction.targetFrame?.isMainFrame ?? true))")
            decisionHandler(.cancel)
        case let .internalLink(href):
            delegate?.spreadView(self, didTapOnInternalLink: href, clickEvent: lastClick)
            decisionHandler(.cancel)
        case let .externalLink(url):
            delegate?.spreadView(self, didTapOnExternalURL: url)
            decisionHandler(.cancel)
        }
    }

    enum NavigationDecision: Equatable {
        /// Loaded in place: one of the book's own pages or frames.
        case load
        /// Turned away: a page or frame the book's own script sent away from the book.
        case cancel
        /// A tapped link to another place in the book, for the navigator.
        case internalLink(String)
        /// A tapped link out of the book, for the app (`NavigatorDelegate.navigator(_:presentExternalURL:)`).
        case externalLink(URL)
    }

    /// What a spread does with a navigation to `url`. A tapped link never loads in place: within the book it goes to the
    /// navigator, out of it to the app. A book served by the navigator's own scheme (`bookIsLocal`) loads nothing else
    /// in place but that scheme's pages and the page's own `about:`, `data:` and `blob:` frames, so no web page ever
    /// loads in its web views (whose Safe Browsing check is off, `makeWebView`). A book whose pages come from the web
    /// loads the rest as before.
    static func navigationDecision(for url: URL?, tapped: Bool, base: any AbsoluteURL, localScheme: String, bookIsLocal: Bool) -> NavigationDecision {
        if tapped, let url {
            if let relative = base.relativize(url) {
                return .internalLink(relative.string)
            }
            return .externalLink(url)
        }
        guard bookIsLocal else {
            return .load
        }
        guard let scheme = url?.scheme?.lowercased() else {
            return .cancel
        }
        return [localScheme.lowercased(), "about", "data", "blob"].contains(scheme) ? .load : .cancel
    }

    /// WebKit ended the page's web content process: the spread says so (`SpreadLoadEvent.terminated`), then the
    /// navigator loads its spreads again.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        loadDid(.terminated)
        delegate?.spreadViewDidTerminate()
    }
}

extension EPUBSpreadView: UIScrollViewDelegate {
    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
        scrollView.isUserInteractionEnabled = true
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        userDidInteract()
        webView.clearSelection()
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        // To be overridden.
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        // Do not remove, overridden in subclasses.
    }
}

extension EPUBSpreadView: WKUIDelegate {
    /// WebKit's edit menu is about to show on the page: its edit-menu interaction tells the web view's UI delegate.
    @available(iOS 16.4, *)
    func webView(_ webView: WKWebView, willPresentEditMenuWithAnimator animator: any UIEditMenuInteractionAnimating) {
        delegate?.spreadView(self, willPresentEditMenu: animator)
    }
}

extension EPUBSpreadView: UIGestureRecognizerDelegate {
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRequireFailureOf otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        // Prevents the tap event from being triggered by the fallback tap
        // gesture recognizer when it is also recognized by the web view.
        true
    }
}

private extension EPUBSpreadView {
    func updateActivityIndicator() {
        switch viewModel.theme {
        case .dark:
            createActivityIndicator(color: .white)
        default:
            createActivityIndicator(color: .systemGray)
        }
    }

    func createActivityIndicator(color: UIColor) {
        guard activityIndicatorView?.color != color else {
            return
        }

        activityIndicatorView?.removeFromSuperview()
        activityIndicatorView = addCenteredActivityIndicator(color: color)
        // A new spinner turns only while it may be seen.
        refreshActivityIndicator()
    }
}

/// Produced by gestures.js
struct ClickEvent {
    let defaultPrevented: Bool
    let point: CGPoint
    let targetElement: String
    let interactiveElement: String?

    init(dict: [String: Any]) {
        defaultPrevented = dict["defaultPrevented"] as? Bool ?? false
        point = CGPoint(x: dict["x"] as? Double ?? 0, y: dict["y"] as? Double ?? 0)
        targetElement = dict["targetElement"] as? String ?? ""
        interactiveElement = dict["interactiveElement"] as? String
    }

    init?(json: Any?) {
        guard let dict = json as? [String: Any] else {
            return nil
        }
        self.init(dict: dict)
    }
}

/// Produced by gestures.js
private extension PointerEvent {
    init?(json: [String: Any]) {
        guard
            let pointerId = json["pointerId"] as? Int,
            let pointerType = json["pointerType"] as? String,
            let phase = PointerEvent.Phase(json: json["phase"]),
            let x = json["x"] as? Double,
            let y = json["y"] as? Double
        else {
            return nil
        }

        let optionalPointer: Pointer? = switch pointerType {
        case "mouse":
            .mouse(MousePointer(id: pointerId, buttons: MouseButtons(json: json)))
        case "touch":
            .touch(TouchPointer(id: pointerId))
        default:
            nil
        }

        guard let pointer = optionalPointer else {
            return nil
        }

        self.init(
            pointer: pointer,
            phase: phase,
            location: CGPoint(x: x, y: y),
            modifiers: KeyModifiers(json: json)
        )
        // FIXME:
//        interactiveElement = dict["interactiveElement"] as? String
    }
}

private extension MouseButtons {
    init(json: [String: Any]) {
        self.init()

        guard let buttons = json["buttons"] as? Int else {
            return
        }

        self = MouseButtons(rawValue: buttons)
    }
}

private extension PointerEvent.Phase {
    init?(json: Any?) {
        guard let json = json as? String else {
            return nil
        }

        switch json {
        case "down": self = .down
        case "cancel": self = .cancel
        case "move": self = .move
        case "up": self = .up
        default: return nil
        }
    }
}

private extension KeyModifiers {
    init(json: [String: Any]) {
        self.init()

        if (json["control"] as? Bool) ?? false {
            insert(.control)
        }
        if (json["command"] as? Bool) ?? false {
            insert(.command)
        }
        if (json["shift"] as? Bool) ?? false {
            insert(.shift)
        }
        if (json["option"] as? Bool) ?? false {
            insert(.option)
        }
    }
}

private extension KeyEvent {
    /// Parses the dictionary created in keyboard.js
    init?(dict: [String: Any]) {
        guard
            let phase = Phase(json: dict["phase"]),
            let code = dict["code"] as? String
        else {
            return nil
        }

        let key: Key
        switch code {
        case "Enter":
            key = .enter
        case "Tab":
            key = .tab
        case "Space":
            key = .space
        case "ArrowDown":
            key = .arrowDown
        case "ArrowLeft":
            key = .arrowLeft
        case "ArrowRight":
            key = .arrowRight
        case "ArrowUp":
            key = .arrowUp
        case "End":
            key = .end
        case "Home":
            key = .home
        case "PageDown":
            key = .pageDown
        case "PageUp":
            key = .pageUp
        case "MetaLeft", "MetaRight":
            key = .command
        case "ControlLeft", "ControlRight":
            key = .control
        case "AltLeft", "AltRight":
            key = .option
        case "ShiftLeft", "ShiftRight":
            key = .shift
        case "Backspace":
            key = .backspace
        case "Escape":
            key = .escape
        default:
            guard let char = dict["key"] as? String else {
                return nil
            }
            key = .character(char.lowercased())
        }

        var modifiers = KeyModifiers(json: dict)
        if let modifier = KeyModifiers(key: key) {
            modifiers.remove(modifier)
        }

        self.init(phase: phase, key: key, modifiers: modifiers)
    }
}

private extension KeyEvent.Phase {
    init?(json: Any?) {
        guard let json = json as? String else {
            return nil
        }

        switch json {
        case "up": self = .up
        case "down": self = .down
        default: return nil
        }
    }
}
