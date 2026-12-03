//
//  Copyright 2026 Readium Foundation. All rights reserved.
//  Use of this source code is governed by the BSD-style license
//  available in the top-level LICENSE file of the project.
//

import Foundation

/// A step of a read of a publication's own file, below any transform of its bytes: its archive or file opened for the
/// read, then the entry's bytes all read (gatefold#94).
public enum ResourceReadStep: Sendable, Equatable {
    /// The archive or file holding the resource is open for this read.
    case fileOpened
    /// The resource's bytes are all read from it, before any transform of them.
    case bodyRead
}

/// Tells whoever listens in the reading task each `ResourceReadStep` of a publication's own file as it happens, so a
/// read that never finishes can say whether it stands before its file opened, before its bytes came, or in a transform
/// after them (gatefold#94). Set `told` around a read with `$told.withValue`; it reaches every task the read starts.
public enum ResourceReadSteps {
    @TaskLocal public static var told: (@Sendable (ResourceReadStep) -> Void)?

    /// Tells the listener, if any, that `step` happened.
    public static func tell(_ step: ResourceReadStep) {
        told?(step)
    }
}
