import Combine
import Domain
import FileProvider
import Foundation
import SharedContracts

/// Sendable projection of a registered File Provider domain.
struct FileProviderDomainInfo: Identifiable, Hashable, Sendable {
    let identifier: String
    let displayName: String

    var id: String { identifier }
}

/// Registers / removes the File Provider domain shown in Finder
/// (docs/06 §4). Domain identifiers are derived from the space ULID and
/// never contain phone numbers or usernames.
@MainActor
final class FileProviderDomainController: ObservableObject {
    @Published private(set) var domains: [FileProviderDomainInfo] = []
    @Published private(set) var lastError: String?

    static func domainIdentifier(for spaceID: DriveItemID) -> String {
        FileProviderDomainNaming.identifier(for: spaceID)
    }

    func refresh() async {
        do {
            domains = try await Self.loadDomains()
            lastError = nil
        } catch {
            lastError = "读取 File Provider 域失败。"
        }
    }

    /// `nonisolated`: NSFileProviderManager invokes the completion on a
    /// background queue, so the closure must not require the main actor.
    private nonisolated static func loadDomains() async throws -> [FileProviderDomainInfo] {
        try await withCheckedThrowingContinuation {
            (continuation: CheckedContinuation<[FileProviderDomainInfo], Error>) in
            NSFileProviderManager.getDomainsWithCompletionHandler { registered, error in
                if let error {
                    continuation.resume(throwing: error)
                    return
                }
                // NSFileProviderDomain is not Sendable: project inside the
                // callback and only send value types.
                let infos = registered.map {
                    FileProviderDomainInfo(identifier: $0.identifier.rawValue, displayName: $0.displayName)
                }
                continuation.resume(returning: infos)
            }
        }
    }

    func enable(spaceID: DriveItemID, title: String) async {
        let identifier = Self.domainIdentifier(for: spaceID)
        guard !domains.contains(where: { $0.identifier == identifier }) else {
            return
        }
        let domain = NSFileProviderDomain(
            identifier: NSFileProviderDomainIdentifier(rawValue: identifier),
            displayName: title
        )
        do {
            try await NSFileProviderManager.add(domain)
            await refresh()
        } catch {
            lastError = "注册 File Provider 域失败。"
        }
    }

    func disable(spaceID: DriveItemID) async {
        let identifier = Self.domainIdentifier(for: spaceID)
        guard domains.contains(where: { $0.identifier == identifier }) else {
            return
        }
        let domain = NSFileProviderDomain(
            identifier: NSFileProviderDomainIdentifier(rawValue: identifier),
            displayName: identifier
        )
        do {
            try await NSFileProviderManager.remove(domain)
            await refresh()
        } catch {
            lastError = "移除 File Provider 域失败。"
        }
    }
}
