import Foundation
import Network
import TVBrowserCore

/// Dedicated Apple TV live log & diagnostic HTTP/SSE server (default port 8090, fallback 8091..8095).
/// Starts at launch before WebKit/UI so startup failures, JS errors, WebKit faults, AVPlayer errors,
/// stderr output, and previous-launch crash dumps can be read over Wi-Fi/LAN from any PC or phone.
final class DiagnosticLogServer: @unchecked Sendable {
    static let shared = DiagnosticLogServer()

    private let queue = DispatchQueue(label: "com.tvbrowserpro.logserver", qos: .utility)
    private let lock = NSLock()
    private var listener: NWListener?
    private var sseClients: [UUID: (connection: NWConnection, subID: UUID)] = [:]
    private(set) var activePort: UInt16 = 0
    var remotePortProvider: (@Sendable () -> UInt16)?

    private init() {}

    var serverURLString: String {
        let ip = LANAddressResolver.localIPv4Address() ?? "apple-tv.local"
        let port = activePort > 0 ? activePort : 8090
        return "http://\(ip):\(port)"
    }

    func start(preferredPort: UInt16 = 8090) {
        queue.async { [weak self] in
            self?.tryBind(port: preferredPort, maxPort: preferredPort + 5)
        }
    }

    func stop() {
        queue.async { [weak self] in
            guard let self else { return }
            self.listener?.cancel()
            self.listener = nil
            self.activePort = 0

            self.lock.lock()
            let clients = Array(self.sseClients.values)
            self.sseClients.removeAll()
            self.lock.unlock()

            for item in clients {
                TVBPLogger.shared.unsubscribe(item.subID)
                item.connection.cancel()
            }
        }
    }

    private func tryBind(port: UInt16, maxPort: UInt16) {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { return }
        do {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            let newListener = try NWListener(using: params, on: nwPort)

            newListener.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    self.activePort = port
                    TVBPLogger.shared.info("LOGPORT", "Diagnostic Log Server active at \(self.serverURLString) (endpoints: /, /stream, /logs, /logs.json, /health, /crash)")
                case .failed:
                    newListener.cancel()
                    if port < maxPort {
                        self.tryBind(port: port + 1, maxPort: maxPort)
                    } else {
                        TVBPLogger.shared.error("LOGPORT", "Failed to bind diagnostic log port in range 8090..8095")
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
        receiveHTTPRequest(on: connection, buffer: Data())
    }

    private func receiveHTTPRequest(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] data, _, isComplete, error in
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
            case .complete(let request, _):
                self.route(request: request, on: connection)
            case .invalid(let reason):
                let resp = HTTPProtocol.buildResponse(status: 400, body: Data("Bad Request: \(reason)".utf8))
                self.sendAndClose(resp, on: connection)
            case .incomplete:
                if isComplete {
                    connection.cancel()
                } else {
                    self.receiveHTTPRequest(on: connection, buffer: accumulated)
                }
            }
        }
    }

    private func route(request: HTTPRequest, on connection: NWConnection) {
        if request.method == "OPTIONS" {
            let resp = HTTPProtocol.buildResponse(status: 204, body: Data())
            sendAndClose(resp, on: connection)
            return
        }

        switch request.path {
        case "/", "/index.html":
            let html = DiagnosticLogWebConsole.htmlPage
            let resp = HTTPProtocol.buildResponse(status: 200, contentType: "text/html; charset=utf-8", body: Data(html.utf8))
            sendAndClose(resp, on: connection)

        case "/stream":
            attachSSEClient(connection)

        case "/logs":
            let entries = filteredEntries(from: request)
            let text = entries.map(\.plainLine).joined(separator: "\n") + "\n"
            let resp = HTTPProtocol.buildResponse(status: 200, contentType: "text/plain; charset=utf-8", body: Data(text.utf8))
            sendAndClose(resp, on: connection)

        case "/logs.json":
            let entries = filteredEntries(from: request)
            let data = (try? JSONEncoder().encode(entries)) ?? Data("[]".utf8)
            let resp = HTTPProtocol.buildResponse(status: 200, contentType: "application/json; charset=utf-8", body: data)
            sendAndClose(resp, on: connection)

        case "/health":
            let rPort = remotePortProvider?() ?? 0
            let snapshot = TVBPLogger.shared.collectHealthSnapshot(logPort: activePort, remotePort: rPort)
            let resp = HTTPProtocol.buildJSONResponse(status: 200, object: snapshot)
            sendAndClose(resp, on: connection)

        case "/crash":
            let body = TVBPLogger.shared.previousCrashReport ?? "No crash report recorded.\n"
            let resp = HTTPProtocol.buildResponse(status: 200, contentType: "text/plain; charset=utf-8", body: Data(body.utf8))
            sendAndClose(resp, on: connection)

        case "/clear":
            if request.method == "POST" {
                TVBPLogger.shared.buffer.clear()
                TVBPLogger.shared.info("LOGPORT", "Log buffer cleared via HTTP POST /clear")
                let resp = HTTPProtocol.buildJSONResponse(status: 200, object: ["ok": true])
                sendAndClose(resp, on: connection)
            } else {
                let resp = HTTPProtocol.buildResponse(status: 405, body: Data("Use POST /clear".utf8))
                sendAndClose(resp, on: connection)
            }

        case "/crash/clear":
            if request.method == "POST" {
                TVBPLogger.shared.clearCrashReport()
                let resp = HTTPProtocol.buildJSONResponse(status: 200, object: ["ok": true])
                sendAndClose(resp, on: connection)
            } else {
                let resp = HTTPProtocol.buildResponse(status: 405, body: Data("Use POST /crash/clear".utf8))
                sendAndClose(resp, on: connection)
            }

        default:
            let resp = HTTPProtocol.buildResponse(status: 404, body: Data("Not Found. Available: /, /stream, /logs, /logs.json, /health, /crash".utf8))
            sendAndClose(resp, on: connection)
        }
    }

    private func filteredEntries(from request: HTTPRequest) -> [LogEntry] {
        let level = request.queryItems["level"].flatMap { LogLevel(rawValue: $0.uppercased()) }
        let category = request.queryItems["category"]
        let query = request.queryItems["q"]
        let limit = request.queryItems["limit"].flatMap(Int.init)
        return TVBPLogger.shared.buffer.snapshot(minLevel: level, category: category, contains: query, limit: limit)
    }

    private func attachSSEClient(_ connection: NWConnection) {
        let clientID = UUID()
        var initialPayload = HTTPProtocol.buildSSEHandshakeHeaders()
        let recent = TVBPLogger.shared.buffer.snapshot(limit: 250)
        for entry in recent {
            initialPayload.append(LogRingBuffer.sseFrame(for: entry))
        }

        let subID = TVBPLogger.shared.subscribe { [weak self] entry in
            guard let self else { return }
            let frame = LogRingBuffer.sseFrame(for: entry)
            self.queue.async {
                connection.send(content: frame, completion: .contentProcessed { sendErr in
                    if sendErr != nil {
                        self.removeSSEClient(clientID)
                    }
                })
            }
        }

        lock.lock()
        sseClients[clientID] = (connection, subID)
        lock.unlock()

        connection.stateUpdateHandler = { [weak self] state in
            if case .failed = state {
                self?.removeSSEClient(clientID)
            } else if case .cancelled = state {
                self?.removeSSEClient(clientID)
            }
        }

        connection.send(content: initialPayload, completion: .contentProcessed { [weak self] err in
            if err != nil {
                self?.removeSSEClient(clientID)
            }
        })
    }

    private func removeSSEClient(_ clientID: UUID) {
        lock.lock()
        let removed = sseClients.removeValue(forKey: clientID)
        lock.unlock()
        if let removed {
            TVBPLogger.shared.unsubscribe(removed.subID)
            removed.connection.cancel()
        }
    }

    private func sendAndClose(_ payload: Data, on connection: NWConnection) {
        connection.send(content: payload, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }
}

private enum DiagnosticLogWebConsole {
    static let htmlPage: String = """
    <!DOCTYPE html>
    <html lang="en">
    <head>
    <meta charset="utf-8" />
    <meta name="viewport" content="width=device-width, initial-scale=1" />
    <title>TV Browser Pro — Apple TV Log Console</title>
    <style>
      :root { color-scheme: dark; --bg:#0b0f17; --panel:#131a27; --border:#253047; --text:#e2e8f0; --muted:#94a3b8; }
      * { box-sizing: border-box; }
      body { margin:0; font-family: ui-monospace, SFMono-Regular, Menlo, Consolas, monospace; background:var(--bg); color:var(--text); display:flex; flex-direction:column; height:100vh; }
      header { padding:12px 16px; background:var(--panel); border-bottom:1px solid var(--border); display:flex; flex-wrap:wrap; gap:10px; align-items:center; justify-content:space-between; }
      .title { font-weight:700; font-size:15px; display:flex; align-items:center; gap:8px; }
      .dot { width:10px; height:10px; border-radius:50%; background:#22c55e; display:inline-block; }
      .dot.off { background:#ef4444; }
      .health { font-size:12px; color:var(--muted); display:flex; gap:14px; flex-wrap:wrap; padding:8px 16px; background:#0f1522; border-bottom:1px solid var(--border); }
      .controls { display:flex; gap:8px; flex-wrap:wrap; align-items:center; }
      input, select, button { background:#0d1320; color:var(--text); border:1px solid var(--border); border-radius:6px; padding:6px 10px; font-size:12px; font-family:inherit; }
      button { cursor:pointer; }
      button:hover { background:#1e293b; }
      #log-list { flex:1; overflow-y:auto; padding:10px 16px; font-size:12.5px; line-height:1.55; }
      .row { padding:2px 0; border-bottom:1px solid rgba(255,255,255,0.03); word-break:break-word; }
      .lvl { display:inline-block; min-width:52px; font-weight:700; }
      .ERROR { color:#f87171; }
      .WARN  { color:#fbbf24; }
      .INFO  { color:#38bdf8; }
      .DEBUG { color:#94a3b8; }
      .cat { color:#a78bfa; margin-right:6px; }
      .ts { color:#64748b; margin-right:6px; }
      #crash-box { display:none; padding:12px 16px; background:#2a1215; border-bottom:1px solid #7f1d1d; white-space:pre-wrap; font-size:12px; max-height:220px; overflow:auto; }
    </style>
    </head>
    <body>
      <header>
        <div class="title"><span id="status-dot" class="dot"></span>TV Browser Pro · Apple TV Live Log Port</div>
        <div class="controls">
          <select id="level-filter">
            <option value="">All Levels</option>
            <option value="ERROR">ERROR</option>
            <option value="WARN">WARN+</option>
            <option value="INFO">INFO+</option>
            <option value="DEBUG">DEBUG</option>
          </select>
          <input id="search-box" type="search" placeholder="Filter category or text..." />
          <button id="btn-pause">Pause</button>
          <button id="btn-crash">Crash Log</button>
          <button id="btn-download">Download .log</button>
          <button id="btn-clear">Clear</button>
        </div>
      </header>
      <div class="health" id="health-bar">Loading Apple TV telemetry...</div>
      <div id="crash-box"></div>
      <div id="log-list"></div>
      <script>
        const rank = { DEBUG: 0, INFO: 1, WARN: 2, ERROR: 3 };
        const logs = [];
        let paused = false;
        const listEl = document.getElementById('log-list');
        const dotEl = document.getElementById('status-dot');
        const levelEl = document.getElementById('level-filter');
        const searchEl = document.getElementById('search-box');

        function matchesFilter(entry) {
          const lvl = levelEl.value;
          if (lvl === 'ERROR' && entry.level !== 'ERROR') return false;
          if (lvl === 'WARN' && rank[entry.level] < rank.WARN) return false;
          if (lvl === 'INFO' && rank[entry.level] < rank.INFO) return false;
          if (lvl === 'DEBUG' && entry.level !== 'DEBUG') return false;
          const q = searchEl.value.trim().toLowerCase();
          if (q && !(entry.category + ' ' + entry.message).toLowerCase().includes(q)) return false;
          return true;
        }

        function createRow(entry) {
          const div = document.createElement('div');
          div.className = 'row';
          const ts = document.createElement('span');
          ts.className = 'ts';
          ts.textContent = (entry.timestamp || '').slice(11, 23);
          const lvl = document.createElement('span');
          lvl.className = 'lvl ' + entry.level;
          lvl.textContent = entry.level;
          const cat = document.createElement('span');
          cat.className = 'cat';
          cat.textContent = '[' + entry.category + ']';
          const msg = document.createElement('span');
          msg.textContent = entry.message;
          div.append(ts, lvl, cat, msg);
          return div;
        }

        function rerender() {
          listEl.innerHTML = '';
          const frag = document.createDocumentFragment();
          for (const e of logs) {
            if (matchesFilter(e)) frag.appendChild(createRow(e));
          }
          listEl.appendChild(frag);
          if (!paused) listEl.scrollTop = listEl.scrollHeight;
        }

        function connectSSE() {
          const es = new EventSource('/stream');
          es.onopen = () => dotEl.classList.remove('off');
          es.onerror = () => dotEl.classList.add('off');
          es.addEventListener('log', (ev) => {
            try {
              const entry = JSON.parse(ev.data);
              logs.push(entry);
              if (logs.length > 2500) logs.shift();
              if (matchesFilter(entry)) {
                listEl.appendChild(createRow(entry));
                if (!paused) listEl.scrollTop = listEl.scrollHeight;
              }
            } catch (_) {}
          });
        }

        async function refreshHealth() {
          try {
            const res = await fetch('/health');
            const h = await res.json();
            document.getElementById('health-bar').textContent =
              'IP: ' + h.lanIP + ' · Log:' + h.logPort + ' · Remote:' + h.remotePort +
              ' · WebKit: ' + (h.webkitAvailable ? 'READY' : 'MISSING') +
              ' · PrivacyShim: ' + (h.privacyStanceShimInstalled ? 'ON' : 'N/A') +
              ' · RAM: ' + h.memoryMB + ' MB · Tabs: ' + (h.tabCount ?? '-') +
              ' · Active: ' + (h.activeURL || 'Home');
          } catch (_) {}
        }

        levelEl.addEventListener('change', rerender);
        searchEl.addEventListener('input', rerender);
        document.getElementById('btn-pause').addEventListener('click', (e) => {
          paused = !paused;
          e.target.textContent = paused ? 'Resume' : 'Pause';
        });
        document.getElementById('btn-clear').addEventListener('click', async () => {
          await fetch('/clear', { method: 'POST' });
          logs.length = 0;
          rerender();
        });
        document.getElementById('btn-download').addEventListener('click', () => {
          window.open('/logs', '_blank');
        });
        document.getElementById('btn-crash').addEventListener('click', async () => {
          const box = document.getElementById('crash-box');
          if (box.style.display === 'block') { box.style.display = 'none'; return; }
          const res = await fetch('/crash');
          box.textContent = await res.text();
          box.style.display = 'block';
        });

        connectSSE();
        refreshHealth();
        setInterval(refreshHealth, 3000);
      </script>
    </body>
    </html>
    """
}
