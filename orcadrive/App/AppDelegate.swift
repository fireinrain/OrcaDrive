import AppKit
import SharedContracts

/// Enforces a single running instance: a menu bar app survives window close,
/// and a second instance would start a second agent competing for the same
/// TDLib database.
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        if !SingleInstanceLock.shared.acquire(at: SingleInstanceLock.defaultLockURL()) {
            Log.info(.appLifecycle, "another instance owns the lock; terminating")
            NSApplication.shared.terminate(nil)
            return
        }
        Log.info(.appLifecycle, "single instance lock acquired")
    }

    func applicationWillTerminate(_ notification: Notification) {
        SingleInstanceLock.shared.release()
    }
}
