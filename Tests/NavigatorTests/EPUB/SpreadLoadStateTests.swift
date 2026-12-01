//
//  Copyright 2026 Readium Foundation. All rights reserved.
//  Use of this source code is governed by the BSD-style license
//  available in the top-level LICENSE file of the project.
//

import Foundation
@testable import ReadiumNavigator
import Testing

/// A spread's load as an app that reloads stalled loads sees it (gatefold#94): who the spread is, when its load counts
/// as done, which messages it hears, and when it may be loaded again.
@MainActor struct SpreadLoadStateTests {
    /// A spread view freed and another made in its place, at the same address, is another spread: an app keyed on the
    /// object's identity gave the new one the old one's still time and reload count.
    @Test func aSpreadMadeWhereAFreedOneWasIsAnotherSpread() {
        var ids = Set<Int>()
        for _ in 0 ..< 100 {
            let state = SpreadLoadState(reusedWebView: false)
            #expect(ids.insert(state.id).inserted)
        }
    }

    /// A reload keeps the spread's id: it is the same spread, loading again.
    @Test func aReloadKeepsTheSpreadsID() {
        var state = SpreadLoadState(reusedWebView: false)
        let id = state.id
        let r1 = state.reload(reloadable: true)
        #expect(r1)
        #expect(state.id == id)
    }

    @Test func aLoadedSpreadIsNotLoadedAgain() {
        var state = SpreadLoadState(reusedWebView: false)
        let r2 = state.loaded(generation: state.generation)
        #expect(r2)
        let r3 = state.reload(reloadable: true)
        #expect(!r3)
    }

    @Test func aClearedSpreadIsNotLoadedAgain() {
        var state = SpreadLoadState(reusedWebView: false)
        state.clear()
        let r4 = state.reload(reloadable: true)
        #expect(!r4)
    }

    @Test func aSpreadThatCantReloadIsNotLoadedAgain() {
        var state = SpreadLoadState(reusedWebView: false)
        let r5 = state.reload(reloadable: false)
        #expect(!r5)
        #expect(state.generation == 0)
    }

    /// The old document's `spreadLoaded`, heard just before a reload and handled just after it, doesn't mark the new
    /// load done: the page would be shown at its start before the new document had even committed.
    @Test func aLoadMessageFromBeforeAReloadIsIgnored() {
        var state = SpreadLoadState(reusedWebView: false)
        let heard = state.generation
        let r6 = state.reload(reloadable: true)
        #expect(r6)
        let r7 = state.loaded(generation: heard)
        #expect(!r7)
        #expect(!state.isLoaded)
        let r8 = state.loaded(generation: state.generation)
        #expect(r8)
        #expect(state.isLoaded)
    }

    /// Until the reload's own navigation commits, the old document's messages are not heard; once it commits, they are.
    @Test func aReloadHearsMessagesOnceItsOwnLoadCommits() {
        var state = SpreadLoadState(reusedWebView: false)
        #expect(state.hearsMessages)
        let r9 = state.reload(reloadable: true)
        #expect(r9)
        #expect(!state.hearsMessages)
        state.committed(ownLoad: false)
        #expect(!state.hearsMessages)
        state.committed(ownLoad: true)
        #expect(state.hearsMessages)
    }

    /// A reload whose navigation fails before it commits leaves the spread's own document on screen: its messages are
    /// heard again, not ignored for good.
    @Test func aReloadThatFailsBeforeItCommitsHearsItsOwnDocumentAgain() {
        var state = SpreadLoadState(reusedWebView: false)
        let r10 = state.reload(reloadable: true)
        #expect(r10)
        state.failedBeforeCommit(ownLoad: true)
        #expect(state.hearsMessages)
    }

    /// A reused web view's first load failing leaves the spread before's document on screen: still not heard.
    @Test func aReusedWebViewsFailedFirstLoadStillIgnoresTheDocumentBefore() {
        var state = SpreadLoadState(reusedWebView: true)
        #expect(!state.hearsMessages)
        state.failedBeforeCommit(ownLoad: true)
        #expect(!state.hearsMessages)
    }

    /// A reused web view whose first load stalled before it committed still shows the spread before's document. A
    /// reload of it that fails before it commits leaves that document on screen: still not heard.
    @Test func aReusedWebViewsFailedReloadBeforeItsOwnCommitStillIgnoresTheDocumentBefore() {
        var state = SpreadLoadState(reusedWebView: true)
        let r12 = state.reload(reloadable: true)
        #expect(r12)
        state.failedBeforeCommit(ownLoad: true)
        #expect(!state.hearsMessages)
    }

    /// Once the spread's own document has committed, a reload that fails before it commits leaves that document.
    @Test func aReusedWebViewsFailedReloadAfterItsOwnCommitHearsItsOwnDocument() {
        var state = SpreadLoadState(reusedWebView: true)
        state.committed(ownLoad: true)
        let r13 = state.reload(reloadable: true)
        #expect(r13)
        state.failedBeforeCommit(ownLoad: true)
        #expect(state.hearsMessages)
    }

    /// A reused web view whose load began no navigation still shows the spread before's document: a reload of it that
    /// fails before it commits leaves that document, still not heard.
    @Test func aReusedWebViewWithNoNavigationStillDoesntShowItsOwnDocument() {
        var state = SpreadLoadState(reusedWebView: true)
        state.startedWithoutNavigation()
        let r14 = state.reload(reloadable: true)
        #expect(r14)
        state.failedBeforeCommit(ownLoad: true)
        #expect(!state.hearsMessages)
    }

    /// A load that began no navigation has nothing to commit: messages are heard at once.
    @Test func aLoadWithNoNavigationHearsMessages() {
        var state = SpreadLoadState(reusedWebView: true)
        state.startedWithoutNavigation()
        #expect(state.hearsMessages)
    }

    @Test func aClearedSpreadIsNotMarkedLoaded() {
        var state = SpreadLoadState(reusedWebView: false)
        let heard = state.generation
        state.clear()
        let r11 = state.loaded(generation: heard)
        #expect(!r11)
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

    /// The request of a load given up for a reload finishing late is not the reload's.
    @Test func aRequestBeforeAReloadFinishingLateIsNotTheReloads() {
        var requests = DocumentRequests()
        requests.expect(chapter, in: ObjectIdentifier(web))
        let stalled = requests.started(chapter, in: ObjectIdentifier(web))
        requests.expect(chapter, in: ObjectIdentifier(web))
        #expect(requests[ObjectIdentifier(web)] == .init(reached: false, finished: false))
        let again = requests.started(chapter, in: ObjectIdentifier(web))
        requests.finished(stalled)
        #expect(requests[ObjectIdentifier(web)] == .init(reached: true, finished: false))
        requests.finished(again)
        #expect(requests[ObjectIdentifier(web)] == .init(reached: true, finished: true))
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
