import XCTest
@testable import OOTD

final class TripQueueTests: XCTestCase {
    private let ids = ["A", "B", "C"]

    func testSerialPreviewAndPartialRollback() {
        var queue = TripQueue()
        queue.submit(.remove(["B"]), current: ids)
        XCTAssertEqual(queue.preview(from: ids), ["A", "C"])
        XCTAssertTrue(queue.canRemove)
        queue.submit(.remove(["C"]), current: ids)
        queue.submit(.remove(["A"]), current: ids)
        queue.submit(.remove(["C"]), current: ids)
        XCTAssertEqual(queue.preview(from: ids), [])
        XCTAssertEqual(queue.active?.ordered(from: ids), ["A", "C"])

        queue.finish(success: false, current: ids)
        XCTAssertEqual(queue.failedRemovals, ["B"])
        XCTAssertEqual(queue.preview(from: ids), ["B"])
        XCTAssertEqual(queue.active?.ordered(from: ids), ["A", "B"])
        queue.finish(success: true, current: ["A", "B"])
        XCTAssertEqual(queue.active, .remove(["A"]))
        XCTAssertEqual(queue.active?.ordered(from: ["A", "B"]), ["B"])
        XCTAssertEqual(queue.preview(from: ["A", "B"]), ["B"])
        queue.finish(success: true, current: ["B"])
        XCTAssertNil(queue.active)
        XCTAssertNil(queue.preview(from: ["B"]))
        XCTAssertEqual(queue.retry(from: ["B"]), .remove(["B"]))
    }

    func testQueuedSecondRemovalOfSameIDClearsFailure() {
        var queue = TripQueue()
        queue.submit(.remove(["A"]), current: ids)
        queue.submit(.remove(["B"]), current: ids)
        queue.finish(success: false, current: ids)
        XCTAssertEqual(queue.preview(from: ids), ["A", "C"])
        queue.submit(.remove(["A"]), current: ids)
        XCTAssertEqual(queue.preview(from: ids), ["C"])
        queue.finish(success: true, current: ["A", "C"])
        XCTAssertEqual(queue.failedRemovals, ["A"])
        XCTAssertEqual(queue.active?.ordered(from: ["A", "C"]), ["C"])
        queue.finish(success: true, current: ["C"])
        XCTAssertTrue(queue.failedRemovals.isEmpty)
        XCTAssertFalse(queue.hasFailure)
        XCTAssertNil(queue.retry(from: ["C"]))
    }

    func testMultipleFailuresRetryTogetherOrIndividually() throws {
        var queue = TripQueue()
        queue.submit(.remove(["A"]), current: ids)
        queue.submit(.remove(["B"]), current: ids)
        queue.finish(success: false, current: ids)
        queue.finish(success: false, current: ids)
        XCTAssertEqual(queue.failedRemovals, ["A", "B"])
        XCTAssertTrue(queue.hasFailure)
        XCTAssertNil(queue.preview(from: ids))

        var individual = queue
        individual.submit(.remove(["B"]), current: ids)
        individual.finish(success: true, current: ["A", "C"])
        XCTAssertEqual(individual.failedRemovals, ["A"])
        XCTAssertTrue(individual.hasFailure)
        individual.submit(.remove(["A"]), current: ["A", "C"])
        individual.finish(success: true, current: ["C"])
        XCTAssertFalse(individual.hasFailure)

        let current = ["D", "B", "A", "C"]
        let retry = try XCTUnwrap(queue.retry(from: current))
        XCTAssertEqual(retry, .remove(["A", "B"]))
        queue.submit(retry, current: current)
        XCTAssertEqual(queue.active?.ordered(from: current), ["D", "C"])
        XCTAssertEqual(queue.preview(from: current), ["D", "C"])
        queue.finish(success: false, current: current)
        XCTAssertEqual(queue.failedRemovals, ["A", "B"])
        let secondRetry = try XCTUnwrap(queue.retry(from: current))
        queue.submit(secondRetry, current: current)
        queue.finish(success: true, current: ["D", "C"])
        XCTAssertFalse(queue.hasFailure)
        XCTAssertNil(queue.active)
    }

    func testPickRejectsRemovalAndRetriesOriginalSelection() throws {
        var queue = TripQueue()
        let pick = TripQueue.Action.pick(["A", "D"])
        queue.submit(pick, current: ids)
        XCTAssertFalse(queue.canRemove)
        queue.submit(.remove(["A"]), current: ids)
        queue.submit(.remove(["D"]), current: ids)
        XCTAssertEqual(queue.preview(from: ids), ["A", "D"])
        XCTAssertEqual(queue.active, pick)
        queue.finish(success: false, current: ids)
        XCTAssertNil(queue.active)
        XCTAssertNil(queue.preview(from: ids))
        XCTAssertTrue(queue.failedRemovals.isEmpty)
        XCTAssertTrue(queue.hasFailure)
        XCTAssertTrue(queue.canRemove)
        let retry = try XCTUnwrap(queue.retry(from: ids))
        XCTAssertEqual(retry, pick)
        queue.submit(retry, current: ids)
        XCTAssertFalse(queue.canRemove)
        XCTAssertEqual(queue.active?.ordered(from: ids), ["A", "D"])
        queue.finish(success: true, current: ["A", "D"])
        XCTAssertFalse(queue.hasFailure)
        XCTAssertNil(queue.active)
    }

    func testSuccessfulPickClearsFailedRemovalOfSelectedLook() {
        var queue = TripQueue()
        queue.submit(.remove(["A"]), current: ids)
        queue.finish(success: false, current: ids)
        XCTAssertEqual(queue.failedRemovals, ["A"])

        queue.submit(.pick(["A", "D"]), current: ids)
        queue.finish(success: true, current: ["A", "D"])
        XCTAssertTrue(queue.failedRemovals.isEmpty)
        XCTAssertFalse(queue.hasFailure)
        XCTAssertNil(queue.retry(from: ["A", "D"]))
    }

    func testRemovalSuccessPreservesOtherFailure() {
        var queue = TripQueue()
        queue.submit(.replace, current: ids)
        queue.finish(success: false, current: ids)
        queue.submit(.remove(["A"]), current: ids)
        queue.finish(success: false, current: ids)
        queue.submit(.remove(["A"]), current: ids)
        queue.finish(success: true, current: ["B", "C"])
        XCTAssertTrue(queue.failedRemovals.isEmpty)
        XCTAssertTrue(queue.hasFailure)
        XCTAssertEqual(queue.retry(from: ["B", "C"]), .replace)
    }

    func testRetryPrunesMissingIDsAndCancelDropsPendingWork() {
        var queue = TripQueue()
        queue.submit(.remove(["A"]), current: ids)
        queue.finish(success: false, current: ids)
        queue.submit(.remove(["B"]), current: ids)
        queue.finish(success: false, current: ids)
        XCTAssertEqual(queue.retry(from: ["B", "C"]), .remove(["B"]))
        XCTAssertNil(queue.retry(from: ["C"]))
        XCTAssertFalse(queue.hasFailure)
        queue.submit(.remove(["A"]), current: ids)
        queue.submit(.remove(["B"]), current: ids)
        queue.cancel()
        XCTAssertNil(queue.active)
        XCTAssertNil(queue.preview(from: ids))
        queue.submit(.refresh, current: ids)
        XCTAssertFalse(queue.canRemove)
        queue.finish(success: true, current: ids)
        XCTAssertNil(queue.active)
    }
}
