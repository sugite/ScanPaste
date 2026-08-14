import Foundation
import XCTest
@testable import ScanPaste

final class ClipboardHistoryStoreTests: XCTestCase {
    func testSnapshotRemainsStableAfterSourceFileChanges() throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory
            .appendingPathComponent("ScanPasteTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? fileManager.removeItem(at: root) }
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)

        let sourceURL = root.appendingPathComponent("changing.log")
        let initialData = Data("first version\n".utf8)
        XCTAssertTrue(fileManager.createFile(atPath: sourceURL.path, contents: initialData))
        let source = try sharedFile(at: sourceURL)
        let snapshotDirectory = root.appendingPathComponent("Snapshots", isDirectory: true)

        let snapshot = try source.makeSnapshot(in: snapshotDirectory, fileManager: fileManager)
        let handle = try FileHandle(forWritingTo: sourceURL)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("new log entry\n".utf8))
        try handle.close()

        XCTAssertEqual(try Data(contentsOf: snapshot.url), initialData)
        XCTAssertNil(snapshot.validationFailure())
        XCTAssertEqual(permissions(at: snapshot.url, fileManager: fileManager), 0o600)
        XCTAssertEqual(permissions(at: snapshotDirectory, fileManager: fileManager), 0o700)
    }

    func testValidationReportsChangedSourceSize() throws {
        let fileManager = FileManager.default
        let root = fileManager.temporaryDirectory
            .appendingPathComponent("ScanPasteTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? fileManager.removeItem(at: root) }
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)

        let sourceURL = root.appendingPathComponent("changing.txt")
        XCTAssertTrue(fileManager.createFile(atPath: sourceURL.path, contents: Data("before".utf8)))
        let source = try sharedFile(at: sourceURL)
        try Data("after-change".utf8).write(to: sourceURL)

        XCTAssertEqual(source.validationFailure(), .sizeChanged)
    }

    private func sharedFile(at url: URL) throws -> ClipboardHistoryStore.SharedFile {
        let keys: Set<URLResourceKey> = [
            .fileSizeKey,
            .contentModificationDateKey,
            .fileResourceIdentifierKey
        ]
        let values = try url.resourceValues(forKeys: keys)
        return ClipboardHistoryStore.SharedFile(
            id: UUID(),
            url: url,
            name: url.lastPathComponent,
            byteCount: Int64(values.fileSize ?? 0),
            contentType: "application/octet-stream",
            modificationDate: values.contentModificationDate,
            resourceIdentifier: values.fileResourceIdentifier.map(String.init(describing:))
        )
    }

    private func permissions(at url: URL, fileManager: FileManager) -> Int? {
        guard
            let attributes = try? fileManager.attributesOfItem(atPath: url.path),
            let value = attributes[.posixPermissions] as? NSNumber
        else { return nil }
        return value.intValue & 0o777
    }
}
