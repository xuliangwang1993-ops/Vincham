import UIKit
import AVFoundation

/// Microphone page: permission + input device selection (external microphone support).
final class MicViewController: UIViewController {
    private let engine = RecorderEngine.shared
    private let content = vStack(.vertical, spacing: 12)
    private let permCard = vCard()
    private let permLabel = vLabel("", .systemFont(ofSize: 14), Theme.text)
    private let permBtn = vButton(L10n.t("请求麦克风权限"), font: .systemFont(ofSize: 14, weight: .semibold), color: .black, bg: .white)
    private let routeLabel = vLabel("—", .systemFont(ofSize: 14), Theme.text)
    private let inputsStack = vStack(.vertical, spacing: 0)
    private let autoSwitch = UISwitch()
    private let scroll = UIScrollView()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Theme.bg
        setup()
        NotificationCenter.default.addObserver(self, selector: #selector(refresh), name: .engineStateChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(refresh), name: AVAudioSession.routeChangeNotification, object: nil)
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

        content.addArrangedSubview(vLabel(L10n.t("麦克风"), .systemFont(ofSize: 27, weight: .bold), Theme.text))
        content.addArrangedSubview(vLabel(L10n.t("外接麦克风 · 输入设备 · 录音权限"), .systemFont(ofSize: 12), Theme.sub))

        // Permission card
        permLabel.numberOfLines = 0
        permBtn.contentEdgeInsets = UIEdgeInsets(top: 9, left: 14, bottom: 9, right: 14)
        permBtn.layer.cornerRadius = 10
        vOn(permBtn) { [weak self] _ in self?.permTapped() }
        let ps = vStack(.vertical, spacing: 8)
        ps.addArrangedSubview(vLabel(L10n.t("录音权限"), .systemFont(ofSize: 15, weight: .semibold), Theme.text))
        ps.addArrangedSubview(permLabel)
        ps.addArrangedSubview(permBtn)
        permCard.addSubview(ps)
        NSLayoutConstraint.activate([
            ps.topAnchor.constraint(equalTo: permCard.topAnchor, constant: 14),
            ps.leadingAnchor.constraint(equalTo: permCard.leadingAnchor, constant: 16),
            ps.trailingAnchor.constraint(equalTo: permCard.trailingAnchor, constant: -16),
            ps.bottomAnchor.constraint(equalTo: permCard.bottomAnchor, constant: -14),
        ])
        content.addArrangedSubview(permCard)

        // Current route
        let rc = vCard()
        let rs = vStack(.vertical, spacing: 6)
        rs.addArrangedSubview(vLabel(L10n.t("当前音频通道"), .systemFont(ofSize: 15, weight: .semibold), Theme.text))
        rs.addArrangedSubview(routeLabel)
        rs.addArrangedSubview(vLabel(L10n.t("插耳机时：用耳机听，仍用手机/外接麦克风拾音；没耳机时：强制扬声器外放。"), .systemFont(ofSize: 12), Theme.sub))
        rc.addSubview(rs)
        NSLayoutConstraint.activate([
            rs.topAnchor.constraint(equalTo: rc.topAnchor, constant: 14),
            rs.leadingAnchor.constraint(equalTo: rc.leadingAnchor, constant: 16),
            rs.trailingAnchor.constraint(equalTo: rc.trailingAnchor, constant: -16),
            rs.bottomAnchor.constraint(equalTo: rc.bottomAnchor, constant: -14),
        ])
        content.addArrangedSubview(rc)

        // Input selection
        let ic = vCard()
        let isv = vStack(.vertical, spacing: 8)
        isv.addArrangedSubview(vLabel(L10n.t("输入设备"), .systemFont(ofSize: 15, weight: .semibold), Theme.text))

        let autoRow = UIStackView(arrangedSubviews: [
            vLabel(L10n.t("自动优先外接麦克风"), .systemFont(ofSize: 14), Theme.text),
            autoSwitch
        ])
        autoRow.axis = .horizontal
        autoRow.alignment = .center
        autoRow.distribution = .equalSpacing
        autoSwitch.isOn = Prefs.autoExternalMic
        vOn(autoSwitch, .valueChanged) { [weak self] _ in
            guard let self = self else { return }
            Prefs.autoExternalMic = self.autoSwitch.isOn
            Prefs.applyToEngine()
            self.refresh()
        }
        isv.addArrangedSubview(autoRow)
        isv.addArrangedSubview(vLabel(L10n.t("开启后：插上 USB-C / Lightning 外接麦自动使用它；否则用内置麦克风。也可以手动指定："), .systemFont(ofSize: 12), Theme.sub))
        isv.addArrangedSubview(inputsStack)
        ic.addSubview(isv)
        NSLayoutConstraint.activate([
            isv.topAnchor.constraint(equalTo: ic.topAnchor, constant: 14),
            isv.leadingAnchor.constraint(equalTo: ic.leadingAnchor, constant: 16),
            isv.trailingAnchor.constraint(equalTo: ic.trailingAnchor, constant: -16),
            isv.bottomAnchor.constraint(equalTo: ic.bottomAnchor, constant: -14),
        ])
        content.addArrangedSubview(ic)

        content.addArrangedSubview(vLabel(L10n.t("支持：USB-C / Lightning 数字麦克风、3.5mm 领夹麦、蓝牙耳机麦克风、内置麦克风。"), .systemFont(ofSize: 12), Theme.faint))
    }

    private func permTapped() {
        if engine.micPermission == .granted {
            if let url = URL(string: UIApplication.openSettingsURLString) {
                UIApplication.shared.open(url, options: [:], completionHandler: nil)
            }
            return
        }
        engine.requestMicPermission { [weak self] _ in self?.refresh() }
    }

    @objc func refresh() {
        // Permission state
        switch engine.micPermission {
        case .granted:
            permLabel.text = L10n.t("已授权：Vincham 可以使用麦克风录音。")
            permBtn.setTitle(L10n.t("打开系统设置"), for: .normal)
        case .denied:
            permLabel.text = L10n.t("已拒绝：请到「设置 → Vincham → 麦克风」开启。")
            permBtn.setTitle(L10n.t("打开系统设置"), for: .normal)
        default:
            permLabel.text = L10n.t("尚未授权。")
            permBtn.setTitle(L10n.t("请求麦克风权限"), for: .normal)
        }

        // Session must be active to enumerate inputs.
        engine.activateSessionForListing()
        routeLabel.text = L10n.f("输入：%@\n输出：%@", engine.currentInputName(), engine.currentOutputName())

        autoSwitch.isOn = Prefs.autoExternalMic

        // Rebuild input list: 自动 + each available input
        inputsStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        inputsStack.addArrangedSubview(inputRow(title: L10n.t("自动"), subtitle: L10n.t("按规则选择"), selected: Prefs.preferredInputUID == nil) { [weak self] in
            Prefs.preferredInputUID = nil
            Prefs.applyToEngine()
            self?.refresh()
        })
        for inp in engine.availableInputs() {
            let typeName: String
            switch inp.portType {
            case .builtInMic: typeName = L10n.t("内置")
            case .usbAudio: typeName = L10n.t("USB 外接")
            case .lineIn: typeName = "Line-in"
            case .headsetMic: typeName = L10n.t("耳机麦")
            case .bluetoothHFP: typeName = L10n.t("蓝牙")
            default: typeName = inp.portType.rawValue
            }
            let selected = Prefs.preferredInputUID == inp.uid
            inputsStack.addArrangedSubview(inputRow(
                title: inp.name,
                subtitle: "\(typeName)\(inp.isExternal ? L10n.t(" · 外接") : "")",
                selected: selected
            ) { [weak self] in
                Prefs.preferredInputUID = inp.uid
                Prefs.applyToEngine()
                self?.refresh()
            })
        }
    }

    private func inputRow(title: String, subtitle: String, selected: Bool, onTap: @escaping () -> Void) -> UIView {
        let b = UIControl()
        b.translatesAutoresizingMaskIntoConstraints = false
        let t = vLabel(title, .systemFont(ofSize: 14, weight: selected ? .semibold : .regular), Theme.text)
        let s = vLabel(subtitle, .systemFont(ofSize: 11), Theme.sub)
        let vv = vStack(.vertical, spacing: 1)
        vv.addArrangedSubview(t)
        vv.addArrangedSubview(s)
        let check = vIcon(selected ? "checkmark.circle.fill" : "circle", size: 18, color: selected ? Theme.jade : Theme.faint)
        let row = UIStackView(arrangedSubviews: [vv, check])
        row.axis = .horizontal
        row.alignment = .center
        row.distribution = .equalSpacing
        row.isUserInteractionEnabled = false
        b.addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: b.topAnchor, constant: 8),
            row.bottomAnchor.constraint(equalTo: b.bottomAnchor, constant: -8),
            row.leadingAnchor.constraint(equalTo: b.leadingAnchor),
            row.trailingAnchor.constraint(equalTo: b.trailingAnchor),
        ])
        vOn(b) { _ in onTap() }
        return b
    }
}
