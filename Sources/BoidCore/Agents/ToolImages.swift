import Foundation

/// Decode only typed image parts, never arbitrary tool text or filesystem paths.
/// Keep the bytes out of the event stream and the session database.
struct ToolImages {
    typealias Object = [String: Any]
    let directory: URL

    func extract(_ content: Any?, nested: Bool = true) -> [AgentEvent] {
        guard let parts = content as? [Object] else { return [] }
        var events: [AgentEvent] = []
        for part in parts {
            switch part["type"] as? String {
            case "image":
                let image = part["source"] as? Object ?? part
                if let raw = image["data"] as? String,
                   let url = save(raw, type: (image["mimeType"] ?? image["media_type"]) as? String) {
                    events.append(.image(url))
                }
            case "text" where nested:
                // Some MCP servers serialize a second CallToolResult inside a text part.
                if let text = part["text"] as? String, text.hasPrefix("{"), text.contains("\"image\""),
                   let result = JSONLine.object(text) {
                    events += extract(result["content"], nested: false)
                }
            default: break
            }
        }
        return events
    }

    func save(_ raw: String, type: String?, key: String = UUID().uuidString) -> URL? {
        let ext: String
        switch type?.lowercased() {
        case "image/jpeg", "image/jpg": ext = "jpg"
        case "image/png": ext = "png"
        case "image/webp": ext = "webp"
        case "image/gif": ext = "gif"
        default: return nil
        }
        let file = directory.appendingPathComponent(key).appendingPathExtension(ext)
        let fm = FileManager.default
        if (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true { return file }
        // Truncated exec results contain an omission marker. Never try to
        // "repair" them by ignoring unknown characters in the base64.
        guard raw.utf8.count <= 32 * 1024 * 1024,
              let bytes = Data(base64Encoded: raw), !bytes.isEmpty else { return nil }
        switch ext {
        case "jpg": guard bytes.starts(with: [0xff, 0xd8]), bytes.suffix(2) == Data([0xff, 0xd9]) else { return nil }
        case "png": guard bytes.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]) else { return nil }
        case "gif": guard bytes.starts(with: "GIF8".utf8) else { return nil }
        case "webp": guard bytes.starts(with: "RIFF".utf8), bytes.dropFirst(8).starts(with: "WEBP".utf8) else { return nil }
        default: return nil
        }
        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true,
                                   attributes: [.posixPermissions: 0o700])
            try bytes.write(to: file, options: .atomic)
            return file
        } catch { return nil }
    }
}

extension BoidPaths {
    public var mediaDir: URL { root.appendingPathComponent("media", isDirectory: true) }
}
