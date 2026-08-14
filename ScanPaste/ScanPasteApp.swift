import AppKit
import SwiftUI

@main
struct ScanPasteApp: App {
    @NSApplicationDelegateAdaptor(ScanPasteAppDelegate.self) private var appDelegate
    @StateObject private var server = ClipboardServer()

    var body: some Scene {
        MenuBarExtra("ScanPaste", systemImage: "doc.on.clipboard") {
            ClipboardMenuView(server: server)
        }
        .menuBarExtraStyle(.window)

        Settings {
            ScanPasteSettingsView()
        }
        .defaultSize(width: 520, height: 420)
        .windowResizability(.contentMinSize)
    }
}

private struct ClipboardMenuView: View {
    @Environment(\.openSettings) private var openSettings
    @ObservedObject var server: ClipboardServer
    @AppStorage("serverPort") private var port = 17_891
    @State private var portText = "17891"
    @State private var selectedAddress = ""
    @State private var showDiagnostics = false

    private var addresses: [LocalAddresses.Entry] {
        LocalAddresses.entries
    }

    private var effectiveAddress: String? {
        if addresses.contains(where: { $0.address == selectedAddress }) {
            return selectedAddress
        }
        return LocalAddresses.preferredIPv4
    }

    private var shareURL: URL? {
        guard let effectiveAddress else { return nil }
        return server.shareURL(address: effectiveAddress)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            statusHeader

            if server.isRunning {
                sharingContent
            } else {
                setupContent
            }

            DisclosureGroup("连接日志", isExpanded: $showDiagnostics) {
                diagnostics
            }
            .font(.caption)
            .foregroundStyle(.secondary)

            Divider()

            HStack(alignment: .firstTextBaseline) {
                Text("只在移动设备点“刷新”时读取当前文本剪贴板")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    openSettings()
                    NSApplication.shared.activate(ignoringOtherApps: true)
                } label: {
                    Image(systemName: "gearshape")
                }
                .buttonStyle(.plain)
                .help("ScanPaste 设置")
                Button("退出") { NSApplication.shared.terminate(nil) }
            }
        }
        .padding(16)
        .frame(minWidth: 340, idealWidth: 390, maxWidth: 460)
        .onAppear {
            portText = String(port)
            if selectedAddress.isEmpty {
                selectedAddress = LocalAddresses.preferredIPv4 ?? ""
            }
        }
    }

    private var statusHeader: some View {
        HStack(spacing: 9) {
            Image(systemName: server.isRunning ? "checkmark.circle.fill" : "circle.dashed")
                .foregroundStyle(server.isRunning ? .green : .secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(server.status)
                    .font(.headline)
                if server.isRunning {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        Text(remainingText(at: context.date))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            Spacer()
        }
    }

    @ViewBuilder
    private var setupContent: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("移动设备访问地址")
                .font(.caption)
                .foregroundStyle(.secondary)

            if addresses.isEmpty {
                Label("未检测到局域网 IPv4 地址", systemImage: "wifi.exclamationmark")
                    .foregroundStyle(.orange)
            } else if addresses.count == 1, let entry = addresses.first {
                Text(entry.displayName)
                    .textSelection(.enabled)
            } else {
                Picker("地址", selection: $selectedAddress) {
                    ForEach(addresses, id: \.self) { entry in
                        Text(entry.displayName).tag(entry.address)
                    }
                }
                .labelsHidden()
            }
        }

        VStack(alignment: .leading, spacing: 5) {
            Text("端口")
                .font(.caption)
                .foregroundStyle(.secondary)
            TextField("17891", text: $portText)
                .textFieldStyle(.roundedBorder)
        }

        Button {
            beginSharing()
        } label: {
            Label("生成分享二维码", systemImage: "qrcode")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .disabled(effectiveAddress == nil)

        Text("二维码使用一次性随机令牌，10 分钟后自动失效。Mac 与移动设备需要能通过当前局域网互相访问。")
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private var sharingContent: some View {
        if let shareURL, let qrImage = QRCodeGenerator.image(for: shareURL.absoluteString) {
            VStack(spacing: 11) {
                Image(nsImage: qrImage)
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
                    .frame(
                        minWidth: 160,
                        idealWidth: 210,
                        maxWidth: 230,
                        minHeight: 160,
                        idealHeight: 210,
                        maxHeight: 230
                    )
                    .padding(20)
                    .background(.white, in: RoundedRectangle(cornerRadius: 14))
                    .shadow(color: .black.opacity(0.06), radius: 16, y: 5)

                Text("用手机或平板扫码")
                    .font(.title3.weight(.semibold))
                Text("打开网页后，点“刷新”读取 Mac 当前剪贴板")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)

            VStack(alignment: .leading, spacing: 4) {
                Text("访问地址")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("\(shareURL.scheme ?? "http")://\(shareURL.host ?? ""):\(shareURL.port ?? port)")
                    .font(.system(.callout, design: .monospaced))
                    .textSelection(.enabled)
            }
        } else {
            Label("无法生成二维码，请停止后重试", systemImage: "exclamationmark.triangle")
                .foregroundStyle(.orange)
        }

        HStack {
            Button("重新生成") { beginSharing() }
                .buttonStyle(.bordered)
            Button("停止分享", role: .destructive) { server.stop() }
                .buttonStyle(.bordered)
            Spacer()
            Text("已读取 \(server.requestCount) 次")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var diagnostics: some View {
        VStack(alignment: .leading, spacing: 6) {
            ScrollView {
                Text(server.diagnosticText.isEmpty ? "暂无连接记录" : server.diagnosticText)
                    .font(.system(size: 10, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minHeight: 72, idealHeight: 95, maxHeight: 150)
            .padding(7)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 7))

            Button("清空日志") { server.clearDiagnostics() }
                .buttonStyle(.link)
        }
        .padding(.top, 6)
    }

    private func beginSharing() {
        guard let newPort = Int(portText), (1...65_535).contains(newPort) else { return }
        port = newPort
        server.startSharing(port: newPort)
    }

    private func remainingText(at date: Date) -> String {
        guard let expiresAt = server.expiresAt else { return "" }
        let seconds = max(0, Int(expiresAt.timeIntervalSince(date)))
        return String(format: "%d:%02d 后自动停止", seconds / 60, seconds % 60)
    }
}
