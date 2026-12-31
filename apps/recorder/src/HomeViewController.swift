import UIKit

/// Main recording screen, styled after the Vincham mockup
/// (step bar → title → big circular record control → my recordings card → 3 action tiles).
final class HomeViewController: UIViewController {
    private let engine = RecorderEngine.shared
    private let orb = RecordOrbView()
    private let spectrum = SpectrumView()
    private let modeControl = UISegmentedControl(items: [L10n.t("监听外放"), L10n.t("纯录音")])
    private let listCard = vCard()
    private let listStack = vStack(.vertical, spacing: 0)
    private let countLabel = vLabel(L10n.t("0 段"), .systemFont(ofSize: 13), Theme.sub)
    private let scroll = UIScrollView()
    private let liveCard = vCard()
    private let liveLabel = vLabel("", .systemFont(ofSize: 14), Theme.text)
    private let markButton = vButton(L10n.t("打标记"), font: .systemFont(ofSize: 13, weight: .semibold), color: .black, bg: Theme.jade)
    private var markCount = 0
    private var ctrlRow: UIView?
    private let pauseButton = vButton(L10n.t("暂停"), font: .systemFont(ofSize: 13, weight: .semibold), color: Theme.text)
    private let content = vStack(.vertical, spacing: 14)

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Theme.bg
        setupLayout()
        Prefs.applyToEngine()

        engine.onBands = { [weak self] bands in
            self?.spectrum.feed(bands)
        }
        engine.onMeter = { [weak self] level, elapsed, peakDb in
            guard let self = self else { return }
            self.orb.setLevel(level)
            if self.engine.isRecording {
                self.orb.setHint(String(format: L10n.t("正在录音 %@ · %.0f dB"), Formatters.duration(elapsed), peakDb))
            }
        }
        NotificationCenter.default.addObserver(self, selector: #selector(onEngineState), name: .engineStateChanged, object: nil)
        refresh()
    }

    @objc private func onEngineState() { refresh() }

    private func centerWrap(_ v: UIView) -> UIView {
        let w = UIView()
        w.translatesAutoresizingMaskIntoConstraints = false
        // The wrapped view must opt out of autoresizing, otherwise a UIStackView
        // keeps its own autoresizing constraints and collapses to zero height.
        v.translatesAutoresizingMaskIntoConstraints = false
        w.addSubview(v)
        NSLayoutConstraint.activate([
            v.centerXAnchor.constraint(equalTo: w.centerXAnchor),
            v.topAnchor.constraint(equalTo: w.topAnchor),
            v.bottomAnchor.constraint(equalTo: w.bottomAnchor),
            v.leadingAnchor.constraint(greaterThanOrEqualTo: w.leadingAnchor),
            v.trailingAnchor.constraint(lessThanOrEqualTo: w.trailingAnchor),
        ])
        return w
    }

    private func setupLayout() {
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
            content.topAnchor.constraint(equalTo: scroll.topAnchor, constant: 2),
            content.leadingAnchor.constraint(equalTo: scroll.leadingAnchor, constant: 18),
            content.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -36),
            content.bottomAnchor.constraint(equalTo: scroll.bottomAnchor, constant: -24),
        ])

        // 0. brand bar (VINCHAM wordmark + V mark)
        let bImg = UIImageView(image: UIImage(named: "BrandMark"))
        bImg.contentMode = .scaleAspectFit
        bImg.layer.cornerRadius = 6
        bImg.clipsToBounds = true
        bImg.translatesAutoresizingMaskIntoConstraints = false
        bImg.widthAnchor.constraint(equalToConstant: 26).isActive = true
        bImg.heightAnchor.constraint(equalToConstant: 26).isActive = true
        let bWord = UILabel()
        bWord.attributedText = NSAttributedString(string: "VINCHAM", attributes: [
            .kern: 3.0,
            .font: UIFont.systemFont(ofSize: 15, weight: .semibold),
            .foregroundColor: UIColor.white,
        ])
        let bRow = UIStackView(arrangedSubviews: [bImg, bWord])
        bRow.axis = .horizontal
        bRow.alignment = .center
        bRow.spacing = 8
        content.addArrangedSubview(centerWrap(bRow))

        // 1. title + guide button
        let titleL = vLabel(L10n.t("现场录音"), .systemFont(ofSize: 27, weight: .bold), Theme.text)
        let subL = vLabel(L10n.t("监听外放 · 高增益抓弱声 · 后台可录"), .systemFont(ofSize: 12), Theme.sub)
        let tv = vStack(.vertical, spacing: 3)
        tv.addArrangedSubview(titleL)
        tv.addArrangedSubview(subL)

        let guide = vButton(L10n.t("录制指南"), font: .systemFont(ofSize: 13, weight: .semibold), color: Theme.text)
        guide.layer.borderWidth = 1
        guide.layer.borderColor = Theme.line.cgColor
        guide.contentEdgeInsets = UIEdgeInsets(top: 8, left: 12, bottom: 8, right: 12)
        vOn(guide) { [weak self] _ in self?.showGuide() }

        let titleRow = UIStackView(arrangedSubviews: [tv, guide])
        titleRow.axis = .horizontal
        titleRow.alignment = .center
        titleRow.spacing = 10
        content.addArrangedSubview(titleRow)

        // 4. orb
        orb.onTap = { [weak self] in self?.toggleRecord() }
        content.addArrangedSubview(centerWrap(orb))

        // 4b. live spectrum under the orb
        let specWrap = UIView()
        specWrap.translatesAutoresizingMaskIntoConstraints = false
        specWrap.addSubview(spectrum)
        NSLayoutConstraint.activate([
            specWrap.heightAnchor.constraint(equalToConstant: 46),
            // SpectrumView draws with Core Graphics and has no intrinsic content
            // size, so without a width the wrapper collapses and nothing is
            // drawn. Pin it to the scroll view's content guide rather than to
            // the parent stack: referencing the stack we are being added to
            // creates a circular constraint and NSISEngine throws.
            specWrap.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -36),
            spectrum.leadingAnchor.constraint(equalTo: specWrap.leadingAnchor, constant: 24),
            spectrum.trailingAnchor.constraint(equalTo: specWrap.trailingAnchor, constant: -24),
            spectrum.topAnchor.constraint(equalTo: specWrap.topAnchor),
            spectrum.bottomAnchor.constraint(equalTo: specWrap.bottomAnchor),
        ])
        content.addArrangedSubview(specWrap)

        // 5. mode toggle
        modeControl.backgroundColor = Theme.card
        modeControl.selectedSegmentTintColor = Theme.cardHi
        modeControl.setTitleTextAttributes([.foregroundColor: UIColor.white, .font: UIFont.systemFont(ofSize: 13, weight: .semibold)], for: .selected)
        modeControl.setTitleTextAttributes([.foregroundColor: Theme.sub, .font: UIFont.systemFont(ofSize: 13, weight: .medium)], for: .normal)
        modeControl.addTarget(self, action: #selector(modeChanged), for: .valueChanged)
        content.addArrangedSubview(centerWrap(modeControl))
        modeControl.widthAnchor.constraint(equalToConstant: 246).isActive = true

        // 5b. live transcript card (only while transcribing)
        liveLabel.numberOfLines = 0
        let lHead = UIStackView(arrangedSubviews: [vLabel(L10n.t("实时转写"), .systemFont(ofSize: 13, weight: .semibold), Theme.jade), UIView()])
        lHead.axis = .horizontal
        let lInner = vStack(.vertical, spacing: 8)
        lInner.addArrangedSubview(lHead)
        lInner.addArrangedSubview(liveLabel)
        liveCard.addSubview(lInner)
        NSLayoutConstraint.activate([
            lInner.topAnchor.constraint(equalTo: liveCard.topAnchor, constant: 12),
            lInner.leadingAnchor.constraint(equalTo: liveCard.leadingAnchor, constant: 14),
            lInner.trailingAnchor.constraint(equalTo: liveCard.trailingAnchor, constant: -14),
            lInner.bottomAnchor.constraint(equalTo: liveCard.bottomAnchor, constant: -12),
        ])
        liveCard.isHidden = true
        content.insertArrangedSubview(liveCard, at: content.arrangedSubviews.firstIndex(of: listCard) ?? 0)

        // 5c. mark button while recording
        markButton.contentEdgeInsets = UIEdgeInsets(top: 9, left: 16, bottom: 9, right: 16)
        markButton.layer.cornerRadius = 10
        markButton.isHidden = true
        vOn(markButton) { [weak self] _ in self?.dropMark() }

        pauseButton.contentEdgeInsets = UIEdgeInsets(top: 9, left: 16, bottom: 9, right: 16)
        pauseButton.layer.cornerRadius = 10
        pauseButton.layer.borderWidth = 1
        pauseButton.layer.borderColor = Theme.line.cgColor
        pauseButton.isHidden = true
        vOn(pauseButton) { [weak self] _ in self?.togglePause() }

        let ctrlRow = UIStackView(arrangedSubviews: [markButton, pauseButton])
        ctrlRow.axis = .horizontal
        ctrlRow.spacing = 10
        ctrlRow.alignment = .center
        let ctrlWrap = centerWrap(ctrlRow)
        ctrlWrap.isHidden = true
        self.ctrlRow = ctrlWrap
        content.insertArrangedSubview(ctrlWrap, at: content.arrangedSubviews.firstIndex(of: listCard) ?? 0)

        // 6. my recordings card
        content.addArrangedSubview(listCard)
        let inner = vStack(.vertical, spacing: 0)
        let head = UIStackView(arrangedSubviews: [vLabel(L10n.t("我的录音"), .systemFont(ofSize: 17, weight: .bold), Theme.text), countLabel])
        head.axis = .horizontal
        head.distribution = .equalSpacing
        head.alignment = .center
        inner.addArrangedSubview(head)
        inner.addArrangedSubview(listStack)
        listCard.addSubview(inner)
        NSLayoutConstraint.activate([
            inner.topAnchor.constraint(equalTo: listCard.topAnchor, constant: 14),
            inner.leadingAnchor.constraint(equalTo: listCard.leadingAnchor, constant: 16),
            inner.trailingAnchor.constraint(equalTo: listCard.trailingAnchor, constant: -16),
            inner.bottomAnchor.constraint(equalTo: listCard.bottomAnchor, constant: -6),
        ])

        // 7. three tiles
        let t1 = TileButton(icon: "plus", title: L10n.t("添加录音"), subtitle: L10n.t("录制新的录音"))
        vOn(t1) { [weak self] _ in self?.toggleRecord() }
        let t2 = TileButton(icon: "play.fill", title: L10n.t("测试录音"), subtitle: L10n.t("试听最近的录音"))
        vOn(t2) { [weak self] _ in self?.playLatest() }
        let t3 = TileButton(icon: "trash", title: L10n.t("删除录音"), subtitle: L10n.t("移除最近录音"))
        vOn(t3) { [weak self] _ in self?.deleteLatest() }
        let tiles = UIStackView(arrangedSubviews: [t1, t2, t3])
        tiles.axis = .horizontal
        tiles.spacing = 10
        tiles.distribution = .fillEqually
        content.addArrangedSubview(tiles)
    }

    // MARK: - Actions

    @objc private func modeChanged() {
        Prefs.mode = modeControl.selectedSegmentIndex == 0 ? .monitor : .recordOnly
        Prefs.applyToEngine()
    }

    private func toggleRecord() {
        if engine.isRecording {
            let url = engine.stop()
            refresh()
            if let url = url, Prefs.autoEnhance {
                let sz = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                if sz > 16000 { runEnhance(url: url) }
            }
        } else {
            Prefs.applyToEngine()
            engine.start { [weak self] err in
                guard let self = self else { return }
                if let err = err {
                    self.showAlert(L10n.t("无法开始录音"), err)
                } else {
                    self.orb.setRecording(true)
                    self.markCount = 0
                }
            }
        }
    }

    private func togglePause() {
        if engine.isPaused {
            _ = engine.resume()
            orb.setHint(L10n.t("继续录音…"))
        } else {
            _ = engine.pause()
            orb.setHint(L10n.t("已暂停 · 再点「继续」恢复"))
        }
        refresh()
    }

    private func dropMark() {
        let t = engine.addMark()
        markCount = engine.currentMarks.count
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        orb.setHint(L10n.f("已标记 %@", Formatters.duration(t)))
        refresh()
    }

    private func runEnhance(url: URL) {
        orb.setHint(L10n.t("正在做 FFT 降噪与提电平…"))
        engine.enhance(url: url, noiseReductionDb: Prefs.nrDb, targetLevelDb: Prefs.targetDb) { [weak self] out in
            guard let self = self else { return }
            self.orb.setHint(L10n.t("点击按钮开始录制"))
            if out == nil {
                self.showAlert(L10n.t("降噪提电平失败"), L10n.t("未能生成增强版，原声已保存。"))
            }
            self.refresh()
        }
    }

    private func togglePlay(_ item: RecordingItem) {
        if engine.playingURL == item.url {
            engine.stopPlayback()
            refresh()
            return
        }
        if let err = engine.play(url: item.url) {
            showAlert(L10n.t("播放失败"), err)
        } else {
        }
        refresh()
    }

    private func playLatest() {
        guard let item = engine.listRecordings().first(where: { !$0.isClean }) ?? engine.listRecordings().first else {
            showAlert(L10n.t("还没有录音"), L10n.t("先点圆形麦克风按钮录一段吧。"))
            return
        }
        togglePlay(item)
    }

    private func deleteLatest() {
        guard let item = engine.listRecordings().first else { return }
        let a = UIAlertController(title: L10n.t("删除录音？"), message: L10n.f("%@ 及其增强版会被移除。", Formatters.prettyName(item)), preferredStyle: .alert)
        a.addAction(UIAlertAction(title: L10n.t("删除"), style: .destructive) { [weak self] _ in
            RecorderEngine.shared.delete(url: item.url)
            self?.refresh()
        })
        a.addAction(UIAlertAction(title: L10n.t("取消"), style: .cancel))
        present(a, animated: true)
    }

    private func showGuide() {
        showAlert(L10n.t("录制指南"), L10n.t("1. 选模式：「监听外放」可实时外放并录音；「纯录音」最灵敏、适合放远处。\n2. 点圆形麦克风按钮开始，再点一次停止。\n3. 锁屏或切到其它 App 仍会继续录制（后台录音）。\n4. 停止后自动生成「降噪增强」版，原声也会保留。\n5. 插耳机可避免外放回响；外接麦克风在「麦克风」页选择。\n6. WAV 文件可在「文件」App →「Vincham」找到。"))
    }

    // MARK: - Refresh

    func refresh() {
        Prefs.applyToEngine()
        modeControl.selectedSegmentIndex = Prefs.mode == .monitor ? 0 : 1
        if !engine.isRecording && engine.playingURL == nil {
            orb.setRecording(false)
        }
        if engine.isRecording != spectrum.active {
            if engine.isRecording { spectrum.startAnimating() } else { spectrum.stopAnimating() }
        }

        let recording = engine.isRecording
        ctrlRow?.isHidden = !recording
        pauseButton.setTitle(engine.isPaused ? L10n.t("继续") : L10n.t("暂停"), for: .normal)
        markButton.isHidden = !recording || engine.isPaused
        markButton.setTitle(markCount > 0 ? L10n.f("打标记 · %@", "\(markCount)") : L10n.t("打标记"), for: .normal)
        if !recording { markCount = engine.currentMarks.count }
        let text = LiveTranscriber.shared.currentText
        liveCard.isHidden = !(recording && Prefs.liveTranscribe)
        liveLabel.text = text.isEmpty ? L10n.t("正在听…（离线识别，不会上传）") : text

        let items = engine.listRecordings()
        let originals = items.filter { !$0.isClean }.count
        countLabel.text = L10n.f("%@ 段", "\(originals)")

        listStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let top = Array(items.prefix(2))
        if top.isEmpty {
            let empty = vLabel(L10n.t("还没有录音。点上方按钮开始第一段。"), .systemFont(ofSize: 13), Theme.faint)
            empty.translatesAutoresizingMaskIntoConstraints = false
            let wrap = UIView()
            wrap.addSubview(empty)
            NSLayoutConstraint.activate([
                empty.topAnchor.constraint(equalTo: wrap.topAnchor, constant: 14),
                empty.bottomAnchor.constraint(equalTo: wrap.bottomAnchor, constant: -10),
                empty.leadingAnchor.constraint(equalTo: wrap.leadingAnchor),
                empty.trailingAnchor.constraint(equalTo: wrap.trailingAnchor),
            ])
            listStack.addArrangedSubview(wrap)
        } else {
            for item in top {
                let row = RecordingRowView(
                    title: (item.isClean ? L10n.t("降噪增强 · ") : L10n.t("原声 · ")) + Formatters.prettyName(item),
                    subtitle: L10n.f("录制于 %@ · %@", Formatters.dateTime.string(from: item.created), Formatters.size(item.size)),
                    isClean: item.isClean,
                    playing: engine.playingURL == item.url,
                    onPlay: { [weak self] in self?.togglePlay(item) },
                    onMore: { [weak self] in
                        self?.showRecordingMenu(item) { self?.refresh() }
                    }
                )
                listStack.addArrangedSubview(row)
            }
        }
    }
}
