import UIKit

/// Live FFT spectrum bars for the Vincham recorder screen.
/// Companion to WaveformView (time domain): this one shows the frequency domain,
/// 16 log-spaced bands from ~80 Hz to ~8 kHz, drawn with Core Graphics only.
///
/// The FFT is a plain radix-2 iterative Cooley-Tukey written here on purpose:
/// this toolchain has trouble linking Accelerate/vDSP, so no vDSP anywhere.
///
/// Threading: `computeBands` keeps smoothing state, so call it from one thread
/// only — the main queue is the intended place. `feed` / `draw` are main-thread.
final class SpectrumView: UIView {

    // MARK: - Layout constants

    /// Number of vertical bars.
    static let bandCount = 16
    /// Lowest band edge in Hz.
    static let minFrequency: Float = 80
    /// Highest band edge in Hz (clamped to Nyquist * 0.95 for low sample rates).
    static let maxFrequency: Float = 8000
    /// FFT window size. Must be a power of two.
    static let fftSize = 1024
    /// dB value mapped to 0 in the normalised output.
    static let floorDb: CGFloat = -72
    /// dB value mapped to 1 in the normalised output.
    static let ceilDb: CGFloat = 0
    /// Rise coefficient (attack): 0 = frozen, 1 = instant.
    static let attack: CGFloat = 0.62
    /// Fall coefficient (release): deliberately much slower than attack.
    static let release: CGFloat = 0.16

    // MARK: - Public state

    /// Latest normalised band heights, index 0 = lowest frequency.
    private(set) var bands: [CGFloat] = Array(repeating: 0, count: SpectrumView.bandCount)

    /// Whether the view is animating. Mirrors WaveformView.active.
    var active: Bool = false {
        didSet {
            guard active != oldValue else { return }
            if active { startTicker() } else { stopTicker() }
            setNeedsDisplay()
        }
    }

    /// Bar gradient: bottom colour. Defaults to Theme.jade.
    var barColor: UIColor = Theme.jade {
        didSet { gradientSlicesCache = []; setNeedsDisplay() }
    }

    /// Bar gradient: top colour. Defaults to Theme.text.
    var barTopColor: UIColor = Theme.text {
        didSet { gradientSlicesCache = []; setNeedsDisplay() }
    }

    /// Gap between bars, in points.
    var barSpacing: CGFloat = 2 { didSet { setNeedsDisplay() } }

    /// Corner radius of each bar.
    var barRadius: CGFloat = 1.5 { didSet { setNeedsDisplay() } }

    // MARK: - Private state

    /// Smoothed spectrum carried across computeBands calls (attack/release).
    private var smoothed: [CGFloat] = Array(repeating: 0, count: SpectrumView.bandCount)
    /// Instantaneous band edges in Hz; rebuilt when the sample rate changes.
    private var bandEdges: [Float] = []
    private var edgesSampleRate: Float = 0
    /// Timestamp of the last feed(), used to decay stale data.
    private var lastFeed: TimeInterval = 0
    private var ticker: Timer?

    // FFT scratch buffers, reused so no allocation happens per frame.
    private var re = [Float](repeating: 0, count: SpectrumView.fftSize)
    private var im = [Float](repeating: 0, count: SpectrumView.fftSize)
    private var hannWindow = [Float](repeating: 0, count: SpectrumView.fftSize)
    private var cosTable = [Float](repeating: 0, count: SpectrumView.fftSize / 2)
    private var sinTable = [Float](repeating: 0, count: SpectrumView.fftSize / 2)
    private var bitReverse = [Int](repeating: 0, count: SpectrumView.fftSize)
    private var tablesReady = false

    // MARK: - Init

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        isUserInteractionEnabled = false
        contentMode = .redraw
        buildTables()
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit { ticker?.invalidate() }

    // MARK: - Public API

    /// Feeds normalised 0...1 band values. 16 is expected; other lengths are
    /// resampled linearly onto 16 bands so callers cannot crash the view.
    func feed(_ values: [CGFloat]) {
        guard !values.isEmpty else { return }
        let n = SpectrumView.bandCount
        let src = values.count == n ? values : resample(values, to: n)
        var next = [CGFloat](repeating: 0, count: n)
        for i in 0..<n { next[i] = min(1, max(0, src[i])) }
        bands = next
        lastFeed = Date().timeIntervalSinceReferenceDate
        setNeedsDisplay()
    }

    /// Starts animating. Safe to call repeatedly; idempotent.
    func startAnimating() {
        active = true
        startTicker()
        setNeedsDisplay()
    }

    /// Stops animating and freezes the bars where they are.
    func stopAnimating() {
        active = false
        stopTicker()
        setNeedsDisplay()
    }

    /// Drops the spectrum back to silence and clears the smoothing state.
    func reset() {
        smoothed = Array(repeating: 0, count: SpectrumView.bandCount)
        bands = smoothed
        setNeedsDisplay()
    }

    /// Computes 16 log-spaced band levels from a block of mono float samples.
    ///
    /// Pipeline: take the most recent `fftSize` samples → Hann window → radix-2
    /// FFT → per-band peak/mean magnitude blend → dB → normalise to 0...1 →
    /// fast attack / slow release smoothing. Returns the smoothed bands; pass
    /// them to `feed(_:)` to display.
    ///
    /// - Parameters:
    ///   - samples: mono Float32 samples (the engine's filtered `out` buffer).
    ///   - count: number of valid samples at `samples`.
    ///   - sampleRate: capture rate in Hz (e.g. 44100 or 48000).
    func computeBands(from samples: UnsafePointer<Float>, count: Int, sampleRate: Float) -> [CGFloat] {
        let n = SpectrumView.fftSize
        guard count > 0, sampleRate > 0 else { return smoothed }
        if !tablesReady { buildTables() }
        if bandEdges.isEmpty || edgesSampleRate != sampleRate {
            buildBandEdges(sampleRate: sampleRate)
        }

        // --- Window the most recent n samples (zero-pad at the front if short) ---
        let usable = min(count, n)
        let start = count - usable
        if usable >= n {
            for i in 0..<n { re[i] = samples[start + i] * hannWindow[i] }
        } else {
            let pad = n - usable
            for i in 0..<pad { re[i] = 0 }
            for i in 0..<usable { re[pad + i] = samples[start + i] * hannWindow[pad + i] }
        }
        for i in 0..<n { im[i] = 0 }

        // --- Radix-2 iterative Cooley-Tukey ---
        for i in 0..<n {
            let j = bitReverse[i]
            if j > i {
                let tr = re[i]; re[i] = re[j]; re[j] = tr
                let ti = im[i]; im[i] = im[j]; im[j] = ti
            }
        }
        var size = 2
        while size <= n {
            let half = size / 2
            let step = n / size
            var k = 0
            while k < n {
                var j = 0
                while j < half {
                    let tw = j * step
                    let wr = cosTable[tw]
                    let wi = sinTable[tw]
                    let i0 = k + j
                    let i1 = i0 + half
                    let xr = re[i1] * wr - im[i1] * wi
                    let xi = re[i1] * wi + im[i1] * wr
                    re[i1] = re[i0] - xr
                    im[i1] = im[i0] - xi
                    re[i0] += xr
                    im[i0] += xi
                    j += 1
                }
                k += size
            }
            size *= 2
        }

        // --- Magnitudes into log bands ---
        let binCount = n / 2
        let binWidth = sampleRate / Float(n)
        // 2/N maps a full-scale sine to amplitude 1; divide by the Hann
        // coherent gain (0.5) so the window does not introduce a -6 dB bias.
        let coherentGain: Float = 0.5
        let normalise = 2.0 / (Float(n) * coherentGain)
        let span = SpectrumView.ceilDb - SpectrumView.floorDb
        var out = [CGFloat](repeating: 0, count: SpectrumView.bandCount)

        for b in 0..<SpectrumView.bandCount {
            let loHz = bandEdges[b]
            let hiHz = bandEdges[b + 1]
            var loBin = Int(floorf(loHz / binWidth))
            var hiBin = Int(ceilf(hiHz / binWidth))
            if loBin < 1 { loBin = 1 }
            if hiBin > binCount { hiBin = binCount }
            if hiBin <= loBin { hiBin = min(binCount, loBin + 1) }

            var peakMag: Float = 0
            var sumMag: Float = 0
            var cnt = 0
            var i = loBin
            while i < hiBin {
                let mag = sqrtf(re[i] * re[i] + im[i] * im[i]) * normalise
                if mag > peakMag { peakMag = mag }
                sumMag += mag
                cnt += 1
                i += 1
            }
            // Blend peak and mean: peak keeps narrow partials visible, mean keeps
            // broadband content (noise, sibilance) from vanishing between bins.
            let meanMag = cnt > 0 ? sumMag / Float(cnt) : 0
            let mag = peakMag * 0.7 + meanMag * 0.3
            let db = mag > 1e-7 ? 20.0 * log10f(mag) : -120.0
            out[b] = min(1, max(0, (CGFloat(db) - SpectrumView.floorDb) / span))
        }

        // --- Fast attack, slow release ---
        for b in 0..<SpectrumView.bandCount {
            let target = out[b]
            let prev = smoothed[b]
            let coeff = target > prev ? SpectrumView.attack : SpectrumView.release
            smoothed[b] = prev + (target - prev) * coeff
        }
        return smoothed
    }

    /// Gives the stack something to size against. Core Graphics views report no
    /// intrinsic size by default, which is why a bare SpectrumView inside a
    /// stack collapses to nothing.
    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: 46)
    }

    // MARK: - Drawing

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        let count = SpectrumView.bandCount
        let spacing = max(1, barSpacing)
        let usable = rect.width - spacing * CGFloat(count - 1)
        guard usable > 4, rect.height > 2 else { return }
        let barW = usable / CGFloat(count)
        let minH: CGFloat = 2
        let slices = gradientSlices

        ctx.setShouldAntialias(true)
        for i in 0..<count {
            let x = CGFloat(i) * (barW + spacing)
            // Inactive: short, static resting bars. Active: the real spectrum.
            let v: CGFloat = active ? bands[i] : 0.12
            let h = max(minH, rect.height * min(1, max(0, v)))
            let y = rect.maxY - h
            let r = min(barRadius, barW / 2)
            let barRect = CGRect(x: x, y: y, width: barW, height: h)

            ctx.saveGState()
            ctx.addPath(UIBezierPath(roundedRect: barRect, cornerRadius: r).cgPath)
            ctx.clip()
            ctx.setAlpha(active ? 1.0 : 0.55)

            // Vertical gradient drawn as stacked slices: jade at the baseline,
            // white at the top. Done manually (no CGGradient/CFArray) because
            // this toolchain has Swift-overlay bridging problems.
            let n = slices.count
            let sliceH = h / CGFloat(n)
            for s in 0..<n {
                // slices[0] is the top colour, so walk backwards for the bottom.
                ctx.setFillColor(slices[n - 1 - s].cgColor)
                ctx.fill(CGRect(x: x, y: y + CGFloat(s) * sliceH,
                                width: barW, height: sliceH + 0.5))
            }
            ctx.restoreGState()
        }
    }

    /// Cached bottom-to-top colour ramp, rebuilt only when the tints change.
    private var gradientSlicesCache: [UIColor] = []

    private var gradientSlices: [UIColor] {
        if !gradientSlicesCache.isEmpty { return gradientSlicesCache }
        gradientSlicesCache = Self.interpolate(from: barColor, to: barTopColor, steps: 24)
        return gradientSlicesCache
    }

    private static func interpolate(from a: UIColor, to b: UIColor, steps: Int) -> [UIColor] {
        var ar: CGFloat = 0, ag: CGFloat = 0, ab: CGFloat = 0, aa: CGFloat = 1
        var br: CGFloat = 1, bg: CGFloat = 1, bb: CGFloat = 1, ba: CGFloat = 1
        _ = a.getRed(&ar, green: &ag, blue: &ab, alpha: &aa)
        _ = b.getRed(&br, green: &bg, blue: &bb, alpha: &ba)
        let n = max(2, steps)
        var out = [UIColor](repeating: a, count: n)
        for i in 0..<n {
            let t = CGFloat(i) / CGFloat(n - 1)
            out[i] = UIColor(red: ar + (br - ar) * t,
                             green: ag + (bg - ag) * t,
                             blue: ab + (bb - ab) * t,
                             alpha: aa + (ba - aa) * t)
        }
        return out
    }

    // MARK: - Ticker

    private func startTicker() {
        guard ticker == nil else { return }
        ticker = Timer.scheduledTimer(withTimeInterval: 0.07, repeats: true) { [weak self] _ in
            self?.tick()
        }
    }

    private func stopTicker() {
        ticker?.invalidate()
        ticker = nil
    }

    /// Decays bars when audio stops arriving, so the display never freezes at a
    /// loud frame after the user pauses the recorder.
    private func tick() {
        guard active else { return }
        let now = Date().timeIntervalSinceReferenceDate
        if now - lastFeed > 0.30 {
            var changed = false
            for i in 0..<bands.count where bands[i] > 0.001 {
                bands[i] *= 0.86
                changed = true
            }
            if changed { setNeedsDisplay() }
        }
    }

    // MARK: - Tables

    private func buildTables() {
        let n = SpectrumView.fftSize
        // Hann window.
        for i in 0..<n {
            hannWindow[i] = 0.5 - 0.5 * cosf(2 * Float.pi * Float(i) / Float(n - 1))
        }
        // Twiddle factors for the largest stage: e^(-j2πi/N).
        for i in 0..<(n / 2) {
            let a = -2 * Float.pi * Float(i) / Float(n)
            cosTable[i] = cosf(a)
            sinTable[i] = sinf(a)
        }
        // Bit-reversal permutation.
        let bits = Int(log2f(Float(n)))
        for i in 0..<n {
            var x = i
            var r = 0
            for _ in 0..<bits {
                r = (r << 1) | (x & 1)
                x >>= 1
            }
            bitReverse[i] = r
        }
        tablesReady = true
    }

    /// Log-spaced band edges: minFrequency ... top, bandCount + 1 values.
    private func buildBandEdges(sampleRate: Float) {
        let nyquist = sampleRate / 2
        let top = min(SpectrumView.maxFrequency, nyquist * 0.95)
        let lo = logf(SpectrumView.minFrequency)
        let hi = logf(max(top, SpectrumView.minFrequency * 2))
        let n = SpectrumView.bandCount
        var edges = [Float](repeating: 0, count: n + 1)
        for i in 0...n {
            let t = Float(i) / Float(n)
            edges[i] = expf(lo + (hi - lo) * t)
        }
        edges[0] = SpectrumView.minFrequency
        edges[n] = top
        bandEdges = edges
        edgesSampleRate = sampleRate
    }

    /// Linear resample of an arbitrary-length band array onto `n` bands.
    private func resample(_ src: [CGFloat], to n: Int) -> [CGFloat] {
        guard !src.isEmpty, n > 0 else { return Array(repeating: 0, count: max(n, 0)) }
        if src.count == n { return src }
        var out = [CGFloat](repeating: 0, count: n)
        let last = CGFloat(src.count - 1)
        for i in 0..<n {
            let pos = n > 1 ? CGFloat(i) / CGFloat(n - 1) * last : 0
            let i0 = Int(floor(pos))
            let i1 = min(src.count - 1, i0 + 1)
            let f = pos - CGFloat(i0)
            out[i] = src[i0] * (1 - f) + src[i1] * f
        }
        return out
    }
}
