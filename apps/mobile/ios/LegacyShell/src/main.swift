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
    private var pendingReturnScheme: String?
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
        vh.onStatus = { [weak self] msg in
            self?.deliverVoiceStatus(msg)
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

    /// Handles soundtitle://gate/handoff?agent_id=...&return_scheme=...
    func handleIncoming(_ url: URL) {
        guard url.scheme?.lowercased() == "soundtitle" else { return }
        let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let agent = comps?.queryItems?.first(where: { $0.name == "agent_id" })?.value ?? ""
        if let rs = comps?.queryItems?.first(where: { $0.name == "return_scheme" })?.value, !rs.isEmpty {
            pendingReturnScheme = rs
        }
        let escapedAgent = jsString(agent)
        let escapedUrl = jsString(url.absoluteString)
        webView.evaluateJavaScript("window.__soundtitleIncoming && window.__soundtitleIncoming(\(escapedAgent), \(escapedUrl))", completionHandler: nil)
    }

    private func deliverVoiceResult(digits: String, error: String?) {
        let encodedDigits = jsString(digits)
        let encodedError = error.map { jsString($0) } ?? "null"
        let js = "window.__soundtitleVoiceResult && window.__soundtitleVoiceResult(\(encodedDigits), \(encodedError))"
        webView.evaluateJavaScript(js, completionHandler: nil)
        if let rs = pendingReturnScheme, let back = URL(string: rs) {
            pendingReturnScheme = nil
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                UIApplication.shared.open(back, options: [:], completionHandler: nil)
            }
        }
    }

    private func deliverVoiceStatus(_ msg: String) {
        let escaped = jsString(msg)
        webView.evaluateJavaScript("window.__soundtitleVoiceStatus && window.__soundtitleVoiceStatus(\(escaped))", completionHandler: nil)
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
    var onStatus: ((String) -> Void)?
    init(onResult: @escaping (String, String?) -> Void) { self.onResult = onResult; super.init() }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "soundtitleVoice" else { return }
        self.onStatus?("正在检查权限…")
        VoiceDigitsRecognizer.requestAuthorization { [weak self] ok in
            guard ok else {
                self?.onStatus?("权限被拒绝：请到 设置 > SoundTitle 打开麦克风和语音识别")
                self?.onResult("", "需要语音识别和麦克风权限")
                return
            }
            self?.onStatus?("权限通过，准备听…")
            VoiceDigitsRecognizer.shared.listen(onLive: { text in
                self?.onLive?(text)
            }, onStatus: { st in
                self?.onStatus?(st)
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
        if let url = connectionOptions.urlContexts.first?.url {
            DispatchQueue.main.async { [weak self] in self?.deliver(url) }
        }
    }

    func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
        if let url = URLContexts.first?.url { deliver(url) }
    }

    private func deliver(_ url: URL) {
        guard let nav = window?.rootViewController as? UINavigationController else { return }
        for vc in nav.viewControllers {
            if let sv = vc as? SoundTitleViewController { sv.handleIncoming(url); return }
        }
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
