import AppKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

final class ClipboardHistoryStore {
    enum Kind: String, Codable {
        case text
        case image
        case files
    }

    struct ImageInfo: Codable {
        let width: Int
        let height: Int
        let byteCount: Int
        let contentType: String
    }

    struct FileInfo: Codable {
        let id: UUID
        let name: String
        let byteCount: Int64
        let contentType: String
    }

    struct Entry: Codable {
        let id: UUID
        let kind: Kind
        let capturedAt: Date
        let text: String?
        let image: ImageInfo?
        let files: [FileInfo]?
    }

    struct SharedFile {
        enum ValidationFailure: String {
            case metadataUnavailable = "metadata_unavailable"
            case notRegularFile = "not_regular_file"
            case sizeChanged = "size_changed"
            case modificationDateChanged = "modification_date_changed"
            case resourceIdentifierChanged = "resource_identifier_changed"
        }

        let id: UUID
        let url: URL
        let name: String
        let byteCount: Int64
        let contentType: String
        let modificationDate: Date?
        let resourceIdentifier: String?

        var response: FileInfo {
            FileInfo(id: id, name: name, byteCount: byteCount, contentType: contentType)
        }

        func isUnchanged() -> Bool {
            validationFailure() == nil
        }

        func validationFailure() -> ValidationFailure? {
            var refreshedURL = url
            refreshedURL.removeAllCachedResourceValues()
            guard let values = try? refreshedURL.resourceValues(forKeys: Self.resourceKeys) else {
                return .metadataUnavailable
            }
            guard values.isRegularFile == true else { return .notRegularFile }
            guard Int64(values.fileSize ?? 0) == byteCount else { return .sizeChanged }

            if let modificationDate,
               let currentModificationDate = values.contentModificationDate,
               modificationDate != currentModificationDate {
                return .modificationDateChanged
            }
            if let resourceIdentifier,
               let currentResourceIdentifier = values.fileResourceIdentifier.map(String.init(describing:)),
               resourceIdentifier != currentResourceIdentifier {
                return .resourceIdentifierChanged
            }
            return nil
        }

        func makeSnapshot(in directoryURL: URL, fileManager: FileManager = .default) throws -> SharedFile {
            try fileManager.createDirectory(
                at: directoryURL,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            try fileManager.setAttributes(
                [.posixPermissions: 0o700],
                ofItemAtPath: directoryURL.path
            )

            let snapshotURL = directoryURL.appendingPathComponent(UUID().uuidString, isDirectory: false)
            do {
                try fileManager.copyItem(at: url, to: snapshotURL)
                try fileManager.setAttributes(
                    [.posixPermissions: 0o600],
                    ofItemAtPath: snapshotURL.path
                )
                guard let values = try? snapshotURL.resourceValues(forKeys: Self.resourceKeys),
                      values.isRegularFile == true,
                      let fileSize = values.fileSize else {
                    throw CocoaError(.fileReadUnknown)
                }
                return SharedFile(
                    id: id,
                    url: snapshotURL,
                    name: name,
                    byteCount: Int64(fileSize),
                    contentType: contentType,
                    modificationDate: values.contentModificationDate,
                    resourceIdentifier: values.fileResourceIdentifier.map(String.init(describing:))
                )
            } catch {
                try? fileManager.removeItem(at: snapshotURL)
                throw error
            }
        }

        private static let resourceKeys: Set<URLResourceKey> = [
            .isRegularFileKey,
            .fileSizeKey,
            .contentModificationDateKey,
            .fileResourceIdentifierKey
        ]
    }

    enum WarningKind {
        case textTooLarge
        case imageTooLarge
        case unsupportedFiles
    }

    private struct ImageSnapshot {
        let data: Data
        let thumbnail: Data
        let width: Int
        let height: Int

        var response: ImageInfo {
            ImageInfo(
                width: width,
                height: height,
                byteCount: data.count,
                contentType: "image/png"
            )
        }
    }

    private enum Content {
        case text(String)
        case image(ImageSnapshot)
        case files([SharedFile])
    }

    private struct Record {
        let id: UUID
        let capturedAt: Date
        let content: Content

        var response: Entry {
            switch content {
            case .text(let text):
                Entry(id: id, kind: .text, capturedAt: capturedAt, text: text, image: nil, files: nil)
            case .image(let image):
                Entry(id: id, kind: .image, capturedAt: capturedAt, text: nil, image: image.response, files: nil)
            case .files(let files):
                Entry(
                    id: id,
                    kind: .files,
                    capturedAt: capturedAt,
                    text: nil,
                    image: nil,
                    files: files.map(\.response)
                )
            }
        }

        func matches(_ candidate: Content) -> Bool {
            switch (content, candidate) {
            case (.text(let lhs), .text(let rhs)):
                lhs == rhs
            case (.image(let lhs), .image(let rhs)):
                lhs.data == rhs.data
            case (.files(let lhs), .files(let rhs)):
                lhs.map { $0.url.standardizedFileURL } == rhs.map { $0.url.standardizedFileURL }
            default:
                false
            }
        }
    }

    static let maximumEntryCount = 10
    private static let maximumTextSize = 1 * 1024 * 1024
    private static let maximumImageSize = 15 * 1024 * 1024
    private static let maximumImageHistorySize = 64 * 1024 * 1024
    private static let maximumFilesPerEntry = 20
    private static let thumbnailMaximumPixelSize = 640

    private var records: [Record] = []
    private(set) var warning: WarningKind?

    var entries: [Entry] { records.map(\.response) }

    func capture(from pasteboard: NSPasteboard) {
        warning = nil

        let fileURLs = readFileURLs(from: pasteboard)
        if !fileURLs.isEmpty {
            let files = fileURLs.compactMap(makeSharedFile(from:))
            guard !files.isEmpty else {
                warning = .unsupportedFiles
                AppLogger.shared.warning("clipboard", "Ignored file clipboard because it contained no regular files")
                return
            }
            if files.count < fileURLs.count || files.count > Self.maximumFilesPerEntry {
                warning = .unsupportedFiles
            }
            let accepted = Array(files.prefix(Self.maximumFilesPerEntry))
            insert(.files(accepted))
            let totalBytes = accepted.reduce(Int64(0)) { $0 + $1.byteCount }
            AppLogger.shared.info("clipboard", "Captured files count=\(accepted.count) bytes=\(totalBytes)")
            return
        }

        if pasteboard.availableType(from: [.png, .tiff]) != nil,
           let snapshot = makeImageSnapshot(from: pasteboard) {
            guard snapshot.data.count <= Self.maximumImageSize else {
                warning = .imageTooLarge
                AppLogger.shared.warning("clipboard", "Skipped image bytes=\(snapshot.data.count) limit=\(Self.maximumImageSize)")
                return
            }
            insert(.image(snapshot))
            enforceImageBudget()
            AppLogger.shared.info(
                "clipboard",
                "Captured image width=\(snapshot.width) height=\(snapshot.height) bytes=\(snapshot.data.count)"
            )
            return
        }

        guard let text = pasteboard.string(forType: .string), !text.isEmpty else {
            AppLogger.shared.debug("clipboard", "Clipboard change contained no supported content")
            return
        }
        let size = Data(text.utf8).count
        guard size <= Self.maximumTextSize else {
            warning = .textTooLarge
            AppLogger.shared.warning("clipboard", "Skipped text bytes=\(size) limit=\(Self.maximumTextSize)")
            return
        }
        insert(.text(text))
        AppLogger.shared.info("clipboard", "Captured text bytes=\(size)")
    }

    func imageData(entryID: UUID, thumbnail: Bool) -> Data? {
        guard let record = records.first(where: { $0.id == entryID }),
              case .image(let image) = record.content else { return nil }
        return thumbnail ? image.thumbnail : image.data
    }

    func sharedFile(entryID: UUID, fileID: UUID) -> SharedFile? {
        guard let record = records.first(where: { $0.id == entryID }),
              case .files(let files) = record.content else { return nil }
        return files.first(where: { $0.id == fileID })
    }

    private func insert(_ content: Content) {
        records.removeAll { $0.matches(content) }
        records.insert(Record(id: UUID(), capturedAt: Date(), content: content), at: 0)
        if records.count > Self.maximumEntryCount {
            records.removeLast(records.count - Self.maximumEntryCount)
        }
    }

    private func enforceImageBudget() {
        func imageBytes() -> Int {
            records.reduce(0) { result, record in
                guard case .image(let image) = record.content else { return result }
                return result + image.data.count + image.thumbnail.count
            }
        }

        while imageBytes() > Self.maximumImageHistorySize,
              let index = records.lastIndex(where: {
                  if case .image = $0.content { return true }
                  return false
              }) {
            records.remove(at: index)
            AppLogger.shared.info("clipboard", "Evicted oldest image to stay within memory budget")
        }
    }

    private func readFileURLs(from pasteboard: NSPasteboard) -> [URL] {
        let objects = pasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) ?? []
        return objects.compactMap { object in
            guard let url = object as? NSURL else { return nil }
            return url as URL
        }
    }

    private func makeSharedFile(from url: URL) -> SharedFile? {
        let keys: Set<URLResourceKey> = [
            .isRegularFileKey,
            .fileSizeKey,
            .contentModificationDateKey,
            .fileResourceIdentifierKey,
            .contentTypeKey
        ]
        guard let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true else {
            return nil
        }
        let contentType = values.contentType?.preferredMIMEType ?? "application/octet-stream"
        return SharedFile(
            id: UUID(),
            url: url.standardizedFileURL,
            name: url.lastPathComponent,
            byteCount: Int64(values.fileSize ?? 0),
            contentType: contentType,
            modificationDate: values.contentModificationDate,
            resourceIdentifier: values.fileResourceIdentifier.map(String.init(describing:))
        )
    }

    private func makeImageSnapshot(from pasteboard: NSPasteboard) -> ImageSnapshot? {
        let pngData: Data?
        if let existing = pasteboard.data(forType: .png), CGImageSourceCreateWithData(existing as CFData, nil) != nil {
            pngData = existing
        } else if let image = NSImage(pasteboard: pasteboard),
                  let tiff = image.tiffRepresentation,
                  let bitmap = NSBitmapImageRep(data: tiff) {
            pngData = bitmap.representation(using: .png, properties: [:])
        } else {
            pngData = nil
        }

        guard let pngData,
              let source = CGImageSourceCreateWithData(pngData as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
              let thumbnail = makeThumbnail(from: source) else {
            return nil
        }
        return ImageSnapshot(data: pngData, thumbnail: thumbnail, width: width, height: height)
    }

    private func makeThumbnail(from source: CGImageSource) -> Data? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: Self.thumbnailMaximumPixelSize
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            output,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else { return nil }
        CGImageDestinationAddImage(
            destination,
            image,
            [kCGImageDestinationLossyCompressionQuality: 0.78] as CFDictionary
        )
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }
}
