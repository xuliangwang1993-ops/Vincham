import Foundation
import Speech
import AVFoundation
import UIKit

/// Offline Chinese digit recogniser for the TOTP read-out.
///
/// Uses SFSpeechRecognizer with `requiresOnDeviceRecognition = true` so no
/// network is used. The recogniser returns Chinese words for digits
/// ("四八二九一三"); `ChineseDigits.digits(from:)` converts them to "482913".
final class VoiceDigitsRecognizer {
    static let shared = VoiceDigitsRecognizer()

    private var recognizer: SFSpeechRecognizer?
    private var audioEngine: AVAudioEngine?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var timeoutWork: DispatchWorkItem?
    private var finished = false
    private var finishHandler: ((String) -> Void)?

    private(set) var lastErrorMessage: String?

    /// Requests speech + microphone permission. Completion is on the main queue.
    static func requestAuthorization(_ completion: @escaping (Bool) -> Void) {
        SFSpeechRecognizer.requestAuthorization { speechStatus in
            guard speechStatus == .authorized else {
                DispatchQueue.main.async { completion(false) }
                return
            }
            AVAudioSession.sharedInstance().requestRecordPermission { micOK in
                DispatchQueue.main.async { completion(micOK) }
            }
        }
    }

    /// Starts listening; `onDigits` is called once with the digit string ("" on failure).
    func listen(timeoutSeconds: TimeInterval = 8, onLive: ((String) -> Void)? = nil, onDigits: @escaping (String) -> Void) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.finished = false
            self.lastErrorMessage = nil

            let locale = Locale(identifier: "zh-CN")
            if self.recognizer == nil {
                self.recognizer = SFSpeechRecognizer(locale: locale)
            }
            guard let recognizer = self.recognizer, recognizer.isAvailable else {
                self.lastErrorMessage = "系统语音识别不可用（可能还没下载中文听写模型）"
                onDigits("")
                return
            }

            do {
                try self.startSession(recognizer: recognizer, timeoutSeconds: timeoutSeconds, onLive: onLive, onDigits: onDigits)
            } catch {
                self.lastErrorMessage = error.localizedDescription
                onDigits("")
            }
        }
    }

    private func startSession(recognizer: SFSpeechRecognizer, timeoutSeconds: TimeInterval, onLive: ((String) -> Void)?, onDigits: @escaping (String) -> Void) throws {
        let engine = AVAudioEngine()
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record, mode: .measurement, options: .duckOthers)
        try session.setActive(true, options: .notifyOthersOnDeactivation)

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.requiresOnDeviceRecognition = true
        request.taskHint = .dictation

        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak request] buffer, _ in
            request?.append(buffer)
        }

        engine.prepare()
        try engine.start()

        self.audioEngine = engine
        self.request = request

        var best = ""
        var didFinish = false

        // All cleanup runs on the main queue so removeTapOnBus can never race
        // with installTap/engine.stop and is invoked at most once.
        let finish: (String) -> Void = { [weak self] digits in
            DispatchQueue.main.async {
                guard let self = self, !didFinish else { return }
                didFinish = true
                self.finished = true
                self.timeoutWork?.cancel()
                self.task?.cancel()
                self.task = nil
                if let e = self.audioEngine {
                    e.inputNode.removeTap(onBus: 0)
                    e.stop()
                }
                self.audioEngine = nil
                self.request = nil
                try? session.setActive(false, options: .notifyOthersOnDeactivation)
                onDigits(digits)
            }
        }

        self.finishHandler = finish
        let work = DispatchWorkItem { finish(best) }
        self.timeoutWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + timeoutSeconds, execute: work)

        self.task = recognizer.recognitionTask(with: request) { result, error in
            if let result = result {
                let text = result.bestTranscription.formattedString
                if let live = onLive {
                    DispatchQueue.main.async { live(text) }
                }
                let digits = ChineseDigits.digits(from: text)
                if digits.count > best.count { best = digits }
                if best.count >= 6 {
                    finish(String(best.prefix(6)))
                }
            }
            if error != nil {
                finish(best)
            }
        }
    }

    func cancel() {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.finishHandler?("")
            self.finishHandler = nil
        }
    }

}

/// Converts spoken Chinese digit words ("四八二九一三") into ASCII digits.
enum ChineseDigits {
    static func digits(from text: String) -> String {
        let map: [Character: Character] = [
            "零": "0", "〇": "0", "一": "1", "二": "2", "三": "3", "四": "4",
            "五": "5", "六": "6", "七": "7", "八": "8", "九": "9",
        ]
        var out = ""
        for ch in text {
            if ch >= "0" && ch <= "9" { out.append(ch); continue }
            if let d = map[ch] { out.append(d) }
        }
        return out
    }
}
