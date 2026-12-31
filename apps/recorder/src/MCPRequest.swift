import Foundation

/// Parsed HTTP request: method, path, headers and body.
struct MCPRequest {
    let method: String
    let path: String
    private let headers: [String: String]
    let body: String?

    var bearer: String? {
        guard let auth = headers["authorization"] else { return nil }
        let parts = auth.split(separator: " ", maxSplits: 1)
        guard parts.count == 2, parts[0].lowercased() == "bearer" else { return nil }
        return String(parts[1])
    }

    func header(_ name: String) -> String? { headers[name.lowercased()] }

    /// Returns nil while the request is still incomplete.
    static func parse(_ data: Data) -> MCPRequest? {
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        guard let headerEnd = text.range(of: "\r\n\r\n") else { return nil }

        let head = String(text[text.startIndex..<headerEnd.lowerBound])
        var lines = head.components(separatedBy: "\r\n")
        guard !lines.isEmpty else { return nil }
        let requestLine = lines.removeFirst().split(separator: " ")
        guard requestLine.count >= 2 else { return nil }
        let method = String(requestLine[0]).uppercased()
        let path = String(requestLine[1])

        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let k = line[line.startIndex..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let v = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[k] = v
        }

        let bodyText = String(text[headerEnd.upperBound...])
        let declared = Int(headers["content-length"] ?? "0") ?? 0
        if declared > 0 {
            // Wait for the whole body before answering.
            guard bodyText.utf8.count >= declared else { return nil }
            let body = String(bodyText.prefix(declared))
            return MCPRequest(method: method, path: path, headers: headers, body: body)
        }
        return MCPRequest(method: method, path: path, headers: headers, body: bodyText)
    }

    /// Decodes a JSON object body. Returns nil when the payload is not JSON.
    static func parseJSON(_ body: String) -> [String: Any]? {
        guard let data = body.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data),
              let dict = obj as? [String: Any] else { return nil }
        return dict
    }

    /// Escapes a string for embedding inside a JSON document.
    static func escape(_ s: String) -> String {
        var out = ""
        out.reserveCapacity(s.count + 8)
        for ch in s.unicodeScalars {
            switch ch {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default:
                if ch.value < 0x20 {
                    out += String(format: "\\u%04x", ch.value)
                } else {
                    out.unicodeScalars.append(ch)
                }
            }
        }
        return out
    }
}
