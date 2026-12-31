import UIKit

/// Symmetric waveform bars like the Vincham mockup; scales with live mic level.
final class WaveformView: UIView {
    var level: CGFloat = 0.35 { didSet { setNeedsDisplay() } }
    var active: Bool = false { didSet { setNeedsDisplay() } }
    private var phase: CGFloat = 0
    private var timer: Timer?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
    }
    required init?(coder: NSCoder) { fatalError() }

    func startAnimating() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 0.08, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            self.phase += 0.35
            self.setNeedsDisplay()
        }
    }
    func stopAnimating() {
        timer?.invalidate()
        timer = nil
    }
    deinit { timer?.invalidate() }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        let bars = 27
        let step = rect.width / CGFloat(bars)
        let midY = rect.midY
        let maxH = rect.height
        ctx.setLineCap(.round)
        ctx.setLineWidth(max(2.0, step * 0.42))
        ctx.setStrokeColor(UIColor(white: 1.0, alpha: active ? 0.95 : 0.82).cgColor)
        for i in 0..<bars {
            let t = CGFloat(i) - CGFloat(bars - 1) / 2.0
            let env = exp(-(t * t) / 46.0)
            let wobble = 0.55 + 0.45 * abs(sin(phase + CGFloat(i) * 0.7))
            let amp = active ? (0.22 + 0.78 * level) : 0.55
            let h = max(4.0, maxH * env * wobble * amp)
            let x = CGFloat(i) * step + step / 2
            ctx.move(to: CGPoint(x: x, y: midY - h / 2))
            ctx.addLine(to: CGPoint(x: x, y: midY + h / 2))
            ctx.strokePath()
        }
    }
}
