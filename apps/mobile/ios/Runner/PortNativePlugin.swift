import AVFoundation
import CoreLocation
import Flutter
import PhotosUI
import UIKit
import Vision

/// Native iOS bridge for Vincham Port:
/// - vincham.port/deep_link (initial/warm vincham://port/... URLs + return-to-app URL launcher)
/// - vincham.port/media (16kHz mono PCM16 WAV recording + Vision QR/OCR on camera/gallery images + coarse city)
/// - vincham.port/credential_sync (syncs TOTP accounts to App Group for iOS 18+ ASCredentialProviderExtension)
final class PortNativePlugin: NSObject, PHPickerViewControllerDelegate, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
  static let shared = PortNativePlugin()

  private static let appGroupSuite = "group.com.soundtitle.soundtitle"
  private static let syncedAccountsKey = "vincham.port.autofill_totp_accounts_v1"

  private var deepLinkChannel: FlutterMethodChannel?
  private var mediaChannel: FlutterMethodChannel?
  private var credentialSyncChannel: FlutterMethodChannel?

  private var initialDeepLink: String?
  private var audioRecorder: AVAudioRecorder?
  private var recordingUrl: URL?
  private var pendingImageResult: FlutterResult?

  func register(with messenger: FlutterBinaryMessenger) {
    let dl = FlutterMethodChannel(name: "vincham.port/deep_link", binaryMessenger: messenger)
    dl.setMethodCallHandler { [weak self] call, result in
      self?.handleDeepLinkCall(call, result: result)
    }
    self.deepLinkChannel = dl

    let media = FlutterMethodChannel(name: "vincham.port/media", binaryMessenger: messenger)
    media.setMethodCallHandler { [weak self] call, result in
      self?.handleMediaCall(call, result: result)
    }
    self.mediaChannel = media

    let cred = FlutterMethodChannel(name: "vincham.port/credential_sync", binaryMessenger: messenger)
    cred.setMethodCallHandler { [weak self] call, result in
      self?.handleCredentialSyncCall(call, result: result)
    }
    self.credentialSyncChannel = cred
  }

  /// Called by AppDelegate / SceneDelegate when a vincham://port/... URL opens the app.
  @discardableResult
  func handleIncomingUrl(_ url: URL) -> Bool {
    guard url.scheme?.lowercased() == "vincham" else { return false }
    let raw = url.absoluteString
    if let ch = deepLinkChannel {
      DispatchQueue.main.async {
        ch.invokeMethod("onDeepLink", arguments: raw)
      }
    } else {
      initialDeepLink = raw
    }
    return true
  }

  private func handleDeepLinkCall(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "getInitialLink":
      let link = initialDeepLink
      initialDeepLink = nil
      result(link)
    case "openUrl":
      guard let args = call.arguments as? [String: Any],
            let raw = args["url"] as? String,
            let url = URL(string: raw) else {
        result(false)
        return
      }
      DispatchQueue.main.async {
        UIApplication.shared.open(url, options: [:]) { ok in
          result(ok)
        }
      }
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func handleMediaCall(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "startRecording":
      startWavRecording(result: result)
    case "stopRecording":
      stopWavRecording(result: result)
    case "scanImage":
      let args = call.arguments as? [String: Any]
      let fromCamera = (args?["source"] as? String) == "camera"
      presentImagePicker(fromCamera: fromCamera, result: result)
    case "getCoarseLocation":
      // Only return coarse location if OS permission is already granted; never prompt unexpectedly.
      let status = CLLocationManager().authorizationStatus
      if status == .authorizedWhenInUse || status == .authorizedAlways {
        result(TimeZone.current.identifier)
      } else {
        result("")
      }
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func handleCredentialSyncCall(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard call.method == "syncAccounts",
          let args = call.arguments as? [String: Any],
          let accounts = args["accounts"] as? [[String: Any]] else {
      result(false)
      return
    }
    let defaults = UserDefaults(suiteName: Self.appGroupSuite) ?? .standard
    if let data = try? JSONSerialization.data(withJSONObject: accounts, options: []) {
      defaults.set(data, forKey: Self.syncedAccountsKey)
      defaults.synchronize()
      result(true)
    } else {
      result(false)
    }
  }

  // MARK: - PCM16 WAV Recording (16kHz mono for STT + SpeechBrain)

  private func startWavRecording(result: @escaping FlutterResult) {
    let session = AVAudioSession.sharedInstance()
    session.requestRecordPermission { [weak self] granted in
      DispatchQueue.main.async {
        guard let self else { return }
        if !granted {
          result(["ok": false, "message": "请在系统设置中允许 Vincham 使用麦克风"])
          return
        }
        do {
          try session.setCategory(.playAndRecord, mode: .measurement, options: [.defaultToSpeaker, .allowBluetooth])
          try session.setActive(true)
          let url = FileManager.default.temporaryDirectory.appendingPathComponent("port_verify_\(UUID().uuidString).wav")
          let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatLinearPCM),
            AVSampleRateKey: 16000.0,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
          ]
          let recorder = try AVAudioRecorder(url: url, settings: settings)
          recorder.prepareToRecord()
          recorder.record()
          self.audioRecorder = recorder
          self.recordingUrl = url
          result(["ok": true, "message": "麦克风已开启，请清晰朗读验证码"])
        } catch {
          result(["ok": false, "message": "启动录音失败: \(error.localizedDescription)"])
        }
      }
    }
  }

  private func stopWavRecording(result: @escaping FlutterResult) {
    guard let recorder = audioRecorder, let url = recordingUrl else {
      result(["ok": false, "message": "当前未在录音"])
      return
    }
    recorder.stop()
    audioRecorder = nil
    recordingUrl = nil
    defer { try? FileManager.default.removeItem(at: url) }
    do {
      let data = try Data(contentsOf: url)
      result([
        "ok": true,
        "bytes": FlutterStandardTypedData(bytes: data),
        "message": "录音完成",
      ])
    } catch {
      result(["ok": false, "message": "读取录音文件失败: \(error.localizedDescription)"])
    }
  }

  // MARK: - Camera / Gallery QR + Vision OCR

  private func topViewController() -> UIViewController? {
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    let root = scenes.first(where: { $0.activationState == .foregroundActive })?.windows.first(where: { $0.isKeyWindow })?.rootViewController
    var top = root
    while let presented = top?.presentedViewController {
      top = presented
    }
    return top
  }

  private func presentImagePicker(fromCamera: Bool, result: @escaping FlutterResult) {
    DispatchQueue.main.async {
      guard let presenter = self.topViewController() else {
        result(["ok": false, "message": "无法打开图像选择器"])
        return
      }
      self.pendingImageResult = result
      if fromCamera && UIImagePickerController.isSourceTypeAvailable(.camera) {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = self
        presenter.present(picker, animated: true)
      } else {
        var config = PHPickerConfiguration()
        config.filter = .images
        config.selectionLimit = 1
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = self
        presenter.present(picker, animated: true)
      }
    }
  }

  func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
    picker.dismiss(animated: true)
    guard let item = results.first?.itemProvider, item.canLoadObject(ofClass: UIImage.self) else {
      pendingImageResult?(["ok": false, "message": "已取消选择图片"])
      pendingImageResult = nil
      return
    }
    item.loadObject(ofClass: UIImage.self) { [weak self] obj, _ in
      guard let self, let image = obj as? UIImage else {
        self?.pendingImageResult?(["ok": false, "message": "读取图片失败"])
        self?.pendingImageResult = nil
        return
      }
      self.analyzeImageWithVision(image)
    }
  }

  func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
    picker.dismiss(animated: true)
    if let image = info[.originalImage] as? UIImage {
      analyzeImageWithVision(image)
    } else {
      pendingImageResult?(["ok": false, "message": "未能获取拍摄照片"])
      pendingImageResult = nil
    }
  }

  func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
    picker.dismiss(animated: true)
    pendingImageResult?(["ok": false, "message": "已取消拍摄"])
    pendingImageResult = nil
  }

  private func analyzeImageWithVision(_ image: UIImage) {
    guard let cgImage = image.cgImage else {
      pendingImageResult?(["ok": false, "message": "图片格式不支持"])
      pendingImageResult = nil
      return
    }
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      var qrPayloads: [String] = []
      var ocrLines: [String] = []

      let barcodeReq = VNDetectBarcodesRequest()
      let textReq = VNRecognizeTextRequest()
      textReq.recognitionLevel = .accurate
      textReq.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
      textReq.usesLanguageCorrection = false

      let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
      try? handler.perform([barcodeReq, textReq])

      if let barcodes = barcodeReq.results {
        for b in barcodes {
          if let payload = b.payloadStringValue, !payload.isEmpty {
            qrPayloads.append(payload)
          }
        }
      }
      if let observations = textReq.results {
        for obs in observations {
          if let candidate = obs.topCandidates(1).first?.string {
            ocrLines.append(candidate)
          }
        }
      }

      DispatchQueue.main.async {
        self?.pendingImageResult?([
          "ok": !qrPayloads.isEmpty || !ocrLines.isEmpty,
          "qrPayloads": qrPayloads,
          "ocrText": ocrLines.joined(separator: "\n"),
          "message": "识别完成",
        ])
        self?.pendingImageResult = nil
      }
    }
  }
}
