import ApplicationServices
import Domain
import Foundation
import Testing

struct TransferCenterTests {
    private func item(_ name: String) -> DriveItem {
        DriveItem(
            kind: .file,
            name: name,
            contentVersion: VersionToken(rawValue: 1),
            metadataVersion: VersionToken(rawValue: 1)
        )
    }

    @Test func successfulTransferEmitsLifecycle() async throws {
        let center = TransferCenter()
        let stream = await center.events()

        let collector = Task { () -> [TransferState] in
            var states: [TransferState] = []
            for await record in stream {
                states.append(record.state)
                if record.state == .completed {
                    break
                }
            }
            return states
        }

        let created = try await center.perform(direction: .upload, itemName: "a.txt") {
            self.item("a.txt")
        }

        let states = await collector.value
        #expect(states == [.queued, .running, .completed])
        #expect(created.name == "a.txt")
        #expect(await center.snapshot().first?.state == .completed)
    }

    @Test func failureIsRecordedAndRethrown() async throws {
        let center = TransferCenter()
        do {
            try await center.perform(direction: .download, itemName: "b.txt") {
                throw DriveError.rateLimited(retryAfter: 5)
            }
            Issue.record("Expected rateLimited")
        } catch let error as DriveError {
            #expect(error == .rateLimited(retryAfter: 5))
        }
        #expect(await center.snapshot().first?.state == .failed)
        #expect(await center.snapshot().first?.recoveryAction == .waitAndRetry)
    }

    @Test func historyIsPruned() async throws {
        let center = TransferCenter(historyLimit: 3)
        for index in 0..<5 {
            try await center.perform(direction: .upload, itemName: "f\(index)") {
                self.item("f\(index)")
            }
        }
        let snapshot = await center.snapshot()
        #expect(snapshot.count == 3)
        #expect(snapshot.map(\.itemName) == ["f4", "f3", "f2"])
    }

    @Test func cancellationStopsRunningWork() async throws {
        let center = TransferCenter()
        let running = Task {
            try await center.perform(direction: .upload, itemName: "slow") {
                try await Task.sleep(nanoseconds: 10_000_000_000)
                return self.item("slow")
            }
        }

        // Wait until the record leaves the queued state.
        var id: ULID?
        for _ in 0..<10_000 {
            if let record = await center.snapshot().first, record.state == .running {
                id = record.id
                break
            }
            await Task.yield()
        }
        let transferID = try #require(id)
        await center.cancel(id: transferID)

        do {
            _ = try await running.value
            Issue.record("Expected cancellation")
        } catch is CancellationError {
            // expected
        }
        #expect(await center.snapshot().first?.state == .cancelled)
    }

    @Test func pausedQueueHoldsTransfersUntilResumed() async throws {
        let center = TransferCenter()
        await center.pause()

        let transfer = Task {
            try await center.perform(direction: .upload, itemName: "held") {
                self.item("held")
            }
        }

        try await Task.sleep(nanoseconds: 50_000_000)
        #expect(await center.snapshot().first?.state == .queued)

        await center.resume()
        _ = try await transfer.value
        #expect(await center.snapshot().first?.state == .completed)
    }

    @Test func cancellingWhilePausedStopsWaiter() async throws {
        let center = TransferCenter()
        await center.pause()

        let transfer = Task {
            try await center.perform(direction: .upload, itemName: "held") {
                self.item("held")
            }
        }

        try await Task.sleep(nanoseconds: 50_000_000)
        let id = try #require(await center.snapshot().first?.id)
        await center.cancel(id: id)

        do {
            _ = try await transfer.value
            Issue.record("Expected cancellation")
        } catch is CancellationError {
            // expected
        }
        #expect(await center.snapshot().first?.state == .cancelled)
    }

    @Test func concurrentTransfersStayIndependent() async throws {
        let center = TransferCenter()
        try await withThrowingTaskGroup(of: Void.self) { group in
            for index in 0..<4 {
                group.addTask {
                    try await center.perform(direction: .upload, itemName: "c\(index)") {
                        self.item("c\(index)")
                    }
                }
            }
            try await group.waitForAll()
        }
        let snapshot = await center.snapshot()
        #expect(snapshot.count == 4)
        #expect(Set(snapshot.map(\.itemName)) == ["c0", "c1", "c2", "c3"])
        #expect(snapshot.allSatisfy { $0.state == .completed })
    }
}
