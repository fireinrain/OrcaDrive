import ApplicationServices
import Domain
import FileProviderAdapter
import Foundation
import IndexStore
import SharedContracts

/// Builds the services used by the File Provider extension.
///
/// Reads the shared SQLite projection from the App Group container and talks
/// to the embedded Telegram agent for remote content. Failures are typed so
/// the principal can report a meaningful File Provider error.
enum FileProviderRuntime {
    /// One sink per extension process; the app and agent write to the same
    /// directory through the App Group.
    private static let installLogSink: Void = {
        if let sink = try? FileLogSink(configuration: .init(directory: FileLogSink.defaultDirectory())) {
            FileLogSinkRegistry.install(sink)
        }
    }()

    static func makeServices() throws -> ExtensionServices {
        _ = installLogSink
        guard let identifier = SharedContainer.identifier() else {
            Log.error(.providerEnumeration, "makeServices: app group identifier unavailable")
            throw DriveError.agentUnavailable
        }
        guard let databaseURL = SharedContainer.indexDatabaseURL(identifier: identifier) else {
            Log.error(
                .providerEnumeration,
                "makeServices: shared container unavailable for \(identifier)")
            throw DriveError.agentUnavailable
        }
        let repository: SQLiteIndexRepository
        do {
            repository = try SQLiteIndexRepository(path: databaseURL.path)
        } catch {
            Log.error(
                .providerEnumeration,
                "makeServices: index open failed \(String(describing: error))")
            throw DriveError.databaseFailure
        }
        Log.info(.providerEnumeration, "makeServices: ready (\(identifier))")
        // The extension cannot connect to the app's embedded XPC service
        // ("No such process"), so requests go through the App Group queue.
        let shared =
            SharedContainer.sharedDirectory(identifier: identifier)
            ?? databaseURL.deletingLastPathComponent()
        let queue = CommandQueue(
            configuration: .init(directory: shared.appendingPathComponent("Commands", isDirectory: true))
        )
        return ExtensionServices(
            repository: repository,
            changeLog: repository,
            content: AgentBackedContentService(client: CommandQueueAgentClient(queue: queue))
        )
    }
}
