import ApplicationServices
import Domain
import Foundation
import IndexStore

/// Dependencies of the File Provider extension principal.
///
/// Production appex wiring: the extension reads its App Group container,
/// opens `SQLiteIndexRepository`, connects to the Telegram agent and creates
/// `FileUseCase`. The principal class is instantiated by the system, so the
/// appex `main` registers a factory before that happens.
public struct ExtensionServices: Sendable {
    public let repository: any DriveItemRepository
    public let changeLog: any ChangeLog
    public let content: any ContentService
    public let rootDisplayName: String

    public init(
        repository: any DriveItemRepository,
        changeLog: any ChangeLog,
        content: any ContentService,
        rootDisplayName: String = "OrcaDrive"
    ) {
        self.repository = repository
        self.changeLog = changeLog
        self.content = content
        self.rootDisplayName = rootDisplayName
    }
}

/// Process-level seam for the system-instantiated principal class.
///
/// This is a deliberate singleton: the File Provider extension principal has
/// no initializer arguments we control, so the appex `main` registers the
/// factory once at process start and the principal only reads it afterwards.
public final class ExtensionServiceRegistry: @unchecked Sendable {
    public static let shared = ExtensionServiceRegistry()

    private let lock = NSLock()
    private var factory: (@Sendable () throws -> ExtensionServices)?

    private init() {}

    public func register(_ factory: @escaping @Sendable () throws -> ExtensionServices) {
        lock.lock()
        defer { lock.unlock() }
        self.factory = factory
    }

    public func unregister() {
        lock.lock()
        defer { lock.unlock() }
        factory = nil
    }

    func make() throws -> ExtensionServices? {
        lock.lock()
        let factory = self.factory
        lock.unlock()
        return try factory?()
    }
}
