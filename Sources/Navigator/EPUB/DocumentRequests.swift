//
//  Copyright 2026 Readium Foundation. All rights reserved.
//  Use of this source code is governed by the BSD-style license
//  available in the top-level LICENSE file of the project.
//

import Foundation

/// Each spread's own id, for as long as the app runs: a web view goes from a spread taken down to the next one laid out,
/// and a spread view freed can be followed by another at the same address, so neither tells one spread from the next
/// (gatefold#94).
@MainActor enum SpreadLoadIDs {
    private static var last = 0

    static func next() -> Int {
        last += 1
        return last
    }
}

/// The document request each web view's spread waits on, and whether it reached the navigator's server and its
/// response finished: where a load an app sees stand still is stuck (gatefold#94). A request stuck before the server is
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

    /// The web view whose document request `serial` is, if it is one: what the server tells as the document's request
    /// reaching it.
    func document(of serial: Int) -> ObjectIdentifier? {
        expected.first(where: { $0.value.serial == serial })?.key
    }

    /// The server finished answering request `serial`, with a response or an error. The web view whose document it
    /// answered, if it was a document's; nil for any other request.
    @discardableResult
    mutating func finished(_ serial: Int) -> ObjectIdentifier? {
        guard let (webView, document) = expected.first(where: { $0.value.serial == serial }) else { return nil }
        var finished = document
        finished.request.finished = true
        expected[webView] = finished
        return webView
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
