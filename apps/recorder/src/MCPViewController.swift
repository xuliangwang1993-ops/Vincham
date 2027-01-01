import UIKit

/// Remote-control panel: shows the MCP endpoint, the bearer token, and lets the
/// owner start or stop the server. Designed for the common case of reading the
/// endpoint off the screen and pasting it into a desktop MCP client.
final class MCPViewController: UIViewController {

    private let server = MCPServer.shared
    private let scroll = UIScrollView()
    private let content = vStack(.vertical, spacing: 14)

    private let statusDot = UIView()
    private let statusLabel = vLabel("", .systemFont(ofSize: 14, weight: .semibold), Theme.text)
    private let endpointLabel = vLabel("", .systemFont(ofSize: 13), Theme.text)
    private let tokenLabel = vLabel("", .systemFont(ofSize: 13), Theme.text)
    private let statsLabel = vLabel("", .systemFont(ofSize: 12), Theme.faint)
    private let toggleButton = vButton("", font: .systemFont(ofSize: 16, weight: .bold), color: .black, bg: Theme.jade)

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Theme.bg
        title = L10n.t("远程控制")
        setup()
        server.onStateChange = { [weak self] in self?.refresh() }
        refresh()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        server.onStateChange = nil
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
            content.topAnchor.constraint(equalTo: scroll.topAnchor, constant: 14),
            content.leadingAnchor.constraint(equalTo: scroll.leadingAnchor, constant: 18),
            content.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -36),
            content.bottomAnchor.constraint(equalTo: scroll.bottomAnchor, constant: -24),
        ])

        content.addArrangedSubview(vLabel(L10n.t("远程控制"), .systemFont(ofSize: 27, weight: .bold), Theme.text))
        content.addArrangedSubview(vLabel(L10n.t("让电脑上的大模型或脚本控制这台手机的录音。协议为 MCP（JSON-RPC 2.0），只在局域网内监听。"), .systemFont(ofSize: 12), Theme.sub))

        // Status card
        let sc = vCard()
        statusDot.translatesAutoresizingMaskIntoConstraints = false
        statusDot.layer.cornerRadius = 5
        NSLayoutConstraint.activate([
            statusDot.widthAnchor.constraint(equalToConstant: 10),
            statusDot.heightAnchor.constraint(equalToConstant: 10),
        ])
        let statusRow = UIStackView(arrangedSubviews: [statusDot, statusLabel, UIView()])
        statusRow.axis = .horizontal
        statusRow.alignment = .center
        statusRow.spacing = 8

        toggleButton.layer.cornerRadius = 12
        toggleButton.contentEdgeInsets = UIEdgeInsets(top: 12, left: 18, bottom: 12, right: 18)
        vOn(toggleButton) { [weak self] _ in self?.toggleServer() }

        let stats = vStack(.vertical, spacing: 4)
        stats.addArrangedSubview(statusRow)
        stats.addArrangedSubview(statsLabel)
        stats.addArrangedSubview(toggleButton)
        sc.addSubview(stats)
        NSLayoutConstraint.activate([
            stats.topAnchor.constraint(equalTo: sc.topAnchor, constant: 16),
            stats.leadingAnchor.constraint(equalTo: sc.leadingAnchor, constant: 16),
            stats.trailingAnchor.constraint(equalTo: sc.trailingAnchor, constant: -16),
            stats.bottomAnchor.constraint(equalTo: sc.bottomAnchor, constant: -16),
        ])
        content.addArrangedSubview(sc)

        // Endpoint card
        content.addArrangedSubview(fieldCard(
            title: L10n.t("服务地址"),
            valueView: endpointLabel,
            copyValue: { [weak self] in self?.endpointText() }
        ))

        // Token card
        content.addArrangedSubview(fieldCard(
            title: L10n.t("访问令牌"),
            valueView: tokenLabel,
            copyValue: { [weak self] in self?.server.token }
        ))
        let regen = vButton(L10n.t("重新生成令牌"), font: .systemFont(ofSize: 14, weight: .semibold), color: Theme.danger)
        regen.layer.borderWidth = 1
        regen.layer.borderColor = Theme.line.cgColor
        regen.contentEdgeInsets = UIEdgeInsets(top: 10, left: 14, bottom: 10, right: 14)
        regen.layer.cornerRadius = 10
        vOn(regen) { [weak self] _ in
            guard let self = self else { return }
            let a = UIAlertController(title: L10n.t("重新生成令牌？"),
                                      message: L10n.t("已连接的客户端会立即失效，需要用新令牌重新连接。"),
                                      preferredStyle: .alert)
            a.addAction(UIAlertAction(title: L10n.t("重新生成"), style: .destructive) { _ in
                _ = self.server.regenerateToken()
                self.refresh()
            })
            a.addAction(UIAlertAction(title: L10n.t("取消"), style: .cancel))
            self.present(a, animated: true)
        }
        content.addArrangedSubview(regen)

        let autoSwitch = UISwitch()
        autoSwitch.isOn = Prefs.mcpAutoStart
        vOn(autoSwitch, .valueChanged) { _ in
            Prefs.mcpAutoStart = autoSwitch.isOn
        }
        let autoRow = UIStackView(arrangedSubviews: [
            vLabel(L10n.t("随 App 启动"), .systemFont(ofSize: 14), Theme.text),
            autoSwitch,
        ])
        autoRow.axis = .horizontal
        autoRow.alignment = .center
        autoRow.distribution = .equalSpacing
        content.addArrangedSubview(autoRow)
        content.addArrangedSubview(vLabel(L10n.t("开启后 App 一启动就监听，远程模型可以直接连上，不需要先在手机上点启动。"), .systemFont(ofSize: 12), Theme.sub))

        let keepSwitch = UISwitch()
        keepSwitch.isOn = Prefs.keepAlive
        vOn(keepSwitch, .valueChanged) { _ in
            Prefs.keepAlive = keepSwitch.isOn
            if keepSwitch.isOn {
                _ = BackgroundKeeper.shared.start()
            } else {
                BackgroundKeeper.shared.stop(deactivateSession: true)
            }
        }
        let keepRow = UIStackView(arrangedSubviews: [
            vLabel(L10n.t("后台保持在线"), .systemFont(ofSize: 14), Theme.text),
            keepSwitch,
        ])
        keepRow.axis = .horizontal
        keepRow.alignment = .center
        keepRow.distribution = .equalSpacing
        content.addArrangedSubview(keepRow)
        content.addArrangedSubview(vLabel(L10n.t("iOS 会在 App 切到后台不久后挂起它，服务也会跟着断开。开启后 App 长时间保持在后台在线，远程随时能连。会略微耗电。"), .systemFont(ofSize: 12), Theme.sub))

        // Audio to remote — off by default, and clearly labelled.
        let audioSwitch = UISwitch()
        audioSwitch.isOn = Prefs.allowRemoteAudio
        vOn(audioSwitch, .valueChanged) { _ in
            Prefs.allowRemoteAudio = audioSwitch.isOn
        }
        let audioRow = UIStackView(arrangedSubviews: [
            vLabel(L10n.t("允许远程取音频"), .systemFont(ofSize: 14), Theme.text),
            audioSwitch,
        ])
        audioRow.axis = .horizontal
        audioRow.alignment = .center
        audioRow.distribution = .equalSpacing
        content.addArrangedSubview(audioRow)
        let warn = vLabel(L10n.t("默认关闭。开启后，连上来的客户端可以取到最近 20 秒的音频，也就是说声音会离开这台手机。其他功能（控制录音、读电平、取文字稿）不需要打开它。"), .systemFont(ofSize: 12), Theme.danger)
        content.addArrangedSubview(warn)

        // How-to card
        let how = vCard()
        let howText = vLabel(L10n.t("接法：在电脑的 MCP 客户端里添加一个 HTTP 服务器，地址填上面的服务地址，请求头加 Authorization: Bearer <令牌>。支持 initialize / tools/list / tools/call。"), .systemFont(ofSize: 12), Theme.sub)
        how.addSubview(howText)
        NSLayoutConstraint.activate([
            howText.topAnchor.constraint(equalTo: how.topAnchor, constant: 14),
            howText.leadingAnchor.constraint(equalTo: how.leadingAnchor, constant: 16),
            howText.trailingAnchor.constraint(equalTo: how.trailingAnchor, constant: -16),
            howText.bottomAnchor.constraint(equalTo: how.bottomAnchor, constant: -14),
        ])
        content.addArrangedSubview(how)

        content.addArrangedSubview(vLabel(L10n.t("共 13 个工具：状态、开始、停止、暂停、继续、打标记、电平、列表、文字稿、增强、导出、播放、删除。"), .systemFont(ofSize: 12), Theme.faint))
    }

    private func fieldCard(title: String, valueView: UILabel, copyValue: @escaping () -> String?) -> UIView {
        let card = vCard()
        let t = vLabel(title, .systemFont(ofSize: 12, weight: .semibold), Theme.faint)
        valueView.font = UIFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        valueView.numberOfLines = 0
        let copy = vButton(L10n.t("拷贝"), font: .systemFont(ofSize: 13, weight: .semibold), color: Theme.text)
        copy.layer.borderWidth = 1
        copy.layer.borderColor = Theme.line.cgColor
        copy.contentEdgeInsets = UIEdgeInsets(top: 6, left: 12, bottom: 6, right: 12)
        copy.layer.cornerRadius = 8
        vOn(copy) { _ in
            if let v = copyValue() {
                UIPasteboard.general.string = v
            }
        }
        let st = vStack(.vertical, spacing: 8)
        st.addArrangedSubview(t)
        st.addArrangedSubview(valueView)
        st.addArrangedSubview(copy)
        card.addSubview(st)
        NSLayoutConstraint.activate([
            st.topAnchor.constraint(equalTo: card.topAnchor, constant: 14),
            st.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),
            st.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -16),
            st.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -14),
        ])
        return card
    }

    private func endpointText() -> String? {
        guard server.isRunning else { return nil }
        return "http://\(localIP()):\(server.port)/mcp"
    }

    /// Best-effort LAN address; falls back to the loopback name.
    private func localIP() -> String {
        var address = "127.0.0.1"
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return address }
        defer { freeifaddrs(ifaddr) }
        for ptr in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let flags = Int32(ptr.pointee.ifa_flags)
            let isUp = (flags & IFF_UP) != 0
            let isLoopback = (flags & IFF_LOOPBACK) != 0
            guard isUp, !isLoopback else { continue }
            guard let sa = ptr.pointee.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET) else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(sa, socklen_t(sa.pointee.sa_len), &host, socklen_t(host.count),
                           nil, 0, NI_NUMERICHOST) == 0 {
                let s = String(cString: host)
                if !s.isEmpty { address = s; break }
            }
        }
        return address
    }

    private func toggleServer() {
        if server.isRunning {
            server.stop()
            refresh()
        } else {
            toggleButton.setTitle(L10n.t("启动中…"), for: .normal)
            _ = server.start { [weak self] err in
                guard let self = self else { return }
                if let err = err {
                    self.showAlert(L10n.t("无法启动"), err)
                }
                self.refresh()
            }
        }
    }

    private func refresh() {
        let running = server.isRunning
        statusDot.backgroundColor = running ? Theme.jade : Theme.faint
        statusLabel.text = running ? L10n.t("运行中") : L10n.t("已停止")
        toggleButton.setTitle(running ? L10n.t("停止服务") : L10n.t("启动服务"), for: .normal)
        toggleButton.backgroundColor = running ? Theme.cardHi : Theme.jade
        toggleButton.setTitleColor(running ? Theme.text : .black, for: .normal)
        endpointLabel.text = endpointText() ?? L10n.t("启动后显示")
        tokenLabel.text = server.token
        if let err = server.lastError, !running {
            statsLabel.text = err
        } else {
            statsLabel.text = L10n.f("端口 %@ · 已处理 %@ 个请求", "\(server.port)", "\(server.requestCount)")
        }
    }
}
