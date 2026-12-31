import UIKit

final class LibraryViewController: UIViewController {
    private let engine = RecorderEngine.shared
    private let scroll = UIScrollView()
    private let content = vStack(.vertical, spacing: 12)
    private let listStack = vStack(.vertical, spacing: 0)
    private let countLabel = vLabel(L10n.t("0 条"), .systemFont(ofSize: 13), Theme.sub)

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Theme.bg
        NotificationCenter.default.addObserver(self, selector: #selector(refresh), name: .engineStateChanged, object: nil)
        setup()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        refresh()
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

        content.addArrangedSubview(vLabel(L10n.t("录音库"), .systemFont(ofSize: 27, weight: .bold), Theme.text))
        content.addArrangedSubview(vLabel(L10n.t("原声与降噪增强版成对保存；点「分享」可导出或发送精修。"), .systemFont(ofSize: 12), Theme.sub))

        // TrueSpectral 获客入口
        let ts = vCard()
        let tsTitle = vLabel(L10n.t("想让远处的人声更清楚？"), .systemFont(ofSize: 15, weight: .semibold), Theme.text)
        let tsSub = vLabel(L10n.t("TrueSpectral 专业音频精修 · 上传一段录音即可试听效果"), .systemFont(ofSize: 12), Theme.sub)
        let tsBtn = vButton(L10n.t("TrueSpectral 精修 →"), font: .systemFont(ofSize: 14, weight: .bold), color: .black, bg: Theme.tsAccent)
        tsBtn.contentEdgeInsets = UIEdgeInsets(top: 10, left: 14, bottom: 10, right: 14)
        tsBtn.layer.cornerRadius = 10
        vOn(tsBtn) { [weak self] _ in
            self?.openURL("https://levo.technology/truespectral/")
        }
        let tsStack = vStack(.vertical, spacing: 6)
        tsStack.addArrangedSubview(tsTitle)
        tsStack.addArrangedSubview(tsSub)
        tsStack.addArrangedSubview(tsBtn)
        ts.addSubview(tsStack)
        NSLayoutConstraint.activate([
            tsStack.topAnchor.constraint(equalTo: ts.topAnchor, constant: 14),
            tsStack.leadingAnchor.constraint(equalTo: ts.leadingAnchor, constant: 16),
            tsStack.trailingAnchor.constraint(equalTo: ts.trailingAnchor, constant: -16),
            tsStack.bottomAnchor.constraint(equalTo: ts.bottomAnchor, constant: -14),
        ])
        content.addArrangedSubview(ts)

        let head = UIStackView(arrangedSubviews: [vLabel(L10n.t("全部录音"), .systemFont(ofSize: 17, weight: .bold), Theme.text), countLabel])
        head.axis = .horizontal
        head.distribution = .equalSpacing
        content.addArrangedSubview(head)

        let card = vCard()
        let inner = vStack(.vertical, spacing: 0)
        inner.addArrangedSubview(listStack)
        card.addSubview(inner)
        NSLayoutConstraint.activate([
            inner.topAnchor.constraint(equalTo: card.topAnchor, constant: 6),
            inner.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 14),
            inner.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -14),
            inner.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -6),
        ])
        content.addArrangedSubview(card)

        content.addArrangedSubview(vLabel(L10n.t("WAV 文件也保存在「文件」App →「我的 iPhone」→「Vincham」。"), .systemFont(ofSize: 12), Theme.faint))
    }

    @objc func refresh() {
        let items = engine.listRecordings()
        countLabel.text = L10n.f("%@ 条", "\(items.count)")
        listStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        if items.isEmpty {
            let l = vLabel(L10n.t("还没有录音。到「录音」页开始第一段吧。"), .systemFont(ofSize: 13), Theme.faint)
            let wrap = UIView()
            wrap.addSubview(l)
            NSLayoutConstraint.activate([
                l.topAnchor.constraint(equalTo: wrap.topAnchor, constant: 16),
                l.bottomAnchor.constraint(equalTo: wrap.bottomAnchor, constant: -16),
                l.leadingAnchor.constraint(equalTo: wrap.leadingAnchor),
                l.trailingAnchor.constraint(equalTo: wrap.trailingAnchor),
            ])
            listStack.addArrangedSubview(wrap)
            return
        }
        for item in items.prefix(60) {
            let meta = RecordingMeta.load(for: item.url)
            var sub = "\(Formatters.dateTime.string(from: item.created)) · \(Formatters.size(item.size))"
            if meta.hasMarks { sub += L10n.f(" · %@ 个标记", "\(meta.marks.count)") }
            if meta.hasTranscript { sub += L10n.t(" · 有文字稿") }
            let row = RecordingRowView(
                title: (item.isClean ? L10n.t("降噪增强 · ") : L10n.t("原声 · ")) + Formatters.prettyName(item),
                subtitle: sub,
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

    private func togglePlay(_ item: RecordingItem) {
        if engine.playingURL == item.url {
            engine.stopPlayback()
        } else if let err = engine.play(url: item.url) {
            showAlert(L10n.t("播放失败"), err)
        }
        refresh()
    }
}
