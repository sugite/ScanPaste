import AppKit
import Foundation
import Network
import Security

final class ClipboardServer: ObservableObject {
    private struct ClipboardHistoryEntry: Codable {
        let id: UUID
        let text: String
        let capturedAt: Date
    }

    private struct ClipboardResponse: Codable {
        let ok: Bool
        let entries: [ClipboardHistoryEntry]?
        let warning: String?
        let error: String?
    }

    private struct HTTPRequest {
        let method: String
        let path: String
        let headers: [String: String]
    }

    private static let maximumHeaderSize = 16 * 1024
    private static let maximumClipboardSize = 1 * 1024 * 1024
    private static let maximumHistoryCount = 10
    private static let clipboardPollingInterval: TimeInterval = 3
    private static let sessionDuration: TimeInterval = 10 * 60

    private let queue = DispatchQueue(label: "com.sugite.ScanPaste.http-server")
    private var listener: NWListener?
    private var sessionID: UUID?
    private var clipboardMonitor: Timer?
    private var observedClipboardChangeCount = NSPasteboard.general.changeCount
    private var clipboardHistory: [ClipboardHistoryEntry] = []
    private var skippedOversizedClipboardItem = false

    @Published private(set) var status = L10n.string("server.status.not_sharing")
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

    init() {
        captureClipboardIfChanged(force: true)

        let monitor = Timer(timeInterval: Self.clipboardPollingInterval, repeats: true) { [weak self] _ in
            self?.captureClipboardIfChanged()
        }
        RunLoop.main.add(monitor, forMode: .common)
        clipboardMonitor = monitor
    }

    deinit {
        clipboardMonitor?.invalidate()
    }

    func startSharing(port: Int) {
        stop(reason: L10n.string("server.status.generating"))
        guard (1...65_535).contains(port), let endpointPort = NWEndpoint.Port(rawValue: UInt16(port)) else {
            status = L10n.string("server.status.invalid_port")
            return
        }

        guard let token = Self.makeToken() else {
            status = L10n.string("server.status.token_failed")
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
        log(L10n.format("server.log.preparing", port))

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
                        self.status = L10n.string("server.status.ready")
                        self.log(L10n.format("server.log.ready", port))
                    case .failed(let error):
                        self.listener = nil
                        self.isRunning = false
                        self.status = L10n.format("server.status.start_failed", error.localizedDescription)
                        self.shareToken = ""
                        self.expiresAt = nil
                        self.activePort = nil
                        self.log(L10n.format("server.log.listener_failed", Self.describe(error)))
                    case .cancelled:
                        self.isRunning = false
                    default:
                        break
                    }
                }
            }
            status = L10n.string("server.status.starting")
            listener.start(queue: queue)

            DispatchQueue.main.asyncAfter(deadline: .now() + Self.sessionDuration) { [weak self] in
                guard let self, self.sessionID == newSessionID else { return }
                self.stop(reason: L10n.string("server.status.expired"))
            }
        } catch {
            listener = nil
            sessionID = nil
            shareToken = ""
            expiresAt = nil
            activePort = nil
            status = L10n.format("server.status.start_failed", error.localizedDescription)
            log(L10n.format("server.log.create_listener_failed", String(describing: error)))
        }
    }

    func stop(reason: String = L10n.string("server.status.stopped")) {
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
                            self.sendError(
                                status: 400,
                                message: L10n.string("web.error.invalid_request"),
                                over: connection
                            )
                            return
                        }
                        self.route(
                            request,
                            sessionID: sessionID,
                            expectedToken: expectedToken,
                            over: connection
                        )
                    case .failure(let error):
                        self.log(L10n.format("server.log.read_request_failed", error.localizedDescription))
                        connection.cancel()
                    }
                }
            case .waiting(let error):
                self.log(L10n.format("server.log.connection_waiting", Self.describe(error)))
            case .failed(let error):
                self.log(L10n.format("server.log.connection_failed", Self.describe(error)))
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
        let acceptLanguage = request.headers["accept-language"]
        let webString: (String) -> String = {
            L10n.webString($0, acceptLanguage: acceptLanguage)
        }

        guard request.method == "GET" else {
            sendError(
                status: 405,
                message: webString("web.error.get_only"),
                over: connection,
                extraHeaders: ["Allow": "GET"]
            )
            return
        }

        switch request.path {
        case "/", "/index.html":
            sendHTTP(
                status: 200,
                contentType: "text/html; charset=utf-8",
                body: Data(Self.mobilePage(acceptLanguage: acceptLanguage).utf8),
                over: connection
            )
        case "/api/clipboard":
            guard request.headers["x-scanpaste-token"] == expectedToken else {
                sendError(status: 401, message: webString("web.error.invalid_qr"), over: connection)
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
                    self.sendError(status: 410, message: webString("web.error.expired"), over: connection)
                    return
                }

                self.captureClipboardIfChanged()
                let entries = self.clipboardHistory

                self.requestCount += 1
                self.sendJSON(
                    ClipboardResponse(
                        ok: true,
                        entries: entries,
                        warning: self.skippedOversizedClipboardItem ? webString("web.error.too_large") : nil,
                        error: nil
                    ),
                    status: 200,
                    over: connection
                )
            }
        default:
            sendError(status: 404, message: webString("web.error.not_found"), over: connection)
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
            ClipboardResponse(ok: false, entries: nil, warning: nil, error: message),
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
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            let body = try encoder.encode(value)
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
                self?.log(L10n.format("server.log.send_failed", Self.describe(error)))
            } else {
                self?.log(L10n.format("server.log.response_sent", status, responseSize))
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

    private func captureClipboardIfChanged(force: Bool = false) {
        dispatchPrecondition(condition: .onQueue(.main))

        let pasteboard = NSPasteboard.general
        let changeCount = pasteboard.changeCount
        guard force || changeCount != observedClipboardChangeCount else { return }
        observedClipboardChangeCount = changeCount

        skippedOversizedClipboardItem = false
        guard let text = pasteboard.string(forType: .string), !text.isEmpty else { return }
        guard Data(text.utf8).count <= Self.maximumClipboardSize else {
            skippedOversizedClipboardItem = true
            return
        }

        clipboardHistory.removeAll { $0.text == text }
        clipboardHistory.insert(
            ClipboardHistoryEntry(id: UUID(), text: text, capturedAt: Date()),
            at: 0
        )
        if clipboardHistory.count > Self.maximumHistoryCount {
            clipboardHistory.removeLast(clipboardHistory.count - Self.maximumHistoryCount)
        }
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
        L10n.format(
            "server.network_error_description",
            String(describing: error),
            error.localizedDescription
        )
    }
}

private enum HTTPServerError: LocalizedError {
    case headersTooLarge
    case incompleteRequest

    var errorDescription: String? {
        switch self {
        case .headersTooLarge: L10n.string("server.error.headers_too_large")
        case .incompleteRequest: L10n.string("server.error.incomplete_request")
        }
    }
}

private extension ClipboardServer {
    static func mobilePage(acceptLanguage: String?) -> String {
        let html: (String) -> String = {
            htmlEscaped(L10n.webString($0, acceptLanguage: acceptLanguage))
        }
        let script: (String) -> String = {
            javascriptLiteral(L10n.webString($0, acceptLanguage: acceptLanguage))
        }
        let language = L10n.webLanguageTag(acceptLanguage: acceptLanguage)

        return #"""
    <!doctype html>
    <html lang="\#(language)">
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
        .intro { padding: 2.8rem 0 1.5rem; }
        h1 { margin: 0; max-width: 18ch; font-size: clamp(2.35rem, 11vw, 4.5rem); line-height: .98; letter-spacing: -.065em; font-weight: 760; }
        .lede { margin: 1.1rem 0 0; max-width: 32rem; color: var(--muted); font-size: 1rem; line-height: 1.55; }
        .history-shell { flex: 1; }
        .history-head { display: flex; align-items: center; justify-content: space-between; gap: 1rem; padding-bottom: .7rem; border-bottom: 1px solid var(--ink); }
        h2 { margin: 0; font-size: .82rem; line-height: 1.3; letter-spacing: .08em; text-transform: uppercase; }
        .history-list { min-height: 12rem; }
        .empty { padding: 3.5rem 1rem; color: var(--muted); text-align: center; line-height: 1.55; border-bottom: 1px solid var(--line); }
        .history-item { padding: 1rem 0 1.1rem; border-bottom: 1px solid var(--line); animation: reveal .3s cubic-bezier(.2, .8, .2, 1) both; animation-delay: calc(var(--index) * 35ms); }
        .history-item.latest { border-left: .2rem solid var(--accent); padding-left: .85rem; }
        .history-meta { display: flex; align-items: center; gap: .65rem; margin-bottom: .65rem; color: var(--muted); font-size: .76rem; }
        .badge { color: var(--accent); font-weight: 760; }
        time { margin-left: auto; font-variant-numeric: tabular-nums; }
        .history-text { margin: 0 0 .85rem; max-height: 12rem; overflow: auto; white-space: pre-wrap; overflow-wrap: anywhere; color: var(--ink); font: .98rem/1.58 ui-monospace, "SFMono-Regular", Menlo, monospace; }
        button {
          min-height: 2.65rem;
          border: 1px solid var(--line);
          border-radius: .8rem;
          padding: 0 .9rem;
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
        #refresh { min-width: 7rem; }
        .copy-item { display: block; margin-left: auto; min-width: 6.5rem; color: white; border-color: transparent; background: var(--accent); }
        .message { min-height: 2.8rem; margin: .85rem 0 0; color: var(--muted); font-size: .88rem; line-height: 1.45; }
        .message.success { color: var(--success); }
        .message.error { color: #bc3429; }
        .toast {
          position: fixed;
          z-index: 20;
          top: max(1rem, env(safe-area-inset-top));
          left: 50%;
          width: max-content;
          max-width: calc(100% - 2rem);
          padding: .72rem 1rem;
          border-radius: 999px;
          color: white;
          background: rgba(23, 25, 29, .94);
          box-shadow: 0 .8rem 2.2rem rgba(23, 25, 29, .2);
          font-size: .88rem;
          font-weight: 680;
          line-height: 1.35;
          text-align: center;
          opacity: 0;
          pointer-events: none;
          transform: translate(-50%, -.65rem);
          transition: opacity .18s ease, transform .22s cubic-bezier(.2, .8, .2, 1);
        }
        .toast.show { opacity: 1; transform: translate(-50%, 0); }
        .toast.error { background: rgba(140, 43, 36, .96); }
        footer { padding-top: 1.2rem; border-top: 1px solid var(--line); color: var(--muted); font-size: .76rem; line-height: 1.55; }
        .busy::after { content: ""; display: inline-block; width: .75rem; height: .75rem; margin-left: .5rem; border: 2px solid currentColor; border-right-color: transparent; border-radius: 50%; animation: spin .7s linear infinite; vertical-align: -.1rem; }
        @keyframes spin { to { transform: rotate(360deg); } }
        @keyframes enter { from { opacity: 0; transform: translateY(.6rem); } }
        @keyframes reveal { from { opacity: 0; transform: translateY(.35rem); } }
        @media (max-width: 28rem) {
          .intro { padding-top: 2.2rem; }
          .history-head { align-items: flex-end; }
          #refresh { min-width: 6.4rem; }
        }
        @media (prefers-reduced-motion: reduce) { *, *::before, *::after { animation-duration: .01ms !important; transition-duration: .01ms !important; } }
      </style>
    </head>
    <body>
      <div id="toast" class="toast" role="status" aria-live="polite" aria-atomic="true"></div>
      <main>
        <header>
          <div class="brand">ScanPaste</div>
          <div class="connection"><span class="dot"></span>\#(html("web.connection"))</div>
        </header>
        <section class="intro">
          <h1>\#(html("web.heading"))</h1>
          <p class="lede">\#(html("web.lede"))</p>
        </section>
        <section class="history-shell" aria-labelledby="history-title">
          <div class="history-head">
            <h2 id="history-title">\#(html("web.history"))</h2>
            <button id="refresh" type="button">\#(html("web.refresh"))</button>
          </div>
          <div id="history" class="history-list" aria-live="polite">
            <div class="empty">\#(html("web.empty_history"))</div>
          </div>
        </section>
        <p id="message" class="message" role="status">\#(html("web.expiry_note"))</p>
        <footer>\#(html("web.footer"))</footer>
      </main>
      <script>
        const token = decodeURIComponent(location.hash.slice(1));
        const history = document.getElementById('history');
        const historyTitle = document.getElementById('history-title');
        const refresh = document.getElementById('refresh');
        const message = document.getElementById('message');
        const toast = document.getElementById('toast');
        const historyLabel = \#(script("web.history"));
        let toastTimer;

        function report(text, kind = '') {
          message.textContent = text;
          message.className = 'message' + (kind ? ' ' + kind : '');
        }

        function showToast(text, kind = 'success') {
          clearTimeout(toastTimer);
          toast.textContent = text;
          toast.className = 'toast' + (kind === 'error' ? ' error' : '');
          void toast.offsetWidth;
          toast.classList.add('show');
          toastTimer = setTimeout(() => toast.classList.remove('show'), kind === 'error' ? 5000 : 1800);
        }

        if (!token) {
          report(\#(script("web.error.missing_token")), 'error');
          refresh.disabled = true;
        }

        function selectForManualCopy(node) {
          const selection = window.getSelection();
          const range = document.createRange();
          range.selectNodeContents(node);
          selection.removeAllRanges();
          selection.addRange(range);
          node.scrollIntoView({ block: 'center', behavior: 'smooth' });
        }

        async function copyText(text, source) {
          try {
            if (window.isSecureContext && navigator.clipboard && navigator.clipboard.writeText) {
              await navigator.clipboard.writeText(text);
              showToast(\#(script("web.copy_success_toast")));
              return;
            }

            const fallback = document.createElement('textarea');
            fallback.value = text;
            fallback.setAttribute('readonly', '');
            fallback.style.position = 'fixed';
            fallback.style.bottom = '0';
            fallback.style.opacity = '.01';
            document.body.appendChild(fallback);
            fallback.focus();
            fallback.select();
            fallback.setSelectionRange(0, text.length);
            const copied = document.execCommand('copy');
            fallback.remove();

            if (copied) {
              showToast(\#(script("web.copy_success_toast")));
            } else {
              selectForManualCopy(source);
              showToast(\#(script("web.manual_copy")), 'error');
            }
          } catch (_) {
            selectForManualCopy(source);
            showToast(\#(script("web.manual_copy")), 'error');
          }
        }

        function renderHistory(entries) {
          history.replaceChildren();
          historyTitle.textContent = historyLabel + ' · ' + entries.length + '/10';

          if (!entries.length) {
            const empty = document.createElement('div');
            empty.className = 'empty';
            empty.textContent = \#(script("web.empty_history"));
            history.appendChild(empty);
            return;
          }

          entries.forEach((entry, index) => {
            const item = document.createElement('article');
            item.className = 'history-item' + (index === 0 ? ' latest' : '');
            item.style.setProperty('--index', index);

            const meta = document.createElement('div');
            meta.className = 'history-meta';

            const position = document.createElement('span');
            position.className = index === 0 ? 'badge' : '';
            position.textContent = index === 0 ? \#(script("web.latest")) : '#' + (index + 1);
            meta.appendChild(position);

            const capturedAt = new Date(entry.capturedAt);
            if (!Number.isNaN(capturedAt.getTime())) {
              const time = document.createElement('time');
              time.dateTime = entry.capturedAt;
              time.textContent = new Intl.DateTimeFormat(undefined, { hour: '2-digit', minute: '2-digit' }).format(capturedAt);
              meta.appendChild(time);
            }

            const text = document.createElement('pre');
            text.className = 'history-text';
            text.tabIndex = 0;
            text.textContent = entry.text || '';

            const copyButton = document.createElement('button');
            copyButton.type = 'button';
            copyButton.className = 'copy-item';
            copyButton.textContent = \#(script("web.copy_item"));
            copyButton.addEventListener('click', () => copyText(entry.text || '', text));

            item.append(meta, text, copyButton);
            history.appendChild(item);
          });
        }

        refresh.addEventListener('click', async () => {
          refresh.disabled = true;
          refresh.classList.add('busy');
          report(\#(script("web.reading")));
          try {
            const response = await fetch('/api/clipboard', {
              method: 'GET',
              cache: 'no-store',
              headers: { 'X-ScanPaste-Token': token }
            });
            const payload = await response.json();
            if (!response.ok || !payload.ok) throw new Error(payload.error || \#(script("web.error.read_failed")));
            const entries = Array.isArray(payload.entries) ? payload.entries : [];
            renderHistory(entries);
            if (payload.warning) {
              report(payload.warning, 'error');
            } else {
              report(entries.length ? \#(script("web.read_success")) : \#(script("web.empty")), 'success');
            }
          } catch (error) {
            report(error.message || \#(script("web.error.connection_failed")), 'error');
          } finally {
            refresh.disabled = false;
            refresh.classList.remove('busy');
          }
        });
      </script>
    </body>
    </html>
    """#
    }

    static func htmlEscaped(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }

    static func javascriptLiteral(_ value: String) -> String {
        guard let data = try? JSONEncoder().encode(value),
              let literal = String(data: data, encoding: .utf8) else {
            return "\"\""
        }
        return literal.replacingOccurrences(of: "</", with: "<\\/")
    }
}
