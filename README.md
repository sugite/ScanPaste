# ScanPaste

ScanPaste 是一个轻量的 macOS 菜单栏 App：在 Mac 上生成临时二维码，iPhone 用系统相机扫码后即可在 Safari 获取 Mac 当前的文本剪贴板。手机端无需安装 App、键盘扩展或快捷指令。

> Scan your Mac clipboard. No iPhone app required.

## 当前能力

- 原生 SwiftUI 菜单栏界面，不显示 Dock 图标。
- 首次启动引导和独立设置窗口。
- 使用 `Network.framework` 在局域网临时提供网页。
- 每次分享生成新的高强度随机令牌，10 分钟后自动失效。
- 只有手机主动点击“刷新”时才读取 Mac 当前文本剪贴板。
- 不保存剪贴板历史，不经过云端。

## 使用方法

1. 使用 Xcode 打开 `ScanPaste.xcodeproj`。
2. 选择 `ScanPaste` scheme 并运行。
3. 点击 Mac 菜单栏的剪贴板图标。
4. 确认局域网地址和端口，点击“生成分享二维码”。
5. 用 iPhone 相机扫描二维码，在 Safari 打开网页。
6. 点击“刷新”，再点击“复制到 iPhone”。
7. 用完后在 Mac 上点击“停止分享”；未手动停止时，会话会在 10 分钟后自动失效。

## 系统要求

- macOS 15.0 或更高版本
- Xcode 26 或兼容版本
- Mac 和手机位于能够互相访问的网络

## 工作方式

Mac 使用 `NWListener` 监听所选端口，默认端口为 `17891`。二维码 URL 的 fragment 保存会话令牌，因此首次页面请求和常规访问日志不会携带令牌。网页只有在用户点击“刷新”后，才将令牌放入请求头并调用剪贴板接口。

文本响应上限为 64 KB，页面和接口响应均禁止缓存。本地 HTTP 页面无法稳定使用现代 Clipboard API，因此网页包含 Safari 兼容的复制降级流程。

更完整的组件说明、安全边界和后续计划见 [架构与路线图](docs/ARCHITECTURE_AND_ROADMAP.md)。

## 网络与安全

当前版本通过普通 HTTP 在局域网内直连，不经过云端，但传输本身没有加密。同一不可信网络上的攻击者仍可能观察流量，请勿在公共 Wi-Fi 上传递密码、密钥等敏感内容。

ScanPaste 保留 Hardened Runtime，但关闭 App Sandbox，以允许来自手机的入站连接。当前形态适合本地运行、未签名分发或 Developer ID 分发，不适合直接提交 Mac App Store。

## 项目状态

当前版本聚焦“Mac 到手机、文本、主动获取、零手机安装”这条最小链路。远程 HTTPS 中继和手机到 Mac 的主动发送已列入路线图，但不会引入剪贴板历史或静默后台同步。
