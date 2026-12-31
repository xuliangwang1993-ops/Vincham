import AVFoundation
import Speech

/// On-device live transcription.
/// Fed with the same mono float buffers the recorder processes, so the text
/// lines up with the recording without a second audio session.
final class LiveTranscriber {
    static let shared = LiveTranscriber()

    private var recognizer: SFSpeechRecognizer?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var liveText: String = ""
    private(set) var isRunning = false
    private(set) var lastError: String?

    /// Called on the main thread whenever the transcript grows.
    var onUpdate: ((String) -> Void)?

    var authorized: Bool {
        SFSpeechRecognizer.authorizationStatus() == .authorized
    }

    func requestAuth(_ done: @escaping (Bool) -> Void) {
        SFSpeechRecognizer.requestAuthorization { status in
            DispatchQueue.main.async { done(status == .authorized) }
        }
    }

    /// Best recognizer locale for the app's current UI language.
    static func localeID() -> String {
        switch L10n.currentCode {
        case "zh-Hans": return "zh-CN"
        case "zh-Hant": return "zh-TW"
        case "ja": return "ja-JP"
        case "ko": return "ko-KR"
        default: return "en-US"
        }
    }

    var currentText: String { liveText }

    @discardableResult
    func start() -> String? {
        stop()
        lastError = nil
        liveText = ""
        guard authorized else {
            lastError = L10n.t("未授权语音识别")
            return lastError
        }
        guard let rec = SFSpeechRecognizer(locale: Locale(identifier: LiveTranscriber.localeID())) else {
            lastError = L10n.t("当前语言不支持转写")
            return lastError
        }
        guard rec.isAvailable else {
            lastError = L10n.t("语音识别暂不可用")
            return lastError
        }

        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        req.taskHint = .dictation
        if rec.supportsOnDeviceRecognition {
            req.requiresOnDeviceRecognition = true
        }

        recognizer = rec
        request = req
        isRunning = true

        task = rec.recognitionTask(with: req) { [weak self] result, error in
            guard let self = self else { return }
            if let result = result {
                let text = result.bestTranscription.formattedString
                self.liveText = text
                DispatchQueue.main.async { self.onUpdate?(text) }
            }
            if error != nil {
                self.isRunning = false
            }
        }
        return nil
    }

    /// Feed processed mono audio. Buffers are encoded immediately, so the
    /// caller may reuse its own buffer after this returns.
    func append(_ buffer: AVAudioPCMBuffer) {
        guard isRunning, let req = request else { return }
        req.append(buffer)
    }

    /// Ends the stream and returns the best transcript collected so far.
    @discardableResult
    func stop() -> String {
        let text = liveText
        if isRunning {
            request?.endAudio()
            task?.finish()
        }
        task = nil
        request = nil
        recognizer = nil
        isRunning = false
        liveText = ""
        return text
    }
}
