import Domain
import Foundation
import IndexStore

/// Sanitized diagnostics bundle (docs/18 §2).
///
/// Deliberately contains no file names, paths, peer IDs, message text,
/// credentials or session data: only versions, counts and revision numbers.
public struct DiagnosticsReport: Codable, Sendable, Equatable {
    public let generatedAt: Date
    public let appVersion: String
    public let macOSVersion: String
    public let architecture: String
    public let schemaVersion: Int32
    public let spaceCount: Int
    public let spaceRevisions: [Int64]
    public let operationCounts: [String: Int]

    public init(
        generatedAt: Date = Date(),
        appVersion: String,
        macOSVersion: String,
        architecture: String,
        schemaVersion: Int32,
        spaceCount: Int,
        spaceRevisions: [Int64],
        operationCounts: [String: Int]
    ) {
        self.generatedAt = generatedAt
        self.appVersion = appVersion
        self.macOSVersion = macOSVersion
        self.architecture = architecture
        self.schemaVersion = schemaVersion
        self.spaceCount = spaceCount
        self.spaceRevisions = spaceRevisions
        self.operationCounts = operationCounts
    }
}

public struct DiagnosticsExporter: Sendable {
    public init() {}

    public func makeReport(repository: SQLiteIndexRepository, appVersion: String) async throws -> DiagnosticsReport {
        let schemaVersion = try await repository.currentSchemaVersion()
        let spaces = try await repository.spaces()
        let counts = try await repository.operationStateCounts()

        return DiagnosticsReport(
            appVersion: appVersion,
            macOSVersion: ProcessInfo.processInfo.operatingSystemVersionString,
            architecture: Self.architecture,
            schemaVersion: schemaVersion,
            spaceCount: spaces.count,
            spaceRevisions: spaces.map(\.remoteRevision).sorted(),
            operationCounts: Dictionary(uniqueKeysWithValues: counts.map { ($0.key.rawValue, $0.value) })
        )
    }

    public func write(_ report: DiagnosticsReport, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(report).write(to: url, options: .atomic)
    }

    private static var architecture: String {
        #if arch(arm64)
            return "arm64"
        #elseif arch(x86_64)
            return "x86_64"
        #else
            return "unknown"
        #endif
    }
}
