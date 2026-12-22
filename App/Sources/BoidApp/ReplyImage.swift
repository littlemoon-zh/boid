#if os(macOS)
import AppKit
import ImageIO
import QuickLook
import SwiftUI

/// Use a downsampled preview in the scroll view and leave full resolution to Quick Look.
struct ReplyImage: View {
    let url: URL
    let label: String
    @State private var preview: URL?
    @State private var thumbnail: CGImage?
    @State private var failed = false

    var body: some View {
        Group {
            if let thumbnail {
                let ratio = CGFloat(thumbnail.width) / CGFloat(thumbnail.height)
                Button { preview = url } label: {
                    Image(decorative: thumbnail, scale: 2)
                        .resizable().scaledToFit()
                        .frame(maxWidth: min(CGFloat(thumbnail.width), 680, 410 * ratio))
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.line))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: label.isEmpty ? url.lastPathComponent : label))
                .help("Preview Image")
                .contextMenu {
                    Button("Preview Image") { preview = url }
                    Button("Copy Image") {
                        guard let image = NSImage(contentsOf: url) else { return }
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.writeObjects([image])
                    }
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                }
                .quickLookPreview($preview)
            } else if failed {
                Label {
                    HStack(spacing: 4) {
                        Text("Image unavailable")
                        Text(verbatim: "· " + (label.isEmpty ? url.lastPathComponent : label))
                    }
                } icon: { Image(systemName: "photo") }
                .font(.callout).foregroundStyle(Theme.muted).lineLimit(2).help(url.path)
            } else {
                ProgressView().controlSize(.small).frame(height: 40)
            }
        }
        .task(id: url) {
            thumbnail = nil
            failed = false
            let source = url
            let image = await Task.detached(priority: .utility) { Self.decode(source) }.value
            guard !Task.isCancelled else { return }
            thumbnail = image
            failed = image == nil
        }
    }

    nonisolated static func decode(_ url: URL) -> CGImage? {
        guard url.isFileURL,
              let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              info.isRegularFile == true, let size = info.fileSize, size <= 64 * 1024 * 1024,
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let type = CGImageSourceGetType(source) as? String,
              ["public.png", "public.jpeg", "public.heic", "public.heif", "public.avif", "public.tiff",
               "com.compuserve.gif", "org.webmproject.webp", "com.microsoft.bmp"].contains(type)
        else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: 1440
        ] as CFDictionary)
    }
}
#endif
