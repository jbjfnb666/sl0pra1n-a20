import UIKit

final class SettingsViewController: UIViewController, UITextFieldDelegate {
    private let baseField = WTTheme.fieldBox("")
    private let landingField = WTTheme.fieldBox("")
    private let consoleSwitch = UISwitch()
    private let pollSwitch = UISwitch()
    private let intervalField = WTTheme.fieldBox("0.6")
    private let pageIntervalField = WTTheme.fieldBox("1.0")

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = WTTheme.bg
        title = "设置"
        navigationController?.navigationBar.barStyle = .black
        navigationController?.navigationBar.tintColor = WTTheme.gold
        navigationController?.navigationBar.titleTextAttributes = [.foregroundColor: WTTheme.text]

        navigationItem.leftBarButtonItem = UIBarButtonItem(title: "取消", style: .plain, target: self, action: #selector(cancel))
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: "保存并重连", style: .done, target: self, action: #selector(save))

        baseField.text = WTSettings.serverBase
        baseField.placeholder = "填 sl0web 启动日志打印的实际地址，如 https://<当前 Mac IP>:8443（Wi-Fi）或 https://169.254.x.x:8443（USB）"
        landingField.text = WTSettings.landingURL
        landingField.placeholder = "留空则自动使用服务端 API 地址 + /"
        intervalField.text = String(format: "%.2f", WTSettings.pollInterval)
        intervalField.keyboardType = .decimalPad
        pageIntervalField.text = String(format: "%.2f", WTSettings.pagePollInterval)
        pageIntervalField.keyboardType = .decimalPad

        consoleSwitch.isOn = WTSettings.consoleHook
        consoleSwitch.onTintColor = WTTheme.gold
        pollSwitch.isOn = WTSettings.pagePoll
        pollSwitch.onTintColor = WTTheme.gold

        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.keyboardDismissMode = .interactive
        scroll.alwaysBounceVertical = true
        view.addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor)
        ])

        let stack = UIStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.spacing = 12
        scroll.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 12),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -24),
            stack.leadingAnchor.constraint(equalTo: scroll.frameLayoutGuide.leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: scroll.frameLayoutGuide.trailingAnchor, constant: -12)
        ])

        let baseHint = WTTheme.label("sl0web 的 API 基地址（App 通过它拉取服务端日志、state、下发命令）。服务端启动时会自动识别当前机器的 IPv4 并打印实际 URL（/admin 顶部与 /sl0/api/state 的 server 字段也会显示），按当前网络实际地址填入即可；没有写死 IP。App 对自签/本地 CA/boringfail 证书都会接受。", size: 11.5, color: WTTheme.muted, lines: 0)
        stack.addArrangedSubview(WTTheme.card("服务端 API 地址", [baseField, baseHint]))

        let landingHint = WTTheme.label("WKWebView 默认加载的利用页地址；需要 boringfail 主机名（DNS 解析到 Mac）或使用带 IP SAN 的本地 CA 证书地址。", size: 11.5, color: WTTheme.muted, lines: 0)
        stack.addArrangedSubview(WTTheme.card("利用页 / WebView 地址", [landingField, landingHint]))

        let sw1 = WTTheme.row([WTTheme.label("console / error 注入捕获", size: 13.5), UIView(), consoleSwitch], spacing: 8)
        let sw2 = WTTheme.row([WTTheme.label("页面状态轮询（__log / #result / c43aim）", size: 13.5), UIView(), pollSwitch], spacing: 8)
        let hookHint = WTTheme.label("⚠️ console 注入会在链页面脚本之前插入一段 JS，可能扰动堆布局与按时序敏感的利用链。默认关闭；排障时再开启。关闭时仍有 NAV/HTTP/页面状态轮询日志与（QEND 后）Agent 推送的 console/chainlog。", size: 11.5, color: WTTheme.orange, lines: 0)
        let rowIv = WTTheme.row([WTTheme.label("服务端日志轮询间隔（秒）", size: 11.5, color: WTTheme.muted), intervalField], spacing: 8)
        let rowPv = WTTheme.row([WTTheme.label("页面轮询间隔（秒）", size: 11.5, color: WTTheme.muted), pageIntervalField], spacing: 8)
        intervalField.widthAnchor.constraint(equalToConstant: 80).isActive = true
        pageIntervalField.widthAnchor.constraint(equalToConstant: 80).isActive = true
        stack.addArrangedSubview(WTTheme.card("调试与日志选项", [sw1, sw2, hookHint, rowIv, rowPv]))

        let note = WTTheme.label("修改保存后会重启 ServerClient 轮询并立即重连。WKWebView 页面在切换 console 捕获开关时会自动重建并重新加载当前 URL。", size: 11.5, color: WTTheme.muted, lines: 0)
        stack.addArrangedSubview(WTTheme.card("说明", [note]))
    }

    @objc private func cancel() {
        dismiss(animated: true)
    }

    @objc private func save() {
        let b = (baseField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let l = (landingField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        WTSettings.serverBase = b
        // Leave landing empty to auto-derive "<serverBase>/" from the current
        // machine's detected address, or keep an explicit landing URL.
        WTSettings.landingURL = l
        WTSettings.consoleHook = consoleSwitch.isOn
        WTSettings.pagePoll = pollSwitch.isOn
        WTSettings.pollInterval = Double(intervalField.text ?? "") ?? 0.6
        WTSettings.pagePollInterval = Double(pageIntervalField.text ?? "") ?? 1.0
        LogStore.shared.append(.deviceWeb, level: "info",
                               "[SETTINGS] server=\(WTSettings.serverBase) landing=\(WTSettings.landingURL) consoleHook=\(WTSettings.consoleHook) pagePoll=\(WTSettings.pagePoll) poll=\(WTSettings.pollInterval) pagePollIv=\(WTSettings.pagePollInterval)")
        NotificationCenter.default.post(name: .wtSettingsChanged, object: nil)
        ServerClient.shared.restart()
        dismiss(animated: true)
    }
}
