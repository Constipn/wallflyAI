import AppKit
import ImageIO
import UniformTypeIdentifiers

/// An image pasted into "My notes". Only metadata is stored in the meeting; the file lives in
/// `Attachments/<meeting ID>/<fileName>`. Images never go to an AI provider, export, search or MCP.
struct MeetingAttachment: Codable, Equatable, Identifiable {
    var id = UUID()
    /// `<lower-case attachment UUID>.<ext>`, never a path.
    var fileName: String
    var addedAt: Date
}

enum AttachmentError: LocalizedError, Equatable {
    case tooLarge, empty, unsupported, outside
    var errorDescription: String? {
        switch self {
        case .tooLarge: return "The image is larger than 50 MB."
        case .empty: return "The image is empty."
        case .unsupported: return "This image format is not supported."
        case .outside: return "The image is outside the meeting's image folder and was not deleted."
        }
    }
}

enum AttachmentFiles {
    static let maxBytes = 50 * 1024 * 1024
    static let extensions: Set<String> = ["png", "jpg", "jpeg", "gif", "bmp"]

    /// Trimmed, lower case, without the leading dot.
    static func normalizedExtension(_ value: String) -> String {
        var ext = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if ext.hasPrefix(".") { ext.removeFirst() }
        return ext
    }
    /// Only `<uuid>.<ext>` with an allowed extension; anything that could name another location is rejected.
    static func isValidFileName(_ name: String) -> Bool {
        guard !name.isEmpty, !name.contains("/"), !name.contains("\\"), !name.contains(":"), !name.contains(".."),
              let dot = name.lastIndex(of: "."), UUID(uuidString: String(name[..<dot])) != nil else { return false }
        return extensions.contains(String(name[name.index(after: dot)...]).lowercased())
    }
    /// Decodable with at least one frame and a positive width.
    static func isDecodableImage(_ data: Data) -> Bool {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int else { return false }
        return width > 0
    }
}

extension MeetingRepository {
    private var attachmentsRoot: URL { root.appendingPathComponent("Attachments", isDirectory: true) }

    /// The meeting's image folder. Another writer of this library format may use the lower-case ID.
    func attachmentDirectory(for meetingID: UUID) -> URL {
        let upper = attachmentsRoot.appendingPathComponent(meetingID.uuidString, isDirectory: true)
        let lower = attachmentsRoot.appendingPathComponent(meetingID.uuidString.lowercased(), isDirectory: true)
        if !FileManager.default.fileExists(atPath: upper.path), FileManager.default.fileExists(atPath: lower.path) { return lower }
        return upper
    }

    func attachmentURL(meetingID: UUID, fileName: String) -> URL? {
        guard AttachmentFiles.isValidFileName(fileName) else { return nil }
        let directory = attachmentDirectory(for: meetingID)
        let url = directory.appendingPathComponent(fileName)
        guard url.lastPathComponent == fileName, url.deletingLastPathComponent().standardizedFileURL == directory.standardizedFileURL else { return nil }
        return url
    }

    /// Writes the image byte for byte. Checks size, content and format before anything is created.
    func addAttachment(meetingID: UUID, data: Data, extension rawExtension: String, at date: Date = Date()) throws -> MeetingAttachment {
        guard data.count <= AttachmentFiles.maxBytes else { throw AttachmentError.tooLarge }
        guard !data.isEmpty else { throw AttachmentError.empty }
        let ext = AttachmentFiles.normalizedExtension(rawExtension)
        guard AttachmentFiles.extensions.contains(ext) else { throw AttachmentError.unsupported }
        try prepare()
        try FileManager.default.createDirectory(at: attachmentsRoot, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let directory = attachmentDirectory(for: meetingID)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let id = UUID()
        let attachment = MeetingAttachment(id: id, fileName: "\(id.uuidString.lowercased()).\(ext)", addedAt: date)
        let url = directory.appendingPathComponent(attachment.fileName)
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        return attachment
    }

    /// Deletes the file first; a missing file counts as deleted. Never follows links out of the meeting's folder.
    func removeAttachment(meetingID: UUID, fileName: String) throws {
        guard let url = attachmentURL(meetingID: meetingID, fileName: fileName) else { throw AttachmentError.outside }
        let directory = url.deletingLastPathComponent()
        guard directory.resolvingSymlinksInPath().standardizedFileURL
                == attachmentsRoot.resolvingSymlinksInPath().appendingPathComponent(directory.lastPathComponent).standardizedFileURL else {
            throw AttachmentError.outside
        }
        if let attributes = try? FileManager.default.attributesOfItem(atPath: url.path) {
            guard attributes[.type] as? FileAttributeType == .typeRegular else { throw AttachmentError.outside }
            try FileManager.default.removeItem(at: url)
        }
        if (try? FileManager.default.contentsOfDirectory(atPath: directory.path))?.isEmpty == true {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    func removeAttachmentDirectory(for meetingID: UUID) throws {
        for name in [meetingID.uuidString, meetingID.uuidString.lowercased()] {
            let directory = attachmentsRoot.appendingPathComponent(name, isDirectory: true)
            guard FileManager.default.fileExists(atPath: directory.path) else { continue }
            guard directory.deletingLastPathComponent().standardizedFileURL == attachmentsRoot.standardizedFileURL else { throw AttachmentError.outside }
            try FileManager.default.removeItem(at: directory)
        }
    }
}

/// One image read from the clipboard, in the format it is stored in.
struct ClipboardImage: Equatable {
    var data: Data
    var fileExtension: String
}

/// Decides what a paste into "My notes" attaches. The first matching rule wins:
/// text wins, then raw PNG, then copied image files, then a bitmap (stored as PNG).
/// nil = not an image paste (normal text paste); [] = an image that could not be read.
enum ClipboardImageReader {
    static let pngSignature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]

    static func read(_ pasteboard: NSPasteboard) -> [ClipboardImage]? {
        let fileURLs = (pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        let imageFiles = fileURLs.filter { AttachmentFiles.extensions.contains($0.pathExtension.lowercased()) }
        // Copying a file in Finder also puts its name on the clipboard as text; image files win over that name.
        if imageFiles.isEmpty, hasText(pasteboard) { return nil }
        if let png = pasteboard.data(forType: .png), png.count > 8, Array(png.prefix(8)) == pngSignature {
            return [ClipboardImage(data: png, fileExtension: "png")]
        }
        if !imageFiles.isEmpty {
            return imageFiles.compactMap { url in
                guard let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber,
                      size.intValue <= AttachmentFiles.maxBytes, let data = try? Data(contentsOf: url),
                      AttachmentFiles.isDecodableImage(data) else { return nil }
                return ClipboardImage(data: data, fileExtension: url.pathExtension.lowercased())
            }
        }
        if let tiff = pasteboard.data(forType: .tiff) {
            guard let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { return [] }
            return [ClipboardImage(data: png, fileExtension: "png")]
        }
        return nil
    }

    /// A drop on "My notes": dropped image files win over their names as text; other formats an image file
    /// may have (HEIC, TIFF, WebP) are stored as PNG. nil = not an image drop (text is dropped as usual).
    static func droppedImages(_ pasteboard: NSPasteboard) -> [ClipboardImage]? {
        let fileURLs = (pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        let imageFiles = fileURLs.filter { url in
            AttachmentFiles.extensions.contains(url.pathExtension.lowercased())
                || UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true
        }
        if !imageFiles.isEmpty { return images(fromFiles: imageFiles) }
        if !fileURLs.isEmpty { return nil }
        return read(pasteboard)
    }

    /// Each readable image file, in its own format when allowed, otherwise converted to PNG.
    /// Files over 50 MB and files that are not images are skipped.
    static func images(fromFiles urls: [URL]) -> [ClipboardImage] {
        urls.compactMap { url in
            guard let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber,
                  size.intValue <= AttachmentFiles.maxBytes, let data = try? Data(contentsOf: url),
                  AttachmentFiles.isDecodableImage(data) else { return nil }
            let ext = url.pathExtension.lowercased()
            if AttachmentFiles.extensions.contains(ext) { return ClipboardImage(data: data, fileExtension: ext) }
            guard let png = NSBitmapImageRep(data: data)?.representation(using: .png, properties: [:]) else { return nil }
            return ClipboardImage(data: png, fileExtension: "png")
        }
    }

    /// Whether Paste should be offered although the clipboard holds no text.
    static func mayContainImages(_ pasteboard: NSPasteboard) -> Bool {
        guard let types = pasteboard.types else { return false }
        return types.contains(.png) || types.contains(.tiff) || types.contains(.fileURL)
    }

    /// Text that is not only whitespace. Unreadable text still counts as text.
    private static func hasText(_ pasteboard: NSPasteboard) -> Bool {
        guard pasteboard.types?.contains(.string) == true else { return false }
        guard let text = pasteboard.string(forType: .string) else { return true }
        return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}
