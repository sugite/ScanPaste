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

    private struct WebConfig: Codable {
        let language: String
        let historyLimit: Int
        let strings: [String: String]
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
    private static let webIndex = loadWebAsset(named: "index", extension: "html")
    private static let webStyles = loadWebAsset(named: "app", extension: "css")
    private static let webScript = loadWebAsset(named: "app", extension: "js")
    private static let webConfigStringKeys = [
        "web.connection",
        "web.heading",
        "web.lede",
        "web.history",
        "web.refresh",
        "web.empty_history",
        "web.expiry_note",
        "web.footer",
        "web.error.missing_token",
        "web.copy_success_toast",
        "web.manual_copy",
        "web.latest",
        "web.copy_item",
        "web.reading",
        "web.error.read_failed",
        "web.read_success",
        "web.empty",
        "web.error.connection_failed"
    ]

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
            sendWebAsset(
                Self.webIndex,
                contentType: "text/html; charset=utf-8",
                over: connection
            )
        case "/app.css":
            sendWebAsset(Self.webStyles, contentType: "text/css; charset=utf-8", over: connection)
        case "/app.js":
            sendWebAsset(Self.webScript, contentType: "text/javascript; charset=utf-8", over: connection)
        case "/api/config":
            let strings = Dictionary(uniqueKeysWithValues: Self.webConfigStringKeys.map {
                ($0, webString($0))
            })
            sendJSON(
                WebConfig(
                    language: L10n.webLanguageTag(acceptLanguage: acceptLanguage),
                    historyLimit: Self.maximumHistoryCount,
                    strings: strings
                ),
                status: 200,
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

    private func sendWebAsset(_ body: Data?, contentType: String, over connection: NWConnection) {
        guard let body else {
            sendHTTP(
                status: 500,
                contentType: "text/plain; charset=utf-8",
                body: Data("ScanPaste web resource unavailable".utf8),
                over: connection
            )
            return
        }
        sendHTTP(status: 200, contentType: contentType, body: body, over: connection)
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
            "Content-Security-Policy: default-src 'self'; script-src 'self'; style-src 'self'; connect-src 'self'; img-src 'self' data:; frame-ancestors 'none'; base-uri 'none'; form-action 'none'"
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

    private static func loadWebAsset(named name: String, extension fileExtension: String) -> Data? {
        let url = Bundle.main.url(
            forResource: name,
            withExtension: fileExtension,
            subdirectory: "Web"
        ) ?? Bundle.main.url(forResource: name, withExtension: fileExtension)
        guard let url else { return nil }
        return try? Data(contentsOf: url)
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
        case 500: "Internal Server Error"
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
