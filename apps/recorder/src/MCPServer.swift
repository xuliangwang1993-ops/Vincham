import Foundation
import AVFoundation
import Network
import Security

/// Minimal MCP (Model Context Protocol) server for Vincham.
///
/// Exposes the recorder's controls over local HTTP + JSON-RPC 2.0 so a remote
/// agent — a desktop MCP client, an LLM tool loop, or a LAN bot — can drive the
/// device: start/stop/pause recording, read level and spectrum, list and fetch
/// clips, pull transcripts, and export M4A.
///
/// Design notes:
/// - Transport is plain HTTP/1.1 on a local port, POST to `/mcp` with a JSON-RPC
///   body (MCP streamable-HTTP style, single JSON response, no SSE). A discovery
///   document is served at `/` and the tool manifest at `/tools`.
/// - Every handler touches UIKit/AVFoundation singletons, so all work is hopped
///   to the main queue and the caller blocks on a semaphore.
/// - Access is gated by a bearer token printed on screen and persisted in
///   UserDefaults; requests without it are rejected with 401.
/// - No third-party dependencies: `NWListener` from Network.framework is enough.
final class MCPServer {

    static let shared = MCPServer()

    /// Default port. 8767 avoids the common 8080/8888 range used by other
    /// dev servers on the same device.
    static let defaultPort: UInt16 = 8767

    private var listener: NWListener?
    private(set) var isRunning = false
    private(set) var port: UInt16 = MCPServer.defaultPort
    private(set) var lastError: String?
    /// Number of requests served since start, shown in the UI.
    private(set) var requestCount = 0
    /// Called on the main queue whenever state changes, so the UI can refresh.
    var onStateChange: (() -> Void)?

    private init() {}

    // MARK: - Token

    /// Bearer token required on every request. Generated once and persisted.
    var token: String {
        let key = "mcpToken"
        if let t = UserDefaults.standard.string(forKey: key), t.count >= 16 { return t }
        var bytes = [UInt8](repeating: 0, count: 16)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        let t = bytes.map { String(format: "%02x", $0) }.joined()
        UserDefaults.standard.set(t, forKey: key)
        return t
    }

    /// Rotates the token, invalidating every previously handed-out client.
    @discardableResult
    func regenerateToken() -> String {
        UserDefaults.standard.removeObject(forKey: "mcpToken")
        let t = token
        onStateChange?()
        return t
    }

    // MARK: - Lifecycle

    @discardableResult
    func start(port requested: UInt16 = MCPServer.defaultPort, completion: ((String?) -> Void)? = nil) -> String? {
        if isRunning { completion?(nil); return nil }
        guard let nwPort = NWEndpoint.Port(rawValue: requested) else {
            let e = L10n.t("端口无效")
            lastError = e
            completion?(e)
            return e
        }
        do {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            let l = try NWListener(using: params, on: nwPort)
            l.stateUpdateHandler = { [weak self] state in
                guard let self = self else { return }
                switch state {
                case .ready:
                    self.isRunning = true
                    self.port = requested
                    self.lastError = nil
                    self.onStateChange?()
                    completion?(nil)
                case .failed(let err):
                    self.isRunning = false
                    self.lastError = err.localizedDescription
                    self.listener?.cancel()
                    self.listener = nil
                    self.onStateChange?()
                    completion?(err.localizedDescription)
                default:
                    break
                }
            }
            l.newConnectionHandler = { [weak self] conn in
                self?.accept(conn)
            }
            l.start(queue: .main)
            listener = l
            return nil
        } catch {
            lastError = error.localizedDescription
            completion?(error.localizedDescription)
            return error.localizedDescription
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
        isRunning = false
        onStateChange?()
    }

    // MARK: - Connection handling

    private func accept(_ conn: NWConnection) {
        conn.start(queue: .main)
        receive(conn, buffer: Data())
    }

    /// Reads until the HTTP headers and any declared body are complete.
    private func receive(_ conn: NWConnection, buffer: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] chunk, _, isDone, error in
            guard let self = self else { return }
            var data = buffer
            if let chunk = chunk { data.append(chunk) }

            if error != nil {
                conn.cancel()
                return
            }

            if let request = MCPRequest.parse(data) {
                self.respond(conn, to: request)
                return
            }
            // Cap at 1 MB so a malformed client cannot exhaust memory.
            if data.count > 1_048_576 || isDone {
                self.send(conn, status: 400, body: self.errorBody(id: nil, code: -32700,
                                                                 message: L10n.t("请求格式错误")))
                return
            }
            self.receive(conn, buffer: data)
        }
    }

    private func send(_ conn: NWConnection, status: Int, body: String, extraHeaders: [String: String] = [:]) {
        var head = "HTTP/1.1 \(status) \(status == 200 ? "OK" : status == 401 ? "Unauthorized" : "Bad Request")\r\n"
        head += "Content-Type: application/json; charset=utf-8\r\n"
        head += "Content-Length: \(body.utf8.count)\r\n"
        head += "Access-Control-Allow-Origin: *\r\n"
        head += "Access-Control-Allow-Headers: authorization, content-type\r\n"
        head += "Access-Control-Allow-Methods: GET, POST, OPTIONS\r\n"
        head += "Connection: close\r\n"
        for (k, v) in extraHeaders { head += "\(k): \(v)\r\n" }
        head += "\r\n"
        let payload = Data((head + body).utf8)
        conn.send(content: payload, completion: .contentProcessed { _ in conn.cancel() })
    }

    private func errorBody(id: Any?, code: Int, message: String) -> String {
        let idPart = id.map { "\($0)" } ?? "null"
        return "{\"jsonrpc\":\"2.0\",\"id\":\(idPart),\"error\":{\"code\":\(code),\"message\":\"\(MCPRequest.escape(message))\"}}"
    }

    // MARK: - Routing

    private func respond(_ conn: NWConnection, to req: MCPRequest) {
        requestCount += 1

        if req.method == "OPTIONS" {
            send(conn, status: 200, body: "{}")
            return
        }

        // Discovery endpoints stay unauthenticated so a client can find the
        // server and learn that it needs a token.
        if req.method == "GET" && (req.path == "/" || req.path == "/health") {
            let body = """
            {"name":"vincham-recorder","protocol":"mcp","version":"1.0",
             "transport":"http-jsonrpc","endpoint":"/mcp",
             "auth":"bearer","toolCount":\(MCPToolCatalog.tools.count),
             "running":\(isRunning)}
            """
            send(conn, status: 200, body: body)
            return
        }
        if req.method == "GET" && req.path == "/tools" {
            send(conn, status: 200, body: MCPToolCatalog.manifestJSON())
            return
        }

        guard req.path == "/mcp" || req.path == "/" else {
            send(conn, status: 400, body: errorBody(id: nil, code: -32601, message: L10n.t("未知路径")))
            return
        }

        // Everything past here needs the token.
        let supplied = req.bearer ?? req.header("x-mcp-token")
        guard let given = supplied, given == token else {
            send(conn, status: 401, body: errorBody(id: nil, code: -32001, message: L10n.t("令牌无效")))
            return
        }

        guard let body = req.body, !body.isEmpty else {
            send(conn, status: 400, body: errorBody(id: nil, code: -32700, message: L10n.t("缺少 JSON-RPC 请求体")))
            return
        }

        guard let rpc = MCPRequest.parseJSON(body) else {
            send(conn, status: 400, body: errorBody(id: nil, code: -32700, message: L10n.t("JSON 解析失败")))
            return
        }

        let idValue = rpc["id"] ?? 0
        let method = rpc["method"] as? String ?? ""
        let params = rpc["params"] as? [String: Any] ?? [:]

        switch method {
        case "initialize":
            send(conn, status: 200, body: MCPToolCatalog.initializeResponse(id: idValue))
        case "tools/list":
            send(conn, status: 200, body: MCPToolCatalog.listResponse(id: idValue))
        case "tools/call":
            let name = params["name"] as? String ?? ""
            let args = params["arguments"] as? [String: Any] ?? [:]
            callTool(name: name, args: args) { result in
                self.send(conn, status: 200, body: MCPToolCatalog.callResponse(id: idValue, result: result))
            }
        case "ping":
            send(conn, status: 200, body: "{\"jsonrpc\":\"2.0\",\"id\":\(idValue),\"result\":{}}")
        default:
            send(conn, status: 200, body: errorBody(id: idValue, code: -32601,
                                                    message: MCPRequest.escape(L10n.f("未知方法：%@", method))))
        }
    }

    // MARK: - Tool dispatch

    /// Runs one tool on the main queue and hands back a `[String: Any]` result.
    private func callTool(name: String, args: [String: Any], done: @escaping ([String: Any]) -> Void) {
        DispatchQueue.main.async {
            let engine = RecorderEngine.shared
            switch name {

            case "recorder_status":
                done(MCPToolCatalog.ok([
                    "recording": engine.isRecording,
                    "paused": engine.isPaused,
                    "elapsed": engine.isRecording ? Date().timeIntervalSince(engine.startedAt ?? Date()) : 0,
                    "mode": engine.mode.rawValue,
                    "input": engine.currentInputName(),
                    "output": engine.currentOutputName(),
                    "marks": engine.currentMarks.count,
                    "micPermission": engine.micPermission == .granted,
                    "serverPort": Int(self.port),
                ]))

            case "recorder_start":
                if let m = args["mode"] as? String,
                   let parsed = RecorderEngine.Mode(rawValue: m) {
                    engine.mode = parsed
                    Prefs.mode = parsed
                }
                if let g = args["gainDb"] as? Double { engine.gainDb = g; Prefs.gainDb = g }
                if let s = args["voiceSensitivity"] as? Double {
                    engine.voiceSensitivity = s; Prefs.voiceSensitivity = s
                }
                if let v = args["voiceActivated"] as? Bool {
                    engine.voiceActivated = v; Prefs.voiceActivated = v
                }
                if let t = args["liveTranscribe"] as? Bool {
                    engine.liveTranscribe = t; Prefs.liveTranscribe = t
                }
                engine.start { err in
                    if let err = err {
                        done(MCPToolCatalog.err(err))
                    } else {
                        NotificationCenter.default.post(name: .engineStateChanged, object: nil)
                        done(MCPToolCatalog.ok(["recording": true, "mode": engine.mode.rawValue]))
                    }
                }

            case "recorder_stop":
                if let url = engine.stop() {
                    let name = url.lastPathComponent
                    NotificationCenter.default.post(name: .engineStateChanged, object: nil)
                    done(MCPToolCatalog.ok([
                        "recording": false,
                        "file": name,
                        "sizeBytes": (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0,
                    ]))
                } else {
                    done(MCPToolCatalog.ok(["recording": false, "file": NSNull()]))
                }

            case "recorder_pause":
                let ok = engine.pause()
                NotificationCenter.default.post(name: .engineStateChanged, object: nil)
                done(MCPToolCatalog.ok(["paused": ok && engine.isPaused]))

            case "recorder_resume":
                let ok = engine.resume()
                NotificationCenter.default.post(name: .engineStateChanged, object: nil)
                done(MCPToolCatalog.ok(["paused": engine.isPaused, "resumed": ok]))

            case "recorder_mark":
                let t = engine.addMark()
                done(MCPToolCatalog.ok(["markedAt": t, "marks": engine.currentMarks.count]))

            case "recorder_level":
                // Peak/RMS over a short window, plus the current 16 spectrum bands.
                let bands = engine.currentBands()
                done(MCPToolCatalog.ok([
                    "peakDb": engine.lastPeakDb,
                    "level": engine.lastLevel,
                    "bands": bands,
                ]))

            case "recorder_list":
                let limit = (args["limit"] as? Int) ?? 50
                let items = engine.listRecordings().prefix(max(1, min(limit, 500))).map { item -> [String: Any] in
                    let meta = RecordingMeta.load(for: item.url)
                    return [
                        "file": item.name,
                        "created": ISO8601DateFormatter().string(from: item.created),
                        "sizeBytes": item.size,
                        "enhanced": item.isClean,
                        "hasTranscript": meta.hasTranscript,
                        "marks": meta.marks,
                    ]
                }
                done(MCPToolCatalog.ok(["count": items.count, "clips": Array(items)]))

            case "recorder_transcript":
                guard let file = args["file"] as? String else {
                    done(MCPToolCatalog.err(L10n.t("缺少 file 参数"))); return
                }
                guard let url = self.resolveClip(file) else {
                    done(MCPToolCatalog.err(L10n.f("找不到录音：%@", file))); return
                }
                let meta = RecordingMeta.load(for: url)
                done(MCPToolCatalog.ok([
                    "file": file,
                    "transcript": meta.transcript,
                    "marks": meta.marks,
                ]))

            case "recorder_enhance":
                guard let file = args["file"] as? String, let url = self.resolveClip(file) else {
                    done(MCPToolCatalog.err(L10n.t("缺少 file 参数或找不到录音"))); return
                }
                let nr = (args["noiseReductionDb"] as? Double) ?? Prefs.nrDb
                let tg = (args["targetLevelDb"] as? Double) ?? Prefs.targetDb
                engine.enhance(url: url, noiseReductionDb: nr, targetLevelDb: tg) { out in
                    if let out = out {
                        done(MCPToolCatalog.ok([
                            "enhanced": (out as NSString).lastPathComponent,
                        ]))
                    } else {
                        done(MCPToolCatalog.err(L10n.t("增强失败")))
                    }
                }

            case "recorder_export":
                guard let file = args["file"] as? String, let url = self.resolveClip(file) else {
                    done(MCPToolCatalog.err(L10n.t("缺少 file 参数或找不到录音"))); return
                }
                engine.exportM4A(url) { out, err in
                    if let out = out {
                        done(MCPToolCatalog.ok(["file": out.lastPathComponent]))
                    } else {
                        done(MCPToolCatalog.err(err ?? L10n.t("导出失败")))
                    }
                }

            case "recorder_chunk":
                guard Prefs.allowRemoteAudio else {
                    done(MCPToolCatalog.err(L10n.t("远程取音频已关闭。请在 Vincham 的设置 → 远程控制里打开。")))
                    return
                }
                let secs = (args["seconds"] as? Double) ?? 10
                if let chunk = engine.recentAudioChunk(seconds: secs) {
                    done(MCPToolCatalog.ok([
                        "seconds": chunk.seconds,
                        "sampleRate": 16000,
                        "format": "wav16",
                        "available": engine.chunkSecondsAvailable,
                        "audioBase64": chunk.data.base64EncodedString(),
                    ]))
                } else {
                    done(MCPToolCatalog.err(L10n.t("还没有可用的音频。先开始录音。")))
                }

            case "server_diagnostics":
                let s = AVAudioSession.sharedInstance()
                done(MCPToolCatalog.ok([
                    "keepAliveActive": BackgroundKeeper.shared.isActive,
                    "keepAliveError": BackgroundKeeper.shared.lastError ?? NSNull(),
                    "sessionConfigured": BackgroundKeeper.shared.sessionConfigured,
                    "category": s.category.rawValue,
                    "mode": s.mode.rawValue,
                    "otherAudioPlaying": s.isOtherAudioPlaying,
                    "isRunning": self.isRunning,
                    "requestCount": self.requestCount,
                ]))

            case "recorder_delete":
                guard let file = args["file"] as? String, let url = self.resolveClip(file) else {
                    done(MCPToolCatalog.err(L10n.t("缺少 file 参数或找不到录音"))); return
                }
                engine.delete(url: url)
                done(MCPToolCatalog.ok(["deleted": file]))

            case "recorder_play":
                guard let file = args["file"] as? String, let url = self.resolveClip(file) else {
                    done(MCPToolCatalog.err(L10n.t("缺少 file 参数或找不到录音"))); return
                }
                if let err = engine.play(url: url) {
                    done(MCPToolCatalog.err(err))
                } else {
                    done(MCPToolCatalog.ok(["playing": file]))
                }

            case "recorder_stop_playback":
                engine.stopPlayback()
                done(MCPToolCatalog.ok(["playing": NSNull()]))

            default:
                done(MCPToolCatalog.err(L10n.f("未知工具：%@", name)))
            }
        }
    }

    /// Maps a bare filename to a clip inside the app's Documents directory,
    /// refusing anything that escapes it.
    private func resolveClip(_ file: String) -> URL? {
        let safe = (file as NSString).lastPathComponent
        guard !safe.isEmpty, safe != ".", safe != ".." else { return nil }
        let url = RecorderEngine.documentsURL.appendingPathComponent(safe)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }
}
