import Domain
import Foundation

/// Retry policy for transient Telegram / transport failures.
///
/// - Server-provided waits (FloodWait) are respected exactly.
/// - Deterministic failures are not retried blindly (docs/04 §11, docs/21 §7).
/// - `random` is injected so tests are deterministic; production passes a
///   value from the system RNG.
public struct RetryPolicy: Sendable {
    public enum Decision: Sendable, Equatable {
        case retry(after: TimeInterval)
        case giveUp
    }

    public let maxAttempts: Int
    public let baseDelay: TimeInterval
    public let maxDelay: TimeInterval
    public let jitterFraction: Double

    public init(
        maxAttempts: Int = 8,
        baseDelay: TimeInterval = 1,
        maxDelay: TimeInterval = 300,
        jitterFraction: Double = 0.2
    ) throws {
        guard maxAttempts > 0, baseDelay >= 0, maxDelay >= baseDelay,
            (0...1).contains(jitterFraction)
        else {
            throw DriveError.invalidRange
        }
        self.maxAttempts = maxAttempts
        self.baseDelay = baseDelay
        self.maxDelay = maxDelay
        self.jitterFraction = jitterFraction
    }

    /// `attempt` is 1-based (the number of the attempt that just failed).
    /// `random` must be in `[0, 1)`.
    public func decision(for error: DriveError, attempt: Int, random: Double) -> Decision {
        guard attempt < maxAttempts else {
            return .giveUp
        }

        switch error {
        case .rateLimited(let retryAfter):
            // Follow the server's wait; never hammer faster.
            return .retry(after: max(0, retryAfter ?? baseDelay))
        case .networkUnavailable, .agentUnavailable, .providerUnavailable:
            return .retry(after: backoff(attempt: attempt, random: random))
        case .remoteReferenceExpired:
            // Only after the adapter refreshed the file reference.
            return .retry(after: backoff(attempt: attempt, random: random))
        case .unknown, .tdlib:
            return .retry(after: backoff(attempt: attempt, random: random))
        case .authenticationRequired, .apiCredentialsMissing, .permissionDenied,
            .operationCancelled, .operationNeedsReconciliation,
            .cryptoAuthenticationFailed, .integrityCheckFailed,
            .unsupportedFormat, .corruptIndex, .localIndexNeedsReset, .corruptPartManifest,
            .databaseFailure, .insufficientDiskSpace,
            .itemNotFound, .remoteObjectNotFound,
            .versionConflict, .itemVersionChanged, .indexConflict, .nameConflict, .invalidMove,
            .invalidRange, .invalidPartManifest, .invalidOperationTransition, .operationNotSupported,
            .operationNotFound, .duplicateIdempotencyKey:
            return .giveUp
        }
    }

    private func backoff(attempt: Int, random: Double) -> TimeInterval {
        let exponent = min(attempt - 1, 20)
        let raw = min(maxDelay, baseDelay * pow(2, Double(exponent)))
        let clampedRandom = min(max(random, 0), 0.9999)
        let jitter = raw * jitterFraction * (2 * clampedRandom - 1)
        return max(0, raw + jitter)
    }
}
