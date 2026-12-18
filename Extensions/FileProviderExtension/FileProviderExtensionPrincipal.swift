import FileProvider
import FileProviderAdapter

/// Principal class named in the extension Info.plist.
///
/// The system instantiates one instance per domain with no other arguments,
/// so shared services are registered here before the superclass reads them.
final class FileProviderExtensionPrincipal: DriveFileProviderExtension {
    required init(domain: NSFileProviderDomain) {
        ExtensionServiceRegistry.shared.register {
            try FileProviderRuntime.makeServices()
        }
        super.init(domain: domain)
    }
}
