//
//  Copyright 2026 Readium Foundation. All rights reserved.
//  Use of this source code is governed by the BSD-style license
//  available in the top-level LICENSE file of the project.
//

@testable import ReadiumShared
import XCTest

private let fixtures = Fixtures(path: "Archive")

/// A publication's own file tells each step of a read to whoever listens in the reading task: its archive opened, then
/// the entry's bytes all read, also through a transform of them, whose read runs in a task of its own (gatefold#94).
class ResourceReadStepsTests: XCTestCase {
    private final class Told: @unchecked Sendable {
        private let lock = NSLock()
        private var _steps: [ResourceReadStep] = []
        var steps: [ResourceReadStep] {
            lock.withLock { _steps }
        }

        func add(_ step: ResourceReadStep) {
            lock.withLock { _steps.append(step) }
        }
    }

    private let path = "A folder/Sub.folder%/file-compressed.txt"

    private func read(_ resource: Resource) async throws -> [ResourceReadStep] {
        let told = Told()
        _ = try await ResourceReadSteps.$told.withValue({ told.add($0) }) {
            try await resource.read().get()
        }
        return told.steps
    }

    func testAMinizipEntrysReadTellsItsFileOpenedThenItsBytesRead() async throws {
        let container = try await MinizipContainer.make(file: fixtures.url(for: "test.zip")).get()
        let entry = try XCTUnwrap(container[XCTUnwrap(AnyURL(path: path))])
        let steps = try await read(entry)
        XCTAssertEqual(steps, [.fileOpened, .bodyRead])
    }

    func testAZIPFoundationEntrysReadTellsItsFileOpenedThenItsBytesRead() async throws {
        let container = try await ZIPFoundationContainer.make(resource: FileResource(file: fixtures.url(for: "test.zip"))).get()
        let entry = try XCTUnwrap(container[XCTUnwrap(AnyURL(path: path))])
        let steps = try await read(entry)
        XCTAssertEqual(steps, [.fileOpened, .bodyRead])
    }

    func testAFilesReadTellsItOpenedThenItsBytesRead() async throws {
        let steps = try await read(FileResource(file: fixtures.url(for: "test.zip")))
        XCTAssertEqual(steps, [.fileOpened, .bodyRead])
    }

    /// A transform reads the entry in a task of its own (`TransformingResource`'s memo): the steps reach the listener
    /// all the same, and the transform's own time comes after them.
    func testAnEntryReadThroughATransformStillTellsItsSteps() async throws {
        let container = try await MinizipContainer.make(file: fixtures.url(for: "test.zip")).get()
        let entry = try XCTUnwrap(container[XCTUnwrap(AnyURL(path: path))])
        let steps = try await read(entry.mapAsString { $0.uppercased() }.buffered(size: 256 * 1024))
        XCTAssertEqual(steps, [.fileOpened, .bodyRead])
    }

    func testAReadNobodyListensToTellsNothingAndStillReads() async throws {
        let container = try await MinizipContainer.make(file: fixtures.url(for: "test.zip")).get()
        let entry = try XCTUnwrap(container[XCTUnwrap(AnyURL(path: path))])
        let data = try await entry.read().get()
        XCTAssertEqual(data.count, 29609)
    }
}
