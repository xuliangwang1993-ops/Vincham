import Foundation

enum Prefs {
    private static let d = UserDefaults.standard

    static var mode: RecorderEngine.Mode {
        get { RecorderEngine.Mode(rawValue: d.string(forKey: "mode") ?? "monitor") ?? .monitor }
        set { d.set(newValue.rawValue, forKey: "mode") }
    }
    static var gainDb: Double {
        get { d.object(forKey: "gainDb") as? Double ?? 18.0 }
        set { d.set(newValue, forKey: "gainDb") }
    }
    static var gateDb: Double {
        get { d.object(forKey: "gateDb") as? Double ?? -62.0 }
        set { d.set(newValue, forKey: "gateDb") }
    }
    static var nrDb: Double {
        get { d.object(forKey: "nrDb") as? Double ?? 18.0 }
        set { d.set(newValue, forKey: "nrDb") }
    }
    static var targetDb: Double {
        get { d.object(forKey: "targetDb") as? Double ?? -16.0 }
        set { d.set(newValue, forKey: "targetDb") }
    }
    static var autoEnhance: Bool {
        get { d.object(forKey: "autoEnhance") as? Bool ?? true }
        set { d.set(newValue, forKey: "autoEnhance") }
    }
    static var voiceSensitivity: Double {
        get { d.object(forKey: "voiceSensitivity") as? Double ?? 1.0 }
        set { d.set(newValue, forKey: "voiceSensitivity") }
    }
    static var voiceActivated: Bool {
        get { d.object(forKey: "voiceActivated") as? Bool ?? false }
        set { d.set(newValue, forKey: "voiceActivated") }
    }
    static var liveTranscribe: Bool {
        get { d.object(forKey: "liveTranscribe") as? Bool ?? false }
        set { d.set(newValue, forKey: "liveTranscribe") }
    }
    static var playSpeed: Double {
        get { d.object(forKey: "playSpeed") as? Double ?? 1.0 }
        set { d.set(newValue, forKey: "playSpeed") }
    }
    /// Start the MCP server as soon as the app launches.
    static var mcpAutoStart: Bool {
        get { d.object(forKey: "mcpAutoStart") as? Bool ?? false }
        set { d.set(newValue, forKey: "mcpAutoStart") }
    }
    /// Hold the process open in the background so remote control keeps working.
    static var keepAlive: Bool {
        get { d.object(forKey: "keepAlive") as? Bool ?? false }
        set { d.set(newValue, forKey: "keepAlive") }
    }
    /// Allow the MCP endpoint to return captured audio. Off by default: the app
    /// otherwise never lets recordings leave the device, and this is the one
    /// path where they can.
    static var allowRemoteAudio: Bool {
        get { d.object(forKey: "allowRemoteAudio") as? Bool ?? false }
        set { d.set(newValue, forKey: "allowRemoteAudio") }
    }
    static var autoExternalMic: Bool {
        get { d.object(forKey: "autoExternalMic") as? Bool ?? true }
        set { d.set(newValue, forKey: "autoExternalMic") }
    }
    static var preferredInputUID: String? {
        get { d.string(forKey: "preferredInputUID") }
        set { d.set(newValue, forKey: "preferredInputUID") }
    }

    static func applyToEngine() {
        let e = RecorderEngine.shared
        e.mode = mode
        e.gainDb = gainDb
        e.gateDb = gateDb
        e.autoExternalMic = autoExternalMic
        e.voiceSensitivity = voiceSensitivity
        e.voiceActivated = voiceActivated
        e.liveTranscribe = liveTranscribe
        e.preferredInputUID = preferredInputUID
    }
}
