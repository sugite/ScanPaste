import ServiceManagement
import SwiftUI

struct ScanPasteSettingsView: View {
    @AppStorage("serverPort") private var serverPort = 17_891
    @State private var launchAtLogin = false
    @State private var loginItemError: String?

    var body: some View {
        Form {
            Section(L10n.string("settings.general")) {
                LabeledContent(L10n.string("settings.default_port")) {
                    TextField(L10n.string("common.port"), value: $serverPort, format: .number)
                        .multilineTextAlignment(.trailing)
                        .frame(minWidth: 80, idealWidth: 96, maxWidth: 120)
                        .onSubmit(validatePort)
                }

                Toggle(L10n.string("settings.launch_at_login"), isOn: Binding(
                    get: { launchAtLogin },
                    set: updateLaunchAtLogin
                ))

                if let loginItemError {
                    Text(loginItemError)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }

            Section(L10n.string("settings.privacy_security")) {
                Text(L10n.string("settings.privacy_description"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Button(L10n.string("settings.show_onboarding")) {
                    OnboardingWindowController.shared.show()
                }

                Button(L10n.string("settings.open_logs")) {
                    AppLogger.shared.revealInFinder()
                }

                Text(L10n.string("settings.log_retention"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section(L10n.string("settings.about")) {
                LabeledContent(L10n.string("settings.version"), value: appVersion)
                Text(L10n.string("settings.tagline"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .padding(4)
        .frame(
            minWidth: 420,
            idealWidth: 520,
            maxWidth: .infinity,
            minHeight: 320,
            idealHeight: 420,
            maxHeight: .infinity
        )
        .onAppear {
            launchAtLogin = SMAppService.mainApp.status == .enabled
            validatePort()
        }
    }

    private var appVersion: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
        return "\(version) (\(build))"
    }

    private func validatePort() {
        if !(1...65_535).contains(serverPort) {
            serverPort = 17_891
        }
    }

    private func updateLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            loginItemError = nil
        } catch {
            loginItemError = L10n.format("settings.login_item_error", error.localizedDescription)
        }

        launchAtLogin = SMAppService.mainApp.status == .enabled
    }
}
