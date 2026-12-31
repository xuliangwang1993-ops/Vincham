import UIKit
import WebKit

/// Stores the SoundTitle account identity (subject + email) in the app's
/// Application Support directory. Written atomically; a missing/corrupt file
/// is treated as "not signed in".
struct AccountIdentity: Codable {
    let subject: String
    let email: String?

    static func fileURL() -> URL? {
        guard let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("account-identity.json")
    }

    static func load() -> AccountIdentity? {
        guard let url = fileURL(), let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(AccountIdentity.self, from: data)
    }

    static func save(_ identity: AccountIdentity) {
        guard let url = fileURL(), let data = try? JSONEncoder().encode(identity) else { return }
        let tmp = url.appendingPathExtension("tmp")
        try? data.write(to: tmp, options: .atomic)
        _ = try? FileManager.default.replaceItemAt(url, withItemAt: tmp)
    }

    static func clear() {
        if let url = fileURL() { try? FileManager.default.removeItem(at: url) }
    }
}

/// Account sign-in using the SoundTitle public account portal.
/// The portal's session cookie (HttpOnly, 24h) lives inside this WebView only;
/// the app stores only the account subject/email read from /api/public/session.
final class AccountLoginViewController: UIViewController, WKNavigationDelegate {
    private let webView = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
    private let status = UILabel()
    private var checking = false
    private var finished = false

    var onSignedIn: ((AccountIdentity) -> Void)?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        title = "SoundTitle 账号"
        navigationItem.leftBarButtonItem = UIBarButtonItem(title: "关闭", style: .plain, target: self, action: #selector(close))
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: "检查登录", style: .plain, target: self, action: #selector(checkNow))

        status.numberOfLines = 0
        status.font = .systemFont(ofSize: 13)
        status.textColor = .secondaryLabel
        status.text = "使用 SoundTitle 账号登录（邮箱一次性验证码）。登录成功后会自动返回。"
        status.translatesAutoresizingMaskIntoConstraints = false
        webView.navigationDelegate = self
        webView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(status)
        view.addSubview(webView)
        let g = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            status.topAnchor.constraint(equalTo: g.topAnchor, constant: 8),
            status.leadingAnchor.constraint(equalTo: g.leadingAnchor, constant: 16),
            status.trailingAnchor.constraint(equalTo: g.trailingAnchor, constant: -16),
            webView.topAnchor.constraint(equalTo: status.bottomAnchor, constant: 8),
            webView.leadingAnchor.constraint(equalTo: g.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: g.trailingAnchor),
            webView.bottomAnchor.constraint(equalTo: g.bottomAnchor),
        ])
        webView.load(URLRequest(url: URL(string: "https://account.soundtitle.org/register/")!))
    }

    @objc private func close() { dismiss(animated: true) }

    @objc private func checkNow() { checkSession() }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        checkSession()
    }

    private func checkSession() {
        if checking || finished { return }
        checking = true
        let script = """
        fetch('/api/public/session',{credentials:'include',headers:{Accept:'application/json'}})
          .then(function(r){return r.text()}).catch(function(){return ''})
        """
        webView.evaluateJavaScript(script) { [weak self] result, _ in
            guard let self else { return }
            self.checking = false
            guard let text = result as? String,
                  let data = text.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
            let authenticated = (obj["authenticated"] as? Bool) ?? false
            if !authenticated { return }
            guard let account = obj["account"] as? [String: Any],
                  let subject = account["subject"] as? String, !subject.isEmpty else { return }
            var email: String?
            if let identities = obj["identities"] as? [[String: Any]], let first = identities.first {
                email = first["email_normalized"] as? String
            }
            let identity = AccountIdentity(subject: subject, email: email)
            AccountIdentity.save(identity)
            self.finished = true
            self.onSignedIn?(identity)
            DispatchQueue.main.async {
                self.status.text = "已登录：\(subject)"
                self.dismiss(animated: true)
            }
        }
    }
}
