import ServiceManagement
import SwiftUI

struct ScanPasteSettingsView: View {
    @AppStorage("serverPort") private var serverPort = 17_891
    @State private var launchAtLogin = false
    @State private var loginItemError: String?

    var body: some View {
        Form {
            Section("通用") {
                LabeledContent("默认监听端口") {
                    TextField("端口", value: $serverPort, format: .number)
                        .multilineTextAlignment(.trailing)
                        .frame(minWidth: 80, idealWidth: 96, maxWidth: 120)
                        .onSubmit(validatePort)
                }

                Toggle("登录时启动 ScanPaste", isOn: Binding(
                    get: { launchAtLogin },
                    set: updateLaunchAtLogin
                ))

                if let loginItemError {
                    Text(loginItemError)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }

            Section("隐私与安全") {
                Text("本地分享会话使用一次性随机令牌，10 分钟后失效。ScanPaste 不保存剪贴板历史。当前局域网传输使用 HTTP，请仅在可信网络中使用。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Button("重新显示首次引导") {
                    OnboardingWindowController.shared.show()
                }
            }

            Section("关于") {
                LabeledContent("版本", value: appVersion)
                Text("ScanPaste · Scan your Mac clipboard. No mobile app required.")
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
            loginItemError = "无法更新登录启动项：\(error.localizedDescription)"
        }

        launchAtLogin = SMAppService.mainApp.status == .enabled
    }
}
