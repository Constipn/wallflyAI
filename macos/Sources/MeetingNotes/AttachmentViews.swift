import AppKit
import ImageIO
import SwiftUI

enum AttachmentTexts {
    static let open = "Open image"
    static let remove = "Remove image…"
    static let confirmTitle = "Remove this image?"
    static let confirmDetail = "The image will be deleted from this meeting."
    static let confirmButton = "Remove image"
    static let closeHint = "Esc or click to close"
    static let strip = "Images"
    static let openFailedTitle = "Image"
    static let openFailed = "The image could not be opened."
    static func tile(_ index: Int) -> String { "Image \(index + 1)" }
}

/// Decoded previews, keyed by path; files are read once and never kept open.
final class AttachmentThumbnails: @unchecked Sendable {
    static let shared = AttachmentThumbnails()
    private let cache: NSCache<NSString, NSImage> = { let cache = NSCache<NSString, NSImage>(); cache.countLimit = 200; return cache }()

    func image(at url: URL, maxPixelSize: Int) -> NSImage? {
        let key = "\(url.path)#\(maxPixelSize)" as NSString
        if let cached = cache.object(forKey: key) { return cached }
        guard let image = Self.decode(url, maxPixelSize: maxPixelSize) else { return nil }
        cache.setObject(image, forKey: key)
        return image
    }

    /// Never larger than the original: the thumbnail limit only scales down.
    static func decode(_ url: URL, maxPixelSize: Int?) -> NSImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) > 0 else { return nil }
        var options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceShouldCacheImmediately: true]
        if let maxPixelSize { options[kCGImageSourceThumbnailMaxPixelSize] = maxPixelSize }
        else if let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int {
            options[kCGImageSourceThumbnailMaxPixelSize] = max(width, height)
        }
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
    }
}

/// One row of image tiles below the editor, oldest left; collapsed (height 0) without images.
struct AttachmentStrip: View {
    let items: [(attachment: MeetingAttachment, url: URL)]
    var horizontalPadding: CGFloat
    var onOpen: (URL) -> Void
    var onRemove: (MeetingAttachment) -> Void

    var body: some View {
        if !items.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(Array(items.enumerated()), id: \.element.attachment.id) { index, item in
                        AttachmentTile(url: item.url, label: AttachmentTexts.tile(index), onOpen: { onOpen(item.url) },
                                       onRemove: { onRemove(item.attachment) })
                    }
                }.padding(.vertical, 6).padding(.trailing, 8)
            }
            .padding(.horizontal, horizontalPadding).padding(.top, 8)
            .accessibilityElement(children: .contain).accessibilityLabel(AttachmentTexts.strip)
        }
    }
}

private struct AttachmentTile: View {
    let url: URL
    let label: String
    var onOpen: () -> Void
    var onRemove: () -> Void
    @ViewState private var hoveringRemove = false

    /// 64 pt high including the border, 64 to 168 pt wide.
    static func width(for image: NSImage?) -> CGFloat {
        guard let image, image.size.height > 0 else { return 62 }
        return min(166, max(62, 62 * image.size.width / image.size.height))
    }

    var body: some View {
        let image = AttachmentThumbnails.shared.image(at: url, maxPixelSize: 336)
        Button(action: onOpen) {
            Group {
                if let image { Image(nsImage: image).resizable().interpolation(.high).scaledToFit() }
                else { Color.clear }
            }
            .frame(width: Self.width(for: image), height: 62)
            .padding(1)
            .background(Palette.sidebar)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Palette.line))
        }
        .buttonStyle(.plain).help(AttachmentTexts.open).accessibilityLabel(label)
        .overlay(alignment: .topTrailing) {
            Button(action: onRemove) {
                Image(systemName: "xmark").font(.system(size: 8, weight: .bold))
                    .foregroundStyle(hoveringRemove ? Color.white : Palette.muted)
                    .frame(width: 18, height: 18)
                    .background(Circle().fill(hoveringRemove ? Palette.accent : Palette.paper))
                    .overlay(Circle().stroke(Palette.line))
            }
            .buttonStyle(.plain).onHover { hoveringRemove = $0 }
            .help(AttachmentTexts.remove).accessibilityLabel(AttachmentTexts.remove)
            .offset(x: 5, y: -5)
        }
        .contextMenu {
            Button(role: .destructive, action: onRemove) { Label(AttachmentTexts.remove, systemImage: "trash") }
        }
    }
}

/// Full view of one image over the window; a click anywhere closes it, Esc via the workspace.
struct AttachmentViewer: View {
    let image: NSImage
    var onClose: () -> Void

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                Color(red: 0x18 / 255, green: 0x1A / 255, blue: 0x1D / 255).opacity(0.9)
                Image(nsImage: image).resizable().interpolation(.high).scaledToFit()
                    // Never enlarged beyond the original pixels.
                    .frame(maxWidth: min(image.size.width, max(1, geometry.size.width - 80)),
                           maxHeight: min(image.size.height, max(1, geometry.size.height - 88)))
                    .padding(EdgeInsets(top: 40, leading: 40, bottom: 48, trailing: 40))
                VStack {
                    Spacer()
                    Text(AttachmentTexts.closeHint).font(.system(size: 12)).foregroundStyle(.white.opacity(0.8)).padding(.bottom, 16)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture(perform: onClose)
        }
    }

    /// Decoded at most to the window size, keeping the aspect ratio and never enlarging.
    static func load(_ url: URL, fitting size: CGSize) -> NSImage? {
        let limit = Int(max(size.width, size.height) * (NSScreen.main?.backingScaleFactor ?? 2))
        guard let original = AttachmentThumbnails.decode(url, maxPixelSize: nil) else { return nil }
        let largest = Int(max(original.size.width, original.size.height))
        return largest > limit ? AttachmentThumbnails.decode(url, maxPixelSize: max(1, limit)) : original
    }
}
