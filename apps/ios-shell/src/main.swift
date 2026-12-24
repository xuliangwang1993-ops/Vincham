import UIKit
import WebKit

/// SoundTitle iOS shell.
///
/// Loads the bundled SoundTitle control-panel preview (www/index.html) inside a
/// WKWebView. The page is the same HTML prototype used on Android/desktop; this
/// shell only provides the native container so the iOS device can be tested
/// before the Flutter iOS build is available. The navigation bar exposes the
/// SoundTitle account sign-in (account.soundtitle.org).
final class SoundTitleViewController: UIViewController, WKNavigationDelegate {
    private let webView = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
    private let accountButton = UIBarButtonItem()
    private var voiceHandler: VoiceMessageHandler?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        navigationItem.title = "SoundTitle"
        accountButton.target = self
        accountButton.action = #selector(openAccount)
        navigationItem.rightBarButtonItem = accountButton
        updateAccountButton()

        webView.navigationDelegate = self
        let vh = VoiceMessageHandler { [weak self] digits, err in
            self?.deliverVoiceResult(digits: digits, error: err)
        }
        vh.onLive = { [weak self] text in
            self?.deliverVoiceLive(text)
        }
        voiceHandler = vh
        webView.configuration.userContentController.add(vh, name: "soundtitleVoice")
        webView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(webView)
        NSLayoutConstraint.activate([
            webView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            webView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            webView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        loadBundledPage()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        updateAccountButton()
    }

    private func updateAccountButton() {
        if let id = AccountIdentity.load() {
            accountButton.title = "账号 ✓"
            accountButton.accessibilityLabel = "已登录 SoundTitle 账号 \(id.subject)"
        } else {
            accountButton.title = "账号"
            accountButton.accessibilityLabel = "登录 SoundTitle 账号"
        }
    }

    @objc private func openAccount() {
        let vc = AccountLoginViewController()
        vc.onSignedIn = { [weak self] _ in
            DispatchQueue.main.async { self?.updateAccountButton() }
        }
        let nav = UINavigationController(rootViewController: vc)
        present(nav, animated: true)
    }

    private func loadBundledPage() {
        guard let url = Bundle.main.url(forResource: "index", withExtension: "html") else {
            let fallback = "<html><body style='background:#0f172a;color:#fff;padding:24px;font-family:-apple-system'>"
                + "<h1>SoundTitle</h1><p>控制面板资源未打包（www/index.html 缺失）。</p></body></html>"
            webView.loadHTMLString(fallback, baseURL: nil)
            return
        }
        webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        title = webView.title
    }

    private func deliverVoiceResult(digits: String, error: String?) {
        let encodedDigits = jsString(digits)
        let encodedError = error.map { jsString($0) } ?? "null"
        let js = "window.__soundtitleVoiceResult && window.__soundtitleVoiceResult(\(encodedDigits), \(encodedError))"
        webView.evaluateJavaScript(js, completionHandler: nil)
    }

    private func deliverVoiceLive(_ text: String) {
        let escaped = jsString(text)
        webView.evaluateJavaScript("window.__soundtitleVoiceLive && window.__soundtitleVoiceLive(\(escaped))", completionHandler: nil)
    }

    private func jsString(_ v: String) -> String {
        let data = try? JSONSerialization.data(withJSONObject: [v], options: [])
        if let data = data, let s = String(data: data, encoding: .utf8) {
            return String(s.dropFirst().dropLast())
        }
        return "\"\""
    }
}

final class VoiceMessageHandler: NSObject, WKScriptMessageHandler {
    private let onResult: (String, String?) -> Void
    var onLive: ((String) -> Void)?
    init(onResult: @escaping (String, String?) -> Void) { self.onResult = onResult; super.init() }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "soundtitleVoice" else { return }
        VoiceDigitsRecognizer.requestAuthorization { [weak self] ok in
            guard ok else { self?.onResult("", "需要语音识别和麦克风权限"); return }
            VoiceDigitsRecognizer.shared.listen(onLive: { text in
                self?.onLive?(text)
            }) { digits in
                self?.onResult(digits, digits.isEmpty ? "没听清，请再读一次" : nil)
            }
        }
    }
}

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        guard let ws = scene as? UIWindowScene else { return }
        let w = UIWindow(windowScene: ws)
        w.rootViewController = UINavigationController(rootViewController: SoundTitleViewController())
        w.makeKeyAndVisible()
        window = w
    }
}

final class AppDelegate: UIResponder, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     configurationForConnecting connectingSceneSession: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let c = UISceneConfiguration(name: "Default", sessionRole: connectingSceneSession.role)
        c.delegateClass = SceneDelegate.self
        return c
    }
}

UIApplicationMain(CommandLine.argc, CommandLine.unsafeArgv, nil, NSStringFromClass(AppDelegate.self))
