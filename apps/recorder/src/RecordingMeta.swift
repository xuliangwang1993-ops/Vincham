import Foundation

/// Sidecar metadata for one recording: transcript + bookmarks.
/// Stored next to the WAV as `Vincham_xxx.meta.json`.
struct RecordingMeta: Codable {
    var transcript: String = ""
    var marks: [Double] = []

    static func sidecarURL(for wav: URL) -> URL {
        let base = wav.deletingPathExtension().lastPathComponent
            .replacingOccurrences(of: "_clean", with: "")
        return wav.deletingLastPathComponent().appendingPathComponent(base + ".meta.json")
    }

    static func load(for wav: URL) -> RecordingMeta {
        let u = sidecarURL(for: wav)
        guard let data = try? Data(contentsOf: u),
              let m = try? JSONDecoder().decode(RecordingMeta.self, from: data) else {
            return RecordingMeta()
        }
        return m
    }

    func save(for wav: URL) {
        let u = RecordingMeta.sidecarURL(for: wav)
        guard let data = try? JSONEncoder().encode(self) else { return }
        try? data.write(to: u, options: .atomic)
    }

    static func delete(for wav: URL) {
        try? FileManager.default.removeItem(at: sidecarURL(for: wav))
    }

    var hasMarks: Bool { !marks.isEmpty }
    var hasTranscript: Bool { !transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}
