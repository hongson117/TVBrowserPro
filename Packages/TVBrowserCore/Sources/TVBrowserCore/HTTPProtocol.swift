import Foundation

public struct HTTPRequest: Equatable, Sendable {
    public let method: String
    public let rawTarget: String
    public let path: String
    public let queryItems: [String: String]
    public let headers: [String: String]
    public let body: Data

    public init(
        method: String,
        rawTarget: String,
        path: String,
        queryItems: [String: String],
        headers: [String: String],
        body: Data
    ) {
        self.method = method
        self.rawTarget = rawTarget
        self.path = path
        self.queryItems = queryItems
        self.headers = headers
        self.body = body
    }

    public func header(_ name: String) -> String? {
        headers[name.lowercased()]
    }

    public var isWebSocketUpgrade: Bool {
        header("upgrade")?.lowercased() == "websocket"
            && (header("connection")?.lowercased().contains("upgrade") ?? false)
            && header("sec-websocket-key") != nil
    }
}

public enum HTTPParseResult: Equatable, Sendable {
    case incomplete
    case invalid(String)
    case complete(HTTPRequest, consumedBytes: Int)
}

public enum HTTPProtocol {
    private static let headerDelimiter = Data([0x0D, 0x0A, 0x0D, 0x0A]) // \r\n\r\n
    private static let maxHeaderBytes = 32 * 1024
    private static let maxBodyBytes = 1024 * 1024 // 1 MB safety bound for LAN control payloads

    public static func parseRequest(from buffer: Data) -> HTTPParseResult {
        guard let delimiterRange = buffer.range(of: headerDelimiter) else {
            if buffer.count > maxHeaderBytes {
                return .invalid("HTTP headers exceed maximum size")
            }
            return .incomplete
        }

        let headerData = buffer[..<delimiterRange.lowerBound]
        guard let headerText = String(data: headerData, encoding: .utf8) else {
            return .invalid("Invalid UTF-8 in HTTP headers")
        }

        let lines = headerText.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else {
            return .invalid("Missing request line")
        }

        let parts = requestLine.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
        guard parts.count >= 2 else {
            return .invalid("Malformed request line")
        }

        let method = String(parts[0]).uppercased()
        let rawTarget = String(parts[1])

        var headers: [String: String] = [:]
        for line in lines.dropFirst() where !line.isEmpty {
            if let colon = line.firstIndex(of: ":") {
                let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                headers[key] = value
            }
        }

        let contentLength: Int
        if let rawLen = headers["content-length"] {
            guard let parsed = Int(rawLen), parsed >= 0, parsed <= maxBodyBytes else {
                return .invalid("Invalid Content-Length")
            }
            contentLength = parsed
        } else {
            contentLength = 0
        }

        let bodyStart = delimiterRange.upperBound
        let requiredTotal = bodyStart + contentLength
        if buffer.count < requiredTotal {
            return .incomplete
        }

        let body = contentLength > 0 ? Data(buffer[bodyStart..<requiredTotal]) : Data()
        let (path, queryItems) = splitTarget(rawTarget)

        let request = HTTPRequest(
            method: method,
            rawTarget: rawTarget,
            path: path,
            queryItems: queryItems,
            headers: headers,
            body: body
        )
        return .complete(request, consumedBytes: requiredTotal)
    }

    public static func buildResponse(
        status: Int = 200,
        reason: String? = nil,
        contentType: String = "text/plain; charset=utf-8",
        extraHeaders: [String: String] = [:],
        body: Data
    ) -> Data {
        let statusReason = reason ?? defaultReason(for: status)
        var lines = [
            "HTTP/1.1 \(status) \(statusReason)",
            "Content-Type: \(contentType)",
            "Content-Length: \(body.count)",
            "Access-Control-Allow-Origin: *",
            "Access-Control-Allow-Methods: GET, POST, OPTIONS",
            "Access-Control-Allow-Headers: Content-Type",
            "Cache-Control: no-store",
            "Connection: close"
        ]
        for (k, v) in extraHeaders.sorted(by: { $0.key < $1.key }) {
            lines.append("\(k): \(v)")
        }
        let headerString = lines.joined(separator: "\r\n") + "\r\n\r\n"
        var data = Data(headerString.utf8)
        data.append(body)
        return data
    }

    public static func buildJSONResponse(status: Int = 200, object: Any) -> Data {
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data("{}".utf8)
        return buildResponse(status: status, contentType: "application/json; charset=utf-8", body: data)
    }

    public static func buildSSEHandshakeHeaders() -> Data {
        let text = [
            "HTTP/1.1 200 OK",
            "Content-Type: text/event-stream; charset=utf-8",
            "Cache-Control: no-cache, no-store",
            "Connection: keep-alive",
            "Access-Control-Allow-Origin: *",
            "X-Accel-Buffering: no",
            "",
            ""
        ].joined(separator: "\r\n")
        return Data(text.utf8)
    }

    public static func buildWebSocketHandshake(clientKey: String) -> Data {
        let accept = webSocketAcceptKey(for: clientKey)
        let text = [
            "HTTP/1.1 101 Switching Protocols",
            "Upgrade: websocket",
            "Connection: Upgrade",
            "Sec-WebSocket-Accept: \(accept)",
            "",
            ""
        ].joined(separator: "\r\n")
        return Data(text.utf8)
    }

    public static func webSocketAcceptKey(for clientKey: String) -> String {
        let magic = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
        let digest = sha1(Data((clientKey.trimmingCharacters(in: .whitespacesAndNewlines) + magic).utf8))
        return digest.base64EncodedString()
    }

    public struct WebSocketFrame: Equatable, Sendable {
        public let opcode: UInt8
        public let payload: Data

        public init(opcode: UInt8, payload: Data) {
            self.opcode = opcode
            self.payload = payload
        }
    }

    /// Parses one client-to-server RFC 6455 frame if complete.
    public static func parseWebSocketFrame(from buffer: Data) -> (frame: WebSocketFrame, consumedBytes: Int)? {
        guard buffer.count >= 2 else { return nil }
        let b0 = buffer[buffer.startIndex]
        let b1 = buffer[buffer.startIndex + 1]
        let opcode = b0 & 0x0F
        let masked = (b1 & 0x80) != 0
        var payloadLen = Int(b1 & 0x7F)
        var offset = 2

        if payloadLen == 126 {
            guard buffer.count >= offset + 2 else { return nil }
            payloadLen = (Int(buffer[buffer.startIndex + offset]) << 8) | Int(buffer[buffer.startIndex + offset + 1])
            offset += 2
        } else if payloadLen == 127 {
            guard buffer.count >= offset + 8 else { return nil }
            var len64: UInt64 = 0
            for i in 0..<8 {
                len64 = (len64 << 8) | UInt64(buffer[buffer.startIndex + offset + i])
            }
            guard len64 <= UInt64(maxBodyBytes) else { return nil }
            payloadLen = Int(len64)
            offset += 8
        }

        let maskLen = masked ? 4 : 0
        guard buffer.count >= offset + maskLen + payloadLen else { return nil }

        var maskKey: [UInt8] = [0, 0, 0, 0]
        if masked {
            for i in 0..<4 {
                maskKey[i] = buffer[buffer.startIndex + offset + i]
            }
            offset += 4
        }

        var payload = Data(count: payloadLen)
        if payloadLen > 0 {
            for i in 0..<payloadLen {
                let raw = buffer[buffer.startIndex + offset + i]
                payload[i] = masked ? (raw ^ maskKey[i & 3]) : raw
            }
        }
        return (WebSocketFrame(opcode: opcode, payload: payload), offset + payloadLen)
    }

    public static func encodeWebSocketTextFrame(_ text: String) -> Data {
        let payload = Data(text.utf8)
        var frame = Data([0x81]) // FIN + text opcode
        if payload.count < 126 {
            frame.append(UInt8(payload.count))
        } else if payload.count <= 0xFFFF {
            frame.append(126)
            frame.append(UInt8((payload.count >> 8) & 0xFF))
            frame.append(UInt8(payload.count & 0xFF))
        } else {
            frame.append(127)
            let len64 = UInt64(payload.count)
            for shift in stride(from: 56, through: 0, by: -8) {
                frame.append(UInt8((len64 >> shift) & 0xFF))
            }
        }
        frame.append(payload)
        return frame
    }

    private static func splitTarget(_ rawTarget: String) -> (String, [String: String]) {
        guard let qIndex = rawTarget.firstIndex(of: "?") else {
            return (rawTarget, [:])
        }
        let path = String(rawTarget[..<qIndex])
        let queryString = String(rawTarget[rawTarget.index(after: qIndex)...])
        var params: [String: String] = [:]
        for pair in queryString.split(separator: "&") {
            let kv = pair.split(separator: "=", maxSplits: 1)
            if let k = kv.first {
                let key = String(k).removingPercentEncoding ?? String(k)
                let val = kv.count > 1 ? (String(kv[1]).replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? String(kv[1])) : ""
                params[key] = val
            }
        }
        return (path, params)
    }

    private static func defaultReason(for status: Int) -> String {
        switch status {
        case 200: return "OK"
        case 204: return "No Content"
        case 400: return "Bad Request"
        case 404: return "Not Found"
        case 405: return "Method Not Allowed"
        case 409: return "Conflict"
        case 500: return "Internal Server Error"
        default: return "Status"
        }
    }

    /// Pure-Swift RFC 3174 SHA-1 used exclusively for RFC 6455 WebSocket Sec-WebSocket-Accept handshakes.
    public static func sha1(_ input: Data) -> Data {
        var bytes = [UInt8](input)
        let bitLen = UInt64(bytes.count) * 8
        bytes.append(0x80)
        while (bytes.count % 64) != 56 {
            bytes.append(0x00)
        }
        for shift in stride(from: 56, through: 0, by: -8) {
            bytes.append(UInt8((bitLen >> shift) & 0xFF))
        }

        var h0: UInt32 = 0x67452301
        var h1: UInt32 = 0xEFCDAB89
        var h2: UInt32 = 0x98BADCFE
        var h3: UInt32 = 0x10325476
        var h4: UInt32 = 0xC3D2E1F0

        @inline(__always)
        func rol(_ v: UInt32, _ bits: UInt32) -> UInt32 {
            (v << bits) | (v >> (32 - bits))
        }

        var w = [UInt32](repeating: 0, count: 80)
        for chunkStart in stride(from: 0, to: bytes.count, by: 64) {
            for i in 0..<16 {
                let idx = chunkStart + i * 4
                w[i] = (UInt32(bytes[idx]) << 24)
                    | (UInt32(bytes[idx + 1]) << 16)
                    | (UInt32(bytes[idx + 2]) << 8)
                    | UInt32(bytes[idx + 3])
            }
            for i in 16..<80 {
                w[i] = rol(w[i - 3] ^ w[i - 8] ^ w[i - 14] ^ w[i - 16], 1)
            }

            var a = h0, b = h1, c = h2, d = h3, e = h4
            for i in 0..<80 {
                let f: UInt32
                let k: UInt32
                switch i {
                case 0..<20:
                    f = (b & c) | ((~b) & d)
                    k = 0x5A827999
                case 20..<40:
                    f = b ^ c ^ d
                    k = 0x6ED9EBA1
                case 40..<60:
                    f = (b & c) | (b & d) | (c & d)
                    k = 0x8F1BBCDC
                default:
                    f = b ^ c ^ d
                    k = 0xCA62C1D6
                }
                let temp = rol(a, 5) &+ f &+ e &+ k &+ w[i]
                e = d
                d = c
                c = rol(b, 30)
                b = a
                a = temp
            }

            h0 = h0 &+ a
            h1 = h1 &+ b
            h2 = h2 &+ c
            h3 = h3 &+ d
            h4 = h4 &+ e
        }

        var out = Data(capacity: 20)
        for h in [h0, h1, h2, h3, h4] {
            out.append(UInt8((h >> 24) & 0xFF))
            out.append(UInt8((h >> 16) & 0xFF))
            out.append(UInt8((h >> 8) & 0xFF))
            out.append(UInt8(h & 0xFF))
        }
        return out
    }
}
