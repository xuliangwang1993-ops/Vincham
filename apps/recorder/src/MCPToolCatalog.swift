import Foundation

/// Tool definitions exposed over MCP, plus the JSON-RPC envelopes around them.
///
/// Descriptions are written for a model to read: they state what the tool does,
/// when to use it, and what it returns, so an agent can chain them without a
/// human translating the documentation.
enum MCPToolCatalog {

    struct Tool {
        let name: String
        let description: String
        let schema: [String: Any]
    }

    static let tools: [Tool] = [
        Tool(
            name: "recorder_status",
            description: "Current recorder state: whether recording or paused, elapsed seconds, mode, active input/output devices, mark count and microphone permission. Call this first to learn the device state before issuing other commands.",
            schema: [
                "type": "object",
                "properties": [:],
                "additionalProperties": false,
            ]
        ),
        Tool(
            name: "recorder_start",
            description: "Start recording. All arguments are optional overrides: omit them to use the settings currently shown in the app. Returns the mode actually used. iOS only allows starting a recording while the app is in the foreground: if it fails with that reason, ask the user to open Vincham on the phone. Once recording has started it keeps running in the background.",
            schema: [
                "type": "object",
                "properties": [
                    "mode": [
                        "type": "string",
                        "enum": ["monitor", "record_only"],
                        "description": "monitor plays the microphone live through the speaker or headphones while recording; record_only is the most sensitive and is best for placing the phone away from the speaker."
                    ],
                    "gainDb": ["type": "number", "minimum": 0, "maximum": 42,
                               "description": "Pre-amplifier gain in dB. Raise it to capture a distant or quiet speaker."],
                    "voiceSensitivity": ["type": "number", "minimum": 0, "maximum": 2,
                                         "description": "Extra voice-band emphasis, 0 to 2. Higher makes speech stand out of the noise floor."],
                    "voiceActivated": ["type": "boolean",
                                       "description": "When true, audio is written only while speech is detected, so silent stretches are skipped."],
                    "liveTranscribe": ["type": "boolean",
                                       "description": "When true, an on-device transcript is produced while recording. Requires speech recognition permission."],
                ],
                "additionalProperties": false,
            ]
        ),
        Tool(
            name: "recorder_stop",
            description: "Stop recording and close the file. Returns the file name and its size on disk. An enhanced copy may be generated afterwards; use recorder_list to check.",
            schema: ["type": "object", "properties": [:], "additionalProperties": false]
        ),
        Tool(
            name: "recorder_pause",
            description: "Pause an in-progress recording. The microphone stays open so resuming is seamless, but nothing is written while paused.",
            schema: ["type": "object", "properties": [:], "additionalProperties": false]
        ),
        Tool(
            name: "recorder_resume",
            description: "Resume a paused recording without restarting the audio session, so no audio is clipped at the seam.",
            schema: ["type": "object", "properties": [:], "additionalProperties": false]
        ),
        Tool(
            name: "recorder_mark",
            description: "Drop a bookmark at the current position of the active recording. Use it to flag a moment worth returning to, then read the marks back with recorder_transcript or recorder_list.",
            schema: ["type": "object", "properties": [:], "additionalProperties": false]
        ),
        Tool(
            name: "recorder_level",
            description: "Live input level and 16-band spectrum of the signal as it is being recorded. Use it to check whether the source is audible before starting, or to verify the level is not clipping. Bands are ordered low to high frequency, 0 to 1.",
            schema: ["type": "object", "properties": [:], "additionalProperties": false]
        ),
        Tool(
            name: "recorder_list",
            description: "List recorded clips, newest first. Each entry gives the file name to pass to the other tools, its timestamp, size, whether it is an enhanced copy, and whether a transcript exists.",
            schema: [
                "type": "object",
                "properties": [
                    "limit": ["type": "integer", "minimum": 1, "maximum": 500,
                              "description": "Maximum number of clips to return. Defaults to 50."],
                ],
                "additionalProperties": false,
            ]
        ),
        Tool(
            name: "recorder_transcript",
            description: "Return the saved transcript and bookmark times for one clip. The transcript only exists if recording was started with liveTranscribe enabled.",
            schema: [
                "type": "object",
                "properties": [
                    "file": ["type": "string", "description": "Clip file name from recorder_list."],
                ],
                "required": ["file"],
                "additionalProperties": false,
            ]
        ),
        Tool(
            name: "recorder_enhance",
            description: "Run offline denoise and level-lift on a clip, producing a separate enhanced file and leaving the original untouched. This takes a few seconds per minute of audio. Returns the enhanced file name.",
            schema: [
                "type": "object",
                "properties": [
                    "file": ["type": "string", "description": "Clip file name from recorder_list."],
                    "noiseReductionDb": ["type": "number", "minimum": 0, "maximum": 36,
                                         "description": "Noise reduction depth in dB. 12 to 20 suits speech in steady noise."],
                    "targetLevelDb": ["type": "number", "minimum": -24, "maximum": -8,
                                      "description": "Speech level to lift towards, in dBFS. -16 is a good default."],
                ],
                "required": ["file"],
                "additionalProperties": false,
            ]
        ),
        Tool(
            name: "recorder_export",
            description: "Export a clip as a compressed M4A (AAC 96 kbps), roughly a tenth of the WAV size, for sending over a network.",
            schema: [
                "type": "object",
                "properties": [
                    "file": ["type": "string", "description": "Clip file name from recorder_list."],
                ],
                "required": ["file"],
                "additionalProperties": false,
            ]
        ),
        Tool(
            name: "recorder_play",
            description: "Play a clip through the device speaker or headphones. Use it for remote auditioning of a recording.",
            schema: [
                "type": "object",
                "properties": [
                    "file": ["type": "string", "description": "Clip file name from recorder_list."],
                ],
                "required": ["file"],
                "additionalProperties": false,
            ]
        ),
        Tool(
            name: "recorder_stop_playback",
            description: "Stop whatever clip is currently playing.",
            schema: ["type": "object", "properties": [:], "additionalProperties": false]
        ),
        Tool(
            name: "recorder_chunk",
            description: "Return the most recent few seconds of audio as a base64 16 kHz mono WAV inside the MCP response, so an audio-capable model can listen to what is happening right now. Works during a recording and also while idle (the last captured audio is kept for 20 seconds after stopping). Poll this every 10-15 seconds for near-live listening; there is no server push. Audio leaves the device when the client reads it, so only call this when the user has agreed to that.",
            schema: [
                "type": "object",
                "properties": [
                    "seconds": ["type": "number", "minimum": 1, "maximum": 20,
                                "description": "How many seconds of the most recent audio to return. Defaults to 10."],
                ],
                "additionalProperties": false,
            ]
        ),
        Tool(
            name: "server_diagnostics",
            description: "Internal state of the MCP server and the audio session: whether the keep-alive is holding the session, whether the audio category has been configured, and the current category. Use this when playback or recording fails with an OSStatus error.",
            schema: ["type": "object", "properties": [:], "additionalProperties": false]
        ),
        Tool(
            name: "recorder_delete",
            description: "Delete a clip and its enhanced copy from the device. This cannot be undone, so confirm the file name first.",
            schema: [
                "type": "object",
                "properties": [
                    "file": ["type": "string", "description": "Clip file name from recorder_list."],
                ],
                "required": ["file"],
                "additionalProperties": false,
            ]
        ),
    ]

    // MARK: - JSON builders

    static func escape(_ s: String) -> String { MCPRequest.escape(s) }

    static func ok(_ value: [String: Any]) -> [String: Any] {
        [
            "content": [
                ["type": "text", "text": jsonString(value)]
            ],
            "isError": false,
        ]
    }

    static func err(_ message: String) -> [String: Any] {
        [
            "content": [
                ["type": "text", "text": message]
            ],
            "isError": true,
        ]
    }

    private static func jsonString(_ obj: Any) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]),
              let s = String(data: data, encoding: .utf8) else { return "{}" }
        return s
    }

    static func manifestJSON() -> String {
        let arr = tools.map { t -> [String: Any] in
            ["name": t.name, "description": t.description, "inputSchema": t.schema]
        }
        return "{\"tools\":\(jsonString(arr))}"
    }

    static func initializeResponse(id: Any) -> String {
        let serverInfo: [String: Any] = [
            "name": "vincham-recorder",
            "version": "1.0.0",
        ]
        let result: [String: Any] = [
            "protocolVersion": "2024-11-05",
            "capabilities": ["tools": ["listChanged": false]],
            "serverInfo": serverInfo,
            "instructions": "Controls a physical iPhone recorder. Start with recorder_status, then recorder_start. Set liveTranscribe true to get a transcript, and read it back with recorder_transcript after recorder_stop.",
        ]
        return "{\"jsonrpc\":\"2.0\",\"id\":\(id),\"result\":\(jsonString(result))}"
    }

    static func listResponse(id: Any) -> String {
        let arr = tools.map { t -> [String: Any] in
            ["name": t.name, "description": t.description, "inputSchema": t.schema]
        }
        return "{\"jsonrpc\":\"2.0\",\"id\":\(id),\"result\":{\"tools\":\(jsonString(arr))}}"
    }

    static func callResponse(id: Any, result: [String: Any]) -> String {
        "{\"jsonrpc\":\"2.0\",\"id\":\(id),\"result\":\(jsonString(result))}"
    }
}
