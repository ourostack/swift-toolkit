//
//  Copyright 2026 Readium Foundation. All rights reserved.
//  Use of this source code is governed by the BSD-style license
//  available in the top-level LICENSE file of the project.
//

import Foundation

/// Stub: keeps nothing. A new spread view always starts a cold page process.
@MainActor
final class WebViewReuse<View: AnyObject> {
    typealias After = @MainActor (TimeInterval, @escaping @MainActor () -> Void) -> Void

    static var keep: TimeInterval {
        2
    }

    init(after: @escaping After) {}

    func give(_ view: View) {}

    func take() -> View? {
        nil
    }

    func drain() {}
}
