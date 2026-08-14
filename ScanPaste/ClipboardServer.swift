import AppKit
import Foundation
import Network
import Security

final class ClipboardServer: ObservableObject {
    private struct ClipboardResponse: Codable {
        let ok: Bool
        let text: String?
        let error: String?
    }

    private struct HTTPRequest {
        let method: String
        let path: String
        let headers: [String: String]
    }

    private static let maximumHeaderSize = 16 * 1024
    private static let maximumClipboardSize = 64 * 1024
    private static let sessionDuration: TimeInterval = 10 * 60

    private let queue = DispatchQueue(label: "com.sugite.ScanPaste.http-server")
    private var listener: NWListener?
    private var sessionID: UUID?

    @Published private(set) var status = "尚未共享"
    @Published private(set) var isRunning = false
    @Published private(set) var requestCount = 0
    @Published private(set) var connectionCount = 0
    @Published private(set) var diagnosticLines: [String] = []
    @Published private(set) var shareToken = ""
    @Published private(set) var expiresAt: Date?
    @Published private(set) var activePort: Int?

    var diagnosticText: String {
        diagnosticLines.joined(separator: "\n")
    }

    func startSharing(port: Int) {
        stop(reason: "正在生成新的分享…")
        guard (1...65_535).contains(port), let endpointPort = NWEndpoint.Port(rawValue: UInt16(port)) else {
            status = "端口无效"
            return
        }

        guard let token = Self.makeToken() else {
            status = "无法生成安全令牌"
            return
        }

        let newSessionID = UUID()
        let expiration = Date().addingTimeInterval(Self.sessionDuration)
        sessionID = newSessionID
        shareToken = token
        expiresAt = expiration
        activePort = port
        requestCount = 0
        connectionCount = 0
        log("准备监听 HTTP 0.0.0.0:\(port)，会话有效期 10 分钟")

        do {
            let parameters = NWParameters.tcp
            parameters.allowLocalEndpointReuse = true
            parameters.requiredLocalEndpoint = .hostPort(
                host: NWEndpoint.Host("0.0.0.0"),
                port: endpointPort
            )
            let listener = try NWListener(using: parameters)
            self.listener = listener

            listener.newConnectionHandler = { [weak self] connection in
                self?.handle(connection, sessionID: newSessionID, expectedToken: token)
            }
            listener.stateUpdateHandler = { [weak self, weak listener] state in
                DispatchQueue.main.async {
                    guard let self, self.listener === listener, self.sessionID == newSessionID else { return }
                    switch state {
                    case .ready:
                        self.isRunning = true
                        self.status = "二维码已就绪"
                        self.log("HTTP 服务已就绪：0.0.0.0:\(port)")
                    case .failed(let error):
                        self.listener = nil
                        self.isRunning = false
                        self.status = "启动失败：\(error.localizedDescription)"
                        self.shareToken = ""
                        self.expiresAt = nil
                        self.activePort = nil
                        self.log("监听器失败：\(Self.describe(error))")
                    case .cancelled:
                        self.isRunning = false
                    default:
                        break
                    }
                }
            }
            status = "正在启动…"
            listener.start(queue: queue)

            DispatchQueue.main.asyncAfter(deadline: .now() + Self.sessionDuration) { [weak self] in
                guard let self, self.sessionID == newSessionID else { return }
                self.stop(reason: "分享已过期")
            }
        } catch {
            listener = nil
            sessionID = nil
            shareToken = ""
            expiresAt = nil
            activePort = nil
            status = "启动失败：\(error.localizedDescription)"
            log("创建监听器失败：\(error)")
        }
    }

    func stop(reason: String = "分享已停止") {
        listener?.cancel()
        listener = nil
        sessionID = nil
        shareToken = ""
        expiresAt = nil
        activePort = nil
        isRunning = false
        status = reason
    }

    func shareURL(address: String) -> URL? {
        guard isRunning, let port = activePort, !shareToken.isEmpty else { return nil }
        var components = URLComponents()
        components.scheme = "http"
        components.host = address
        components.port = port
        components.path = "/"
        components.fragment = shareToken
        return components.url
    }

    func clearDiagnostics() {
        diagnosticLines.removeAll()
    }

    private func handle(_ connection: NWConnection, sessionID: UUID, expectedToken: String) {
        DispatchQueue.main.async { [weak self] in
            self?.connectionCount += 1
        }

        connection.stateUpdateHandler = { [weak self, weak connection] state in
            guard let self, let connection else { return }
            switch state {
            case .ready:
                self.receiveHeaders(over: connection) { result in
                    switch result {
                    case .success(let data):
                        guard let request = Self.parseRequest(data) else {
                            self.sendError(status: 400, message: "请求格式无效", over: connection)
                            return
                        }
                        self.route(
                            request,
                            sessionID: sessionID,
                            expectedToken: expectedToken,
                            over: connection
                        )
                    case .failure(let error):
                        self.log("读取 HTTP 请求失败：\(error.localizedDescription)")
                        connection.cancel()
                    }
                }
            case .waiting(let error):
                self.log("连接等待：\(Self.describe(error))")
            case .failed(let error):
                self.log("连接失败：\(Self.describe(error))")
                connection.cancel()
            default:
                break
            }
        }
        connection.start(queue: queue)

        queue.asyncAfter(deadline: .now() + 8) { [weak connection] in
            connection?.cancel()
        }
    }

    private func route(
        _ request: HTTPRequest,
        sessionID: UUID,
        expectedToken: String,
        over connection: NWConnection
    ) {
        log("\(request.method) \(request.path)")

        guard request.method == "GET" else {
            sendError(status: 405, message: "仅支持 GET", over: connection, extraHeaders: ["Allow": "GET"])
            return
        }

        switch request.path {
        case "/", "/index.html":
            sendHTTP(
                status: 200,
                contentType: "text/html; charset=utf-8",
                body: Data(Self.mobilePage.utf8),
                over: connection
            )
        case "/api/clipboard":
            guard request.headers["x-pastecontrol-token"] == expectedToken else {
                sendError(status: 401, message: "二维码无效，请在 Mac 上重新生成", over: connection)
                return
            }

            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                guard
                    self.sessionID == sessionID,
                    self.isRunning,
                    let expiresAt = self.expiresAt,
                    expiresAt > Date()
                else {
                    self.sendError(status: 410, message: "分享已过期，请在 Mac 上重新生成", over: connection)
                    return
                }

                let text = NSPasteboard.general.string(forType: .string) ?? ""
                guard Data(text.utf8).count <= Self.maximumClipboardSize else {
                    self.sendError(status: 413, message: "剪贴板文本超过 64 KB", over: connection)
                    return
                }

                self.requestCount += 1
                self.sendJSON(ClipboardResponse(ok: true, text: text, error: nil), status: 200, over: connection)
            }
        default:
            sendError(status: 404, message: "页面不存在", over: connection)
        }
    }

    private func receiveHeaders(
        over connection: NWConnection,
        accumulated: Data = Data(),
        completion: @escaping (Result<Data, Error>) -> Void
    ) {
        if accumulated.range(of: Data("\r\n\r\n".utf8)) != nil {
            completion(.success(accumulated))
            return
        }
        guard accumulated.count < Self.maximumHeaderSize else {
            completion(.failure(HTTPServerError.headersTooLarge))
            return
        }

        connection.receive(minimumIncompleteLength: 1, maximumLength: 4_096) {
            [weak self] data, _, isComplete, error in
            if let error {
                completion(.failure(error))
                return
            }
            var buffer = accumulated
            if let data { buffer.append(data) }
            if buffer.range(of: Data("\r\n\r\n".utf8)) != nil {
                completion(.success(buffer))
            } else if isComplete || data == nil {
                completion(.failure(HTTPServerError.incompleteRequest))
            } else {
                self?.receiveHeaders(over: connection, accumulated: buffer, completion: completion)
            }
        }
    }

    private static func parseRequest(_ data: Data) -> HTTPRequest? {
        guard
            let headerRange = data.range(of: Data("\r\n\r\n".utf8)),
            let text = String(data: data[..<headerRange.lowerBound], encoding: .utf8)
        else { return nil }

        let lines = text.components(separatedBy: "\r\n")
        guard let first = lines.first else { return nil }
        let requestParts = first.split(separator: " ", omittingEmptySubsequences: true)
        guard requestParts.count == 3, requestParts[2].hasPrefix("HTTP/") else { return nil }

        let target = String(requestParts[1])
        guard target.hasPrefix("/") else { return nil }
        let path = String(target.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)[0])

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let separator = line.firstIndex(of: ":") else { continue }
            let name = line[..<separator].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let value = line[line.index(after: separator)...].trimmingCharacters(in: .whitespacesAndNewlines)
            headers[name] = value
        }
        return HTTPRequest(method: String(requestParts[0]).uppercased(), path: path, headers: headers)
    }

    private func sendError(
        status: Int,
        message: String,
        over connection: NWConnection,
        extraHeaders: [String: String] = [:]
    ) {
        sendJSON(
            ClipboardResponse(ok: false, text: nil, error: message),
            status: status,
            over: connection,
            extraHeaders: extraHeaders
        )
    }

    private func sendJSON<T: Encodable>(
        _ value: T,
        status: Int,
        over connection: NWConnection,
        extraHeaders: [String: String] = [:]
    ) {
        do {
            let body = try JSONEncoder().encode(value)
            sendHTTP(
                status: status,
                contentType: "application/json; charset=utf-8",
                body: body,
                over: connection,
                extraHeaders: extraHeaders
            )
        } catch {
            connection.cancel()
        }
    }

    private func sendHTTP(
        status: Int,
        contentType: String,
        body: Data,
        over connection: NWConnection,
        extraHeaders: [String: String] = [:]
    ) {
        let reason = Self.reasonPhrase(for: status)
        var headers = [
            "HTTP/1.1 \(status) \(reason)",
            "Content-Type: \(contentType)",
            "Content-Length: \(body.count)",
            "Connection: close",
            "Cache-Control: no-store, private, max-age=0",
            "Pragma: no-cache",
            "X-Content-Type-Options: nosniff",
            "Referrer-Policy: no-referrer",
            "Content-Security-Policy: default-src 'self'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; connect-src 'self'; img-src 'self' data:; frame-ancestors 'none'; base-uri 'none'"
        ]
        for (name, value) in extraHeaders.sorted(by: { $0.key < $1.key }) {
            headers.append("\(name): \(value)")
        }

        var response = Data((headers.joined(separator: "\r\n") + "\r\n\r\n").utf8)
        response.append(body)
        let responseSize = response.count
        connection.send(content: response, completion: .contentProcessed { [weak self] error in
            if let error {
                self?.log("发送响应失败：\(Self.describe(error))")
            } else {
                self?.log("已响应 \(status)，\(responseSize) 字节")
            }
            connection.cancel()
        })
    }

    private static func makeToken() -> String? {
        var bytes = [UInt8](repeating: 0, count: 18)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { return nil }
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func reasonPhrase(for status: Int) -> String {
        switch status {
        case 200: "OK"
        case 400: "Bad Request"
        case 401: "Unauthorized"
        case 404: "Not Found"
        case 405: "Method Not Allowed"
        case 410: "Gone"
        case 413: "Payload Too Large"
        default: "Error"
        }
    }

    private func log(_ message: String) {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        let line = "\(formatter.string(from: Date()))  \(message)"
        NSLog("ScanPaste server: %@", line)
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.diagnosticLines.append(line)
            if self.diagnosticLines.count > 80 {
                self.diagnosticLines.removeFirst(self.diagnosticLines.count - 80)
            }
        }
    }

    private static func describe(_ error: NWError) -> String {
        "\(String(describing: error))（\(error.localizedDescription)）"
    }
}

private enum HTTPServerError: LocalizedError {
    case headersTooLarge
    case incompleteRequest

    var errorDescription: String? {
        switch self {
        case .headersTooLarge: "HTTP 请求头过大"
        case .incompleteRequest: "HTTP 请求不完整"
        }
    }
}

private extension ClipboardServer {
    static let mobilePage = #"""
    <!doctype html>
    <html lang="zh-CN">
    <head>
      <meta charset="utf-8">
      <meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
      <meta name="color-scheme" content="light">
      <meta name="theme-color" content="#f5f3ee">
      <title>ScanPaste</title>
      <style>
        :root {
          --paper: #f5f3ee;
          --ink: #17191d;
          --muted: #6f716f;
          --line: rgba(23, 25, 29, .14);
          --accent: #0a73ff;
          --accent-pressed: #0059ce;
          --success: #12854c;
          font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "Helvetica Neue", sans-serif;
          color: var(--ink);
          background: var(--paper);
        }
        * { box-sizing: border-box; }
        body {
          margin: 0;
          min-height: 100dvh;
          background:
            radial-gradient(circle at 92% 4%, rgba(10, 115, 255, .10), transparent 31rem),
            var(--paper);
        }
        main {
          width: min(100%, 44rem);
          min-height: 100dvh;
          margin: 0 auto;
          padding: max(1.5rem, env(safe-area-inset-top)) 1.25rem max(1.5rem, env(safe-area-inset-bottom));
          display: flex;
          flex-direction: column;
          animation: enter .35s cubic-bezier(.2, .8, .2, 1) both;
        }
        header { display: flex; align-items: center; justify-content: space-between; gap: 1rem; }
        .brand { font-size: 1.05rem; font-weight: 720; letter-spacing: -.02em; }
        .connection { display: inline-flex; align-items: center; gap: .45rem; color: var(--muted); font-size: .83rem; }
        .dot { width: .55rem; height: .55rem; border-radius: 50%; background: var(--success); box-shadow: 0 0 0 .28rem rgba(18, 133, 76, .11); }
        .intro { padding: 3.4rem 0 1.35rem; }
        h1 { margin: 0; max-width: 18ch; font-size: clamp(2.35rem, 11vw, 4.5rem); line-height: .98; letter-spacing: -.065em; font-weight: 760; }
        .lede { margin: 1.1rem 0 0; max-width: 32rem; color: var(--muted); font-size: 1rem; line-height: 1.55; }
        .clipboard {
          flex: 1;
          min-height: 15rem;
          width: 100%;
          resize: none;
          border: 1px solid var(--line);
          border-radius: 1.25rem;
          padding: 1.15rem;
          color: var(--ink);
          background: rgba(255,255,255,.58);
          box-shadow: 0 1.25rem 3rem rgba(32, 31, 28, .06);
          font: 1.05rem/1.65 ui-monospace, "SFMono-Regular", Menlo, monospace;
          outline: none;
          -webkit-appearance: none;
        }
        .clipboard:focus { border-color: rgba(10, 115, 255, .55); box-shadow: 0 0 0 .25rem rgba(10, 115, 255, .11); }
        .actions { display: grid; grid-template-columns: 1fr 1.35fr; gap: .75rem; padding-top: 1rem; }
        button {
          min-height: 3.45rem;
          border: 1px solid var(--line);
          border-radius: 1rem;
          padding: 0 1rem;
          font: inherit;
          font-weight: 680;
          color: var(--ink);
          background: rgba(255,255,255,.66);
          -webkit-tap-highlight-color: transparent;
          transition: transform .12s ease, background .12s ease, opacity .12s ease;
        }
        button.primary { border-color: transparent; color: white; background: var(--accent); }
        button:active { transform: scale(.975); }
        button.primary:active { background: var(--accent-pressed); }
        button:disabled { opacity: .42; }
        .message { min-height: 2.8rem; margin: .85rem 0 0; color: var(--muted); font-size: .88rem; line-height: 1.45; }
        .message.success { color: var(--success); }
        .message.error { color: #bc3429; }
        footer { padding-top: 1.2rem; border-top: 1px solid var(--line); color: var(--muted); font-size: .76rem; line-height: 1.55; }
        .busy::after { content: ""; display: inline-block; width: .75rem; height: .75rem; margin-left: .5rem; border: 2px solid currentColor; border-right-color: transparent; border-radius: 50%; animation: spin .7s linear infinite; vertical-align: -.1rem; }
        @keyframes spin { to { transform: rotate(360deg); } }
        @keyframes enter { from { opacity: 0; transform: translateY(.6rem); } }
        @media (prefers-reduced-motion: reduce) { *, *::before, *::after { animation-duration: .01ms !important; transition-duration: .01ms !important; } }
      </style>
    </head>
    <body>
      <main>
        <header>
          <div class="brand">ScanPaste</div>
          <div class="connection"><span class="dot"></span>直连 Mac</div>
        </header>
        <section class="intro">
          <h1>把 Mac 文本带到这里。</h1>
          <p class="lede">需要时再读取，不保存历史。先点刷新获取当前剪贴板，再复制到 iPhone。</p>
        </section>
        <textarea id="content" class="clipboard" readonly aria-label="Mac 剪贴板内容" placeholder="点击下方“刷新”，读取 Mac 当前的文本剪贴板。"></textarea>
        <div class="actions">
          <button id="refresh" type="button">刷新</button>
          <button id="copy" class="primary" type="button" disabled>复制到 iPhone</button>
        </div>
        <p id="message" class="message" role="status">二维码将在生成后 10 分钟失效。</p>
        <footer>内容通过当前局域网直接传输，不经过云端。公共或不可信 Wi‑Fi 上请勿分享敏感文本。</footer>
      </main>
      <script>
        const token = decodeURIComponent(location.hash.slice(1));
        const content = document.getElementById('content');
        const refresh = document.getElementById('refresh');
        const copy = document.getElementById('copy');
        const message = document.getElementById('message');

        function report(text, kind = '') {
          message.textContent = text;
          message.className = 'message' + (kind ? ' ' + kind : '');
        }

        if (!token) {
          report('二维码缺少访问令牌，请在 Mac 上重新生成。', 'error');
          refresh.disabled = true;
        }

        refresh.addEventListener('click', async () => {
          refresh.disabled = true;
          refresh.classList.add('busy');
          report('正在读取 Mac 剪贴板…');
          try {
            const response = await fetch('/api/clipboard', {
              method: 'GET',
              cache: 'no-store',
              headers: { 'X-ScanPaste-Token': token }
            });
            const payload = await response.json();
            if (!response.ok || !payload.ok) throw new Error(payload.error || '读取失败');
            content.value = payload.text || '';
            copy.disabled = false;
            report(content.value ? '已读取最新文本。' : 'Mac 文本剪贴板目前为空。', 'success');
          } catch (error) {
            report(error.message || '无法连接 Mac，请确认仍在同一局域网。', 'error');
          } finally {
            refresh.disabled = false;
            refresh.classList.remove('busy');
          }
        });

        copy.addEventListener('click', async () => {
          const text = content.value;
          try {
            if (window.isSecureContext && navigator.clipboard && navigator.clipboard.writeText) {
              await navigator.clipboard.writeText(text);
              report('已复制，可以去其他 App 粘贴了。', 'success');
              return;
            }

            content.focus();
            content.select();
            content.setSelectionRange(0, text.length);
            if (document.execCommand('copy')) {
              report('已复制，可以去其他 App 粘贴了。', 'success');
            } else {
              report('文本已选中，请长按选区并选择“复制”。', 'error');
            }
          } catch (_) {
            content.focus();
            content.select();
            content.setSelectionRange(0, text.length);
            report('文本已选中，请长按选区并选择“复制”。', 'error');
          }
        });
      </script>
    </body>
    </html>
    """#
}
