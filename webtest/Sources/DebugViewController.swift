import UIKit

final class DebugViewController: UIViewController, UITextFieldDelegate {
    private let scrollView = UIScrollView()
    private let content = UIStackView()

    private let statusLabel = WTTheme.label("等待服务器状态…", size: 11.5, color: WTTheme.text, mono: true, lines: 0)
    private let runURLField = WTTheme.fieldBox("点击上方按钮发起一次运行…")
    private let evalInput = WTTheme.textView(height: 92)
    private let evalOutput = WTTheme.textView(height: 170, editable: false)
    private let remoteInput = WTTheme.fieldBox("要发送给远程 Agent 的 JS 函数体（可 return / await）")
    private let remoteOutput = WTTheme.textView(height: 160, editable: false)
    private let sessionLabel = WTTheme.label("", size: 11.5, color: WTTheme.muted, mono: true, lines: 0)
    private let deviceSeg = UISegmentedControl(items: ["无设备"])

    private var remoteDevices: [[String: Any]] = []
    private var lastRunURL: String = ""

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = WTTheme.bg
        buildUI()
        NotificationCenter.default.addObserver(self, selector: #selector(stateChanged), name: .wtServerState, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(stateChanged), name: .wtServerOnline, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(sessionReset), name: LogStore.didReset, object: nil)
        refreshStatus()
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        refreshStatus()
        updateSessionLabel()
    }

    // MARK: - UI

    private func buildUI() {
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.keyboardDismissMode = .interactive
        scrollView.alwaysBounceVertical = true
        view.addSubview(scrollView)
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor)
        ])

        content.translatesAutoresizingMaskIntoConstraints = false
        content.axis = .vertical
        content.spacing = 12
        content.alignment = .fill
        scrollView.addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: 10),
            content.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -24),
            content.leadingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.leadingAnchor, constant: 10),
            content.trailingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.trailingAnchor, constant: -10)
        ])

        let tap = UITapGestureRecognizer(target: self, action: #selector(dismissKeyboard))
        tap.cancelsTouchesInView = false
        scrollView.addGestureRecognizer(tap)

        buildStatusCard()
        buildRunCard()
        buildEvalCard()
        buildRemoteCard()
        buildSessionCard()
    }

    private func buildStatusCard() {
        statusLabel.textColor = WTTheme.text
        content.addArrangedSubview(WTTheme.card("服务器 / 链状态（实时）", [statusLabel]))
    }

    private func buildRunCard() {
        let full = WTTheme.smallButton("▶ 完整链", color: WTTheme.gold, textColor: .black)
        full.addAction(UIAction { [weak self] _ in self?.startRun(mode: "full") }, for: .touchUpInside)
        let probe = WTTheme.smallButton("Probe 112615", color: WTTheme.field)
        probe.addAction(UIAction { [weak self] _ in self?.startRun(mode: "probe") }, for: .touchUpInside)
        let brotli = WTTheme.smallButton("Brotli 111497", color: WTTheme.field)
        brotli.addAction(UIAction { [weak self] _ in self?.startRun(mode: "full", extra: "anch=1") }, for: .touchUpInside)
        let row1 = WTTheme.row([full, probe, brotli], spacing: 7)

        runURLField.delegate = self
        let loadWeb = WTTheme.smallButton("在 WebView 加载", color: WTTheme.field)
        loadWeb.addAction(UIAction { [weak self] _ in self?.loadRunInWebView() }, for: .touchUpInside)
        let openSafariBtn = WTTheme.smallButton("在 Safari 打开", color: WTTheme.field)
        openSafariBtn.addAction(UIAction { [weak self] _ in
            let u = self?.runURLField.text ?? ""
            if !u.isEmpty { self?.openSafari(u) }
        }, for: .touchUpInside)
        let landing = WTTheme.smallButton("利用页 Safari", color: WTTheme.field)
        landing.addAction(UIAction { [weak self] _ in self?.openSafari(WTSettings.landingURL) }, for: .touchUpInside)
        let row2 = WTTheme.row([loadWeb, openSafariBtn, landing], spacing: 7)

        let hint = WTTheme.label("Probe 112615：/r/<tag>?m=probe（内置抽签，看 /probeD 是否非零）。Brotli 111497：m=full 加 anch=1，跑到 Brotli 写引擎的 a1–a6 + anchor 后停（看 /t4 ctor=Text 与 /cont/anc，不进入 native-call）。完整链：m=full 跑到 /pl/install、/pl/selftest、/pl/phasec、/budget、QEND。WebView 加载可看设备侧日志；Safari 是原版验证环境。", size: 11.5, color: WTTheme.muted, lines: 0)
        content.addArrangedSubview(WTTheme.card("发起测试运行", [row1, runURLField, row2, hint]))
    }

    private func buildEvalCard() {
        evalInput.text = "return {href: location.href, sys: !!window.sys, halfHost: !!window.__halfHost, status: String(window.w18status || '')}"
        let run = WTTheme.smallButton("▶ 执行 JS (WebView)", color: WTTheme.gold, textColor: .black)
        run.addAction(UIAction { [weak self] _ in self?.runWebEval() }, for: .touchUpInside)
        let reload = WTTheme.smallButton("重载", color: WTTheme.field)
        reload.addAction(UIAction { [weak self] _ in WebSession.shared.controller?.reloadPage() }, for: .touchUpInside)
        let clear = WTTheme.smallButton("清空站点数据", color: WTTheme.field)
        clear.addAction(UIAction { [weak self] _ in
            self?.evalOutput.text = "正在清理…"
            WebSession.shared.controller?.clearWebsiteData {
                self?.evalOutput.text = "已清空 WKWebsiteDataStore 全部站点数据"
            }
        }, for: .touchUpInside)

        let scripts: [(String, String)] = [
            ("页面状态", "return JSON.stringify({href: location.href, title: document.title, sys: !!window.sys, halfHost: !!window.__halfHost, ready: !!window.w18ready, status: String(window.w18status || ''), pg: window.__pg ? {g: window.__pg.g, S: String(window.__pg.S || '')} : null, logLen: (window.__log || []).length})"),
            ("sys.status()", "return window.sys ? window.sys.status() : {e: 'no-sys'}"),
            ("capabilities", "return window.__halfHost ? window.__halfHost.getCapabilities() : {e: 'no-halfHost'}"),
            ("chainlog", "const cl = window.__halfHost ? window.__halfHost.getChainLog() : null; return cl ? (cl.lines || []).slice(-60).join('\\n') + '\\n---PANEL---\\n' + (cl.panel || '').slice(-2500) : 'no chainlog'"),
            ("__log 末尾", "return (window.__log || []).slice(-80).join('\\n')"),
            ("c43aim", "return localStorage.getItem('c43aim') || '(none)'"),
            ("w18ui 面板", "const el = document.getElementById('w18ui'); return el ? el.textContent.slice(-4000) : '(no #w18ui)'"),
        ]
        var chips: [(String, () -> Void)] = []
        for (title, code) in scripts {
            chips.append((title, { [weak self] in
                self?.evalInput.text = code
                self?.runWebEval()
            }))
        }
        let hint = WTTheme.label("在已加载的 WKWebView 里执行 async 函数体（等价 Web Inspector 控制台 / pwn eval）；每次执行都会记入设备端日志。", size: 11.5, color: WTTheme.muted, lines: 0)
        content.addArrangedSubview(WTTheme.card("页内 JS 调试（WebView）", [
            WTTheme.chipRow(chips), evalInput, WTTheme.row([run, reload, clear], spacing: 7), evalOutput, hint
        ]))
    }

    private func buildRemoteCard() {
        deviceSeg.selectedSegmentIndex = 0
        deviceSeg.isEnabled = false
        deviceSeg.selectedSegmentTintColor = WTTheme.gold
        deviceSeg.backgroundColor = WTTheme.field
        deviceSeg.setTitleTextAttributes([.foregroundColor: WTTheme.muted,
                                          .font: UIFont.systemFont(ofSize: 11.5, weight: .semibold)], for: .normal)
        deviceSeg.setTitleTextAttributes([.foregroundColor: UIColor.black,
                                          .font: UIFont.systemFont(ofSize: 11.5, weight: .bold)], for: .selected)
        remoteInput.delegate = self
        let send = WTTheme.smallButton("发送 eval", color: WTTheme.gold, textColor: .black)
        send.addAction(UIAction { [weak self] _ in self?.sendRemoteEval() }, for: .touchUpInside)
        let chipItems: [(String, () -> Void)] = [
            ("chainlog", { [weak self] in self?.sendRemote(type: "chainlog") }),
            ("status", { [weak self] in self?.sendRemote(type: "status") }),
            ("capabilities", { [weak self] in self?.sendRemote(type: "capabilities") }),
            ("sys.status()", { [weak self] in self?.sendRemoteEval(code: "return window.sys ? window.sys.status() : {e:'no-sys'}") }),
            ("页面扩展", { [weak self] in self?.sendRemoteEval(code: "return {b2: !!(window.sys && window.sys.b2), coreipc: !!(window.sys && window.sys.coreipc), sysExtras: window.__ncSysExtrasAuto || null, half: !!window.__halfHost}") }),
        ]
        let hint = WTTheme.label("对已注册 Agent 的已接管页面（Safari 或 WebView 均可）下发服务器命令；Agent 的 console 与初始 chainlog 会自动流入“设备端 · Agent 页”。", size: 11.5, color: WTTheme.muted, lines: 0)
        content.addArrangedSubview(WTTheme.card("远程 Agent 调试（通过服务端）", [
            deviceSeg, remoteInput, WTTheme.row([send], spacing: 7), WTTheme.chipRow(chipItems), remoteOutput, hint
        ]))
    }

    private func buildSessionCard() {
        let share = WTTheme.smallButton("分享日志文件", color: WTTheme.field)
        share.addAction(UIAction { [weak self] _ in self?.shareLogs(share) }, for: .touchUpInside)
        let copy = WTTheme.smallButton("复制合并日志", color: WTTheme.field)
        copy.addAction(UIAction { [weak self] _ in
            UIPasteboard.general.string = LogStore.shared.combinedText()
            self?.sessionLabel.text = "已复制合并日志到剪贴板（\(LogStore.shared.combinedText().count) 字符）"
        }, for: .touchUpInside)
        let newS = WTTheme.smallButton("新建会话", color: WTTheme.field)
        newS.addAction(UIAction { [weak self] _ in
            LogStore.shared.newSession()
            self?.updateSessionLabel()
        }, for: .touchUpInside)
        let hint = WTTheme.label("所有日志实时写入 App Documents/Sessions/<时间>/（device-web.log / device-agent.log / server.log / beacons.log / all.log / meta.json），并开启 Files/Finder 文件共享；WebContent 崩溃也不会丢日志。", size: 11.5, color: WTTheme.muted, lines: 0)
        content.addArrangedSubview(WTTheme.card("日志记录 / 导出", [sessionLabel, WTTheme.row([share, copy, newS], spacing: 7), hint]))
    }

    // MARK: - helpers

    @objc private func dismissKeyboard() {
        view.endEditing(true)
    }

    @objc private func stateChanged() {
        refreshStatus()
    }

    @objc private func sessionReset() {
        updateSessionLabel()
    }

    private func updateSessionLabel() {
        sessionLabel.text = "会话目录: Documents/Sessions/\(LogStore.shared.sessionDir.lastPathComponent)"
    }

    private func refreshStatus() {
        let c = ServerClient.shared
        var lines: [String] = []
        lines.append("Server : \(c.baseURL)  [\(c.online ? "ONLINE" : "OFFLINE")]")
        let p = c.params()
        let udid = (p["udid"] as? String) ?? ""
        lines.append("Target : \(p["model"] ?? "?")  iOS \(p["os"] ?? "?") (\(p["build"] ?? "?"))  udid \(udid.prefix(8))…")
        let runs = c.runs()
        if let r = runs.first {
            let gates = (r["gates"] as? [String: Any]) ?? [:]
            let has = (r["has"] as? [String: Any]) ?? [:]
            func g(_ k: String) -> String {
                if (has[k] as? Bool) != true { return "未到" }
                if let b = gates[k] as? Bool { return b ? "PASS" : "FAIL" }
                return "…"
            }
            let tag = (r["tag"] as? String) ?? "?"
            let st = (r["stateLabel"] as? String) ?? (r["state"] as? String) ?? "?"
            let mode = (r["mode"] as? String) ?? "?"
            let d = r["D"].map { "\($0)" } ?? "—"
            let gateStr = "I=\(g("install")) S=\(g("selftest")) P=\(g("phasec"))"
            lines.append("Run    : \(tag)  mode=\(mode)  state=\(st)  D=\(d)")
            lines.append("         gates: \(gateStr)  last=\(r["lastEvent"] ?? "—")  beacons=\(r["eventCount"] ?? 0)  ip=\(r["ip"] ?? "—")")
        } else {
            lines.append("Run    : (暂无运行记录)")
        }
        let devs = c.devices()
        if devs.isEmpty {
            lines.append("Device : 暂无已接管设备（链到 QEND 后 Agent 自动注册）")
        } else {
            for d in devs {
                let cs = (d["capsSummary"] as? [String: Any]) ?? [:]
                lines.append("Device : \(d["name"] ?? "?")  online=\(d["online"] ?? false)  tag=\(d["tag"] ?? "—")  sys=\(cs["sys"] ?? false) b2=\(cs["b2"] ?? false) coreipc=\(cs["coreipc"] ?? false)")
            }
        }
        statusLabel.text = lines.joined(separator: "\n")
        refreshDevices()
    }

    private func refreshDevices() {
        let devs = ServerClient.shared.devices()
        remoteDevices = devs
        let prevId: String? = {
            if deviceSeg.selectedSegmentIndex >= 0, deviceSeg.selectedSegmentIndex < remoteDevices.count {
                return remoteDevices[deviceSeg.selectedSegmentIndex]["id"] as? String
            }
            return nil
        }()
        deviceSeg.removeAllSegments()
        if devs.isEmpty {
            deviceSeg.insertSegment(withTitle: "无已接管设备", at: 0, animated: false)
            deviceSeg.selectedSegmentIndex = 0
            deviceSeg.isEnabled = false
            return
        }
        for (i, d) in devs.enumerated() {
            let name = (d["tag"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? (d["name"] as? String) ?? "device\(i)"
            deviceSeg.insertSegment(withTitle: String(name.prefix(14)), at: i, animated: false)
        }
        var sel = 0
        if let pid = prevId, let idx = devs.firstIndex(where: { ($0["id"] as? String) == pid }) {
            sel = idx
        }
        deviceSeg.selectedSegmentIndex = sel
        deviceSeg.isEnabled = true
    }

    private func selectedRemoteDevice() -> [String: Any]? {
        let idx = deviceSeg.selectedSegmentIndex
        guard idx >= 0, idx < remoteDevices.count else { return nil }
        return remoteDevices[idx]
    }

    // MARK: - actions

    private func startRun(mode: String, extra: String = "") {
        runURLField.text = "正在请求 /sl0/api/run/start …"
        ServerClient.shared.startRun(mode: mode, extra: extra) { [weak self] doc, err in
            guard let self = self else { return }
            if let doc = doc {
                let url = (doc["url"] as? String) ?? ""
                self.lastRunURL = url
                self.runURLField.text = url
                self.refreshStatus()
            } else {
                self.runURLField.text = "失败: \(err ?? "unknown")"
            }
        }
    }

    private func loadRunInWebView() {
        let u = runURLField.text ?? ""
        guard u.hasPrefix("http") else {
            evalOutput.text = "没有可加载的运行 URL，请先点击“开始完整链”"
            return
        }
        NotificationCenter.default.post(name: .wtSelectTab, object: nil, userInfo: ["index": 0])
        WebSession.shared.controller?.load(u)
    }

    private func openSafari(_ s: String) {
        let raw = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: raw) else { return }
        LogStore.shared.append(.deviceWeb, level: "info", "[APP] open in Safari \(raw)")
        UIApplication.shared.open(url, options: [:], completionHandler: nil)
    }

    private func runWebEval() {
        let code = evalInput.text ?? ""
        if code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return }
        view.endEditing(true)
        evalOutput.text = "执行中…"
        WebSession.shared.runJS(code) { [weak self] s in
            self?.evalOutput.text = s
        }
    }

    private func sendRemoteEval() {
        let code = (remoteInput.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        sendRemoteEval(code: code.isEmpty ? "return location.href" : code)
    }

    private func sendRemoteEval(code: String) {
        guard let dev = selectedRemoteDevice(), let id = dev["id"] as? String else {
            remoteOutput.text = "没有已接管设备：先让链到达 QEND 并注册 Agent"
            return
        }
        view.endEditing(true)
        remoteInput.text = code
        remoteOutput.text = "等待设备执行…"
        ServerClient.shared.sendCommand(deviceId: id, type: "eval", args: ["js": code], timeout: 30) { [weak self] cmd, err in
            if let cmd = cmd {
                self?.remoteOutput.text = ServerClient.prettyCommand(cmd)
            } else {
                self?.remoteOutput.text = "失败: \(err ?? "unknown")"
            }
        }
    }

    private func sendRemote(type: String) {
        guard let dev = selectedRemoteDevice(), let id = dev["id"] as? String else {
            remoteOutput.text = "没有已接管设备：先让链到达 QEND 并注册 Agent"
            return
        }
        remoteOutput.text = "等待设备执行 \(type)…"
        ServerClient.shared.sendCommand(deviceId: id, type: type, args: [:], timeout: 30) { [weak self] cmd, err in
            if let cmd = cmd {
                let text = ServerClient.prettyCommand(cmd)
                self?.remoteOutput.text = text.count > 30000 ? String(text.prefix(30000)) + "\n…" : text
            } else {
                self?.remoteOutput.text = "失败: \(err ?? "unknown")"
            }
        }
    }

    private func shareLogs(_ sender: UIView) {
        let urls = LogStore.shared.sessionFiles()
        let av = UIActivityViewController(activityItems: urls, applicationActivities: nil)
        av.popoverPresentationController?.sourceView = sender
        av.popoverPresentationController?.sourceRect = sender.bounds
        present(av, animated: true)
    }

    // MARK: - UITextFieldDelegate

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        if textField === remoteInput {
            sendRemoteEval()
        }
        textField.resignFirstResponder()
        return true
    }
}
