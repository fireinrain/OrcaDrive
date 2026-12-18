import Domain
import Testing

struct ErrorRecoveryTests {
    @Test func mapsRepresentativeErrors() {
        #expect(ErrorRecovery.guidance(for: .authenticationRequired).action == .signInAgain)
        #expect(ErrorRecovery.guidance(for: .apiCredentialsMissing).action == .signInAgain)
        #expect(ErrorRecovery.guidance(for: .rateLimited(retryAfter: 5)).action == .waitAndRetry)
        #expect(ErrorRecovery.guidance(for: .networkUnavailable).action == .checkNetwork)
        #expect(ErrorRecovery.guidance(for: .agentUnavailable).action == .checkNetwork)
        #expect(ErrorRecovery.guidance(for: .insufficientDiskSpace).action == .freeDiskSpace)
        #expect(ErrorRecovery.guidance(for: .cryptoAuthenticationFailed).action == .enterEncryptionPassword)
        #expect(ErrorRecovery.guidance(for: .permissionDenied).action == .checkChannelPermissions)
        #expect(ErrorRecovery.guidance(for: .versionConflict).action == .resolveConflict)
        #expect(ErrorRecovery.guidance(for: .nameConflict).action == .resolveConflict)
        #expect(ErrorRecovery.guidance(for: .operationCancelled).action == .none)
        #expect(ErrorRecovery.guidance(for: .corruptIndex).action == .contactSupport)
        #expect(ErrorRecovery.guidance(for: .unknown).action == .retry)
    }

    @Test func categoriesAreConsistentWithActions() {
        let cases: [DriveError] = [
            .authenticationRequired, .permissionDenied, .rateLimited(retryAfter: nil),
            .networkUnavailable, .remoteObjectNotFound, .versionConflict,
            .insufficientDiskSpace, .cryptoAuthenticationFailed, .databaseFailure,
            .operationCancelled, .unsupportedFormat, .integrityCheckFailed,
            .tdlib(code: 500, sanitizedMessage: "x"), .unknown,
        ]
        for error in cases {
            let guidance = ErrorRecovery.guidance(for: error)
            if guidance.action == .none {
                #expect(guidance.category == .cancelled, "\(error) unexpectedly silent")
            }
        }
    }
}
