//
//  Copyright 2026 Readium Foundation. All rights reserved.
//  Use of this source code is governed by the BSD-style license
//  available in the top-level LICENSE file of the project.
//

import Foundation

/// WebKit's first layout of a resource in columns can be stale. In a Project Gutenberg title page on a narrow
/// iPhone-sized column, a table row was laid out a line too tall on 19 of 20 loads, and the next change to the body
/// (the first decoration) laid the resource out again: the row shrank, and every word after it moved back, up to a
/// page. Any element added to the body, in or out of flow, lays it out again, and the result holds once the element
/// is gone. So a reflowable spread lays its resource out again once, before it goes to its pending location, and the
/// place it goes to is measured on the layout the reader keeps.
enum LayoutSettle {
    /// Adds an empty element to the body, forces a layout, and takes it away. True once done.
    static let script = """
    (function () {
      if (!document.body) { return false; }
      const nudge = document.createElement("div");
      nudge.style.cssText = "position: absolute; width: 0; height: 0; pointer-events: none;";
      document.body.appendChild(nudge);
      void document.body.offsetHeight;
      nudge.remove();
      void document.body.offsetHeight;
      return true;
    })();
    """
}
