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
        window.title = "欢迎使用 ScanPaste"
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
                    Text("欢迎使用 ScanPaste")
                        .font(.largeTitle.bold())
                    Text("不安装移动端 App，也能把 Mac 当前文本剪贴板带到手机或平板。")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }

                ViewThatFits(in: .horizontal) {
                    stepsLayout(axis: .horizontal)
                    stepsLayout(axis: .vertical)
                }

                Label("内容仅在你主动刷新时读取；当前版本只通过局域网传输，不保存历史。", systemImage: "lock.shield")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))

                VStack(spacing: 8) {
                    Button("开始使用") {
                        completion()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)

                    Text("ScanPaste 会留在菜单栏，不会显示 Dock 图标。")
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
                title: "在 Mac 复制",
                detail: "复制需要带到移动设备的文本"
            )
            OnboardingStep(
                number: 2,
                icon: "qrcode.viewfinder",
                title: "生成并扫码",
                detail: "从菜单栏生成临时二维码"
            )
            OnboardingStep(
                number: 3,
                icon: "ipad.and.iphone",
                title: "刷新并复制",
                detail: "在浏览器获取并复制文本"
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

                Text("\(number)")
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
