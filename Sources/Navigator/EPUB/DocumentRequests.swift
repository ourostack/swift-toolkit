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

/// How far the navigator's server got answering a spread's document request, each step recorded as it happens, and
/// whether WebKit stopped the request: where a request that reached the server and was never answered is stuck
/// (gatefold#94). A request WebKit stopped is never answered, whatever stage it reached.
public struct DocumentServe: Equatable, Sendable {
    /// The serve's steps, in order. Each is the last one finished: `started` is a request still waiting on its
    /// resource, from the server's cache or its route's handler.
    public enum Stage: Int, Comparable, Sendable, CaseIterable, CustomStringConvertible {
        /// The request reached the server.
        case started
        /// The resource is in hand: from the server's cache, or its route's handler returned it.
        case resourceReady
        /// Its length was read, to answer a byte range. A transformed resource (an HTML document with styles put in)
        /// has no length to read, so this comes at once and its whole read is the steps after.
        case lengthRead
        /// The publication's file holding it is open for the read (`ResourceReadStep.fileOpened`).
        case fileOpened
        /// Its bytes are all read from the publication's file, before any transform of them
        /// (`ResourceReadStep.bodyRead`).
        case bodyRead
        /// Its bytes were read, transformed if it is.
        case readDone
        /// The response was handed to WebKit, the document or an error.
        case responseSent

        public static func < (lhs: Stage, rhs: Stage) -> Bool {
            lhs.rawValue < rhs.rawValue
        }

        public var description: String {
            switch self {
            case .started: "started"
            case .resourceReady: "resource ready"
            case .lengthRead: "length read"
            case .fileOpened: "file opened"
            case .bodyRead: "body read"
            case .readDone: "read done"
            case .responseSent: "response sent"
            }
        }
    }

    /// The last step finished; for a request WebKit stopped, the last finished before it stopped it.
    public var stage: Stage
    /// Whether the resource came from the server's cache; nil until the server looked.
    public var cacheHit: Bool?
    /// WebKit stopped the request (`webView(_:stop:)`).
    public var stopped: Bool
    /// When each step finished, in milliseconds from the request reaching the server: a step's time less the one
    /// before it is how long that step took. `started` is zero. A step a request never finished has none.
    public var msSinceStart: [Stage: Int]

    public init(stage: Stage = .started, cacheHit: Bool? = nil, stopped: Bool = false, msSinceStart: [Stage: Int] = [:]) {
        self.stage = stage
        self.cacheHit = cacheHit
        self.stopped = stopped
        self.msSinceStart = msSinceStart
    }

    /// Two serves are the same when they stand at the same step, from the same place, stopped or not: their steps'
    /// times are not compared.
    public static func == (lhs: DocumentServe, rhs: DocumentServe) -> Bool {
        lhs.stage == rhs.stage && lhs.cacheHit == rhs.cacheHit && lhs.stopped == rhs.stopped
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
        /// How far the server got with that request.
        var serve: DocumentServe?
        /// When that request reached the server, in the system's uptime.
        var startUptime: TimeInterval = 0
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

    /// A request for `url` from `webView` reached the server, at `uptime` (the system's, in seconds). Its serial, for
    /// `finished`.
    mutating func started(_ url: URL, in webView: ObjectIdentifier, at uptime: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Int {
        lastSerial += 1
        if var document = expected[webView], document.url == Self.key(url) {
            document.request = Request(reached: true, finished: false)
            document.serial = lastSerial
            document.serve = DocumentServe(msSinceStart: [.started: 0])
            document.startUptime = uptime
            expected[webView] = document
        }
        return lastSerial
    }

    /// The web view whose document request `serial` is, if it is one: what the server tells as the document's request
    /// reaching it.
    func document(of serial: Int) -> ObjectIdentifier? {
        expected.first(where: { $0.value.serial == serial })?.key
    }

    /// How far the server got with the request of `webView`'s document; nil until it reached the server.
    func serve(of webView: ObjectIdentifier) -> DocumentServe? {
        expected[webView]?.serve
    }

    /// The server finished `stage` of request `serial`. A step never goes back: a late note of an earlier one keeps
    /// the later. Once WebKit stopped the request its stage stays the one it stood at then, whatever the server's
    /// stopped work finishes after. Any request but a document's current one is not followed. Each step keeps the
    /// time it was first reached, in milliseconds since the request reached the server.
    mutating func reached(_ stage: DocumentServe.Stage, of serial: Int, at uptime: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard let start = expected.first(where: { $0.value.serial == serial })?.value.startUptime else { return }
        update(serial) { serve in
            guard !serve.stopped else { return }
            serve.stage = max(serve.stage, stage)
            if serve.msSinceStart[stage] == nil {
                serve.msSinceStart[stage] = Int(((uptime - start) * 1000).rounded())
            }
        }
    }

    /// The server looked for request `serial`'s resource in its cache.
    mutating func lookedUp(_ serial: Int, hit: Bool) {
        update(serial) { $0.cacheHit = hit }
    }

    /// WebKit stopped request `serial`.
    mutating func stopped(_ serial: Int) {
        update(serial) { $0.stopped = true }
    }

    private mutating func update(_ serial: Int, _ change: (inout DocumentServe) -> Void) {
        guard let (webView, document) = expected.first(where: { $0.value.serial == serial }), var serve = document.serve
        else { return }
        change(&serve)
        expected[webView]?.serve = serve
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
