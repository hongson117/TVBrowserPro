import CoreGraphics
import Foundation
import Network
import TVBrowserCore

@MainActor
protocol iPhoneRemoteDelegate: AnyObject {
    func remoteStateSnapshot() -> [String: Any]
    func remoteNavigate(input: String, newTab: Bool)
    func remoteSubmitInput(text: String, fieldID: String?, submit: Bool)
    func remotePerformAction(_ action: String, payload: [String: Any])
    func remoteTrackpadMove(dx: Double, dy: Double)
    func remoteTrackpadScroll(dx: Double, dy: Double)
    func remoteTrackpadClick()
    func remoteTrackpadDoubleClick()
}

/// Embedded LAN HTTP + WebSocket server for the iPhone Companion web remote (default port 8080, fallback 8081..8085).
/// Zero app installation required on iPhone: open http://<apple-tv-ip>:8080 or scan the QR code on TV.
final class iPhoneRemoteServer: @unchecked Sendable {
    static let shared = iPhoneRemoteServer()

    weak var delegate: iPhoneRemoteDelegate?

    private let queue = DispatchQueue(label: "com.tvbrowserpro.remoteserver", qos: .userInteractive)
    private var listener: NWListener?
    private(set) var activePort: UInt16 = 0

    private init() {}

    var serverURLString: String {
        let ip = LANAddressResolver.localIPv4Address() ?? "apple-tv.local"
        let port = activePort > 0 ? activePort : 8080
        return "http://\(ip):\(port)"
    }

    func start(preferredPort: UInt16 = 8080) {
        queue.async { [weak self] in
            self?.tryBind(port: preferredPort, maxPort: preferredPort + 5)
        }
    }

    func stop() {
        queue.async { [weak self] in
            self?.listener?.cancel()
            self?.listener = nil
            self?.activePort = 0
        }
    }

    private func tryBind(port: UInt16, maxPort: UInt16) {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { return }
        do {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            let newListener = try NWListener(using: params, on: nwPort)
            newListener.service = NWListener.Service(name: "TV Browser Pro Remote", type: "_http._tcp")

            newListener.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    self.activePort = port
                    TVBPLogger.shared.info("REMOTE", "iPhone Companion Remote active at \(self.serverURLString)")
                case .failed:
                    newListener.cancel()
                    if port < maxPort {
                        self.tryBind(port: port + 1, maxPort: maxPort)
                    } else {
                        TVBPLogger.shared.error("REMOTE", "Failed to bind iPhone Remote port in range 8080..8085")
                    }
                default:
                    break
                }
            }

            newListener.newConnectionHandler = { [weak self] conn in
                self?.acceptConnection(conn)
            }

            self.listener = newListener
            newListener.start(queue: queue)
        } catch {
            if port < maxPort {
                tryBind(port: port + 1, maxPort: maxPort)
            }
        }
    }

    private func acceptConnection(_ connection: NWConnection) {
        connection.start(queue: queue)
        receiveHTTP(on: connection, buffer: Data())
    }

    private func receiveHTTP(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 32768) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if error != nil {
                connection.cancel()
                return
            }

            var accumulated = buffer
            if let data, !data.isEmpty {
                accumulated.append(data)
            }

            switch HTTPProtocol.parseRequest(from: accumulated) {
            case .complete(let request, let consumed):
                if request.isWebSocketUpgrade && request.path == "/ws/trackpad" {
                    let leftover = consumed < accumulated.count ? Data(accumulated[consumed...]) : Data()
                    self.upgradeToWebSocket(request: request, leftover: leftover, on: connection)
                } else {
                    self.handleHTTPRequest(request, on: connection)
                }
            case .invalid(let reason):
                let resp = HTTPProtocol.buildResponse(status: 400, body: Data("Bad Request: \(reason)".utf8))
                self.sendAndClose(resp, on: connection)
            case .incomplete:
                if isComplete {
                    connection.cancel()
                } else {
                    self.receiveHTTP(on: connection, buffer: accumulated)
                }
            }
        }
    }

    private func upgradeToWebSocket(request: HTTPRequest, leftover: Data, on connection: NWConnection) {
        guard let key = request.header("sec-websocket-key") else {
            connection.cancel()
            return
        }
        let handshake = HTTPProtocol.buildWebSocketHandshake(clientKey: key)
        connection.send(content: handshake, completion: .contentProcessed { [weak self] err in
            guard let self, err == nil else {
                connection.cancel()
                return
            }
            self.receiveWebSocket(on: connection, buffer: leftover)
        })
    }

    private func receiveWebSocket(on connection: NWConnection, buffer: Data) {
        var working = buffer
        while let parsed = HTTPProtocol.parseWebSocketFrame(from: working) {
            working.removeFirst(parsed.consumedBytes)
            let frame = parsed.frame
            switch frame.opcode {
            case 0x01: // text
                if let text = String(data: frame.payload, encoding: .utf8) {
                    handleTrackpadMessage(text)
                }
            case 0x08: // close
                connection.cancel()
                return
            case 0x09: // ping -> pong
                var pong = Data([0x8A, UInt8(min(frame.payload.count, 125))])
                pong.append(frame.payload.prefix(125))
                connection.send(content: pong, completion: .contentProcessed { _ in })
            default:
                break
            }
        }

        connection.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if error != nil || isComplete {
                connection.cancel()
                return
            }
            if let data, !data.isEmpty {
                working.append(data)
            }
            self.receiveWebSocket(on: connection, buffer: working)
        }
    }

    private func handleTrackpadMessage(_ jsonText: String) {
        guard let data = jsonText.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = dict["type"] as? String else {
            return
        }

        Task { @MainActor [weak self] in
            guard let delegate = self?.delegate else { return }
            switch type {
            case "move":
                let dx = (dict["dx"] as? Double) ?? 0
                let dy = (dict["dy"] as? Double) ?? 0
                delegate.remoteTrackpadMove(dx: dx, dy: dy)
            case "scroll":
                let dx = (dict["dx"] as? Double) ?? 0
                let dy = (dict["dy"] as? Double) ?? 0
                delegate.remoteTrackpadScroll(dx: dx, dy: dy)
            case "click":
                delegate.remoteTrackpadClick()
            case "dblclick":
                delegate.remoteTrackpadDoubleClick()
            default:
                break
            }
        }
    }

    private func handleHTTPRequest(_ request: HTTPRequest, on connection: NWConnection) {
        if request.method == "OPTIONS" {
            sendAndClose(HTTPProtocol.buildResponse(status: 204, body: Data()), on: connection)
            return
        }

        switch (request.method, request.path) {
        case ("GET", "/"), ("GET", "/index.html"):
            let logPort = DiagnosticLogServer.shared.activePort > 0 ? DiagnosticLogServer.shared.activePort : 8090
            let html = iPhoneRemoteWebUI.renderHTML(logPort: logPort)
            let resp = HTTPProtocol.buildResponse(status: 200, contentType: "text/html; charset=utf-8", body: Data(html.utf8))
            sendAndClose(resp, on: connection)

        case ("GET", "/api/state"):
            Task { @MainActor [weak self] in
                let snapshot = self?.delegate?.remoteStateSnapshot() ?? [:]
                let resp = HTTPProtocol.buildJSONResponse(status: 200, object: snapshot)
                self?.queue.async {
                    self?.sendAndClose(resp, on: connection)
                }
            }

        case ("POST", "/api/navigate"):
            let json = parseJSONBody(request.body)
            let input = (json["input"] as? String) ?? (json["url"] as? String) ?? ""
            let newTab = (json["newTab"] as? Bool) ?? false
            guard !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                sendAndClose(HTTPProtocol.buildJSONResponse(status: 400, object: ["ok": false, "error": "Missing input"]), on: connection)
                return
            }
            Task { @MainActor [weak self] in
                self?.delegate?.remoteNavigate(input: input, newTab: newTab)
                let resp = HTTPProtocol.buildJSONResponse(status: 200, object: ["ok": true])
                self?.queue.async {
                    self?.sendAndClose(resp, on: connection)
                }
            }

        case ("POST", "/api/input"):
            let json = parseJSONBody(request.body)
            let text = (json["text"] as? String) ?? ""
            let fieldID = json["fieldID"] as? String
            let submit = (json["submit"] as? Bool) ?? false
            Task { @MainActor [weak self] in
                self?.delegate?.remoteSubmitInput(text: text, fieldID: fieldID, submit: submit)
                let resp = HTTPProtocol.buildJSONResponse(status: 200, object: ["ok": true])
                self?.queue.async {
                    self?.sendAndClose(resp, on: connection)
                }
            }

        case ("POST", "/api/action"):
            let json = parseJSONBody(request.body)
            let action = (json["action"] as? String) ?? ""
            guard !action.isEmpty else {
                sendAndClose(HTTPProtocol.buildJSONResponse(status: 400, object: ["ok": false, "error": "Missing action"]), on: connection)
                return
            }
            Task { @MainActor [weak self] in
                self?.delegate?.remotePerformAction(action, payload: json)
                let resp = HTTPProtocol.buildJSONResponse(status: 200, object: ["ok": true])
                self?.queue.async {
                    self?.sendAndClose(resp, on: connection)
                }
            }

        case ("POST", "/api/trackpad"):
            if let text = String(data: request.body, encoding: .utf8) {
                handleTrackpadMessage(text)
            }
            sendAndClose(HTTPProtocol.buildJSONResponse(status: 200, object: ["ok": true]), on: connection)

        default:
            sendAndClose(HTTPProtocol.buildResponse(status: 404, body: Data("Not Found".utf8)), on: connection)
        }
    }

    private func parseJSONBody(_ data: Data) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }

    private func sendAndClose(_ payload: Data, on connection: NWConnection) {
        connection.send(content: payload, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }
}
