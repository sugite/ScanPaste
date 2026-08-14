import AppKit
import Foundation
import OSLog

final class AppLogger: @unchecked Sendable {
    enum Level: String {
        case debug = "DEBUG"
        case info = "INFO"
        case warning = "WARN"
        case error = "ERROR"
    }

    static let shared = AppLogger()
    static let directoryPermissions = 0o700
    static let filePermissions = 0o600
    private static let systemLogger = Logger(subsystem: "com.sugite.ScanPaste", category: "file-logger")

    let directoryURL: URL

    private let queue = DispatchQueue(label: "com.sugite.ScanPaste.file-logger")
    private let fileManager: FileManager
    private let calendar: Calendar
    private let dateProvider: @Sendable () -> Date
    private var currentDay = ""
    private var fileHandle: FileHandle?

    init(
        directoryURL: URL? = nil,
        fileManager: FileManager = .default,
        calendar: Calendar = .current,
        dateProvider: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.fileManager = fileManager
        self.calendar = calendar
        self.dateProvider = dateProvider

        if let directoryURL {
            self.directoryURL = directoryURL
        } else {
            let applicationSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? fileManager.temporaryDirectory
            self.directoryURL = applicationSupport
                .appendingPathComponent("ScanPaste", isDirectory: true)
                .appendingPathComponent("Logs", isDirectory: true)
        }
    }

    deinit {
        try? fileHandle?.close()
    }

    func debug(_ category: String, _ message: String) {
        write(level: .debug, category: category, message: message)
    }

    func info(_ category: String, _ message: String) {
        write(level: .info, category: category, message: message)
    }

    func warning(_ category: String, _ message: String) {
        write(level: .warning, category: category, message: message)
    }

    func error(_ category: String, _ message: String) {
        write(level: .error, category: category, message: message)
    }

    func revealInFinder() {
        queue.async { [weak self] in
            guard let self else { return }
            try? Self.prepareLogDirectory(at: self.directoryURL, fileManager: self.fileManager)
            DispatchQueue.main.async {
                NSWorkspace.shared.activateFileViewerSelecting([self.directoryURL])
            }
        }
    }

    private func write(level: Level, category: String, message: String) {
        let timestamp = dateProvider()
        queue.async { [weak self] in
            self?.append(level: level, category: category, message: message, timestamp: timestamp)
        }
    }

    func flushPendingWrites() {
        queue.sync {}
    }

    private func append(level: Level, category: String, message: String, timestamp: Date) {
        do {
            try rotateIfNeeded(for: timestamp)
            let safeCategory = sanitize(category)
            let safeMessage = sanitize(message)
            let line = "\(Self.timestampFormatter.string(from: timestamp)) [\(level.rawValue)] [\(safeCategory)] \(safeMessage)\n"
            try fileHandle?.write(contentsOf: Data(line.utf8))
        } catch {
            Self.systemLogger.error("File logger failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func rotateIfNeeded(for date: Date) throws {
        let day = Self.dayFormatter.string(from: date)
        guard day != currentDay || fileHandle == nil else { return }

        try fileHandle?.close()
        fileHandle = nil
        currentDay = day

        let logURL = directoryURL.appendingPathComponent("ScanPaste-\(day).log", isDirectory: false)
        try Self.prepareLogFile(at: logURL, fileManager: fileManager)
        let handle = try FileHandle(forWritingTo: logURL)
        try handle.seekToEnd()
        fileHandle = handle
        cleanupExpiredLogs(referenceDate: date)
    }

    static func prepareLogFile(at logURL: URL, fileManager: FileManager = .default) throws {
        try prepareLogDirectory(at: logURL.deletingLastPathComponent(), fileManager: fileManager)
        if !fileManager.fileExists(atPath: logURL.path) {
            let created = fileManager.createFile(
                atPath: logURL.path,
                contents: nil,
                attributes: [.posixPermissions: filePermissions]
            )
            guard created else {
                throw NSError(
                    domain: NSCocoaErrorDomain,
                    code: CocoaError.fileWriteUnknown.rawValue,
                    userInfo: [NSFilePathErrorKey: logURL.path]
                )
            }
        }
        try fileManager.setAttributes(
            [.posixPermissions: filePermissions],
            ofItemAtPath: logURL.path
        )
    }

    private static func prepareLogDirectory(at logsURL: URL, fileManager: FileManager) throws {
        let applicationDirectory = logsURL.deletingLastPathComponent()
        for directory in [applicationDirectory, logsURL] {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            try fileManager.setAttributes(
                [.posixPermissions: directoryPermissions],
                ofItemAtPath: directory.path
            )
        }
    }

    private func cleanupExpiredLogs(referenceDate: Date) {
        guard
            let cutoff = calendar.date(
                byAdding: .day,
                value: -6,
                to: calendar.startOfDay(for: referenceDate)
            ),
            let urls = try? fileManager.contentsOfDirectory(
                at: directoryURL,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            )
        else { return }

        for url in urls {
            let name = url.deletingPathExtension().lastPathComponent
            guard name.hasPrefix("ScanPaste-"), url.pathExtension == "log" else { continue }
            try? fileManager.setAttributes(
                [.posixPermissions: Self.filePermissions],
                ofItemAtPath: url.path
            )
            let day = String(name.dropFirst("ScanPaste-".count))
            guard let fileDate = Self.dayFormatter.date(from: day), fileDate < cutoff else { continue }
            try? fileManager.removeItem(at: url)
        }
    }

    private func sanitize(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
    }

    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    private static let timestampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSSZZZZZ"
        return formatter
    }()
}
