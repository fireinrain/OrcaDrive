import Foundation

/// Typed error model shared by the domain layer.
///
/// Cases mirror docs/17 §3. Associated values must never carry unsanitized
/// Telegram responses, credentials or file content.
public enum DriveError: Error, Sendable, Equatable {
    // MARK: Input / model validation
    case invalidRange
    case invalidPartManifest
    case corruptPartManifest
    case invalidOperationTransition(from: OperationState, to: OperationState)

    // MARK: Remote state
    case itemNotFound
    case remoteObjectNotFound
    case remoteReferenceExpired
    case versionConflict
    case itemVersionChanged
    case nameConflict
    case invalidMove
    case indexConflict
    case corruptIndex
    /// Local projection was created before the ULID identifier format.
    case localIndexNeedsReset

    // MARK: Account / permission
    case authenticationRequired
    case apiCredentialsMissing
    case permissionDenied

    // MARK: Transient failures
    case rateLimited(retryAfter: TimeInterval?)
    case networkUnavailable
    case insufficientDiskSpace
    case providerUnavailable
    case agentUnavailable

    // MARK: Local failures
    case databaseFailure
    case integrityCheckFailed
    case cryptoAuthenticationFailed
    case unsupportedFormat
    case operationNotSupported

    // MARK: Operation lifecycle
    case operationNeedsReconciliation
    case operationCancelled
    case operationNotFound
    case duplicateIdempotencyKey

    // MARK: Telegram boundary
    /// `sanitizedMessage` must already be scrubbed of secrets and PII.
    case tdlib(code: Int, sanitizedMessage: String)

    case unknown
}
