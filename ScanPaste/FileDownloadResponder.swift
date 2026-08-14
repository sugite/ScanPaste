import Foundation
import Network

enum FileDownloadResponder {
    private static let chunkSize = 256 * 1024
    private static let idleTimeout: TimeInterval = 30

    static func send(
        file: ClipboardHistoryStore.SharedFile,
        method: String,
        rangeHeader: String?,
        over connection: NWConnection,
        on queue: DispatchQueue
    ) {
        queue.async {
            do {
                let handle = try FileHandle(forReadingFrom: file.url)
                let selection = try selectRange(header: rangeHeader, fileSize: file.byteCount)
                try handle.seek(toOffset: UInt64(selection.start))

                let status = selection.isPartial ? 206 : 200
                var extraHeaders = [
                    "Accept-Ranges": "bytes",
                    "Content-Disposition": contentDisposition(filename: file.name)
                ]
                if selection.isPartial {
                    extraHeaders["Content-Range"] = "bytes \(selection.start)-\(selection.end)/\(file.byteCount)"
                }
                let headers = responseHeaders(
                    status: status,
                    contentType: file.contentType,
                    contentLength: selection.length,
                    extraHeaders: extraHeaders
                )

                AppLogger.shared.info(
                    "download",
                    "Started fileID=\(file.id.uuidString) method=\(method) status=\(status) offset=\(selection.start) bytes=\(selection.length)"
                )
                connection.send(content: headers, completion: .contentProcessed { error in
                    if let error {
                        try? handle.close()
                        AppLogger.shared.error("download", "Header send failed fileID=\(file.id.uuidString) error=\(error)")
                        connection.cancel()
                    } else if method == "HEAD" || selection.length == 0 {
                        try? handle.close()
                        connection.cancel()
                    } else {
                        stream(
                            handle: handle,
                            fileID: file.id,
                            remaining: selection.length,
                            sent: 0,
                            connection: connection,
                            queue: queue
                        )
                    }
                })
            } catch RangeError.unsatisfiable {
                sendRangeError(fileSize: file.byteCount, over: connection)
                AppLogger.shared.warning("download", "Rejected unsatisfiable range fileID=\(file.id.uuidString)")
            } catch {
                AppLogger.shared.error("download", "Unable to open fileID=\(file.id.uuidString) error=\(error.localizedDescription)")
                sendSimpleError(status: 500, over: connection)
            }
        }
    }

    private static func stream(
        handle: FileHandle,
        fileID: UUID,
        remaining: Int64,
        sent: Int64,
        connection: NWConnection,
        queue: DispatchQueue
    ) {
        guard remaining > 0 else {
            try? handle.close()
            AppLogger.shared.info("download", "Completed fileID=\(fileID.uuidString) bytes=\(sent)")
            connection.cancel()
            return
        }

        do {
            let count = Int(min(Int64(chunkSize), remaining))
            guard let data = try handle.read(upToCount: count), !data.isEmpty else {
                throw CocoaError(.fileReadUnknown)
            }
            let timeout = DispatchWorkItem {
                try? handle.close()
                AppLogger.shared.error("download", "Idle timeout fileID=\(fileID.uuidString) sent=\(sent)")
                connection.cancel()
            }
            queue.asyncAfter(deadline: .now() + idleTimeout, execute: timeout)
            connection.send(
                content: data,
                contentContext: .defaultMessage,
                isComplete: remaining == Int64(data.count),
                completion: .contentProcessed { error in
                    timeout.cancel()
                    if let error {
                        try? handle.close()
                        AppLogger.shared.error("download", "Chunk send failed fileID=\(fileID.uuidString) error=\(error)")
                        connection.cancel()
                        return
                    }
                    stream(
                        handle: handle,
                        fileID: fileID,
                        remaining: remaining - Int64(data.count),
                        sent: sent + Int64(data.count),
                        connection: connection,
                        queue: queue
                    )
                }
            )
        } catch {
            try? handle.close()
            AppLogger.shared.error("download", "File read failed fileID=\(fileID.uuidString) error=\(error.localizedDescription)")
            connection.cancel()
        }
    }

    private struct Selection {
        let start: Int64
        let end: Int64
        let length: Int64
        let isPartial: Bool
    }

    private enum RangeError: Error {
        case unsatisfiable
    }

    private static func selectRange(header: String?, fileSize: Int64) throws -> Selection {
        guard let header, !header.isEmpty else {
            return Selection(start: 0, end: max(0, fileSize - 1), length: fileSize, isPartial: false)
        }
        guard fileSize > 0, header.hasPrefix("bytes="), !header.contains(",") else {
            throw RangeError.unsatisfiable
        }
        let value = String(header.dropFirst("bytes=".count))
        let parts = value.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2 else { throw RangeError.unsatisfiable }

        let start: Int64
        let end: Int64
        if parts[0].isEmpty {
            guard let suffix = Int64(parts[1]), suffix > 0 else { throw RangeError.unsatisfiable }
            start = max(0, fileSize - suffix)
            end = fileSize - 1
        } else {
            guard let parsedStart = Int64(parts[0]), parsedStart >= 0, parsedStart < fileSize else {
                throw RangeError.unsatisfiable
            }
            start = parsedStart
            if parts[1].isEmpty {
                end = fileSize - 1
            } else {
                guard let parsedEnd = Int64(parts[1]), parsedEnd >= start else {
                    throw RangeError.unsatisfiable
                }
                end = min(parsedEnd, fileSize - 1)
            }
        }
        return Selection(start: start, end: end, length: end - start + 1, isPartial: true)
    }

    private static func responseHeaders(
        status: Int,
        contentType: String,
        contentLength: Int64,
        extraHeaders: [String: String]
    ) -> Data {
        let reason = status == 206 ? "Partial Content" : "OK"
        var lines = [
            "HTTP/1.1 \(status) \(reason)",
            "Content-Type: \(contentType)",
            "Content-Length: \(contentLength)",
            "Connection: close",
            "Cache-Control: no-store, private, max-age=0",
            "X-Content-Type-Options: nosniff",
            "Referrer-Policy: no-referrer"
        ]
        for (name, value) in extraHeaders.sorted(by: { $0.key < $1.key }) {
            lines.append("\(name): \(value)")
        }
        return Data((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8)
    }

    private static func sendRangeError(fileSize: Int64, over connection: NWConnection) {
        let data = Data((
            "HTTP/1.1 416 Range Not Satisfiable\r\n" +
            "Content-Range: bytes */\(fileSize)\r\n" +
            "Content-Length: 0\r\nConnection: close\r\n\r\n"
        ).utf8)
        connection.send(content: data, completion: .contentProcessed { _ in connection.cancel() })
    }

    private static func sendSimpleError(status: Int, over connection: NWConnection) {
        let data = Data("HTTP/1.1 \(status) Internal Server Error\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8)
        connection.send(content: data, completion: .contentProcessed { _ in connection.cancel() })
    }

    private static func contentDisposition(filename: String) -> String {
        let limited = String(filename.prefix(180))
        let fallback = limited.unicodeScalars.map { scalar -> Character in
            guard scalar.isASCII, scalar.value >= 32, scalar != "\"", scalar != "\\" else { return "_" }
            return Character(String(scalar))
        }
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let encoded = limited.addingPercentEncoding(withAllowedCharacters: allowed) ?? "download"
        return "attachment; filename=\"\(String(fallback))\"; filename*=UTF-8''\(encoded)"
    }
}
