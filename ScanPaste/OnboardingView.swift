import AppKit
import SwiftUI

@MainActor
final class OnboardingWindowController: NSObject, NSWindowDelegate {
    static let shared = OnboardingWindowController()

    private var window: NSWindow?

    func show() {
        if let window {
            NSApplication.shared.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            return
        }

        let rootView = OnboardingView { [weak self] in
            UserDefaults.standard.set(true, forKey: ScanPasteDefaults.hasCompletedOnboarding)
            self?.window?.close()
        }
        let hostingController = NSHostingController(rootView: rootView)
        let window = NSWindow(contentViewController: hostingController)
        window.title = L10n.string("onboarding.welcome")
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.setContentSize(NSSize(width: 620, height: 470))
        window.minSize = NSSize(width: 420, height: 360)
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()

        self.window = window
        NSApplication.shared.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        window = nil
    }
}

private struct OnboardingView: View {
    let completion: () -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                VStack(spacing: 10) {
                    Image(systemName: "doc.on.clipboard.fill")
                        .font(.system(size: 48))
                        .foregroundStyle(.tint)
                    Text(L10n.string("onboarding.welcome"))
                        .font(.largeTitle.bold())
                    Text(L10n.string("onboarding.subtitle"))
                        .font(.title3)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }

                ViewThatFits(in: .horizontal) {
                    stepsLayout(axis: .horizontal)
                    stepsLayout(axis: .vertical)
                }

                Label(L10n.string("onboarding.privacy_note"), systemImage: "lock.shield")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))

                VStack(spacing: 8) {
                    Button(L10n.string("onboarding.get_started")) {
                        completion()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)

                    Text(L10n.string("onboarding.menu_bar_note"))
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(34)
            .frame(maxWidth: .infinity)
        }
        .frame(
            minWidth: 420,
            idealWidth: 620,
            maxWidth: .infinity,
            minHeight: 360,
            idealHeight: 470,
            maxHeight: .infinity
        )
    }

    @ViewBuilder
    private func stepsLayout(axis: Axis) -> some View {
        let steps = Group {
            OnboardingStep(
                number: 1,
                icon: "doc.on.doc",
                title: L10n.string("onboarding.step1.title"),
                detail: L10n.string("onboarding.step1.detail")
            )
            OnboardingStep(
                number: 2,
                icon: "qrcode.viewfinder",
                title: L10n.string("onboarding.step2.title"),
                detail: L10n.string("onboarding.step2.detail")
            )
            OnboardingStep(
                number: 3,
                icon: "ipad.and.iphone",
                title: L10n.string("onboarding.step3.title"),
                detail: L10n.string("onboarding.step3.detail")
            )
        }

        if axis == .horizontal {
            HStack(alignment: .top, spacing: 14) { steps }
        } else {
            VStack(spacing: 18) { steps }
        }
    }
}

private struct OnboardingStep: View {
    let number: Int
    let icon: String
    let title: String
    let detail: String

    var body: some View {
        VStack(spacing: 10) {
            ZStack(alignment: .topLeading) {
                Image(systemName: icon)
                    .font(.system(size: 30))
                    .frame(width: 58, height: 58)
                    .background(.blue.opacity(0.1), in: RoundedRectangle(cornerRadius: 14))

                Text(verbatim: String(number))
                    .font(.caption2.bold())
                    .foregroundStyle(.white)
                    .frame(width: 20, height: 20)
                    .background(.blue, in: Circle())
                    .offset(x: -6, y: -6)
            }
            Text(title)
                .font(.headline)
            Text(detail)
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
    }
}
