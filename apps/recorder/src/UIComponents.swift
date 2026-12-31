import UIKit

/// Square tile button like “＋ 添加声纹 / 录制新的声纹” in the mockup.
final class TileButton: UIControl {
    init(icon: String, title: String, subtitle: String) {
        super.init(frame: .zero)
        backgroundColor = Theme.card
        layer.cornerRadius = 14
        layer.borderWidth = 1
        layer.borderColor = Theme.cardBorder.cgColor
        translatesAutoresizingMaskIntoConstraints = false

        let iv = vIcon(icon, size: 16, color: Theme.text)
        let t = vLabel(title, .systemFont(ofSize: 14, weight: .semibold), Theme.text)
        let s = vLabel(subtitle, .systemFont(ofSize: 11), Theme.faint)
        s.textAlignment = .center
        let st = vStack(.vertical, spacing: 4)
        st.alignment = .center
        st.addArrangedSubview(iv)
        st.addArrangedSubview(t)
        st.addArrangedSubview(s)
        st.isUserInteractionEnabled = false
        addSubview(st)
        NSLayoutConstraint.activate([
            st.centerXAnchor.constraint(equalTo: centerXAnchor),
            st.centerYAnchor.constraint(equalTo: centerYAnchor),
            st.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 4),
            st.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -4),
            heightAnchor.constraint(equalToConstant: 88),
        ])
        addTarget(self, action: #selector(touchDown), for: .touchDown)
        addTarget(self, action: #selector(touchUp), for: [.touchUpInside, .touchUpOutside, .touchCancel])
    }
    required init?(coder: NSCoder) { fatalError() }

    @objc private func touchDown() { alpha = 0.6 }
    @objc private func touchUp() { alpha = 1.0 }
}

/// Big circular recording orb from the mockup: ring + waveform + hint text + mic button.
final class RecordOrbView: UIView {
    let waveform = WaveformView()
    private let hintLabel = vLabel(L10n.t("点击按钮开始录制"), .systemFont(ofSize: 14, weight: .medium), Theme.sub)
    private let subLabel = vLabel(L10n.t("🎙 环境安静，口齿清晰"), .systemFont(ofSize: 12), Theme.faint)
    let micButton = UIButton(type: .system)
    private let ring1 = UIView()
    private let ring2 = UIView()
    var onTap: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false

        for (r, w) in [(ring1, 1.2), (ring2, 1.0)] {
            r.translatesAutoresizingMaskIntoConstraints = false
            r.backgroundColor = .clear
            r.layer.cornerRadius = 135
            r.layer.borderWidth = CGFloat(w)
            r.layer.borderColor = UIColor(white: 1, alpha: r === ring1 ? 0.22 : 0.10).cgColor
            r.isUserInteractionEnabled = false
            addSubview(r)
        }
        ring2.layer.cornerRadius = 118

        waveform.translatesAutoresizingMaskIntoConstraints = false
        addSubview(waveform)

        hintLabel.textAlignment = .center
        subLabel.textAlignment = .center
        addSubview(hintLabel)
        addSubview(subLabel)

        micButton.translatesAutoresizingMaskIntoConstraints = false
        micButton.backgroundColor = .white
        micButton.tintColor = .black
        micButton.layer.cornerRadius = 32
        micButton.setImage(UIImage(systemName: "mic.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 22, weight: .semibold)), for: .normal)
        micButton.addTarget(self, action: #selector(tapped), for: .touchUpInside)
        addSubview(micButton)

        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 270),
            heightAnchor.constraint(equalToConstant: 270),

            ring1.centerXAnchor.constraint(equalTo: centerXAnchor),
            ring1.centerYAnchor.constraint(equalTo: centerYAnchor),
            ring1.widthAnchor.constraint(equalToConstant: 270),
            ring1.heightAnchor.constraint(equalToConstant: 270),
            ring2.centerXAnchor.constraint(equalTo: centerXAnchor),
            ring2.centerYAnchor.constraint(equalTo: centerYAnchor),
            ring2.widthAnchor.constraint(equalToConstant: 236),
            ring2.heightAnchor.constraint(equalToConstant: 236),

            waveform.centerXAnchor.constraint(equalTo: centerXAnchor),
            waveform.topAnchor.constraint(equalTo: topAnchor, constant: 56),
            waveform.widthAnchor.constraint(equalToConstant: 190),
            waveform.heightAnchor.constraint(equalToConstant: 64),

            hintLabel.topAnchor.constraint(equalTo: waveform.bottomAnchor, constant: 14),
            hintLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 22),
            hintLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -22),
            subLabel.topAnchor.constraint(equalTo: hintLabel.bottomAnchor, constant: 6),
            subLabel.centerXAnchor.constraint(equalTo: centerXAnchor),

            micButton.centerXAnchor.constraint(equalTo: centerXAnchor),
            micButton.topAnchor.constraint(equalTo: subLabel.bottomAnchor, constant: 16),
            micButton.widthAnchor.constraint(equalToConstant: 64),
            micButton.heightAnchor.constraint(equalToConstant: 64),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    @objc private func tapped() { onTap?() }

    func setRecording(_ rec: Bool) {
        waveform.active = rec
        if rec {
            waveform.startAnimating()
            let img = UIImage(systemName: "stop.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 20, weight: .bold))
            micButton.setImage(img, for: .normal)
            micButton.backgroundColor = Theme.danger
            micButton.tintColor = .white
        } else {
            waveform.stopAnimating()
            micButton.setImage(UIImage(systemName: "mic.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 22, weight: .semibold)), for: .normal)
            micButton.backgroundColor = .white
            micButton.tintColor = .black
        }
    }

    func setLevel(_ level: CGFloat) { waveform.level = level }
    func setHint(_ text: String) { hintLabel.text = text }
}

/// A single recording row (icon + title + subtitle + play & more buttons).
final class RecordingRowView: UIView {
    init(title: String, subtitle: String, isClean: Bool, playing: Bool, onPlay: @escaping () -> Void, onMore: @escaping () -> Void) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        let iconWrap = UIView()
        iconWrap.backgroundColor = Theme.cardHi
        iconWrap.layer.cornerRadius = 20
        iconWrap.translatesAutoresizingMaskIntoConstraints = false
        let iv = vIcon(isClean ? "waveform.badge.plus" : "waveform", size: 17, color: isClean ? Theme.jade : Theme.text)
        iconWrap.addSubview(iv)
        NSLayoutConstraint.activate([
            iconWrap.widthAnchor.constraint(equalToConstant: 40),
            iconWrap.heightAnchor.constraint(equalToConstant: 40),
            iv.centerXAnchor.constraint(equalTo: iconWrap.centerXAnchor),
            iv.centerYAnchor.constraint(equalTo: iconWrap.centerYAnchor),
        ])

        let t = vLabel(title, .systemFont(ofSize: 15, weight: .semibold), Theme.text)
        let s = vLabel(subtitle, .systemFont(ofSize: 12), Theme.sub)
        let texts = vStack(.vertical, spacing: 2)
        texts.addArrangedSubview(t)
        texts.addArrangedSubview(s)

        let playBtn = vButton(playing ? L10n.t("停止") : L10n.t("测试 ▶"), font: .systemFont(ofSize: 12, weight: .semibold), color: isClean ? Theme.jade : Theme.text)
        vOn(playBtn) { _ in onPlay() }

        let more = UIButton(type: .system)
        more.setImage(UIImage(systemName: "ellipsis"), for: .normal)
        more.tintColor = Theme.sub
        more.translatesAutoresizingMaskIntoConstraints = false
        vOn(more) { _ in onMore() }
        more.widthAnchor.constraint(equalToConstant: 28).isActive = true

        let st = UIStackView(arrangedSubviews: [iconWrap, texts, playBtn, more])
        st.axis = .horizontal
        st.alignment = .center
        st.spacing = 10
        st.translatesAutoresizingMaskIntoConstraints = false
        addSubview(st)
        NSLayoutConstraint.activate([
            st.leadingAnchor.constraint(equalTo: leadingAnchor),
            st.trailingAnchor.constraint(equalTo: trailingAnchor),
            st.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            st.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
        ])
        // hairline
        let sep = UIView()
        sep.backgroundColor = Theme.line
        sep.translatesAutoresizingMaskIntoConstraints = false
        addSubview(sep)
        NSLayoutConstraint.activate([
            sep.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 50),
            sep.trailingAnchor.constraint(equalTo: trailingAnchor),
            sep.bottomAnchor.constraint(equalTo: bottomAnchor),
            sep.heightAnchor.constraint(equalToConstant: 0.7),
        ])
        self.heightAnchor.constraint(greaterThanOrEqualToConstant: 58).isActive = true
    }
    required init?(coder: NSCoder) { fatalError() }
}
