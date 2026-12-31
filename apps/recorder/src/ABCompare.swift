import Foundation

/// A/B 对比试听：在「原声」与「降噪增强版」之间来回切换播放。
///
/// 状态机很简单：
///   - `originalURL` / `enhancedURL`：这一对对比音频；
///   - `playingEnhanced`：当前（或最近一次）播的是哪一版。
///
/// 播放全部复用 `RecorderEngine.shared`，本类不持有 AVAudioPlayer，
/// 这样与库里的普通播放、倍速设置、音频会话配置完全一致。
final class ABComparer {

    static let shared = ABComparer()

    // MARK: - 状态

    /// 原声文件（一定存在才会 prepare 成功）。
    private(set) var originalURL: URL?
    /// 增强版文件；nil 表示这一对没法对比。
    private(set) var enhancedURL: URL?
    /// true = 当前在播（或最近播的）是增强版；false = 原声。
    private(set) var playingEnhanced: Bool = false
    /// 是否已经 prepare 过一对可对比的音频。
    var isReady: Bool { originalURL != nil && enhancedURL != nil }

    private init() {}

    // MARK: - 准备

    /// 设置要对比的一对音频。
    /// - Parameters:
    ///   - original: 原声 WAV（若传入的是 `_clean.wav`，会自动回退到同目录的原声）。
    ///   - enhanced: 增强版；传 nil 时自动按命名约定探测 `xxx_clean.wav`。
    func prepare(original: URL, enhanced: URL?) {
        let base = ABComparer.originalBaseURL(for: original)
        self.originalURL = base
        if let e = enhanced {
            self.enhancedURL = FileManager.default.fileExists(atPath: e.path) ? e : nil
        } else {
            self.enhancedURL = ABComparer.enhancedURL(for: base)
        }
        self.playingEnhanced = false
    }

    /// 清空对比对并停止播放。
    func reset() {
        RecorderEngine.shared.stopPlayback()
        originalURL = nil
        enhancedURL = nil
        playingEnhanced = false
    }

    // MARK: - 播放

    /// 切换到「另一版」并播放。
    /// - Returns: 出错时返回可展示的文案（已本地化），成功返回 nil。
    @discardableResult
    func toggle() -> String? {
        guard let original = originalURL else {
            return L10n.t("请先选择要比对的录音")
        }
        // 增强版可能已被删除 / 重新生成，播放前再确认一次。
        if let e = enhancedURL, !FileManager.default.fileExists(atPath: e.path) {
            enhancedURL = ABComparer.enhancedURL(for: original)
        }
        guard let enhanced = enhancedURL else {
            return L10n.t("这条录音还没有降噪增强版")
        }

        syncWithEngine(original: original, enhanced: enhanced)

        let target = playingEnhanced ? original : enhanced
        let willPlayEnhanced = (target == enhanced)

        // 关键：先停再播，避免两路 AVAudioPlayer 叠在一起。
        RecorderEngine.shared.stopPlayback()
        if let err = RecorderEngine.shared.play(url: target) {
            return err
        }
        // play() 内部已按 Prefs.playSpeed 设过一次 rate；这里再显式同步一次，
        // 保证用户在对比过程中改过倍速也立刻生效。
        RecorderEngine.shared.setRate(Float(Prefs.playSpeed))

        playingEnhanced = willPlayEnhanced
        return nil
    }

    /// 只停止播放，不清空对比对（切菜单、页面离开时用）。
    func stop() {
        RecorderEngine.shared.stopPlayback()
        playingEnhanced = false
    }

    /// 停止播放并清空状态。
    func stopAndClear() {
        stop()
        originalURL = nil
        enhancedURL = nil
    }

    // MARK: - 展示

    /// 当前在播的是哪一版（已本地化：「原声」/「降噪增强版」）。
    var currentLabel: String {
        playingEnhanced ? L10n.t("降噪增强版") : L10n.t("原声")
    }

    /// 下面一版会播什么（用于按钮/提示里的「切到 …」）。
    var nextLabel: String {
        playingEnhanced ? L10n.t("原声") : L10n.t("降噪增强版")
    }

    /// 当前这一版的 URL。
    var currentURL: URL? {
        playingEnhanced ? enhancedURL : originalURL
    }

    /// 引擎此刻真的在放这一对里的某个文件吗（用于菜单标题判断）。
    var isPlayingPair: Bool {
        guard let p = RecorderEngine.shared.playingURL else { return false }
        return p == originalURL || p == enhancedURL
    }

    // MARK: - 命名约定

    /// 若同目录存在 `xxx_clean.wav` 则返回它，否则 nil。
    /// 传入的已经是 `_clean.wav` 时返回 nil（它本身不是原声）。
    static func enhancedURL(for original: URL) -> URL? {
        let base = originalBaseURL(for: original)
        let dir = base.deletingLastPathComponent()
        let stem = base.deletingPathExtension().lastPathComponent
        let candidate = dir.appendingPathComponent(stem + "_clean.wav")
        guard candidate.path != base.path else { return nil }
        return FileManager.default.fileExists(atPath: candidate.path) ? candidate : nil
    }

    /// 把 `xxx_clean.wav` 归一到原声 `xxx.wav`；本来就是原声则原样返回。
    static func originalBaseURL(for url: URL) -> URL {
        let name = url.lastPathComponent
        guard name.hasSuffix("_clean.wav") else { return url }
        let stem = String(name.dropLast("_clean.wav".count))
        return url.deletingLastPathComponent().appendingPathComponent(stem + ".wav")
    }

    /// 一对里原声与增强版是否都在磁盘上。
    static func hasPair(original: URL) -> Bool {
        let base = originalBaseURL(for: original)
        guard FileManager.default.fileExists(atPath: base.path) else { return false }
        return enhancedURL(for: base) != nil
    }

    // MARK: - 内部

    /// 引擎可能被别处（普通「播放」菜单项）启动过，播放前对齐内部状态。
    private func syncWithEngine(original: URL, enhanced: URL) {
        guard let p = RecorderEngine.shared.playingURL else { return }
        if p == original {
            playingEnhanced = false
        } else if p == enhanced {
            playingEnhanced = true
        }
    }
}
