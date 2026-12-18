import Foundation

/// Coarse error family shown in the UI and used for retry decisions.
public enum RecoveryCategory: String, Codable, Sendable, CaseIterable {
    case authentication
    case permission
    case network
    case rateLimit
    case remoteContent
    case conflict
    case localDisk
    case crypto
    case database
    case provider
    case cancelled
    case unsupported
    case internalState
}

/// Concrete next step offered to the user. The UI localizes these; the core
/// never returns raw TDLib text (AGENTS.md §10).
public enum RecoveryAction: String, Codable, Sendable, CaseIterable {
    case signInAgain
    case checkChannelPermissions
    case waitAndRetry
    case checkNetwork
    case freeDiskSpace
    case enterEncryptionPassword
    case resolveConflict
    case retry
    case contactSupport
    case none
}

public struct RecoveryGuidance: Hashable, Sendable {
    public let category: RecoveryCategory
    public let action: RecoveryAction

    public init(category: RecoveryCategory, action: RecoveryAction) {
        self.category = category
        self.action = action
    }
}

public enum ErrorRecovery {
    public static func guidance(for error: DriveError) -> RecoveryGuidance {
        switch error {
        case .authenticationRequired, .apiCredentialsMissing:
            return RecoveryGuidance(category: .authentication, action: .signInAgain)

        case .permissionDenied:
            return RecoveryGuidance(category: .permission, action: .checkChannelPermissions)

        case .rateLimited:
            return RecoveryGuidance(category: .rateLimit, action: .waitAndRetry)

        case .networkUnavailable, .agentUnavailable, .providerUnavailable:
            return RecoveryGuidance(category: .network, action: .checkNetwork)

        case .itemNotFound, .remoteObjectNotFound, .remoteReferenceExpired:
            return RecoveryGuidance(category: .remoteContent, action: .retry)

        case .versionConflict, .itemVersionChanged, .indexConflict, .nameConflict, .invalidMove:
            return RecoveryGuidance(category: .conflict, action: .resolveConflict)

        case .insufficientDiskSpace:
            return RecoveryGuidance(category: .localDisk, action: .freeDiskSpace)

        case .cryptoAuthenticationFailed:
            return RecoveryGuidance(category: .crypto, action: .enterEncryptionPassword)

        case .databaseFailure:
            return RecoveryGuidance(category: .database, action: .contactSupport)

        case .localIndexNeedsReset:
            return RecoveryGuidance(category: .database, action: .retry)

        case .operationCancelled:
            return RecoveryGuidance(category: .cancelled, action: .none)

        case .unsupportedFormat, .operationNotSupported:
            return RecoveryGuidance(category: .unsupported, action: .contactSupport)

        case .integrityCheckFailed, .operationNeedsReconciliation, .operationNotFound,
            .duplicateIdempotencyKey:
            return RecoveryGuidance(category: .internalState, action: .retry)

        case .tdlib, .unknown:
            return RecoveryGuidance(category: .internalState, action: .retry)

        case .invalidRange, .invalidPartManifest, .corruptPartManifest, .corruptIndex,
            .invalidOperationTransition:
            return RecoveryGuidance(category: .internalState, action: .contactSupport)
        }
    }
}
