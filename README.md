# ScanPaste

[English](README.md) | [简体中文](README.zh-CN.md)

ScanPaste is a lightweight macOS menu bar app that turns your Mac's current text clipboard into a temporary local web page. Scan a QR code with a phone or tablet, open the page in a browser, and fetch the text when you need it—no mobile app, keyboard extension, or shortcut required.

> Scan your Mac clipboard. No mobile app required.

## Features

- Native SwiftUI menu bar interface with no Dock icon.
- First-run onboarding and a dedicated settings window.
- Temporary local web page powered by `Network.framework`.
- A new cryptographically secure random token for every share.
- Sessions expire automatically after 10 minutes.
- The Mac clipboard is read only after the mobile device explicitly taps **Refresh**.
- No clipboard history, disk persistence, cloud service, or analytics.
- English and Simplified Chinese interfaces.

## Usage

1. Open `ScanPaste.xcodeproj` in Xcode.
2. Select the `ScanPaste` scheme and run the app.
3. Click the clipboard icon in the Mac menu bar.
4. Confirm the local address and port, then click **Generate Sharing QR Code**.
5. Scan the QR code with a phone or tablet and open it in a browser.
6. Tap **Refresh**, then **Copy to This Device**.
7. Click **Stop Sharing** when finished. Otherwise, the session expires automatically after 10 minutes.

## Requirements

- macOS 15.0 or later
- Xcode 26 or a compatible version for local builds
- A Mac and mobile device that can reach each other on the same network
- An iPhone, iPad, Android device, or another device with a modern browser

## How It Works

The Mac uses `NWListener` on the selected port (`17891` by default). The QR code stores the session token in the URL fragment, so the token is not included in the initial HTTP request or ordinary access logs. JavaScript reads the fragment locally and sends the token in the `X-ScanPaste-Token` header only after the user taps **Refresh**.

Text responses are limited to 64 KB, and both the page and API responses disable caching. Local HTTP pages cannot consistently use the modern Clipboard API, so the page includes cross-browser copy fallbacks and a manual-copy fallback.

The mobile page follows the browser's language preference. The macOS app follows the system language.

For component details, security boundaries, and future plans, see [Architecture and Roadmap](docs/ARCHITECTURE_AND_ROADMAP.en.md).

## Network and Security

The current version transfers text directly over plain HTTP on the local network and does not use a cloud service. The connection is not encrypted, so another party on an untrusted network may be able to observe the text. Do not share passwords, private keys, or other sensitive material on public Wi-Fi.

ScanPaste keeps Hardened Runtime enabled but disables App Sandbox so it can accept inbound connections from mobile devices. The current architecture is suitable for local development, unsigned distribution, or Developer ID distribution, but not for direct Mac App Store submission.

## Project Status

The first version intentionally focuses on one small workflow: Mac to mobile device, text only, explicit fetch, and no mobile installation. A remote HTTPS relay and explicit mobile-to-Mac transfer are on the roadmap, while clipboard history and silent background synchronization remain out of scope.
