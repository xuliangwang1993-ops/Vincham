import AVFoundation
import Foundation

/// Rolling window of recent capture audio, so a remote model can pull the last
/// few seconds without waiting for a file to be closed.
///
/// Why a buffer rather than reading the WAV: the recorder is actively writing
/// that file, and reading a file another handle is appending to is undefined at
/// the tail. Keeping the samples in memory sidesteps it entirely and lets a
/// chunk be served mid-recording.
///
/// Memory is bounded: at 48 kHz mono float32 the whole 20 s window is under
/// 4 MB, and it is dropped the moment recording stops.
final class AudioChunkBuffer {

    /// Seconds of history to retain. 20 s covers a 15 s request plus slack for
    /// a client that polls slightly late.
    static let capacitySeconds: Double = 20

    private var samples: [Float] = []
    private var sampleRate: Double = 48000
    private let lock = NSLock()

    /// Resets the buffer for a new recording at the given rate.
    func begin(sampleRate: Double) {
        lock.lock()
        self.sampleRate = sampleRate > 0 ? sampleRate : 48000
        samples.removeAll(keepingCapacity: true)
        samples.reserveCapacity(Int(self.sampleRate * AudioChunkBuffer.capacitySeconds))
        lock.unlock()
    }

    func clear() {
        lock.lock()
        samples.removeAll(keepingCapacity: false)
        lock.unlock()
    }

    /// Appends freshly captured mono samples, trimming the oldest audio once the
    /// window is full.
    func append(_ mono: UnsafeBufferPointer<Float>) {
        lock.lock()
        samples.append(contentsOf: mono)
        let limit = Int(sampleRate * AudioChunkBuffer.capacitySeconds)
        if samples.count > limit {
            samples.removeFirst(samples.count - limit)
        }
        lock.unlock()
    }

    var secondsAvailable: Double {
        lock.lock()
        defer { lock.unlock() }
        return sampleRate > 0 ? Double(samples.count) / sampleRate : 0
    }

    /// Copies the most recent `seconds` of audio, resampled to `targetRate` and
    /// converted to 16-bit PCM. Returns nil when nothing has been captured yet.
    func snapshot(seconds: Double, targetRate: Double = 16000) -> (data: Data, seconds: Double)? {
        lock.lock()
        let rate = sampleRate
        let wanted = Int(max(0, min(seconds, AudioChunkBuffer.capacitySeconds)) * rate)
        let start = max(0, samples.count - wanted)
        let slice = Array(samples[start...])
        lock.unlock()

        guard !slice.isEmpty, rate > 0, targetRate > 0 else { return nil }

        let resampled = AudioChunkBuffer.resample(slice, from: rate, to: targetRate)
        guard !resampled.isEmpty else { return nil }
        let pcm = AudioChunkBuffer.wav16(resampled, sampleRate: targetRate)
        let duration = Double(resampled.count) / targetRate
        return (pcm, duration)
    }

    // MARK: - Conversion

    /// Linear-interpolation resampler. Speech models do not need better than
    /// this, and it keeps the MCP path free of an AVAudioConverter setup that
    /// can fail in ways that are hard to report over JSON-RPC.
    private static func resample(_ input: [Float], from: Double, to: Double) -> [Float] {
        if abs(from - to) < 1 {
            return input
        }
        let ratio = to / from
        let outCount = Int(Double(input.count) * ratio)
        guard outCount > 1 else { return [] }
        var out = [Float](repeating: 0, count: outCount)
        let step = from / to
        for i in 0..<outCount {
            let pos = Double(i) * step
            let i0 = Int(pos)
            let i1 = min(input.count - 1, i0 + 1)
            let frac = Float(pos - Double(i0))
            out[i] = input[i0] * (1 - frac) + input[i1] * frac
        }
        return out
    }

    /// Builds a canonical 44-byte-header mono 16-bit WAV.
    private static func wav16(_ samples: [Float], sampleRate: Double) -> Data {
        let rate = UInt32(sampleRate)
        let channels: UInt16 = 1
        let bits: UInt16 = 16
        let byteRate = rate * UInt32(channels) * UInt32(bits / 8)
        let blockAlign = channels * (bits / 8)
        let dataBytes = UInt32(samples.count * 2)

        var d = Data(capacity: 44 + samples.count * 2)
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }

        d.append(contentsOf: Array("RIFF".utf8))
        u32(36 + dataBytes)
        d.append(contentsOf: Array("WAVE".utf8))
        d.append(contentsOf: Array("fmt ".utf8))
        u32(16)
        u16(1)                       // PCM
        u16(channels)
        u32(rate)
        u32(byteRate)
        u16(blockAlign)
        u16(bits)
        d.append(contentsOf: Array("data".utf8))
        u32(dataBytes)
        for s in samples {
            let clamped = max(-1, min(1, s))
            let v = Int16(clamped * 32767)
            withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) }
        }
        return d
    }
}
