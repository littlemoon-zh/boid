import Foundation

/// Large screenshots are often truncated in exec's MCP result. The matching
/// function output in the native thread contains the original image. Older
/// Boid versions also kept only the tool start, so resolve those on read.
public enum CodexScreenshots {
    public static func read(events: [StoredEvent], configDir: String?, directory: URL,
                            after lastID: Int64 = 0) -> [Int64: [URL]] {
        var thread: String?
        var requests: [String: [StoredEvent]] = [:]
        for (index, row) in events.enumerated() {
            if case .started(let id, _) = row.event { thread = id }
            guard row.id > lastID, let thread, case .toolUse(let name, _) = row.event,
                  name == "cua_repl.js" || name == "node_repl.js" else { continue }
            // The live parser already saved an intact result.
            if index + 1 < events.count, case .image = events[index + 1].event { continue }
            requests[thread, default: []].append(row)
        }
        var images: [Int64: [URL]] = [:]
        for (id, rows) in requests {
            guard let first = rows.first,
                  let data = CodexUsageLog.rollout(id: id, created: first.createdAt,
                                                  home: CodexUsageLog.home(configDir: configDir)) else { continue }
            let writer = ToolImages(directory: directory)
            var pending: [String: Int64] = [:]
            var unmatched = rows
            var offset = data.startIndex
            let completed = Data("\"item_completed\"".utf8)
            let toolCall = Data("\"McpToolCall\"".utf8)
            let output = Data("\"function_call_output\"".utf8)
            while offset < data.endIndex && !(pending.isEmpty && unmatched.isEmpty) {
                let end = data[offset...].firstIndex(of: 10) ?? data.endIndex
                let line = data[offset..<end]
                offset = end + 1
                let prefix = line.prefix(512)
                guard line.count <= 48 * 1024 * 1024,
                      (prefix.range(of: completed) != nil && prefix.range(of: toolCall) != nil)
                       || (!pending.isEmpty && prefix.range(of: output) != nil),
                      let root = try? JSONSerialization.jsonObject(with: line) as? ToolImages.Object,
                      let event = root["payload"] as? ToolImages.Object else { continue }

                if root["type"] as? String == "event_msg", event["type"] as? String == "item_completed",
                   let item = event["item"] as? ToolImages.Object, item["type"] as? String == "McpToolCall",
                   let server = item["server"] as? String, let tool = item["tool"] as? String,
                   let call = item["id"] as? String, let ms = JSONLine.double(event["started_at_ms"] ?? item["started_at_ms"]) {
                    let start = Date(timeIntervalSince1970: ms / 1000)
                    let fingerprint = AgentEvent.toolUse(name: "\(server).\(tool)", detail: JSONLine.summarize(item["arguments"]))
                    // exec's item_N is not the native call ID. Bind on the exact
                    // tool + argument summary and start time before following it.
                    let matches = unmatched.indices.filter { unmatched[$0].event == fingerprint }
                    func distance(_ i: Int) -> TimeInterval { abs(unmatched[i].createdAt.timeIntervalSince(start)) }
                    if let i = matches.min(by: { distance($0) < distance($1) }), distance(i) < 3 {
                        pending[call] = unmatched.remove(at: i).id
                    }
                } else if root["type"] as? String == "response_item", event["type"] as? String == "function_call_output",
                          let call = event["call_id"] as? String, let row = pending.removeValue(forKey: call),
                          let parts = event["output"] as? [ToolImages.Object] {
                    for (index, part) in parts.enumerated() where part["type"] as? String == "input_image" {
                        guard let url = part["image_url"] as? String, url.hasPrefix("data:image/"),
                              let split = url.range(of: ";base64,") else { continue }
                        let type = String(url[url.index(url.startIndex, offsetBy: 5)..<split.lowerBound])
                        if let file = writer.save(String(url[split.upperBound...]), type: type,
                                                  key: "\(id)-\(row)-\(index)") {
                            images[row, default: []].append(file)
                        }
                    }
                }
            }
        }
        return images
    }
}
