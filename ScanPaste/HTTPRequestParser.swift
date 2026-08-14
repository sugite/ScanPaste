import Foundation

struct HTTPRequest: Equatable {
    let method: String
    let path: String
    let headers: [String: String]
}

enum HTTPRequestParser {
    static let maximumRequestTargetLength = 2_048
    private static let maximumRequestLineLength = 4_096
    private static let maximumHeaderCount = 100

    static func parse(_ data: Data, maximumHeaderSize: Int = 16 * 1_024) -> HTTPRequest? {
        let terminator = Data("\r\n\r\n".utf8)
        guard
            maximumHeaderSize > 0,
            let headerRange = data.range(of: terminator),
            data.distance(from: data.startIndex, to: headerRange.lowerBound) <= maximumHeaderSize,
            let text = String(data: data[..<headerRange.lowerBound], encoding: .utf8)
        else { return nil }

        let lines = text.components(separatedBy: "\r\n")
        guard
            let requestLine = lines.first,
            requestLine.utf8.count <= maximumRequestLineLength,
            lines.count - 1 <= maximumHeaderCount
        else { return nil }

        let requestParts = requestLine.split(separator: " ", omittingEmptySubsequences: true)
        guard
            requestParts.count == 3,
            isToken(requestParts[0]),
            requestParts[2] == "HTTP/1.0" || requestParts[2] == "HTTP/1.1"
        else { return nil }

        let target = String(requestParts[1])
        guard
            !target.isEmpty,
            target.utf8.count <= maximumRequestTargetLength,
            target.first == "/",
            !target.contains("#"),
            target.utf8.allSatisfy({ (0x21...0x7E).contains($0) })
        else { return nil }

        let path = String(target.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)[0])
        guard !path.isEmpty else { return nil }

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard
                !line.isEmpty,
                line.first != " ",
                line.first != "\t",
                let separator = line.firstIndex(of: ":")
            else { return nil }

            let rawName = line[..<separator]
            let value = line[line.index(after: separator)...].trimmingCharacters(in: .whitespaces)
            let name = rawName.lowercased()
            guard
                isToken(rawName),
                headers[name] == nil,
                value.utf8.allSatisfy({ $0 == 0x09 || (0x20...0x7E).contains($0) })
            else { return nil }
            headers[name] = value
        }

        if requestParts[2] == "HTTP/1.1", headers["host"] == nil {
            return nil
        }

        return HTTPRequest(
            method: String(requestParts[0]).uppercased(),
            path: path,
            headers: headers
        )
    }

    private static func isToken<S: StringProtocol>(_ value: S) -> Bool {
        !value.isEmpty && value.utf8.allSatisfy { byte in
            switch byte {
            case 0x30...0x39, 0x41...0x5A, 0x61...0x7A:
                true
            case 0x21, 0x23...0x27, 0x2A, 0x2B, 0x2D, 0x2E, 0x5E, 0x5F, 0x60, 0x7C, 0x7E:
                true
            default:
                false
            }
        }
    }
}
