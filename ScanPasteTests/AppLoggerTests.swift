import Foundation
import XCTest
@testable import ScanPaste

final class AppLoggerTests: XCTestCase {
    func testPrepareLogFileCreatesDirectoryAndFileWithRestrictedPermissions() throws {
        let fileManager = FileManager.default
        let root = temporaryRoot(fileManager: fileManager)
        defer { try? fileManager.removeItem(at: root) }

        let logs = root
            .appendingPathComponent("ScanPaste", isDirectory: true)
            .appendingPathComponent("Logs", isDirectory: true)
        let logURL = logs.appendingPathComponent("ScanPaste-2026-08-14.log")

        try AppLogger.prepareLogFile(at: logURL, fileManager: fileManager)

        XCTAssertTrue(fileManager.fileExists(atPath: logURL.path))
        XCTAssertEqual(permissions(at: logURL, fileManager: fileManager), AppLogger.filePermissions)
        XCTAssertEqual(permissions(at: logs, fileManager: fileManager), AppLogger.directoryPermissions)
        XCTAssertEqual(
            permissions(at: logs.deletingLastPathComponent(), fileManager: fileManager),
            AppLogger.directoryPermissions
        )
    }

    func testPrepareLogFileRestrictsExistingPermissions() throws {
        let fileManager = FileManager.default
        let root = temporaryRoot(fileManager: fileManager)
        defer { try? fileManager.removeItem(at: root) }

        let logs = root
            .appendingPathComponent("ScanPaste", isDirectory: true)
            .appendingPathComponent("Logs", isDirectory: true)
        try fileManager.createDirectory(at: logs, withIntermediateDirectories: true)
        let logURL = logs.appendingPathComponent("ScanPaste-2026-08-14.log")
        XCTAssertTrue(fileManager.createFile(
            atPath: logURL.path,
            contents: Data(),
            attributes: [.posixPermissions: 0o644]
        ))

        try AppLogger.prepareLogFile(at: logURL, fileManager: fileManager)

        XCTAssertEqual(permissions(at: logURL, fileManager: fileManager), AppLogger.filePermissions)
        XCTAssertEqual(permissions(at: logs, fileManager: fileManager), AppLogger.directoryPermissions)
        XCTAssertEqual(
            permissions(at: logs.deletingLastPathComponent(), fileManager: fileManager),
            AppLogger.directoryPermissions
        )
    }

    func testWritingOnANewDayRotatesToANewLogFile() throws {
        let fileManager = FileManager.default
        let root = temporaryRoot(fileManager: fileManager)
        defer { try? fileManager.removeItem(at: root) }
        let logs = root.appendingPathComponent("Logs", isDirectory: true)
        let calendar = testCalendar()
        let clock = TestClock(date: makeDate(2026, 8, 14, calendar: calendar))
        let logger = AppLogger(
            directoryURL: logs,
            fileManager: fileManager,
            calendar: calendar,
            dateProvider: { clock.date }
        )

        logger.info("test", "first day")
        logger.flushPendingWrites()
        clock.date = makeDate(2026, 8, 15, calendar: calendar)
        logger.info("test", "second day")
        logger.flushPendingWrites()

        XCTAssertTrue(fileManager.fileExists(atPath: logs.appendingPathComponent("ScanPaste-2026-08-14.log").path))
        XCTAssertTrue(fileManager.fileExists(atPath: logs.appendingPathComponent("ScanPaste-2026-08-15.log").path))
    }

    func testRotationDeletesOnlyExpiredScanPasteLogs() throws {
        let fileManager = FileManager.default
        let root = temporaryRoot(fileManager: fileManager)
        defer { try? fileManager.removeItem(at: root) }
        let logs = root.appendingPathComponent("Logs", isDirectory: true)
        try fileManager.createDirectory(at: logs, withIntermediateDirectories: true)

        let expired = logs.appendingPathComponent("ScanPaste-2026-08-07.log")
        let retainedBoundary = logs.appendingPathComponent("ScanPaste-2026-08-08.log")
        let unrelated = logs.appendingPathComponent("notes.txt")
        for url in [expired, retainedBoundary, unrelated] {
            XCTAssertTrue(fileManager.createFile(atPath: url.path, contents: Data()))
        }

        let calendar = testCalendar()
        let referenceDate = makeDate(2026, 8, 14, calendar: calendar)
        let logger = AppLogger(
            directoryURL: logs,
            fileManager: fileManager,
            calendar: calendar,
            dateProvider: { referenceDate }
        )
        logger.info("test", "trigger cleanup")
        logger.flushPendingWrites()

        XCTAssertFalse(fileManager.fileExists(atPath: expired.path))
        XCTAssertTrue(fileManager.fileExists(atPath: retainedBoundary.path))
        XCTAssertTrue(fileManager.fileExists(atPath: unrelated.path))
        XCTAssertTrue(fileManager.fileExists(atPath: logs.appendingPathComponent("ScanPaste-2026-08-14.log").path))
    }

    private func temporaryRoot(fileManager: FileManager) -> URL {
        fileManager.temporaryDirectory
            .appendingPathComponent("ScanPasteTests-\(UUID().uuidString)", isDirectory: true)
    }

    private func testCalendar() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_US_POSIX")
        calendar.timeZone = .current
        return calendar
    }

    private func makeDate(_ year: Int, _ month: Int, _ day: Int, calendar: Calendar) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12))!
    }

    private func permissions(at url: URL, fileManager: FileManager) -> Int? {
        guard
            let attributes = try? fileManager.attributesOfItem(atPath: url.path),
            let value = attributes[.posixPermissions] as? NSNumber
        else { return nil }
        return value.intValue & 0o777
    }
}

private final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var storedDate: Date

    init(date: Date) {
        storedDate = date
    }

    var date: Date {
        get { lock.withLock { storedDate } }
        set { lock.withLock { storedDate = newValue } }
    }
}
