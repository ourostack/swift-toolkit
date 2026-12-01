//
//  Copyright 2026 Readium Foundation. All rights reserved.
//  Use of this source code is governed by the BSD-style license
//  available in the top-level LICENSE file of the project.
//

import Foundation

/// A spread's load, as an app that loads stalled spreads again sees it (gatefold#94).
///
/// - `id` is this spread's and no other's, for as long as the app runs: a spread view freed and another made at the
///   same address is another spread, where an object identity would make them one. A reload keeps it.
/// - `generation` counts the spread's loads. A `spreadLoaded` message is handled in a task of its own; one heard just
///   before a reload and handled after it is the old document's, so it marks nothing loaded (`loaded(generation:)`).
/// - `hearsMessages`: a reused web view still holds the spread before's document, and a reload the stalled one, until
///   the spread's own navigation commits. If a reload's navigation fails before it commits, the document on screen is
///   whatever was there before it: the spread's own, heard again, once one has committed; until then, in a reused web
///   view, the spread before's, still not heard.
@MainActor struct SpreadLoadState {
    private static var lastID = 0

    let id: Int
    private(set) var generation = 0
    private(set) var isLoaded = false
    private(set) var isCleared = false
    private var awaitsOwnCommit: Bool
    /// The document on screen is the spread's own: one of its navigations committed, or the web view was new.
    private var showsOwnDocument: Bool

    init(reusedWebView: Bool) {
        Self.lastID += 1
        id = Self.lastID
        awaitsOwnCommit = reusedWebView
        showsOwnDocument = !reusedWebView
    }

    var hearsMessages: Bool {
        !awaitsOwnCommit
    }

    /// A navigation committed; `ownLoad` when it is the spread's own.
    mutating func committed(ownLoad: Bool) {
        guard ownLoad else { return }
        awaitsOwnCommit = false
        showsOwnDocument = true
    }

    /// A navigation failed before it committed; `ownLoad` when it is the spread's own.
    mutating func failedBeforeCommit(ownLoad: Bool) {
        if ownLoad, showsOwnDocument { awaitsOwnCommit = false }
    }

    /// The spread's load began no navigation: there is nothing to commit.
    /// A reused web view still shows the spread before's document then, so a reload's failure leaves that one.
    mutating func startedWithoutNavigation() {
        awaitsOwnCommit = false
    }

    /// The spread's script said it loaded, in the load `generation` it was heard in. True when that is the load under
    /// way, and the spread is now loaded.
    mutating func loaded(generation: Int) -> Bool {
        guard generation == self.generation, !isCleared else { return false }
        isLoaded = true
        return true
    }

    /// Starts a reload, if the spread can be loaded again: a kind that can (`reloadable`), not yet loaded, not cleared.
    mutating func reload(reloadable: Bool) -> Bool {
        guard reloadable, !isLoaded, !isCleared else { return false }
        generation += 1
        awaitsOwnCommit = true
        return true
    }

    mutating func clear() {
        isCleared = true
    }
}

/// The document request each web view's spread waits on, and whether it reached the navigator's server and its
/// response finished: where a load an app sees stall stands (gatefold#94). A request stuck before the server is
/// WebKit's; one that reached it and never finished is the server's, or the publication's read beneath it.
struct DocumentRequests {
    struct Request: Equatable {
        var reached: Bool
        var finished: Bool
    }

    private struct Expected {
        var url: String
        var request = Request(reached: false, finished: false)
        /// The serial of the request that reached the server for it.
        var serial: Int?
    }

    private var expected: [ObjectIdentifier: Expected] = [:]
    private var lastSerial = 0

    /// The request of `webView`'s document, if a spread's load waits on one.
    subscript(webView: ObjectIdentifier) -> Request? {
        expected[webView]?.request
    }

    /// A spread began loading `url` in `webView`: whatever the web view asked before is forgotten.
    mutating func expect(_ url: URL, in webView: ObjectIdentifier) {
        expected[webView] = Expected(url: Self.key(url))
    }

    /// A request for `url` from `webView` reached the server. Its serial, for `finished`.
    mutating func started(_ url: URL, in webView: ObjectIdentifier) -> Int {
        lastSerial += 1
        if var document = expected[webView], document.url == Self.key(url) {
            document.request = Request(reached: true, finished: false)
            document.serial = lastSerial
            expected[webView] = document
        }
        return lastSerial
    }

    /// The server finished answering request `serial`, with a response or an error.
    mutating func finished(_ serial: Int) {
        guard let (webView, document) = expected.first(where: { $0.value.serial == serial }) else { return }
        var finished = document
        finished.request.finished = true
        expected[webView] = finished
    }

    mutating func forget(_ webView: ObjectIdentifier) {
        expected[webView] = nil
    }

    /// A document's URL as the same document however it is written: the page's place in it (the fragment) is not
    /// another request, and WebKit may write the URL other than the navigator did, with escapes in another case, a
    /// character left plain that the navigator escaped, or dot segments. So the key is the scheme and host in lower case
    /// and the path with its dot segments resolved and its escapes decoded, which a file's name doesn't change.
    private static func key(_ url: URL) -> String {
        let standard = url.standardized
        let scheme = standard.scheme?.lowercased() ?? ""
        let host = standard.host?.lowercased() ?? ""
        // `path` comes decoded; iOS 15 has no `path(percentEncoded:)`. An escape that isn't UTF-8 decodes to no path,
        // so such a path is kept as written.
        let encoded = URLComponents(url: standard, resolvingAgainstBaseURL: false)?.percentEncodedPath ?? ""
        let path = standard.path.isEmpty ? encoded : standard.path
        let query = standard.query.map { "?" + ($0.removingPercentEncoding ?? $0) } ?? ""
        return "\(scheme)://\(host)\(path)\(query)"
    }
}
