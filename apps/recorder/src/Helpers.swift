import UIKit
import ObjectiveC

enum Formatters {
    static let dateTime: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy/MM/dd HH:mm"
        return f
    }()

    static func prettyName(_ item: RecordingItem) -> String {
        var s = item.name
        s = s.replacingOccurrences(of: "Vincham_", with: "")
        s = s.replacingOccurrences(of: "_clean.wav", with: "")
        s = s.replacingOccurrences(of: ".wav", with: "")
        guard s.count >= 15 else { return item.name }
        let a = Array(s)
        let y = String(a[0..<4]), mo = String(a[4..<6]), da = String(a[6..<8])
        let hh = String(a[9..<11]), mi = String(a[11..<13]), se = String(a[13..<15])
        return "\(y)-\(mo)-\(da) \(hh):\(mi):\(se)"
    }

    static func size(_ b: Int64) -> String {
        if b >= 1_048_576 { return String(format: "%.1f MB", Double(b) / 1_048_576.0) }
        if b >= 1024 { return String(format: "%.0f KB", Double(b) / 1024.0) }
        return "\(b) B"
    }

    static func duration(_ s: Double) -> String {
        let t = Int(max(0, s))
        return String(format: "%02d:%02d", t / 60, t % 60)
    }
}

extension UIViewController {
    func showAlert(_ title: String, _ message: String) {
        let a = UIAlertController(title: title, message: message, preferredStyle: .alert)
        a.addAction(UIAlertAction(title: L10n.t("好"), style: .default))
        present(a, animated: true)
    }

    /// Common menu for a recording row: play / enhance / share / delete.
    func showRecordingMenu(_ item: RecordingItem, onChanged: @escaping () -> Void) {
        let engine = RecorderEngine.shared
        let sheet = UIAlertController(title: nil, message: item.isClean ? L10n.t("降噪增强版") : L10n.t("原声"), preferredStyle: .actionSheet)
        sheet.addAction(UIAlertAction(title: L10n.t("播放"), style: .default) { _ in
            _ = engine.play(url: item.url)
            onChanged()
        })
        if !item.isClean {
            sheet.addAction(UIAlertAction(title: L10n.t("降噪提电平 → 生成增强版"), style: .default) { _ in
                engine.enhance(url: item.url, noiseReductionDb: Prefs.nrDb, targetLevelDb: Prefs.targetDb) { _ in
                    onChanged()
                }
            })
        }
        let meta = RecordingMeta.load(for: item.url)
        if meta.hasTranscript {
            sheet.addAction(UIAlertAction(title: L10n.t("查看文字稿"), style: .default) { [weak self] _ in
                let a = UIAlertController(title: L10n.t("文字稿"), message: meta.transcript, preferredStyle: .alert)
                a.addAction(UIAlertAction(title: L10n.t("拷贝"), style: .default) { _ in
                    UIPasteboard.general.string = meta.transcript
                })
                a.addAction(UIAlertAction(title: L10n.t("好"), style: .cancel))
                self?.present(a, animated: true)
            })
        }
        if meta.hasMarks {
            sheet.addAction(UIAlertAction(title: L10n.f("标记（%@ 个）", "\(meta.marks.count)"), style: .default) { [weak self] _ in
                let list = meta.marks.map { Formatters.duration($0) }.joined(separator: " · ")
                self?.showAlert(L10n.t("录音标记"), list)
            })
        }
        sheet.addAction(UIAlertAction(title: L10n.f("复听速度（现在 %@）", speedName(Prefs.playSpeed)), style: .default) { [weak self] _ in
            let pick = UIAlertController(title: L10n.t("复听速度"), message: nil, preferredStyle: .actionSheet)
            for s in [0.75, 1.0, 1.25, 1.5, 2.0] {
                pick.addAction(UIAlertAction(title: speedName(s), style: .default) { _ in
                    Prefs.playSpeed = s
                    engine.setRate(Float(s))
                    onChanged()
                })
            }
            pick.addAction(UIAlertAction(title: L10n.t("取消"), style: .cancel))
            self?.present(pick, animated: true)
        })
        sheet.addAction(UIAlertAction(title: L10n.t("导出 M4A（压缩，便于发送）"), style: .default) { [weak self] _ in
            guard let self = self else { return }
            engine.exportM4A(item.url) { out, err in
                guard let out = out else {
                    self.showAlert(L10n.t("导出失败"), err ?? "")
                    return
                }
                let vc = UIActivityViewController(activityItems: [out], applicationActivities: nil)
                if let pop = vc.popoverPresentationController {
                    pop.sourceView = self.view
                    pop.sourceRect = CGRect(x: self.view.bounds.midX, y: self.view.bounds.midY, width: 0, height: 0)
                }
                self.present(vc, animated: true)
            }
        })
        sheet.addAction(UIAlertAction(title: L10n.t("分享原始 WAV"), style: .default) { [weak self] _ in
            guard let self = self else { return }
            let vc = UIActivityViewController(activityItems: [item.url], applicationActivities: nil)
            if let pop = vc.popoverPresentationController {
                pop.sourceView = self.view
                pop.sourceRect = CGRect(x: self.view.bounds.midX, y: self.view.bounds.midY, width: 0, height: 0)
            }
            self.present(vc, animated: true)
        })
        sheet.addAction(UIAlertAction(title: L10n.t("删除"), style: .destructive) { _ in
            engine.delete(url: item.url)
            onChanged()
        })
        sheet.addAction(UIAlertAction(title: L10n.t("取消"), style: .cancel))
        present(sheet, animated: true)
    }

    func openURL(_ s: String) {
        guard let url = URL(string: s) else { return }
        UIApplication.shared.open(url, options: [:], completionHandler: nil)
    }
}

func speedName(_ s: Double) -> String {
    s == floor(s) ? String(format: "%.1f×", s) : String(format: "%.2fx", s).replacingOccurrences(of: "x", with: "×")
}

extension Notification.Name {
    static let engineStateChanged = Notification.Name("vincham.engineStateChanged")
}


private var vActionSinkKey: UInt8 = 0

final class ActionSink: NSObject {
    private let handler: (UIControl) -> Void
    init(_ handler: @escaping (UIControl) -> Void) { self.handler = handler }
    @objc func fire(_ sender: UIControl) { handler(sender) }
}

/// Selector-based closure target (avoids UIAction Swift-overlay symbol issues on this toolchain).
func vOn(_ control: UIControl, _ event: UIControl.Event = .touchUpInside, _ handler: @escaping (UIControl) -> Void) {
    let sink = ActionSink(handler)
    objc_setAssociatedObject(control, &vActionSinkKey, sink, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    control.addTarget(sink, action: #selector(ActionSink.fire(_:)), for: event)
}
