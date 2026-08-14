<p align="center">
  <img src="ScanPaste/Assets.xcassets/AppIcon.appiconset/icon_256x256.png" width="120" height="120" alt="ScanPaste App 图标">
</p>

<h1 align="center">ScanPaste</h1>

<p align="center">
  把 Mac 上的文本、图片和文件带到身边的任意设备。<br>
  扫码即用，手机无需安装 App。
</p>

<p align="center">
  <a href="README.md">English</a> · <a href="README.zh-CN.md">简体中文</a>
</p>

<p align="center">
  <img src="https://img.shields.io/badge/macOS-15.0%2B-000000?logo=apple&logoColor=white" alt="macOS 15.0+">
  <img src="https://img.shields.io/badge/Swift-5.0-F05138?logo=swift&logoColor=white" alt="Swift 5.0">
  <a href="https://github.com/sugite/ScanPaste/actions/workflows/ci.yml"><img src="https://github.com/sugite/ScanPaste/actions/workflows/ci.yml/badge.svg" alt="CI"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-2f80ed" alt="MIT License"></a>
</p>

ScanPaste 是一个轻量的 macOS 菜单栏 App。它会在当前局域网临时提供一个带鉴权的网页，手机或平板扫码后，就能复制 Mac 文本、保存图片或下载文件。

无需移动端 App，无需键盘扩展，无需账号，也不经过云端中转。

## 能做什么

| 文本 | 图片 | 文件 |
| --- | --- | --- |
| 浏览最近 10 条记录，通过浏览器兼容方案复制文本。 | 查看缩略图和原图，长按保存；浏览器支持时也可调起系统分享。 | 下载一个或多个普通文件，支持短期凭证、流式传输和 HTTP Range。 |

其他能力：

- 原生 SwiftUI 菜单栏界面，不显示 Dock 图标。
- 提供首次启动引导、可调整大小的设置窗口、端口配置和登录时启动。
- macOS 与移动网页均支持英文和简体中文。
- 剪贴板历史只保存在内存中，退出 ScanPaste 后清空。
- 诊断日志只记录元数据，按天分割并最多保留 7 天。

## 快速开始

1. 启动 ScanPaste，点击菜单栏中的剪贴板图标。
2. 根据需要选择局域网地址，然后点击“生成分享二维码”。
3. 使用处于同一可达网络的手机或平板扫码。
4. 在网页点击“刷新”，查看最近的剪贴板记录。

分享会话会在 30 分钟后自动停止，也可以随时在菜单栏中停止或重新生成。

## 工作方式

```mermaid
flowchart LR
    A["macOS 剪贴板"] --> B["内存历史<br/>最多 10 条"]
    B --> C["本地 NWListener<br/>临时 HTTP 会话"]
    C --> D["二维码令牌<br/>保存在 URL fragment"]
    D --> E["移动端浏览器"]
    E -->|"带鉴权的刷新"| C
    C -->|"文本、图片或文件流"| E
```

ScanPaste 每 3 秒检查一次 `NSPasteboard.changeCount`。每次剪贴板变化会生成一条按新到旧排列的历史记录：

| 剪贴板内容 | 保存方式 | 限制 |
| --- | --- | --- |
| 文本 | 完整保存在内存 | 单条 1 MiB |
| 复制的图片或截图 | PNG 原图和 JPEG 缩略图保存在内存 | 单张 15 MiB，图片历史总预算 64 MiB |
| 从 Finder 复制的文件 | 只保存 File URL 和安全元数据，下载时读取文件 | 每条最多 20 个普通文件 |

从 Finder 复制 PNG/JPG 会按“文件”处理。要测试图片预览链路，可以在预览或浏览器中复制图像内容，或者按 `Control-Shift-Command-4` 将截图复制到剪贴板。

移动网页以独立的 HTML、CSS 和 JavaScript 资源维护在 `ScanPaste/Web`，运行时文案和限制由 `/api/config` 提供。

## 安全与隐私

ScanPaste 面向可信局域网中的短时使用：

- 每次分享都会生成新的高强度随机令牌，并在 30 分钟后失效。
- 令牌保存在二维码 URL 的 fragment 中，不会随首次 HTTP 请求发送；JavaScript 随后通过 `X-ScanPaste-Token` 请求头鉴权。
- 文件下载使用资源级随机凭证，2 分钟后失效；下载 URL 不包含主会话令牌。
- 页面和接口响应均禁止缓存。
- 网页永远不会收到 Mac 的绝对文件路径。
- 日志不记录剪贴板正文、访问令牌和绝对文件路径。

当前本地服务使用普通 HTTP，流量没有加密。请勿在公共或不可信 Wi-Fi 上传递密码、私钥等敏感内容。

项目已启用 Hardened Runtime，但目前关闭 App Sandbox。当前形态适合本地编译、未签名分发或 Developer ID 分发，不适合直接提交 Mac App Store。

## 当前限制

- 目前只支持 Mac 到移动设备，网页还不能主动把内容发回 Mac。
- 仅支持局域网，没有远程 HTTPS 中继。
- 文件夹会被跳过，不会自动打包。
- 超过 15 MiB 的图片会被跳过，并在移动网页提示。
- 下载时，文件必须仍然存在，且大小、修改时间和资源标识与复制时一致。
- Web Share 和现代 Clipboard API 取决于浏览器及安全上下文；页面为局域网 HTTP 提供了可用的降级方案。

## 从源码构建

要求：

- macOS 15.0 或更高版本
- Xcode 26 或兼容工具链

```bash
git clone https://github.com/sugite/ScanPaste.git
cd ScanPaste
open ScanPaste.xcodeproj
```

选择共享的 `ScanPaste` scheme，在 **My Mac** 上运行。也可以通过命令行进行未签名构建：

```bash
xcodebuild \
  -project ScanPaste.xcodeproj \
  -scheme ScanPaste \
  -configuration Release \
  CODE_SIGNING_ALLOWED=NO \
  build
```

## 发布版本

如需在本机生成与 GitHub Release 相同的未签名 ZIP：

```bash
bash Scripts/package-release.sh 1.0.0
```

脚本会在 `dist/` 下生成：

```text
ScanPaste-1.0.0-macOS.zip
ScanPaste-1.0.0-macOS.zip.sha256
```

`.github/workflows/release.yml` 已配置自动发布。确认用于发布的提交已经进入 `main` 后，创建并推送语义化版本标签：

```bash
git tag -a v1.0.0 -m "ScanPaste v1.0.0"
git push origin v1.0.0
```

GitHub Actions 会自动执行测试、构建 Release App、打包 ZIP、生成 SHA-256 校验文件，并创建包含两个附件的 GitHub Release。GitHub 自动显示的“Source code”压缩包只是源码，普通用户应下载 `ScanPaste-<版本>-macOS.zip`。

当前发布产物没有签名。用户首次运行需要右键选择“打开”，或者前往“系统设置 → 隐私与安全性”允许 ScanPaste。后续可以在不改变标签发布流程的前提下，增加 Developer ID 签名、Apple 公证和 DMG。

## 常见问题

**手机打不开网页**

- 确认 Mac 和移动设备在当前网络中能够互相访问。
- 尝试菜单栏 App 中显示的其他地址。
- macOS 询问时，允许入站连接和本地网络访问。
- 避免使用开启了客户端隔离的访客 Wi-Fi。

**网页提示令牌无效**

重新生成二维码并打开扫码得到的完整地址。旧标签页属于之前的分享会话，会被拒绝。

**文件突然无法下载**

文件可能在复制后被移动或修改。请在 Finder 中重新复制，然后刷新网页。

**需要进一步定位问题**

打开“设置 → 打开日志目录”。日志位于 ScanPaste 的 Application Support 目录，按天分割并在 7 天后自动删除。

## 项目结构

```text
ScanPaste/
├── ScanPasteApp.swift             菜单栏 App 入口
├── ClipboardServer.swift          本地 HTTP 路由与会话
├── HTTPRequestParser.swift        严格的 HTTP 请求校验
├── ClipboardHistoryStore.swift    文本、图片和文件历史
├── FileDownloadResponder.swift    流式传输与 Range 响应
├── AppLogger.swift                按天轮转的诊断日志
├── Localizable.xcstrings          中英文文案
└── Web/                            移动端网页
ScanPasteTests/                     解析器与日志安全测试
```

## 路线图

- [x] 最近文本剪贴板
- [x] 图片预览与原图访问
- [x] 多个普通文件下载
- [x] macOS 和移动网页本地化
- [x] 自动发布未签名 ZIP
- [ ] 远程 HTTPS 中继
- [ ] 移动设备主动发送到 Mac
- [ ] 签名发布与自动更新

## 参与贡献

欢迎提交 Issue 和 Pull Request。请尽量保持改动聚焦，保留“移动端零安装”的核心流程，同步更新英文与简体中文用户文案，并在提交 PR 前确认共享的 `ScanPaste` scheme 可以正常构建并通过测试。

如果发现安全问题，请勿在公开 Issue 中粘贴访问令牌、剪贴板内容或私人文件路径。

## 许可证

ScanPaste 使用 [MIT License](LICENSE) 开源。
