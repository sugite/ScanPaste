import AppKit
import Foundation
import Network
import OSLog
import Security

final class ClipboardServer: ObservableObject {
    private struct ClipboardResponse: Codable {
        let ok: Bool
        let entries: [ClipboardHistoryStore.Entry]?
        let warning: String?
        let error: String?
    }

    private struct DownloadTicketResponse: Codable {
        let ok: Bool
        let url: String?
        let error: String?
    }

    private struct DownloadTicket {
        let sessionID: UUID
        let file: ClipboardHistoryStore.SharedFile
        let expiresAt: Date
    }

    private struct WebConfig: Codable {
        let language: String
        let historyLimit: Int
        let strings: [String: String]
    }

    private static let maximumHeaderSize = 16 * 1024
    private static let clipboardPollingInterval: TimeInterval = 3
    private static let sessionDuration: TimeInterval = 30 * 60
    private static let downloadTicketDuration: TimeInterval = 2 * 60
    private static let downloadSnapshotDirectory = FileManager.default.temporaryDirectory
        .appendingPathComponent("ScanPaste", isDirectory: true)
        .appendingPathComponent("DownloadSnapshots", isDirectory: true)
    private static let webIndex = loadWebAsset(named: "index", extension: "html")
    private static let webStyles = loadWebAsset(named: "app", extension: "css")
    private static let webScript = loadWebAsset(named: "app", extension: "js")
    private static let systemLogger = Logger(subsystem: "com.sugite.ScanPaste", category: "server")
    private static let diagnosticTimestampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "HH:mm:ss.SSS"
        return formatter
    }()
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
        "web.error.connection_failed",
        "web.text",
        "web.image",
        "web.files",
        "web.open_image",
        "web.share_image",
        "web.download_image",
        "web.download",
        "web.image_hint",
        "web.image_load_failed",
        "web.preparing_download",
        "web.download_started",
        "web.error.file_unavailable",
        "web.error.image_too_large",
        "web.error.unsupported_files",
        "web.close"
    ]

    private let queue = DispatchQueue(label: "com.sugite.ScanPaste.http-server")
    private var listener: NWListener?
    private var sessionID: UUID?
    private var sessionExpirationWorkItem: DispatchWorkItem?
    private var clipboardMonitor: Timer?
    private var observedClipboardChangeCount = NSPasteboard.general.changeCount
    private let historyStore = ClipboardHistoryStore()
    private var downloadTickets: [String: DownloadTicket] = [:]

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
        try? FileManager.default.removeItem(at: Self.downloadSnapshotDirectory)
        AppLogger.shared.info("app", "Clipboard server initialized logs=Application Support/ScanPaste/Logs retentionDays=7")
        captureClipboardIfChanged(force: true)

        let monitor = Timer(timeInterval: Self.clipboardPollingInterval, repeats: true) { [weak self] _ in
            self?.captureClipboardIfChanged()
        }
        RunLoop.main.add(monitor, forMode: .common)
        clipboardMonitor = monitor
    }

    deinit {
        clipboardMonitor?.invalidate()
        sessionExpirationWorkItem?.cancel()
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
        AppLogger.shared.info("server", "Starting listener port=\(port) sessionMinutes=30")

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
                        self.sessionExpirationWorkItem?.cancel()
                        self.sessionExpirationWorkItem = nil
                        self.listener = nil
                        self.sessionID = nil
                        self.isRunning = false
                        self.status = L10n.format("server.status.start_failed", error.localizedDescription)
                        self.shareToken = ""
                        self.expiresAt = nil
                        self.activePort = nil
                        self.removeAllDownloadTickets()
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

            let expirationWorkItem = DispatchWorkItem { [weak self] in
                guard let self, self.sessionID == newSessionID else { return }
                self.stop(reason: L10n.string("server.status.expired"))
            }
            sessionExpirationWorkItem = expirationWorkItem
            DispatchQueue.main.asyncAfter(
                deadline: .now() + Self.sessionDuration,
                execute: expirationWorkItem
            )
        } catch {
            sessionExpirationWorkItem?.cancel()
            sessionExpirationWorkItem = nil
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
        sessionExpirationWorkItem?.cancel()
        sessionExpirationWorkItem = nil
        if listener != nil {
            AppLogger.shared.info("server", "Sharing stopped reason=\(reason)")
        }
        listener?.cancel()
        listener = nil
        sessionID = nil
        shareToken = ""
        expiresAt = nil
        activePort = nil
        removeAllDownloadTickets()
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
        let requestTimeout = DispatchWorkItem { [weak connection] in
            AppLogger.shared.debug("http", "Closed idle connection before request headers completed")
            connection?.cancel()
        }
        DispatchQueue.main.async { [weak self] in
            self?.connectionCount += 1
        }
        AppLogger.shared.debug("http", "Accepted TCP connection")

        connection.stateUpdateHandler = { [weak self, weak connection] state in
            guard let self, let connection else { return }
            switch state {
            case .ready:
                self.queue.asyncAfter(deadline: .now() + 8, execute: requestTimeout)
                self.receiveHeaders(over: connection) { result in
                    requestTimeout.cancel()
                    switch result {
                    case .success(let data):
                        guard let request = HTTPRequestParser.parse(
                            data,
                            maximumHeaderSize: Self.maximumHeaderSize
                        ) else {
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
                        if let serverError = error as? HTTPServerError {
                            let status = switch serverError {
                            case .headersTooLarge: 431
                            case .incompleteRequest: 400
                            }
                            self.sendError(
                                status: status,
                                message: error.localizedDescription,
                                over: connection
                            )
                        } else {
                            connection.cancel()
                        }
                    }
                }
            case .waiting(let error):
                self.log(L10n.format("server.log.connection_waiting", Self.describe(error)))
            case .failed(let error):
                requestTimeout.cancel()
                self.log(L10n.format("server.log.connection_failed", Self.describe(error)))
                connection.cancel()
            case .cancelled:
                requestTimeout.cancel()
            default:
                break
            }
        }
        connection.start(queue: queue)
    }

    private func route(
        _ request: HTTPRequest,
        sessionID: UUID,
        expectedToken: String,
        over connection: NWConnection
    ) {
        let loggedPath = Self.redactedPathForLogging(request.path)
        log("\(request.method) \(loggedPath)")
        let acceptLanguage = request.headers["accept-language"]
        let webString: (String) -> String = {
            L10n.webString($0, acceptLanguage: acceptLanguage)
        }

        if request.path.hasPrefix("/download/") {
            guard request.method == "GET" || request.method == "HEAD" else {
                sendError(status: 405, message: webString("web.error.get_only"), over: connection)
                return
            }
            routeDownload(
                request,
                sessionID: sessionID,
                webString: webString,
                over: connection
            )
            return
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
                    historyLimit: ClipboardHistoryStore.maximumEntryCount,
                    strings: strings
                ),
                status: 200,
                over: connection
            )
        case "/api/clipboard":
            withAuthorizedSession(
                request: request,
                sessionID: sessionID,
                expectedToken: expectedToken,
                webString: webString,
                over: connection
            ) { [weak self] in
                guard let self else { return }
                self.captureClipboardIfChanged()
                let entries = self.historyStore.entries
                self.requestCount += 1
                let warningKey: String? = switch self.historyStore.warning {
                case .textTooLarge: "web.error.too_large"
                case .imageTooLarge: "web.error.image_too_large"
                case .unsupportedFiles: "web.error.unsupported_files"
                case nil: nil
                }
                AppLogger.shared.info(
                    "api",
                    "Returned history entries=\(entries.count) kinds=\(entries.map(\.kind.rawValue).joined(separator: ","))"
                )
                self.sendJSON(
                    ClipboardResponse(
                        ok: true,
                        entries: entries,
                        warning: warningKey.map(webString),
                        error: nil
                    ),
                    status: 200,
                    over: connection
                )
            }
        default:
            let components = request.path.split(separator: "/").map(String.init)
            if components.count == 4,
               components[0] == "api",
               components[1] == "history",
               let entryID = UUID(uuidString: components[2]),
               components[3] == "image" || components[3] == "thumbnail" {
                withAuthorizedSession(
                    request: request,
                    sessionID: sessionID,
                    expectedToken: expectedToken,
                    webString: webString,
                    over: connection
                ) { [weak self] in
                    guard let self,
                          let data = self.historyStore.imageData(
                              entryID: entryID,
                              thumbnail: components[3] == "thumbnail"
                          ) else {
                        self?.sendError(status: 404, message: webString("web.error.not_found"), over: connection)
                        return
                    }
                    AppLogger.shared.info(
                        "image",
                        "Served entryID=\(entryID.uuidString) variant=\(components[3]) bytes=\(data.count)"
                    )
                    self.sendHTTP(
                        status: 200,
                        contentType: components[3] == "thumbnail" ? "image/jpeg" : "image/png",
                        body: data,
                        over: connection
                    )
                }
            } else if components.count == 6,
                      components[0] == "api",
                      components[1] == "history",
                      components[3] == "files",
                      components[5] == "ticket",
                      let entryID = UUID(uuidString: components[2]),
                      let fileID = UUID(uuidString: components[4]) {
                withAuthorizedSession(
                    request: request,
                    sessionID: sessionID,
                    expectedToken: expectedToken,
                    webString: webString,
                    over: connection
                ) { [weak self] in
                    guard let self,
                          let file = self.historyStore.sharedFile(entryID: entryID, fileID: fileID),
                          let token = Self.makeToken() else {
                        self?.sendError(status: 404, message: webString("web.error.file_unavailable"), over: connection)
                        return
                    }
                    AppLogger.shared.info(
                        "download",
                        "Creating snapshot fileID=\(fileID.uuidString) sourceBytes=\(file.byteCount)"
                    )
                    self.queue.async { [weak self] in
                        guard let self else { return }
                        do {
                            let snapshot = try file.makeSnapshot(in: Self.downloadSnapshotDirectory)
                            DispatchQueue.main.async { [weak self] in
                                guard let self else {
                                    try? FileManager.default.removeItem(at: snapshot.url)
                                    return
                                }
                                let now = Date()
                                guard self.sessionID == sessionID,
                                      self.isRunning,
                                      let sessionExpiresAt = self.expiresAt,
                                      sessionExpiresAt > now else {
                                    try? FileManager.default.removeItem(at: snapshot.url)
                                    AppLogger.shared.warning(
                                        "download",
                                        "Discarded snapshot because session expired fileID=\(fileID.uuidString)"
                                    )
                                    self.sendError(
                                        status: 410,
                                        message: webString("web.error.file_unavailable"),
                                        over: connection
                                    )
                                    return
                                }
                                self.cleanupDownloadTickets(referenceDate: now)
                                self.downloadTickets[token] = DownloadTicket(
                                    sessionID: sessionID,
                                    file: snapshot,
                                    expiresAt: now.addingTimeInterval(Self.downloadTicketDuration)
                                )
                                AppLogger.shared.info(
                                    "download",
                                    "Issued ticket fileID=\(fileID.uuidString) snapshotBytes=\(snapshot.byteCount) ttlSeconds=120"
                                )
                                self.sendJSON(
                                    DownloadTicketResponse(ok: true, url: "/download/\(token)", error: nil),
                                    status: 200,
                                    over: connection
                                )
                            }
                        } catch {
                            AppLogger.shared.error(
                                "download",
                                "Snapshot failed fileID=\(fileID.uuidString) error=\(error.localizedDescription)"
                            )
                            self.sendError(
                                status: 409,
                                message: webString("web.error.file_unavailable"),
                                over: connection
                            )
                        }
                    }
                }
            } else {
                sendError(status: 404, message: webString("web.error.not_found"), over: connection)
            }
        }
    }

    private func withAuthorizedSession(
        request: HTTPRequest,
        sessionID: UUID,
        expectedToken: String,
        webString: @escaping (String) -> String,
        over connection: NWConnection,
        operation: @escaping () -> Void
    ) {
        guard request.headers["x-scanpaste-token"] == expectedToken else {
            AppLogger.shared.warning("auth", "Rejected request with invalid token")
            sendError(status: 401, message: webString("web.error.invalid_qr"), over: connection)
            return
        }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            guard self.sessionID == sessionID,
                  self.isRunning,
                  let expiresAt = self.expiresAt,
                  expiresAt > Date() else {
                AppLogger.shared.warning("auth", "Rejected request for expired session")
                self.sendError(status: 410, message: webString("web.error.expired"), over: connection)
                return
            }
            operation()
        }
    }

    private func routeDownload(
        _ request: HTTPRequest,
        sessionID: UUID,
        webString: @escaping (String) -> String,
        over connection: NWConnection
    ) {
        let components = request.path.split(separator: "/").map(String.init)
        guard components.count == 2, components[0] == "download" else {
            sendError(status: 404, message: webString("web.error.not_found"), over: connection)
            return
        }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let now = Date()
            self.cleanupDownloadTickets(referenceDate: now)
            guard let ticket = self.downloadTickets[components[1]] else {
                AppLogger.shared.warning("download", "Rejected ticket reason=missing_or_expired")
                self.sendError(status: 410, message: webString("web.error.file_unavailable"), over: connection)
                return
            }
            guard ticket.sessionID == sessionID, self.sessionID == sessionID else {
                AppLogger.shared.warning(
                    "download",
                    "Rejected ticket reason=session_mismatch fileID=\(ticket.file.id.uuidString)"
                )
                self.sendError(status: 410, message: webString("web.error.file_unavailable"), over: connection)
                return
            }
            guard self.isRunning,
                  let sessionExpiresAt = self.expiresAt,
                  sessionExpiresAt > now else {
                AppLogger.shared.warning(
                    "download",
                    "Rejected ticket reason=session_expired fileID=\(ticket.file.id.uuidString)"
                )
                self.sendError(status: 410, message: webString("web.error.file_unavailable"), over: connection)
                return
            }
            if let failure = ticket.file.validationFailure() {
                AppLogger.shared.warning(
                    "download",
                    "Rejected ticket reason=snapshot_\(failure.rawValue) fileID=\(ticket.file.id.uuidString)"
                )
                self.sendError(status: 410, message: webString("web.error.file_unavailable"), over: connection)
                return
            }
            FileDownloadResponder.send(
                file: ticket.file,
                method: request.method,
                rangeHeader: request.headers["range"],
                over: connection,
                on: self.queue
            )
        }
    }

    private func cleanupDownloadTickets(referenceDate: Date = Date()) {
        let expiredTokens = downloadTickets.compactMap { token, ticket in
            ticket.expiresAt <= referenceDate ? token : nil
        }
        for token in expiredTokens {
            guard let ticket = downloadTickets.removeValue(forKey: token) else { continue }
            try? FileManager.default.removeItem(at: ticket.file.url)
        }
    }

    private func removeAllDownloadTickets() {
        for ticket in downloadTickets.values {
            try? FileManager.default.removeItem(at: ticket.file.url)
        }
        downloadTickets.removeAll()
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
            AppLogger.shared.error("http", "JSON encoding failed error=\(String(describing: error))")
            sendHTTP(
                status: 500,
                contentType: "text/plain; charset=utf-8",
                body: Data("Internal Server Error".utf8),
                over: connection
            )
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
            "Content-Security-Policy: default-src 'self'; script-src 'self'; style-src 'self'; connect-src 'self'; img-src 'self' data: blob:; frame-ancestors 'none'; base-uri 'none'; form-action 'none'"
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

    private static func redactedPathForLogging(_ path: String) -> String {
        if path.hasPrefix("/download/") {
            return "/download/<ticket>"
        }
        let components = path.split(separator: "/").map(String.init)
        if components.count == 4,
           components[0] == "api",
           components[1] == "history" {
            return "/api/history/<entry>/\(components[3])"
        }
        if components.count == 6,
           components[0] == "api",
           components[1] == "history",
           components[3] == "files" {
            return "/api/history/<entry>/files/<file>/\(components[5])"
        }
        return path
    }

    private func captureClipboardIfChanged(force: Bool = false) {
        dispatchPrecondition(condition: .onQueue(.main))

        let pasteboard = NSPasteboard.general
        let changeCount = pasteboard.changeCount
        guard force || changeCount != observedClipboardChangeCount else { return }
        observedClipboardChangeCount = changeCount

        historyStore.capture(from: pasteboard)
    }

    private static func reasonPhrase(for status: Int) -> String {
        switch status {
        case 200: "OK"
        case 206: "Partial Content"
        case 400: "Bad Request"
        case 401: "Unauthorized"
        case 404: "Not Found"
        case 405: "Method Not Allowed"
        case 409: "Conflict"
        case 410: "Gone"
        case 413: "Payload Too Large"
        case 416: "Range Not Satisfiable"
        case 431: "Request Header Fields Too Large"
        case 500: "Internal Server Error"
        default: "Error"
        }
    }

    private func log(_ message: String) {
        let timestamp = Date()
        Self.systemLogger.info("\(message, privacy: .public)")
        AppLogger.shared.info("server", message)
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let line = "\(Self.diagnosticTimestampFormatter.string(from: timestamp))  \(message)"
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
