//
//  Copyright 2026 Readium Foundation. All rights reserved.
//  Use of this source code is governed by the BSD-style license
//  available in the top-level LICENSE file of the project.
//

import WebKit

/// A spread's own load of its document, and whether its navigation has committed: until then the web view still shows
/// whatever it showed before, and the document's page has no scripts of its own. An app can tell a load that stands
/// still before its commit (WebKit's page process never took the document in) from one that stands still after it
/// (the page took it in and never finished), and log which (gatefold#858, #880).
@MainActor
final class OwnLoad {
    private(set) var navigation: WKNavigation?
    /// Its navigation committed.
    private(set) var committed = false
    /// Its navigation failed: nothing more comes of it.
    private(set) var failed = false

    /// The spread began loading its document in `navigation`.
    func began(_ navigation: WKNavigation?) {
        self.navigation = navigation
        committed = false
        failed = false
    }

    /// `navigation` committed in the spread's web view: the spread's own, or another (a page the web view showed
    /// before, still loading).
    func didCommit(_ navigation: WKNavigation) {
        if isOwn(navigation) { committed = true }
    }

    /// `navigation` failed in the spread's web view. WebKit may name none.
    func didFail(_ navigation: WKNavigation?) {
        if isOwn(navigation) { failed = true }
    }

    func isOwn(_ navigation: WKNavigation?) -> Bool {
        navigation != nil && navigation === self.navigation
    }
}
