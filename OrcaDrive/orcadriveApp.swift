import SwiftUI

@main
struct OrcaDriveApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model = AppModel()
    @StateObject private var domainController = FileProviderDomainController()
    @StateObject private var launchAtLogin = LaunchAtLoginController()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(model)
                .environmentObject(domainController)
                .environmentObject(launchAtLogin)
        }

        // macOS 13+ API. If the minimum target is locked to 12.3, this must
        // be replaced by an AppKit NSStatusItem.
        MenuBarExtra {
            MenuBarView()
                .environmentObject(model)
                .environmentObject(domainController)
        } label: {
            Label("OrcaDrive", systemImage: "externaldrive.badge.icloud")
        }
    }
}
