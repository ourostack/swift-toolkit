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
