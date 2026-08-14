import AppKit
import SwiftUI

@main
struct ScanPasteApp: App {
    @NSApplicationDelegateAdaptor(ScanPasteAppDelegate.self) private var appDelegate
    @StateObject private var server = ClipboardServer()

    var body: some Scene {
        MenuBarExtra {
            ClipboardMenuView(server: server)
        } label: {
            Label {
                Text(verbatim: "ScanPaste")
            } icon: {
                Image(systemName: "doc.on.clipboard")
            }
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
    @State private var portText = String(17_891)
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

            DisclosureGroup(L10n.string("menu.connection_log"), isExpanded: $showDiagnostics) {
                diagnostics
            }
            .font(.caption)
            .foregroundStyle(.secondary)

            Divider()

            HStack(alignment: .firstTextBaseline) {
                Text(L10n.string("menu.privacy_note"))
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
                .help(L10n.string("menu.settings_help"))
                Button(L10n.string("menu.quit")) { NSApplication.shared.terminate(nil) }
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
            Text(L10n.string("menu.mobile_address"))
                .font(.caption)
                .foregroundStyle(.secondary)

            if addresses.isEmpty {
                Label(L10n.string("menu.no_local_ipv4"), systemImage: "wifi.exclamationmark")
                    .foregroundStyle(.orange)
            } else if addresses.count == 1, let entry = addresses.first {
                Text(entry.displayName)
                    .textSelection(.enabled)
            } else {
                Picker(L10n.string("menu.address"), selection: $selectedAddress) {
                    ForEach(addresses, id: \.self) { entry in
                        Text(entry.displayName).tag(entry.address)
                    }
                }
                .labelsHidden()
            }
        }

        VStack(alignment: .leading, spacing: 5) {
            Text(L10n.string("common.port"))
                .font(.caption)
                .foregroundStyle(.secondary)
            TextField(String(17_891), text: $portText)
                .textFieldStyle(.roundedBorder)
        }

        Button {
            beginSharing()
        } label: {
            Label(L10n.string("menu.generate_qr"), systemImage: "qrcode")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .disabled(effectiveAddress == nil)

        Text(L10n.string("menu.qr_security_note"))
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

                Text(L10n.string("menu.scan_with_mobile"))
                    .font(.title3.weight(.semibold))
                Text(L10n.string("menu.refresh_instruction"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Label(L10n.string("menu.qr_security_note"), systemImage: "lock.shield")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity)

            VStack(alignment: .leading, spacing: 4) {
                Text(L10n.string("menu.access_address"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(displayAddress(for: shareURL))
                    .font(.system(.callout, design: .monospaced))
                    .textSelection(.enabled)
            }
        } else {
            Label(L10n.string("menu.qr_failed"), systemImage: "exclamationmark.triangle")
                .foregroundStyle(.orange)
        }

        HStack {
            Button(L10n.string("menu.regenerate")) { beginSharing() }
                .buttonStyle(.bordered)
            Button(L10n.string("menu.stop_sharing"), role: .destructive) { server.stop() }
                .buttonStyle(.bordered)
            Spacer()
            Text(requestCountText)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var diagnostics: some View {
        VStack(alignment: .leading, spacing: 6) {
            ScrollView {
                Text(server.diagnosticText.isEmpty ? L10n.string("menu.no_connection_records") : server.diagnosticText)
                    .font(.system(size: 10, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minHeight: 72, idealHeight: 95, maxHeight: 150)
            .padding(7)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 7))

            Button(L10n.string("menu.clear_log")) { server.clearDiagnostics() }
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
        return L10n.format("menu.auto_stop_countdown", seconds / 60, seconds % 60)
    }

    private var requestCountText: String {
        L10n.requestCount(server.requestCount)
    }

    private func displayAddress(for url: URL) -> String {
        "\(url.scheme ?? "http")://\(url.host ?? ""):\(url.port ?? port)"
    }
}
