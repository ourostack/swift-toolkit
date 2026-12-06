//
//  Copyright 2026 Readium Foundation. All rights reserved.
//  Use of this source code is governed by the BSD-style license
//  available in the top-level LICENSE file of the project.
//

@testable import ReadiumNavigator
import ReadiumShared
import Testing
import WebKit

/// WebKit stops a request when its web view leaves the page that asked, and a request answered after that throws
/// "This task has already been stopped", which ends the app. A closed book's web view kept for the next book
/// (`WarmWebView.adopt`) leaves its page as its slot (`WebViewSchemeSlot`) lets go of the closed book's server, and the
/// next navigator gives the slot its own server (`WarmWebView.take`). WebKit's stop of a request still being answered
/// must reach the server answering it, whichever server the slot has by then, so it is never answered.
@MainActor struct StoppedSchemeTaskTests {
    /// A request as WebKit hands it to a scheme handler. It notes what it is told, and what it is told once stopped.
    /// WebKit tells it only on the main thread, as the server does here.
    private final class Request: NSObject, WKURLSchemeTask, @unchecked Sendable {
        let request: URLRequest
        var stopped = false
        private(set) var told: [String] = []
        private(set) var toldOnceStopped: [String] = []

        init(_ url: URL) {
            request = URLRequest(url: url)
        }

        private func tell(_ what: String) {
            told.append(what)
            if stopped {
                toldOnceStopped.append(what)
            }
        }

        func didReceive(_ response: URLResponse) {
            tell("response")
        }

        func didReceive(_ data: Data) {
            tell("data")
        }

        func didFinish() {
            tell("finish")
        }

        func didFailWithError(_ error: any Error) {
            tell("error")
        }
    }

    /// Holds each chapter read until opened, so a request is stopped while the server is still answering it.
    @MainActor private final class Gate {
        private(set) var waiting = 0
        private var held: [CheckedContinuation<Void, Never>] = []

        func pass() async {
            waiting += 1
            await withCheckedContinuation { held.append($0) }
        }

        func open() {
            let all = held
            held = []
            for one in all {
                one.resume()
            }
        }
    }

    /// Waits up to `seconds` for `done`. The suites run together on the main actor, so a step here can wait seconds
    /// for its turn (a test of nothing slow took 12 s on CI).
    private func until(_ seconds: Double = 30, _ done: () -> Bool) async throws {
        let end = Date().addingTimeInterval(seconds)
        while !done(), Date() < end {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    /// Starts two chapter requests through a slot whose server holds their reads. Once both reads are held, the slot
    /// moves on to `next`, and WebKit stops the first request. The second is never stopped: once it is answered, the
    /// server has answered all it would. Returns the stopped request and the other.
    private func stopOne(onceTheSlotMovesOnTo next: WebViewServer?) async throws -> (stopped: Request, answered: Request) {
        let server = WebViewServer(scheme: "readium", formatSniffer: DefaultFormatSniffer())
        let gate = Gate()
        let base = server.serve(at: UUID().uuidString) { _ in
            await gate.pass()
            return (DataResource(string: "<!DOCTYPE html><html><body><p>Chapter</p></body></html>"), .xhtml)
        }
        let slot = WebViewSchemeSlot()
        slot.server = server
        let webView = WKWebView(frame: .zero)
        let stopped = Request(base.url.appendingPathComponent("chapter1.xhtml"))
        let answered = Request(base.url.appendingPathComponent("chapter2.xhtml"))
        // The server notes how far it got with the request never stopped, as it does a spread's document.
        server.expectDocument(answered.request.url!, in: webView)
        slot.webView(webView, start: stopped)
        slot.webView(webView, start: answered)
        try await until { gate.waiting == 2 }
        #expect(gate.waiting == 2, "the server never read both chapters")

        slot.server = next
        stopped.stopped = true
        slot.webView(webView, stop: stopped)
        gate.open()
        try await until { answered.told.contains("finish") }
        #expect(
            answered.told == ["response", "data", "finish"],
            "the request never stopped was not answered; the server got to \(String(describing: server.documentServe(in: webView)))"
        )
        // Both reads were let through together, so the stopped one's task is as far on: give it a while more to
        // answer, if it would. Unfixed, it had answered by now on CI.
        try await Task.sleep(nanoseconds: 500_000_000)
        withExtendedLifetime(server) {}
        return (stopped, answered)
    }

    @Test func aRequestStoppedOnceItsWebViewIsKeptForTheNextBookIsNotAnswered() async throws {
        let (stopped, _) = try await stopOne(onceTheSlotMovesOnTo: nil)
        #expect(stopped.toldOnceStopped.isEmpty, "WebKit's stopped request was told \(stopped.toldOnceStopped)")
    }

    @Test func aRequestStoppedOnceTheNextNavigatorTookItsWebViewIsNotAnswered() async throws {
        let next = WebViewServer(scheme: "readium", formatSniffer: DefaultFormatSniffer())
        let (stopped, _) = try await stopOne(onceTheSlotMovesOnTo: next)
        #expect(stopped.toldOnceStopped.isEmpty, "WebKit's stopped request was told \(stopped.toldOnceStopped)")
        withExtendedLifetime(next) {}
    }

    /// The closed book's stop comes once the next book's navigator has the slot, while the next book's own first
    /// request is being answered: the stop is the closed book's request's alone, and the next book's is answered.
    @Test func theClosedBooksStopLeavesTheNextBooksRequestAnswered() async throws {
        let closed = WebViewServer(scheme: "readium", formatSniffer: DefaultFormatSniffer())
        let next = WebViewServer(scheme: "readium", formatSniffer: DefaultFormatSniffer())
        let gate = Gate()
        let chapter = { (server: WebViewServer) in
            server.serve(at: UUID().uuidString) { _ in
                await gate.pass()
                return (DataResource(string: "<!DOCTYPE html><html><body><p>Chapter</p></body></html>"), .xhtml)
            }
        }
        let closedBase = chapter(closed)
        let nextBase = chapter(next)
        let slot = WebViewSchemeSlot()
        let webView = WKWebView(frame: .zero)

        slot.server = closed
        let closedRequest = Request(closedBase.url.appendingPathComponent("chapter9.xhtml"))
        slot.webView(webView, start: closedRequest)
        try await until { gate.waiting == 1 }
        slot.server = nil
        slot.server = next
        let nextRequest = Request(nextBase.url.appendingPathComponent("chapter1.xhtml"))
        slot.webView(webView, start: nextRequest)
        try await until { gate.waiting == 2 }
        #expect(gate.waiting == 2, "the servers never read both chapters")

        closedRequest.stopped = true
        slot.webView(webView, stop: closedRequest)
        gate.open()
        try await until { nextRequest.told.contains("finish") }
        #expect(nextRequest.told == ["response", "data", "finish"], "the next book's request was told \(nextRequest.told)")
        try await Task.sleep(nanoseconds: 500_000_000)
        #expect(closedRequest.toldOnceStopped.isEmpty, "the closed book's stopped request was told \(closedRequest.toldOnceStopped)")
        withExtendedLifetime((closed, next)) {}
    }

    /// The slot's own record of a request goes with the request: it holds neither the request nor its server.
    @Test func theSlotHoldsNoRequestNorServerOnceTheRequestIsDone() async throws {
        weak var goneRequest: Request?
        weak var goneServer: WebViewServer?
        let slot = WebViewSchemeSlot()
        let webView = WKWebView(frame: .zero)
        do {
            let server = WebViewServer(scheme: "readium", formatSniffer: DefaultFormatSniffer())
            let base = server.serve(at: UUID().uuidString) { _ in
                (DataResource(string: "<p>Chapter</p>"), .xhtml)
            }
            slot.server = server
            let request = Request(base.url.appendingPathComponent("chapter1.xhtml"))
            slot.webView(webView, start: request)
            try await until { request.told.contains("finish") }
            #expect(request.told == ["response", "data", "finish"])
            slot.server = nil
            goneRequest = request
            goneServer = server
        }
        try await until { goneRequest == nil && goneServer == nil }
        #expect(goneRequest == nil, "the slot held the request once it was answered")
        #expect(goneServer == nil, "the slot held the server once its request was answered")
    }
}
