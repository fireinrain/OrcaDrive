import Domain
import Testing
import TransferEngine

struct PartPlannerTests {
    @Test func splitsIntoContiguousRanges() throws {
        let planner = try PartPlanner(maxPartSize: 4)
        let ranges = try planner.plan(logicalSize: 10)
        #expect(ranges.map(\.offset) == [0, 4, 8])
        #expect(ranges.map(\.length) == [4, 4, 2])
    }

    @Test func exactMultipleHasNoTrailingEmptyRange() throws {
        let planner = try PartPlanner(maxPartSize: 4)
        #expect(try planner.plan(logicalSize: 8).map(\.length) == [4, 4])
    }

    @Test func singleSmallFile() throws {
        let planner = try PartPlanner(maxPartSize: 4)
        #expect(try planner.plan(logicalSize: 1).map(\.length) == [1])
        #expect(try planner.plan(logicalSize: 4).map(\.length) == [4])
    }

    @Test func emptyFileHasNoParts() throws {
        // Remote representation of empty files still needs TDLib verification.
        let planner = try PartPlanner(maxPartSize: 4)
        #expect(try planner.plan(logicalSize: 0).isEmpty)
    }

    @Test func invalidInputsAreRejected() throws {
        #expect(throws: DriveError.invalidRange) {
            _ = try PartPlanner(maxPartSize: 0)
        }
        let planner = try PartPlanner(maxPartSize: 4)
        #expect(throws: DriveError.invalidRange) {
            _ = try planner.plan(logicalSize: -1)
        }
    }

    @Test func rangesAlwaysCoverTheFile() throws {
        let planner = try PartPlanner(maxPartSize: 7)
        for size in 0...100 {
            let ranges = try planner.plan(logicalSize: Int64(size))
            var expectedOffset: Int64 = 0
            for range in ranges {
                #expect(range.offset == expectedOffset)
                expectedOffset = range.endOffset
            }
            #expect(expectedOffset == Int64(size))
        }
    }
}
