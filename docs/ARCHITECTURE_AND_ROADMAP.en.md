# ScanPaste Architecture and Roadmap

[English](ARCHITECTURE_AND_ROADMAP.en.md) | [简体中文](ARCHITECTURE_AND_ROADMAP.md)

This document describes ScanPaste's product boundaries, current local-network architecture, proposed remote-relay design, and implementation roadmap. It serves as both a technical design document and a development checklist.

Last updated: 2026-08-14

## 1. Product Positioning

ScanPaste solves one deliberately narrow problem: a user has copied text on a Mac and wants it on a mobile device immediately, without installing a mobile app, extension, or shortcut.

Core experience:

1. Open ScanPaste from the Mac menu bar.
2. Generate a short-lived QR code.
3. Scan it with a phone or tablet and open the temporary page in a mobile browser.
4. Explicitly fetch, copy, or send text.

Product principles:

- **Mac-only installation**: only the Mac needs a native app.
- **Explicit action**: clipboard reads and writes must be triggered by the user.
- **Ephemeral by default**: sessions and content are short-lived and never form a history database.
- **Local first**: prefer a direct local-network connection without an internet dependency.
- **Small and auditable**: keep the product single-purpose so its network and clipboard behavior remain easy to inspect.

Explicitly out of scope:

- A general clipboard-history manager.
- Silent background clipboard access on mobile devices.
- Permanent availability or automatic synchronization of every copy operation.
- Images, files, and rich text in the first phase.
- Accounts, contacts, team spaces, or cloud content storage in the first phase.

## 2. macOS App Shape

ScanPaste is a complete macOS app whose primary entry point is the menu bar:

- `MenuBarExtra`: starts and stops sharing, generates QR codes, and shows status and diagnostics.
- Onboarding window: explains the three-step workflow and privacy boundaries on first launch.
- Settings window: controls the default port and launch-at-login behavior and shows privacy and version information.
- `LSUIElement = true`: hides the Dock icon and avoids an unnecessary main window.

A conventional main window should be reconsidered only if the app later needs persistent views such as a device list or file queue. Clipboard history itself remains out of scope.

## 3. Current Local-Network Architecture

```mermaid
flowchart LR
    U["Mac user"] --> M["Menu bar UI"]
    M --> S["ClipboardServer / NWListener"]
    M --> Q["QRCodeGenerator"]
    A["LocalAddresses"] --> M
    Q --> C["Mobile device scans QR code"]
    C --> W["Temporary mobile web page"]
    W -->|"HTTP + session token"| S
    S -->|"Read after explicit refresh"| P["NSPasteboard"]
    P --> S
    S -->|"Up to 64 KB of text"| W
    W -->|"Explicit copy"| I["Mobile-device clipboard"]
```

### 3.1 Component Responsibilities

| Component | Responsibility |
| --- | --- |
| `ScanPasteApp` | App lifecycle and composition of menu bar and settings scenes |
| `ScanPasteAppDelegate` | Displays onboarding on first launch |
| `ClipboardMenuView` | Local address, port, QR code, status, and diagnostics |
| `ClipboardServer` | Short-lived sessions, HTTP listener, authentication, and clipboard reads |
| `LocalAddresses` | Enumerates and ranks local IPv4 addresses reachable by a mobile device |
| `QRCodeGenerator` | Generates a QR code from the temporary access URL |
| `OnboardingView` | Explains the workflow and privacy model |
| `ScanPasteSettingsView` | Stores the default port, manages launch at login, and shows version information |
| `L10n` | Resolves app strings and browser-language-specific web strings |

### 3.2 Local Session Flow

1. The user clicks **Generate Sharing QR Code**.
2. The Mac generates a new 144-bit random token and a 10-minute expiration time.
3. `NWListener` listens on the selected TCP port.
4. The QR code points to `http://<mac-ip>:<port>/#<token>`.
5. The URL fragment is not sent with the initial HTTP request; local JavaScript reads it instead.
6. After the user taps **Refresh**, the page sends the token in the `X-ScanPaste-Token` header.
7. The server validates the token and expiration time before reading `NSPasteboard`.
8. The server returns no more than 64 KB of plain text and disables caching.
9. The user taps **Copy to This Device**. If automatic copying is denied, the page selects the text and asks the user to copy it manually.
10. Stopping the share or reaching the expiration time closes the listener and invalidates the token.

### 3.3 Current Security Boundary

Already implemented:

- An independent random token for every sharing session.
- The token stays in the URL fragment and out of ordinary HTTP request lines.
- Sessions expire automatically; regeneration invalidates the previous token.
- The clipboard is read only after an explicit request from the mobile device.
- No history, disk persistence, or third-party service.
- Response-size limits and `no-store` headers.

Known limitations:

- Local transfers use HTTP and do not provide transport encryption.
- A passive observer on the same network may see returned text.
- Enterprise, guest, or hotspot networks may isolate clients and block direct local connections.
- App Sandbox is currently disabled; input validation and network exposure should be tightened before a wider release.

## 4. Proposed Remote Mode

Remote mode should not expose the Mac's local HTTP listener to the public internet. Instead, the Mac should establish an encrypted outbound connection to a relay.

```mermaid
flowchart LR
    M["ScanPaste macOS App"] <-->|"WSS / end-to-end ciphertext"| R["HTTPS relay"]
    R <-->|"HTTPS/WSS / end-to-end ciphertext"| W["Mobile browser"]
    K["Session key in QR fragment"] --> M
    K --> W
```

### 4.1 Recommended Protocol

- The Mac creates a `session_id` and a 256-bit random `session_key`.
- The Mac connects to `wss://relay.example/...`, avoiding public IP, port-forwarding, and inbound firewall requirements.
- The QR code contains the public session address and the `session_key` in the URL fragment.
- The Mac and mobile browser encrypt messages end to end; the relay routes opaque ciphertext by `session_id`.
- The relay stores only short-lived routing state in memory and never persists plaintext or clipboard history.
- Every message contains a protocol version, direction, sequence number, timestamp, random nonce, and authentication tag to prevent replay and tampering.
- Sessions last 5–10 minutes and enforce connection, message-size, and request-rate limits.

### 4.2 Explicit Two-Way Interaction

“Two-way” means explicit user actions, not silent synchronization:

- **Mac → mobile device**: the user taps **Get Mac Clipboard** and the Mac responds within an active session. Per-request confirmation can be added later.
- **Mobile device → Mac**: the user pastes or types text into the web page and clicks **Send to Mac**. The Mac previews the content and asks for confirmation before writing it to the clipboard.

iOS/iPadOS Safari and Android browsers restrict web clipboard access in different ways. The page therefore cannot reliably read a mobile clipboard silently, and neither the protocol nor product copy should promise background synchronization.

### 4.3 Remote-Mode Security Requirements

Before remote mode ships:

- Publish a separate threat-model document.
- Use a reviewed end-to-end encryption design; do not invent low-level cryptographic primitives.
- Keep session keys out of server logs, request paths, query parameters, and analytics.
- Require Mac-side confirmation before writing mobile text to the Mac clipboard by default.
- Never persist content; redact logs by default.
- Add rate limits, payload limits, expiration cleanup, and abuse protection.
- Document which metadata an official relay can observe.
- Support self-hosted relays with the same open protocol.
- Keep local mode functional when the relay is unavailable.

## 5. Target Code Organization

The codebase is currently small enough for a single target. Split by responsibility when remote mode begins:

```text
ScanPaste/
├── App/                 # Lifecycle, menu bar, settings, onboarding
├── LocalShare/          # NWListener, local addresses, HTTP page
├── RemoteShare/         # WSS session, relay protocol, E2E encryption
├── Clipboard/           # NSPasteboard read/write policy
├── Shared/              # Session models, limits, logging, utilities
└── Resources/           # Icons, localization, web assets
```

If the embedded web page continues to grow, move it out of the Swift multiline string into versioned static resources. Add tests for routing, authentication, expiration, and payload limits.

## 6. Roadmap

### M0: Open-Source Preparation

- [x] Rename the product to ScanPaste.
- [x] Keep the menu bar as the primary entry point and hide the Dock icon.
- [x] Add first-run onboarding.
- [x] Add settings and launch-at-login support.
- [x] Add English and Simplified Chinese localization and documentation.
- [x] Update README, architecture documentation, and `.gitignore`.
- [ ] Choose a license. MIT is the simple default; Apache-2.0 adds an explicit patent grant.
- [ ] Add `LICENSE`, `CONTRIBUTING.md`, a code of conduct, and issue templates.
- [ ] Confirm the repository contains no signing certificates, personal paths, archives, or sensitive logs.
- [ ] Add screenshots, a demonstration GIF, and a security notice.

### M1: Stabilize Local Mode

- [ ] Add tests for token validation, session expiration, HTTP parsing, and the 64 KB limit.
- [ ] Move HTML/CSS/JavaScript into versioned static resources.
- [ ] Improve multi-interface selection and notifications after network changes.
- [ ] Add clear errors for port conflicts, firewalls, and client isolation.
- [ ] Redact diagnostics consistently and add one-click diagnostic copying.
- [x] Add English and Simplified Chinese UI and README files.
- [ ] Add GitHub Actions build checks.
- [ ] Sign and notarize releases with Developer ID and publish verifiable archives.

### M2: Remote-Relay Prototype

- [ ] Write a threat model and protocol draft before implementation.
- [ ] Implement short-lived `session_id`, end-to-end keys, and encrypted message envelopes.
- [ ] Implement a minimal stateless or memory-only HTTPS + WebSocket relay.
- [ ] Support an outbound Mac connection and browser QR-code joining.
- [ ] Keep transfers text-only with strict size and rate limits.
- [ ] Provide a local development relay and self-hosting instructions.
- [ ] Complete an external security review or public audit before running an official service.

### M3: Explicit Two-Way Text Transfer

- [ ] Add **Send to Mac** to the mobile page.
- [ ] Show source, preview, and confirmation controls on the Mac.
- [ ] Handle rejection, expiration, duplicate messages, and replay attempts.
- [ ] Offer **Automatically Accept for This Session**, disabled by default.
- [ ] Do not extend the original session expiration after reconnecting.

### M4: Evaluate from Real Demand

Consider these only when issues and real usage demonstrate a need:

- Image or file transfer.
- Multiple Macs or mobile devices in one session.
- Recent devices in the menu bar, not clipboard history.
- Capacity, cost, and availability work for an official public relay.
- An optional direct P2P/WebRTC channel.

## 7. Release and Repository Checklist

Before the first public GitHub release:

1. Keep the repository, Xcode project, target, scheme, and app name consistently named `ScanPaste`.
2. Confirm that the Bundle ID and signing team belong to the maintainer.
3. Exclude `xcuserdata`, DerivedData, archives, and unsigned distribution packages.
4. Choose a license and document third-party licenses.
5. State “trusted local network, unencrypted HTTP, no mobile app” prominently in the README.
6. Publish version number, SHA-256 checksum, minimum macOS version, and installation instructions with every release.
7. Provide a private security-reporting channel rather than requiring a public issue.

## 8. Keep-It-Simple Decision Rule

A proposed feature must satisfy at least one of these conditions without breaking the default short-lived, explicit, no-history model:

- It clearly reduces the steps required for a first successful transfer.
- It solves local-network unreachability, a frequent failure mode.
- It reduces the risk of accidentally exposing clipboard content.
- Multiple independent users have requested it based on real use.

If a feature requires accounts, permanent storage, or background capture of every clipboard change, it should be treated as a separate product rather than a natural extension of ScanPaste.
