import AppKit

@MainActor
final class ScanPasteAppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        guard !UserDefaults.standard.bool(forKey: ScanPasteDefaults.hasCompletedOnboarding) else {
            return
        }

        OnboardingWindowController.shared.show()
    }
}

enum ScanPasteDefaults {
    static let hasCompletedOnboarding = "hasCompletedOnboarding"
}
