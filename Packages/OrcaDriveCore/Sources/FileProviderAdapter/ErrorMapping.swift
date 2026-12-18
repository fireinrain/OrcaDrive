import Domain
import FileProvider
import Foundation

enum ProviderErrorMapping {
    static func providerError(_ code: NSFileProviderError.Code) -> NSError {
        NSError(domain: NSFileProviderErrorDomain, code: code.rawValue, userInfo: nil)
    }

    /// Maps domain errors onto the only two error domains File Provider accepts.
    static func map(_ error: Error) -> Error {
        let nsError = error as NSError
        if nsError.domain == NSFileProviderErrorDomain {
            return nsError
        }
        if let driveError = error as? DriveError {
            switch driveError {
            case .itemNotFound, .remoteObjectNotFound, .operationNotFound:
                return providerError(.noSuchItem)
            case .authenticationRequired:
                return providerError(.notAuthenticated)
            case .networkUnavailable, .providerUnavailable, .agentUnavailable:
                return providerError(.serverUnreachable)
            case .operationCancelled:
                return NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError)
            case .permissionDenied:
                return NSError(domain: NSCocoaErrorDomain, code: NSFileReadNoPermissionError)
            case .operationNotSupported:
                return NSError(domain: NSCocoaErrorDomain, code: NSFeatureUnsupportedError)
            case .versionConflict:
                if #available(macOS 12.3, *) {
                    return providerError(.versionNoLongerAvailable)
                }
                return providerError(.noSuchItem)
            default:
                break
            }
        }
        return NSError(
            domain: NSCocoaErrorDomain,
            code: NSXPCConnectionReplyInvalid,
            userInfo: [NSUnderlyingErrorKey: error]
        )
    }
}
