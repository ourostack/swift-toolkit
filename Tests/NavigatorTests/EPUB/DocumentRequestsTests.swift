//
//  Copyright 2026 Readium Foundation. All rights reserved.
//  Use of this source code is governed by the BSD-style license
//  available in the top-level LICENSE file of the project.
//

import Foundation
@testable import ReadiumNavigator
import Testing

/// Each spread has an id of its own: a spread view freed and another made in its place, at the same address, is another
/// spread, where an app keyed on the object's identity would give the new one the old one's history (gatefold#94).
@MainActor struct SpreadLoadIDsTests {
    @Test func everySpreadHasAnIDOfItsOwn() {
        var ids = Set<Int>()
        for _ in 0 ..< 100 {
            #expect(ids.insert(SpreadLoadIDs.next()).inserted)
        }
    }
}

/// Whether a spread's document request reached the navigator's server, and whether its response finished: where an app
/// can see a stalled load stand (gatefold#94).
@MainActor struct DocumentRequestsTests {
    private let web = NSObject()
    private let other = NSObject()
    private let chapter = URL(string: "readium://book/OEBPS/chapter1.xhtml")!

    @Test func aRequestNotYetMadeHasNotReachedTheServer() {
        var requests = DocumentRequests()
        requests.expect(chapter, in: ObjectIdentifier(web))
        #expect(requests[ObjectIdentifier(web)] == .init(reached: false, finished: false))
    }

    @Test func theDocumentsRequestReachesTheServerThenFinishes() {
        var requests = DocumentRequests()
        requests.expect(chapter, in: ObjectIdentifier(web))
        let serial = requests.started(URL(string: "readium://book/OEBPS/chapter1.xhtml#p3")!, in: ObjectIdentifier(web))
        #expect(requests[ObjectIdentifier(web)] == .init(reached: true, finished: false))
        requests.finished(serial)
        #expect(requests[ObjectIdentifier(web)] == .init(reached: true, finished: true))
    }

    /// A stylesheet, an image or another web view's request is not the document's.
    @Test func anotherRequestIsNotTheDocuments() {
        var requests = DocumentRequests()
        requests.expect(chapter, in: ObjectIdentifier(web))
        let css = requests.started(URL(string: "readium://book/OEBPS/style.css")!, in: ObjectIdentifier(web))
        let elsewhere = requests.started(chapter, in: ObjectIdentifier(other))
        requests.finished(css)
        requests.finished(elsewhere)
        #expect(requests[ObjectIdentifier(web)] == .init(reached: false, finished: false))
    }

    /// A web view's earlier load of the same document, finishing late, is not its next load's: a reused web view
    /// starts its spread's load again.
    @Test func anEarlierLoadsRequestFinishingLateIsNotTheNextLoads() {
        var requests = DocumentRequests()
        requests.expect(chapter, in: ObjectIdentifier(web))
        let earlier = requests.started(chapter, in: ObjectIdentifier(web))
        requests.expect(chapter, in: ObjectIdentifier(web))
        #expect(requests[ObjectIdentifier(web)] == .init(reached: false, finished: false))
        let again = requests.started(chapter, in: ObjectIdentifier(web))
        requests.finished(earlier)
        #expect(requests[ObjectIdentifier(web)] == .init(reached: true, finished: false))
        requests.finished(again)
        #expect(requests[ObjectIdentifier(web)] == .init(reached: true, finished: true))
    }

    /// The answer to a web view's document request names that web view, so the server can tell the spread its document
    /// was answered (gatefold#858). Any other request's answer names none: a stylesheet's, another web view's, or an
    /// earlier load's finishing late.
    @Test func onlyTheDocumentsAnswerNamesItsWebView() {
        var requests = DocumentRequests()
        requests.expect(chapter, in: ObjectIdentifier(web))
        let earlier = requests.started(chapter, in: ObjectIdentifier(web))
        requests.expect(chapter, in: ObjectIdentifier(web))
        let css = requests.started(URL(string: "readium://book/OEBPS/style.css")!, in: ObjectIdentifier(web))
        let elsewhere = requests.started(chapter, in: ObjectIdentifier(other))
        let document = requests.started(chapter, in: ObjectIdentifier(web))
        #expect(requests.finished(earlier) == nil)
        #expect(requests.finished(css) == nil)
        #expect(requests.finished(elsewhere) == nil)
        #expect(requests.finished(document) == ObjectIdentifier(web))
    }

    /// A request that reaches the server names the web view whose document it is, so the server can tell the spread
    /// its document's request arrived (gatefold#859). Any other request names none: a stylesheet's, another web view's,
    /// or one made before the web view's spread began its load.
    @Test func onlyTheDocumentsRequestNamesItsWebViewAsItReachesTheServer() {
        var requests = DocumentRequests()
        let before = requests.started(chapter, in: ObjectIdentifier(web))
        requests.expect(chapter, in: ObjectIdentifier(web))
        let css = requests.started(URL(string: "readium://book/OEBPS/style.css")!, in: ObjectIdentifier(web))
        let elsewhere = requests.started(chapter, in: ObjectIdentifier(other))
        let document = requests.started(chapter, in: ObjectIdentifier(web))
        #expect(requests.document(of: before) == nil)
        #expect(requests.document(of: css) == nil)
        #expect(requests.document(of: elsewhere) == nil)
        #expect(requests.document(of: document) == ObjectIdentifier(web))
    }

    /// WebKit may write a document's URL other than the navigator did: escapes in another case, a character the
    /// navigator escaped left plain, or a dot segment. It is still the document's request.
    @Test(arguments: [
        ("readium://book/OEBPS/caf%C3%A9%20one.xhtml", "readium://book/OEBPS/caf%c3%a9%20one.xhtml"),
        ("readium://book/OEBPS/caf%C3%A9.xhtml", "readium://book/OEBPS/caf\u{e9}.xhtml"),
        ("readium://book/OEBPS/text/ch%281%29.xhtml", "readium://book/OEBPS/text/ch(1).xhtml"),
        ("readium://book/OEBPS/text/ch1.xhtml", "readium://book/OEBPS/text/../text/./ch1.xhtml"),
        ("readium://book/OEBPS/ch1.xhtml", "READIUM://book/OEBPS/ch1.xhtml"),
    ])
    func theSameDocumentWrittenAnotherWayIsTheDocuments(expected: String, asked: String) throws {
        var requests = DocumentRequests()
        let expectedURL = try #require(URL(string: expected))
        let askedURL = try #require(URL(string: asked))
        requests.expect(expectedURL, in: ObjectIdentifier(web))
        _ = requests.started(askedURL, in: ObjectIdentifier(web))
        #expect(requests[ObjectIdentifier(web)] == .init(reached: true, finished: false))
    }

    /// An escape that isn't UTF-8 decodes to no path at all: two such files are still two documents.
    @Test func filesWhoseEscapesArentUTF8AreStillTwoDocuments() {
        var requests = DocumentRequests()
        requests.expect(URL(string: "readium://book/OEBPS/caf%E9.xhtml")!, in: ObjectIdentifier(web))
        _ = requests.started(URL(string: "readium://book/OEBPS/th%E9.xhtml")!, in: ObjectIdentifier(web))
        #expect(requests[ObjectIdentifier(web)] == .init(reached: false, finished: false))
        _ = requests.started(URL(string: "readium://book/OEBPS/caf%E9.xhtml")!, in: ObjectIdentifier(web))
        #expect(requests[ObjectIdentifier(web)] == .init(reached: true, finished: false))
    }

    /// Another file whose name differs only by its case is another document.
    @Test func aFileWhoseNameDiffersByCaseIsAnotherDocument() {
        var requests = DocumentRequests()
        requests.expect(chapter, in: ObjectIdentifier(web))
        _ = requests.started(URL(string: "readium://book/OEBPS/Chapter1.xhtml")!, in: ObjectIdentifier(web))
        #expect(requests[ObjectIdentifier(web)] == .init(reached: false, finished: false))
    }

    @Test func aWebViewNotExpectingADocumentHasNone() {
        var requests = DocumentRequests()
        _ = requests.started(chapter, in: ObjectIdentifier(web))
        #expect(requests[ObjectIdentifier(web)] == nil)
    }
}

/// How far the server got answering a document's request, and whether WebKit stopped it: where a request that reached
/// the server and was never answered stands (gatefold#94).
@MainActor struct DocumentServeTests {
    private let web = NSObject()
    private let other = NSObject()
    private let chapter = URL(string: "readium://book/OEBPS/chapter1.xhtml")!

    @Test func aRequestNotYetMadeHasNoServe() {
        var requests = DocumentRequests()
        requests.expect(chapter, in: ObjectIdentifier(web))
        #expect(requests.serve(of: ObjectIdentifier(web)) == nil)
    }

    @Test func aRequestThatReachedTheServerHasStarted() {
        var requests = DocumentRequests()
        requests.expect(chapter, in: ObjectIdentifier(web))
        _ = requests.started(chapter, in: ObjectIdentifier(web))
        #expect(requests.serve(of: ObjectIdentifier(web)) == DocumentServe(stage: .started, cacheHit: nil, stopped: false))
    }

    /// Each step is recorded as it happens, with where the resource came from.
    @Test func eachStepIsRecordedAsItHappens() {
        var requests = DocumentRequests()
        requests.expect(chapter, in: ObjectIdentifier(web))
        let serial = requests.started(chapter, in: ObjectIdentifier(web))
        requests.lookedUp(serial, hit: false)
        #expect(requests.serve(of: ObjectIdentifier(web)) == DocumentServe(stage: .started, cacheHit: false))
        requests.reached(.resourceReady, of: serial)
        #expect(requests.serve(of: ObjectIdentifier(web))?.stage == .resourceReady)
        requests.reached(.lengthRead, of: serial)
        #expect(requests.serve(of: ObjectIdentifier(web))?.stage == .lengthRead)
        requests.reached(.readDone, of: serial)
        #expect(requests.serve(of: ObjectIdentifier(web))?.stage == .readDone)
        requests.reached(.responseSent, of: serial)
        #expect(requests.serve(of: ObjectIdentifier(web)) == DocumentServe(stage: .responseSent, cacheHit: false))
    }

    /// The read's own steps come between its length and its read done: the publication's file opened, then its bytes
    /// read before any transform (gatefold#94).
    @Test func theReadsStepsComeBetweenItsLengthAndItsReadDone() {
        #expect(DocumentServe.Stage.allCases == [.started, .resourceReady, .lengthRead, .fileOpened, .bodyRead, .readDone, .responseSent])
        var requests = DocumentRequests()
        requests.expect(chapter, in: ObjectIdentifier(web))
        let serial = requests.started(chapter, in: ObjectIdentifier(web))
        requests.reached(.lengthRead, of: serial)
        requests.reached(.fileOpened, of: serial)
        #expect(requests.serve(of: ObjectIdentifier(web))?.stage == .fileOpened)
        requests.reached(.bodyRead, of: serial)
        #expect(requests.serve(of: ObjectIdentifier(web))?.stage == .bodyRead)
        #expect(DocumentServe.Stage.fileOpened.description == "file opened")
        #expect(DocumentServe.Stage.bodyRead.description == "body read")
    }

    /// Each step keeps its time from the request reaching the server, so a serve that stands still says how long each
    /// step before it took (gatefold#94). A step told from the reading task and noted later keeps the time it happened.
    @Test func eachStepKeepsItsTimeFromTheRequestReachingTheServer() {
        var requests = DocumentRequests()
        requests.expect(chapter, in: ObjectIdentifier(web))
        let start: TimeInterval = 1_000
        let serial = requests.started(chapter, in: ObjectIdentifier(web), at: start)
        requests.reached(.resourceReady, of: serial, at: start + 0.005)
        requests.reached(.lengthRead, of: serial, at: start + 0.006)
        requests.reached(.fileOpened, of: serial, at: start + 0.04)
        requests.reached(.bodyRead, of: serial, at: start + 1.2)
        let serve = requests.serve(of: ObjectIdentifier(web))
        #expect(serve?.msSinceStart == [.started: 0, .resourceReady: 5, .lengthRead: 6, .fileOpened: 40, .bodyRead: 1_200])
        // A step told late, after a later one, takes nothing back and keeps no time.
        requests.reached(.fileOpened, of: serial, at: start + 1.3)
        #expect(requests.serve(of: ObjectIdentifier(web))?.msSinceStart[.fileOpened] == 40)
        // Once WebKit stopped it, nothing after is timed.
        requests.stopped(serial)
        requests.reached(.readDone, of: serial, at: start + 2.0)
        #expect(requests.serve(of: ObjectIdentifier(web))?.msSinceStart[.readDone] == nil)
    }

    /// A step noted late never takes the serve back.
    @Test func aStepNeverGoesBack() {
        var requests = DocumentRequests()
        requests.expect(chapter, in: ObjectIdentifier(web))
        let serial = requests.started(chapter, in: ObjectIdentifier(web))
        requests.reached(.readDone, of: serial)
        requests.reached(.resourceReady, of: serial)
        #expect(requests.serve(of: ObjectIdentifier(web))?.stage == .readDone)
    }

    /// WebKit stopping the request is kept with the stage it stood at.
    @Test func aStoppedRequestKeepsItsStage() {
        var requests = DocumentRequests()
        requests.expect(chapter, in: ObjectIdentifier(web))
        let serial = requests.started(chapter, in: ObjectIdentifier(web))
        requests.lookedUp(serial, hit: true)
        requests.reached(.resourceReady, of: serial)
        requests.stopped(serial)
        #expect(requests.serve(of: ObjectIdentifier(web)) == DocumentServe(stage: .resourceReady, cacheHit: true, stopped: true))
    }

    /// A stopped request's stage is where it stood when WebKit stopped it: the server's stopped work finishing
    /// later does not move it.
    @Test func aStoppedRequestsStageStaysWhereItStood() {
        var requests = DocumentRequests()
        requests.expect(chapter, in: ObjectIdentifier(web))
        let serial = requests.started(chapter, in: ObjectIdentifier(web))
        requests.stopped(serial)
        requests.lookedUp(serial, hit: false)
        requests.reached(.readDone, of: serial)
        #expect(requests.serve(of: ObjectIdentifier(web)) == DocumentServe(stage: .started, cacheHit: false, stopped: true))
    }

    /// Steps of a stylesheet's request, another web view's, or the web view's earlier load are not the document's.
    @Test func anotherRequestsStepsAreNotTheDocuments() {
        var requests = DocumentRequests()
        requests.expect(chapter, in: ObjectIdentifier(web))
        let earlier = requests.started(chapter, in: ObjectIdentifier(web))
        requests.expect(chapter, in: ObjectIdentifier(web))
        let css = requests.started(URL(string: "readium://book/OEBPS/style.css")!, in: ObjectIdentifier(web))
        let elsewhere = requests.started(chapter, in: ObjectIdentifier(other))
        let document = requests.started(chapter, in: ObjectIdentifier(web))
        for serial in [earlier, css, elsewhere] {
            requests.lookedUp(serial, hit: true)
            requests.reached(.responseSent, of: serial)
            requests.stopped(serial)
        }
        #expect(requests.serve(of: ObjectIdentifier(web)) == DocumentServe())
        requests.reached(.lengthRead, of: document)
        #expect(requests.serve(of: ObjectIdentifier(web))?.stage == .lengthRead)
    }

    /// A web view's next load starts its serve afresh: the earlier load's steps are not its.
    @Test func aNextLoadStartsAfresh() {
        var requests = DocumentRequests()
        requests.expect(chapter, in: ObjectIdentifier(web))
        let earlier = requests.started(chapter, in: ObjectIdentifier(web))
        requests.lookedUp(earlier, hit: false)
        requests.reached(.readDone, of: earlier)
        requests.stopped(earlier)
        requests.expect(chapter, in: ObjectIdentifier(web))
        #expect(requests.serve(of: ObjectIdentifier(web)) == nil)
        _ = requests.started(chapter, in: ObjectIdentifier(web))
        #expect(requests.serve(of: ObjectIdentifier(web)) == DocumentServe())
    }
}
