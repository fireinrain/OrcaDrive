import Domain
import Testing
import TransferEngine

struct RetryPolicyTests {
    @Test func exponentialBackoffGrowsAndCaps() throws {
        let policy = try RetryPolicy(maxAttempts: 10, baseDelay: 1, maxDelay: 8, jitterFraction: 0)
        #expect(policy.decision(for: .networkUnavailable, attempt: 1, random: 0.5) == .retry(after: 1))
        #expect(policy.decision(for: .networkUnavailable, attempt: 2, random: 0.5) == .retry(after: 2))
        #expect(policy.decision(for: .networkUnavailable, attempt: 4, random: 0.5) == .retry(after: 8))
        #expect(policy.decision(for: .networkUnavailable, attempt: 7, random: 0.5) == .retry(after: 8))
    }

    @Test func respectsServerFloodWaitExactly() throws {
        let policy = try RetryPolicy(baseDelay: 1, jitterFraction: 0.5)
        #expect(policy.decision(for: .rateLimited(retryAfter: 25), attempt: 1, random: 0) == .retry(after: 25))
        #expect(policy.decision(for: .rateLimited(retryAfter: nil), attempt: 1, random: 0) == .retry(after: 1))
    }

    @Test func givesUpOnPermanentErrors() throws {
        let policy = try RetryPolicy()
        let permanent: [DriveError] = [
            .permissionDenied,
            .authenticationRequired,
            .apiCredentialsMissing,
            .operationCancelled,
            .cryptoAuthenticationFailed,
            .integrityCheckFailed,
            .insufficientDiskSpace,
            .corruptIndex,
            .itemNotFound,
            .remoteObjectNotFound,
            .versionConflict,
        ]
        for error in permanent {
            #expect(policy.decision(for: error, attempt: 1, random: 0.5) == .giveUp, "\(error) must not retry")
        }
    }

    @Test func givesUpAfterMaxAttempts() throws {
        let policy = try RetryPolicy(maxAttempts: 3, jitterFraction: 0)
        #expect(policy.decision(for: .networkUnavailable, attempt: 3, random: 0.5) == .giveUp)
        #expect(policy.decision(for: .networkUnavailable, attempt: 2, random: 0.5) == .retry(after: 2))
    }

    @Test func unknownErrorsUseBackoff() throws {
        let policy = try RetryPolicy(jitterFraction: 0)
        #expect(policy.decision(for: .unknown, attempt: 1, random: 0.5) == .retry(after: 1))
        #expect(
            policy.decision(for: .tdlib(code: 500, sanitizedMessage: "x"), attempt: 2, random: 0.5) == .retry(after: 2))
    }

    @Test func jitterStaysWithinFraction() throws {
        let policy = try RetryPolicy(baseDelay: 10, maxDelay: 100, jitterFraction: 0.2)
        for step in 0...10 {
            let random = Double(step) / 10
            guard case .retry(let delay) = policy.decision(for: .networkUnavailable, attempt: 1, random: random) else {
                Issue.record("Expected retry")
                return
            }
            #expect(delay >= 8 && delay <= 12)
        }
    }

    @Test func invalidParametersAreRejected() {
        #expect(throws: DriveError.invalidRange) {
            _ = try RetryPolicy(maxAttempts: 0)
        }
        #expect(throws: DriveError.invalidRange) {
            _ = try RetryPolicy(baseDelay: 5, maxDelay: 1)
        }
        #expect(throws: DriveError.invalidRange) {
            _ = try RetryPolicy(jitterFraction: 1.5)
        }
    }
}
