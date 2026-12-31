import AVFoundation
import Foundation

/// Offline spectral-subtraction denoiser + leveler for recorded field-monitor WAV files.
/// Pure Swift radix-2 FFT, self-contained and safe for background threads.
enum FieldMonitorEnhancer {
  private static let fftSize = 1024
  private static let hopSize = 256
  private static let targetRmsDB: Float = -16.0

  /// Produces `<name>_clean.wav` next to the source file and returns its path.
  static func enhance(sourceURL: URL, noiseReductionDB: Double, gainTargetDB: Double) -> Result<String, FieldMonitorError> {
    do {
      let file = try AVAudioFile(forReading: sourceURL)
      let sr = file.fileFormat.sampleRate
      let fmt = AVAudioFormat(
        commonFormat: .pcmFormatFloat32,
        sampleRate: file.fileFormat.sampleRate,
        channels: 1,
        interleaved: false
      )!
      guard let inBuf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(file.length)) else {
        return .failure(.enhanceFailed("无法分配录音缓冲区"))
      }
      try file.read(into: inBuf)
      let n = Int(inBuf.frameLength)
      guard n > fftSize else {
        return .failure(.enhanceFailed("录音太短，无法做频谱降噪"))
      }
      let src = inBuf.floatChannelData![0]
      var samples = Array(UnsafeBufferPointer(start: src, count: n))

      // 1) Wiener / decision-directed spectral gain with noise-frame updates.
      let numFrames = max(1, (n - fftSize) / hopSize + 1)
      var hann = [Float](repeating: 0, count: fftSize)
      for i in 0..<fftSize {
        hann[i] = 0.5 * (1.0 - cosf(2.0 * Float.pi * Float(i) / Float(fftSize - 1)))
      }
      let half = fftSize / 2 + 1
      let nrDb = Float(min(max(noiseReductionDB, 0), 36))
      let floorGain: Float = powf(10.0, -nrDb / 20.0)

      // Estimate initial noise power from the quietest leading frames.
      var noisePow = [Float](repeating: 0, count: half)
      var noiseInitFrames = 0
      for f in 0..<min(numFrames, 24) {
        var re = [Float](repeating: 0, count: fftSize)
        var im = [Float](repeating: 0, count: fftSize)
        let off = f * hopSize
        var power: Float = 0
        for i in 0..<fftSize {
          let x = off + i < n ? samples[off + i] : 0
          re[i] = x
          power += x * x
        }
        power /= Float(fftSize)
        if sqrtf(power) > 0.012 { continue }
        for i in 0..<fftSize { re[i] *= hann[i] }
        fft(&re, &im, inverse: false)
        for k in 0..<half { noisePow[k] += re[k] * re[k] + im[k] * im[k] }
        noiseInitFrames += 1
      }
      if noiseInitFrames == 0 {
        // Entire clip is active speech: fall back to quietest frame power.
        var minPower = Float.greatestFiniteMagnitude
        var minSpec = [Float](repeating: 0, count: half)
        for f in 0..<numFrames {
          var re = [Float](repeating: 0, count: fftSize)
          var im = [Float](repeating: 0, count: fftSize)
          let off = f * hopSize
          var power: Float = 0
          for i in 0..<fftSize {
            let x = off + i < n ? samples[off + i] : 0
            re[i] = x * hann[i]
            power += x * x
          }
          if power < minPower {
            minPower = power
            fft(&re, &im, inverse: false)
            for k in 0..<half { minSpec[k] = re[k] * re[k] + im[k] * im[k] }
          }
        }
        noisePow = minSpec
        noiseInitFrames = 1
      }
      for k in 0..<half {
        noisePow[k] = max(noisePow[k] / Float(noiseInitFrames), 1e-12)
      }
      let noiseRmsRef = sqrtf(noisePow.reduce(0, +) / Float(half) / Float(fftSize))

      var prevCleanPow = [Float](repeating: 0, count: half)
      var prevGain = [Float](repeating: 1.0, count: half)
      var out = [Float](repeating: 0, count: n + fftSize)
      var norm = [Float](repeating: 0, count: n + fftSize)

      for f in 0..<numFrames {
        var re = [Float](repeating: 0, count: fftSize)
        var im = [Float](repeating: 0, count: fftSize)
        let off = f * hopSize
        var framePower: Float = 0
        for i in 0..<fftSize {
          let x = off + i < n ? samples[off + i] : 0
          re[i] = x * hann[i]
          framePower += x * x
        }
        let frameRms = sqrtf(framePower / Float(fftSize))
        fft(&re, &im, inverse: false)
        var powSpec = [Float](repeating: 0, count: half)
        for k in 0..<half { powSpec[k] = re[k] * re[k] + im[k] * im[k] }

        // Only noise-like frames (well below speech energy) update the noise profile.
        if frameRms < noiseRmsRef * 1.8 {
          for k in 0..<half { noisePow[k] = 0.92 * noisePow[k] + 0.08 * powSpec[k] }
        }

        var gain = [Float](repeating: floorGain, count: half)
        let ddAlpha: Float = 0.96
        for k in 0..<half {
          let gamma = powSpec[k] / max(noisePow[k], 1e-12)
          let xi = ddAlpha * (prevCleanPow[k] / max(noisePow[k], 1e-12)) + (1.0 - ddAlpha) * max(gamma - 1.0, 0.0)
          gain[k] = max(xi / (1.0 + xi), floorGain)
        }
        // 3-tap frequency smoothing + temporal smoothing tame musical noise.
        var smooth = gain
        if half > 2 {
          for k in 1..<(half - 1) {
            smooth[k] = 0.25 * gain[k - 1] + 0.5 * gain[k] + 0.25 * gain[k + 1]
          }
        }
        for k in 0..<half {
          smooth[k] = 0.6 * smooth[k] + 0.4 * prevGain[k]
          prevGain[k] = smooth[k]
          re[k] *= smooth[k]
          im[k] *= smooth[k]
          prevCleanPow[k] = powSpec[k] * smooth[k] * smooth[k]
        }
        for k in 1..<(fftSize / 2) {
          re[fftSize - k] = re[k]
          im[fftSize - k] = -im[k]
        }
        fft(&re, &im, inverse: true)
        for i in 0..<fftSize {
          let idx = off + i
          out[idx] += re[i] * hann[i]
          norm[idx] += hann[i] * hann[i]
        }
      }

      var cleaned = [Float](repeating: 0, count: n)
      for i in 0..<n {
        cleaned[i] = norm[i] > 1e-6 ? out[i] / norm[i] : samples[i]
      }

      // 2) Gated speech leveler: one global gain from speech-active frames;
      //    noise floor is not individually amplified.
      let hopRms = max(1, Int(sr * 0.1))
      var frameRmsList: [Float] = []
      var t = 0
      while t * hopRms < n {
        let s0 = t * hopRms
        let e = min(n, s0 + hopRms)
        var sq: Float = 0
        for i in s0..<e { sq += cleaned[i] * cleaned[i] }
        frameRmsList.append(sqrtf(sq / Float(e - s0)))
        t += 1
      }
      let sortedRms = frameRmsList.sorted()
      let activeCount = max(1, sortedRms.count * 3 / 5)
      let speechRms = sortedRms.suffix(activeCount).reduce(0, +) / Float(activeCount)
      let desiredRms = Float(pow(10.0, gainTargetDB / 20.0))
      var gGlobal = desiredRms / max(speechRms, 1e-6)
      gGlobal = min(max(gGlobal, 0.25), 64.0) // up to +36 dB for very quiet recordings
      var outClean = [Float](repeating: 0, count: n)
      for i in 0..<n {
        var v = cleaned[i] * gGlobal
        let av = abs(v)
        if av > 0.8 {
          let ex = av - 0.8
          v = (v > 0 ? 1 : -1) * (0.8 + ex / (1.0 + ex * 5.0))
        }
        outClean[i] = max(min(v, 0.97), -0.97)
      }

      // 3) Write clean WAV (16-bit mono).
      let base = sourceURL.deletingPathExtension().lastPathComponent
      let cleanURL = sourceURL.deletingLastPathComponent()
        .appendingPathComponent("\(base)_clean.wav")
      if FileManager.default.fileExists(atPath: cleanURL.path) {
        try? FileManager.default.removeItem(at: cleanURL)
      }
      let wavSettings: [String: Any] = [
        AVFormatIDKey: kAudioFormatLinearPCM,
        AVSampleRateKey: sr,
        AVNumberOfChannelsKey: 1,
        AVLinearPCMBitDepthKey: 16,
        AVLinearPCMIsBigEndianKey: false,
        AVLinearPCMIsFloatKey: false,
        AVLinearPCMIsNonInterleaved: false,
      ]
      let outFile = try AVAudioFile(
        forWriting: cleanURL,
        settings: wavSettings,
        commonFormat: .pcmFormatInt16,
        interleaved: false
      )
      guard let writeBuf = AVAudioPCMBuffer(pcmFormat: outFile.processingFormat, frameCapacity: AVAudioFrameCount(n)) else {
        return .failure(.enhanceFailed("无法分配写入缓冲区"))
      }
      writeBuf.frameLength = AVAudioFrameCount(n)
      let dst = writeBuf.int16ChannelData![0]
      for i in 0..<n {
        dst[i] = Int16(outClean[i] * 32767.0)
      }
      try outFile.write(from: writeBuf)
      return .success(cleanURL.path)
    } catch {
      return .failure(.enhanceFailed("降噪提电平失败：\(error.localizedDescription)"))
    }
  }

  /// In-place iterative radix-2 Cooley-Tukey FFT (n is a power of two).
  private static func fft(_ re: inout [Float], _ im: inout [Float], inverse: Bool) {
    let n = re.count
    guard n >= 2, (n & (n - 1)) == 0 else { return }
    var j = 0
    for i in 0..<n {
      if i < j {
        re.swapAt(i, j)
        im.swapAt(i, j)
      }
      var m = n >> 1
      while m >= 1 && j >= m {
        j -= m
        m >>= 1
      }
      j += m
    }
    let sign: Float = inverse ? 1.0 : -1.0
    var size = 2
    while size <= n {
      let half = size >> 1
      let angle = sign * 2.0 * Float.pi / Float(size)
      let wRe = cosf(angle)
      let wIm = sinf(angle)
      var start = 0
      while start < n {
        var curRe: Float = 1.0
        var curIm: Float = 0.0
        for k in 0..<half {
          let a = start + k
          let b = a + half
          let tRe = re[b] * curRe - im[b] * curIm
          let tIm = re[b] * curIm + im[b] * curRe
          re[b] = re[a] - tRe
          im[b] = im[a] - tIm
          re[a] += tRe
          im[a] += tIm
          let nextRe = curRe * wRe - curIm * wIm
          curIm = curRe * wIm + curIm * wRe
          curRe = nextRe
        }
        start += size
      }
      size <<= 1
    }
    if inverse {
      let invN = 1.0 / Float(n)
      for i in 0..<n {
        re[i] *= invN
        im[i] *= invN
      }
    }
  }
}
