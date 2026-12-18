import Domain
import FileProvider
import IndexStore
import SharedContracts
import XCTest

final class FileProviderDomainTests: XCTestCase {
    /// Verifies that the app can register and remove a File Provider domain
    /// at runtime (the Finder-side listing still needs manual verification).
    func testAddAndRemoveDomain() async throws {
        let identifier = NSFileProviderDomainIdentifier(rawValue: "orcadrive-test-\(ULID.generate().description)")
        let domain = NSFileProviderDomain(identifier: identifier, displayName: "OrcaDrive Test")

        try await add(domain)
        let registered = try await domainIdentifiers()
        XCTAssertTrue(registered.contains(identifier.rawValue))

        try await remove(domain)
        let afterRemoval = try await domainIdentifiers()
        XCTAssertFalse(afterRemoval.contains(identifier.rawValue))
    }

    /// The extension must be reachable and expose the user-visible root.
    func testDomainLaunchesExtensionAndExposesStorage() async throws {
        let identifier = NSFileProviderDomainIdentifier(rawValue: "orcadrive-e2e-\(ULID.generate().description)")
        let domain = NSFileProviderDomain(identifier: identifier, displayName: "OrcaDriveE2E")
        try await add(domain)

        do {
            let manager = try XCTUnwrap(NSFileProviderManager(for: domain))
            var visiblePath: String?
            for _ in 0..<20 {
                visiblePath = try? await userVisibleRootPath(manager: manager)
                if visiblePath != nil {
                    break
                }
                try await Task.sleep(nanoseconds: 500_000_000)
            }
            XCTAssertNotNil(visiblePath, "Extension did not expose a user-visible root")
        } catch {
            try await remove(domain)
            throw error
        }

        try await remove(domain)
    }

    /// The same primitives the extension uses, exercised inside the sandboxed
    /// app host.
    func testSharedContainerOpensInSandbox() async throws {
        let identifier = try XCTUnwrap(SharedContainer.identifier())
        XCTAssertTrue(identifier.hasSuffix("com.fireinrian.orcadrive"))
        let shared = try XCTUnwrap(SharedContainer.sharedDirectory(identifier: identifier))

        // Fresh database inside the shared container: proves sandbox access
        // without depending on the app's existing index contents.
        let testsDirectory = shared.appendingPathComponent("Tests", isDirectory: true)
        try FileManager.default.createDirectory(at: testsDirectory, withIntermediateDirectories: true)
        let url = testsDirectory.appendingPathComponent("\(ULID.generate().description).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }

        let repository = try SQLiteIndexRepository(path: url.path)
        _ = try await repository.spaces()
        await repository.close()
    }

    private func userVisibleRootPath(manager: NSFileProviderManager) async throws -> String? {
        try await withCheckedThrowingContinuation { continuation in
            manager.getUserVisibleURL(for: .rootContainer) { url, error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: url?.path)
                }
            }
        }
    }

    // MARK: - Helpers

    /// Only Sendable values cross the continuation: NSFileProviderDomain is
    /// projected to its identifier inside the callback.
    private func domainIdentifiers() async throws -> [String] {
        try await withCheckedThrowingContinuation { continuation in
            NSFileProviderManager.getDomainsWithCompletionHandler { domains, error in
                if let error {
                    continuation.resume(throwing: error)
                    return
                }
                continuation.resume(returning: domains.map { $0.identifier.rawValue })
            }
        }
    }

    private func add(_ domain: NSFileProviderDomain) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            NSFileProviderManager.add(domain) { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            }
        }
    }

    private func remove(_ domain: NSFileProviderDomain) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            NSFileProviderManager.remove(domain) { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            }
        }
    }
}
