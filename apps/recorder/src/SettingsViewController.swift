import UIKit

final class SliderRow: UIView {
    let titleLabel = vLabel("", .systemFont(ofSize: 14, weight: .medium), Theme.text)
    let slider = UISlider()
    private let format: (Float) -> String
    private let baseTitle: String
    var onChange: ((Float) -> Void)?

    init(title: String, min: Float, max: Float, value: Float, step: Float, format: @escaping (Float) -> String) {
        self.baseTitle = title
        self.format = format
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        slider.minimumValue = min
        slider.maximumValue = max
        slider.value = value
        slider.translatesAutoresizingMaskIntoConstraints = false
        vOn(slider, .valueChanged) { [weak self] _ in
            guard let self = self else { return }
            self.titleLabel.text = "\(self.baseTitle) \(self.format(self.slider.value))"
            self.onChange?(self.slider.value)
        }
        titleLabel.text = "\(title) \(format(value))"
        let s = vStack(.vertical, spacing: 4)
        s.addArrangedSubview(titleLabel)
        s.addArrangedSubview(slider)
        addSubview(s)
        NSLayoutConstraint.activate([
            s.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            s.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
            s.leadingAnchor.constraint(equalTo: leadingAnchor),
            s.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    func set(_ value: Float) {
        slider.value = value
        titleLabel.text = "\(baseTitle) \(format(value))"
    }
}

final class SettingsViewController: UIViewController {
    private let scroll = UIScrollView()
    private let content = vStack(.vertical, spacing: 12)
    private let modeControl = UISegmentedControl(items: [L10n.t("监听外放"), L10n.t("纯录音")])
    private let presetControl = UISegmentedControl(items: [L10n.t("轻度"), L10n.t("人声增强"), L10n.t("极限抓弱声")])
    private let autoEnhSwitch = UISwitch()
    private let vadSwitch = UISwitch()
    private let sttSwitch = UISwitch()
    private let speedButton = vButton("1.0×", font: .systemFont(ofSize: 13, weight: .semibold), color: Theme.text)
    private let langLabel = vLabel("", .systemFont(ofSize: 14), Theme.text)
    private var gainRow: SliderRow!
    private var gateRow: SliderRow!
    private var voiceSensRow: SliderRow!
    private var nrRow: SliderRow!
    private var targetRow: SliderRow!

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Theme.bg
        setup()
        NotificationCenter.default.addObserver(self, selector: #selector(refresh), name: .engineStateChanged, object: nil)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        refresh()
    }

    private func card(_ title: String, _ sub: String? = nil) -> (UIView, UIStackView) {
        let c = vCard()
        let s = vStack(.vertical, spacing: 8)
        s.addArrangedSubview(vLabel(title, .systemFont(ofSize: 15, weight: .semibold), Theme.text))
        if let sub = sub {
            s.addArrangedSubview(vLabel(sub, .systemFont(ofSize: 12), Theme.sub))
        }
        c.addSubview(s)
        NSLayoutConstraint.activate([
            s.topAnchor.constraint(equalTo: c.topAnchor, constant: 14),
            s.leadingAnchor.constraint(equalTo: c.leadingAnchor, constant: 16),
            s.trailingAnchor.constraint(equalTo: c.trailingAnchor, constant: -16),
            s.bottomAnchor.constraint(equalTo: c.bottomAnchor, constant: -14),
        ])
        return (c, s)
    }

    private func setup() {
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        scroll.addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: scroll.topAnchor, constant: 12),
            content.leadingAnchor.constraint(equalTo: scroll.leadingAnchor, constant: 18),
            content.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -36),
            content.bottomAnchor.constraint(equalTo: scroll.bottomAnchor, constant: -30),
        ])

        content.addArrangedSubview(vLabel(L10n.t("设置"), .systemFont(ofSize: 27, weight: .bold), Theme.text))

        // Language
        let (lCard, lStack) = card(L10n.t("语言"))
        langLabel.text = L10n.currentName
        let langBtn = vButton(L10n.t("更改语言"), font: .systemFont(ofSize: 14, weight: .semibold), color: .black, bg: .white)
        langBtn.contentEdgeInsets = UIEdgeInsets(top: 9, left: 14, bottom: 9, right: 14)
        langBtn.layer.cornerRadius = 10
        vOn(langBtn) { [weak self] _ in self?.pickLanguage() }
        lStack.addArrangedSubview(langLabel)
        lStack.addArrangedSubview(langBtn)
        content.addArrangedSubview(lCard)

        // Mode
        let (mc, ms) = card(L10n.t("录音模式"), L10n.t("监听外放：边听边录（无耳机强制外放；有耳机自动改走耳机）。纯录音：关系统 AGC，最灵敏。"))
        modeControl.backgroundColor = Theme.cardHi
        modeControl.selectedSegmentTintColor = UIColor(white: 0.32, alpha: 1)
        modeControl.setTitleTextAttributes([.foregroundColor: UIColor.white, .font: UIFont.systemFont(ofSize: 13, weight: .semibold)], for: .selected)
        modeControl.setTitleTextAttributes([.foregroundColor: Theme.sub, .font: UIFont.systemFont(ofSize: 13, weight: .medium)], for: .normal)
        vOn(modeControl, .valueChanged) { [weak self] _ in
            guard let self = self else { return }
            Prefs.mode = self.modeControl.selectedSegmentIndex == 0 ? .monitor : .recordOnly
            Prefs.applyToEngine()
        }
        ms.addArrangedSubview(modeControl)

        vOn(vadSwitch, .valueChanged) { [weak self] _ in
            Prefs.voiceActivated = self?.vadSwitch.isOn ?? false
            Prefs.applyToEngine()
        }
        let vadRow = UIStackView(arrangedSubviews: [vLabel(L10n.t("声控录音（有人声才录）"), .systemFont(ofSize: 14), Theme.text), vadSwitch])
        vadRow.axis = .horizontal
        vadRow.alignment = .center
        vadRow.distribution = .equalSpacing
        ms.addArrangedSubview(vadRow)
        ms.addArrangedSubview(vLabel(L10n.t("开启后只有检测到人声才写入录音；没说话时静默（外放监听也会静音）。"), .systemFont(ofSize: 12), Theme.sub))

        vOn(sttSwitch, .valueChanged) { [weak self] _ in
            guard let self = self else { return }
            let on = self.sttSwitch.isOn
            if on && !LiveTranscriber.shared.authorized {
                LiveTranscriber.shared.requestAuth { ok in
                    DispatchQueue.main.async {
                        if ok {
                            Prefs.liveTranscribe = true
                            Prefs.applyToEngine()
                        } else {
                            self.sttSwitch.setOn(false, animated: true)
                            Prefs.liveTranscribe = false
                            Prefs.applyToEngine()
                            self.showAlert(L10n.t("未授权语音识别"), L10n.t("请到 系统设置 → Vincham 打开「语音识别」。"))
                        }
                    }
                }
                return
            }
            Prefs.liveTranscribe = on
            Prefs.applyToEngine()
        }
        let sttRow = UIStackView(arrangedSubviews: [vLabel(L10n.t("实时转写（离线）"), .systemFont(ofSize: 14), Theme.text), sttSwitch])
        sttRow.axis = .horizontal
        sttRow.alignment = .center
        sttRow.distribution = .equalSpacing
        ms.addArrangedSubview(sttRow)
        ms.addArrangedSubview(vLabel(L10n.t("录音时边录边出文字稿，识别在本机完成、不上传；文字稿随录音保存。"), .systemFont(ofSize: 12), Theme.sub))
        speedButton.layer.borderWidth = 1
        speedButton.layer.borderColor = Theme.line.cgColor
        speedButton.contentEdgeInsets = UIEdgeInsets(top: 6, left: 12, bottom: 6, right: 12)
        speedButton.layer.cornerRadius = 8
        vOn(speedButton) { [weak self] _ in
            guard let self = self else { return }
            let pick = UIAlertController(title: L10n.t("复听速度"), message: nil, preferredStyle: .actionSheet)
            for s in [0.75, 1.0, 1.25, 1.5, 2.0] {
                pick.addAction(UIAlertAction(title: speedName(s), style: .default) { _ in
                    Prefs.playSpeed = s
                    self.speedButton.setTitle(speedName(s), for: .normal)
                    RecorderEngine.shared.setRate(Float(s))
                })
            }
            pick.addAction(UIAlertAction(title: L10n.t("取消"), style: .cancel))
            self.present(pick, animated: true)
        }
        let speedRow = UIStackView(arrangedSubviews: [vLabel(L10n.t("复听速度"), .systemFont(ofSize: 14), Theme.text), speedButton])
        speedRow.axis = .horizontal
        speedRow.alignment = .center
        speedRow.distribution = .equalSpacing
        ms.addArrangedSubview(speedRow)
        ms.addArrangedSubview(vLabel(L10n.t("播放录音时的速度；1.5–2× 适合快速核对长录音。"), .systemFont(ofSize: 12), Theme.sub))
        content.addArrangedSubview(mc)

        // Gain & gate
        let (gc, gs) = card(L10n.t("增益与门限"))
        gainRow = SliderRow(title: L10n.t("预放大增益"), min: 0, max: 42, value: Float(Prefs.gainDb), step: 1, format: { String(format: "%.0f dB", $0) })
        gainRow.onChange = { v in Prefs.gainDb = Double(v); Prefs.applyToEngine() }
        voiceSensRow = SliderRow(title: L10n.t("人声灵敏度"), min: 0, max: 2, value: Float(Prefs.voiceSensitivity), step: 0.1, format: { String(format: "%.1f×", $0) })
        voiceSensRow.onChange = { v in Prefs.voiceSensitivity = Double(v); Prefs.applyToEngine() }
        gs.addArrangedSubview(voiceSensRow)
        gateRow = SliderRow(title: L10n.t("底噪抑制阈值"), min: -80, max: -25, value: Float(Prefs.gateDb), step: 1, format: { String(format: "%.0f dB", $0) })
        gateRow.onChange = { v in Prefs.gateDb = Double(v); Prefs.applyToEngine() }
        gs.addArrangedSubview(gainRow)
        gs.addArrangedSubview(gateRow)
        content.addArrangedSubview(gc)

        // Denoise & leveler
        let (nc, ns) = card(L10n.t("降噪与提电平（离线后处理）"), L10n.t("停止录音后自动生成「降噪增强」版：FFT 谱降噪 + 语音提电平。"))
        presetControl.backgroundColor = Theme.cardHi
        presetControl.selectedSegmentTintColor = UIColor(white: 0.32, alpha: 1)
        presetControl.setTitleTextAttributes([.foregroundColor: UIColor.white, .font: UIFont.systemFont(ofSize: 12, weight: .semibold)], for: .selected)
        presetControl.setTitleTextAttributes([.foregroundColor: Theme.sub, .font: UIFont.systemFont(ofSize: 12, weight: .medium)], for: .normal)
        vOn(presetControl, .valueChanged) { [weak self] _ in self?.applyPreset() }
        ns.addArrangedSubview(presetControl)

        nrRow = SliderRow(title: L10n.t("降噪深度"), min: 0, max: 36, value: Float(Prefs.nrDb), step: 1, format: { String(format: "%.0f dB", $0) })
        nrRow.onChange = { v in Prefs.nrDb = Double(v); self.syncPresetFromValues() }
        targetRow = SliderRow(title: L10n.t("提电平目标"), min: -24, max: -8, value: Float(Prefs.targetDb), step: 1, format: { String(format: "%.0f dBFS", $0) })
        targetRow.onChange = { v in Prefs.targetDb = Double(v); self.syncPresetFromValues() }
        ns.addArrangedSubview(nrRow)
        ns.addArrangedSubview(targetRow)

        let autoRow = UIStackView(arrangedSubviews: [vLabel(L10n.t("停止后自动生成降噪增强版"), .systemFont(ofSize: 14), Theme.text), autoEnhSwitch])
        autoRow.axis = .horizontal
        autoRow.alignment = .center
        autoRow.distribution = .equalSpacing
        vOn(autoEnhSwitch, .valueChanged) { [weak self] _ in
            Prefs.autoEnhance = self?.autoEnhSwitch.isOn ?? true
        }
        ns.addArrangedSubview(autoRow)
        content.addArrangedSubview(nc)

        // Background capability
        let (bc, bs) = card(L10n.t("后台录音"), L10n.t("锁屏或切到其它 App 时继续录音（UIBackgroundModes: audio）。录完停止会自动做降噪增强。"))
        bs.addArrangedSubview(vLabel(L10n.t("▶ 已启用后台音频能力"), .systemFont(ofSize: 14, weight: .semibold), Theme.jade))
        content.addArrangedSubview(bc)

        // TrueSpectral acquisition
        let (tc, ts) = card(L10n.t("TrueSpectral 精修"), L10n.t("录完想再清楚一点？把 WAV 分享或上传到 TrueSpectral 做深度修复。"))
        let tsBtn = vButton(L10n.t("打开 TrueSpectral 上传页 →"), font: .systemFont(ofSize: 14, weight: .bold), color: .black, bg: Theme.tsAccent)
        tsBtn.contentEdgeInsets = UIEdgeInsets(top: 10, left: 14, bottom: 10, right: 14)
        tsBtn.layer.cornerRadius = 10
        vOn(tsBtn) { [weak self] _ in self?.openURL("https://levo.technology/truespectral/") }
        ts.addArrangedSubview(tsBtn)
        content.addArrangedSubview(tc)

        // Remote control (MCP)
        let rc = vCard()
        let rcInner = vStack(.vertical, spacing: 8)
        rcInner.addArrangedSubview(vLabel(L10n.t("远程控制（MCP）"), .systemFont(ofSize: 15, weight: .semibold), Theme.text))
        rcInner.addArrangedSubview(vLabel(L10n.t("把录音机开放给电脑上的大模型或脚本控制：开始/停止录音、读电平、取文字稿。"), .systemFont(ofSize: 12), Theme.sub))
        let rcBtn = vButton(L10n.t("打开远程控制 →"), font: .systemFont(ofSize: 14, weight: .bold), color: .black, bg: Theme.jade)
        rcBtn.contentEdgeInsets = UIEdgeInsets(top: 10, left: 14, bottom: 10, right: 14)
        rcBtn.layer.cornerRadius = 10
        vOn(rcBtn) { [weak self] _ in
            // The tab bar is not inside a navigation stack, so wrap the panel
            // in its own one to get a title bar and a way back.
            let panel = MCPViewController()
            let nav = UINavigationController(rootViewController: panel)
            nav.modalPresentationStyle = .fullScreen
            let ap = UINavigationBarAppearance()
            ap.configureWithOpaqueBackground()
            ap.backgroundColor = Theme.bg
            ap.titleTextAttributes = [.foregroundColor: UIColor.white]
            nav.navigationBar.standardAppearance = ap
            nav.navigationBar.scrollEdgeAppearance = ap
            nav.navigationBar.tintColor = .white
            panel.navigationItem.leftBarButtonItem = UIBarButtonItem(
                title: L10n.t("返回"),
                style: .plain,
                target: self,
                action: #selector(self?.dismissPanel))
            self?.present(nav, animated: true)
        }
        rcInner.addArrangedSubview(rcBtn)
        rc.addSubview(rcInner)
        NSLayoutConstraint.activate([
            rcInner.topAnchor.constraint(equalTo: rc.topAnchor, constant: 14),
            rcInner.leadingAnchor.constraint(equalTo: rc.leadingAnchor, constant: 16),
            rcInner.trailingAnchor.constraint(equalTo: rc.trailingAnchor, constant: -16),
            rcInner.bottomAnchor.constraint(equalTo: rc.bottomAnchor, constant: -14),
        ])
        content.addArrangedSubview(rc)

        content.addArrangedSubview(vLabel(L10n.t("Vincham v1.0 · 全场处理在本机完成，不上传录音。"), .systemFont(ofSize: 12), Theme.faint))
    }

    private func applyPreset() {
        switch presetControl.selectedSegmentIndex {
        case 0: Prefs.nrDb = 8; Prefs.targetDb = -14
        case 2: Prefs.nrDb = 26; Prefs.targetDb = -14
        default: Prefs.nrDb = 18; Prefs.targetDb = -16
        }
        nrRow.set(Float(Prefs.nrDb))
        targetRow.set(Float(Prefs.targetDb))
    }

    private func syncPresetFromValues() {
        if Prefs.nrDb <= 10 { presetControl.selectedSegmentIndex = 0 }
        else if Prefs.nrDb >= 23 { presetControl.selectedSegmentIndex = 2 }
        else { presetControl.selectedSegmentIndex = 1 }
    }

    private func pickLanguage() {
        let sheet = UIAlertController(title: L10n.t("语言"), message: nil, preferredStyle: .actionSheet)
        for (code, name) in L10n.languages {
            let sysName = L10n.languages.first(where: { $0.code == L10n.systemCode() })?.name ?? "English"
            let title = code == "auto" ? L10n.t("跟随系统") + " (" + sysName + ")" : name
            sheet.addAction(UIAlertAction(title: title, style: .default) { _ in
                L10n.savedCode = code
                if let w = self.view.window {
                    w.rootViewController = VinchamTabController()
                }
            })
        }
        sheet.addAction(UIAlertAction(title: L10n.t("取消"), style: .cancel))
        present(sheet, animated: true)
    }

    @objc func refresh() {
        langLabel.text = L10n.currentName
        modeControl.selectedSegmentIndex = Prefs.mode == .monitor ? 0 : 1
        gainRow.set(Float(Prefs.gainDb))
        voiceSensRow.set(Float(Prefs.voiceSensitivity))
        gateRow.set(Float(Prefs.gateDb))
        nrRow.set(Float(Prefs.nrDb))
        targetRow.set(Float(Prefs.targetDb))
        vadSwitch.isOn = Prefs.voiceActivated
        sttSwitch.isOn = Prefs.liveTranscribe
        speedButton.setTitle(speedName(Prefs.playSpeed), for: .normal)
        autoEnhSwitch.isOn = Prefs.autoEnhance
        syncPresetFromValues()
    }

    @objc func dismissPanel() {
        dismiss(animated: true)
    }
}
