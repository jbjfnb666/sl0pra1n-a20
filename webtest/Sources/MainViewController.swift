import UIKit

final class MainViewController: UIViewController {
    private let webVC = WebViewController()
    private let logsVC = LogsViewController()
    private let debugVC = DebugViewController()
    private var controllers: [UIViewController] = []
    private var selectedIndex = 0
    private let container = UIView()
    private var seg: UISegmentedControl!
    private let serverDot = UIView()
    private let serverLabel = WTTheme.label("", size: 11, color: WTTheme.muted, mono: true)
    private let runLabel = WTTheme.label("", size: 11.5, color: WTTheme.muted, mono: true, lines: 1)
    private var observers: [NSObjectProtocol] = []
    private let header = UIView()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = WTTheme.bg
        buildHeader()
        buildTabs()
        buildContainer()
        controllers = [webVC, logsVC, debugVC]
        for (i, vc) in controllers.enumerated() {
            addChild(vc)
            vc.view.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(vc.view)
            NSLayoutConstraint.activate([
                vc.view.topAnchor.constraint(equalTo: container.topAnchor),
                vc.view.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                vc.view.trailingAnchor.constraint(equalTo: container.trailingAnchor),
                vc.view.bottomAnchor.constraint(equalTo: container.bottomAnchor)
            ])
            vc.didMove(toParent: self)
            vc.view.isHidden = (i != 0)
        }
        observers.append(NotificationCenter.default.addObserver(forName: .wtServerState, object: nil, queue: .main) { [weak self] _ in
            self?.updateHeader()
        })
        observers.append(NotificationCenter.default.addObserver(forName: .wtServerOnline, object: nil, queue: .main) { [weak self] _ in
            self?.updateHeader()
        })
        observers.append(NotificationCenter.default.addObserver(forName: .wtSelectTab, object: nil, queue: .main) { [weak self] note in
            let idx = (note.userInfo?["index"] as? Int) ?? (note.object as? Int)
            if let idx = idx { self?.selectTab(idx) }
        })
        NotificationCenter.default.addObserver(forName: .wtSettingsChanged, object: nil, queue: .main) { [weak self] _ in
            self?.updateHeader()
        }
        updateHeader()
    }

    deinit {
        for o in observers { NotificationCenter.default.removeObserver(o) }
    }

    // MARK: - header

    private func buildHeader() {
        header.translatesAutoresizingMaskIntoConstraints = false
        header.backgroundColor = WTTheme.bg
        view.addSubview(header)

        let title = UILabel()
        title.translatesAutoresizingMaskIntoConstraints = false
        title.text = "WebTest"
        title.textColor = WTTheme.gold
        title.font = WTTheme.mono(19, .heavy)
        title.setContentCompressionResistancePriority(.required, for: .horizontal)
        title.setContentHuggingPriority(.required, for: .horizontal)

        serverDot.translatesAutoresizingMaskIntoConstraints = false
        serverDot.layer.cornerRadius = 4
        serverDot.backgroundColor = WTTheme.dim

        serverLabel.font = WTTheme.mono(10.5)
        serverLabel.textAlignment = .right
        serverLabel.lineBreakMode = .byTruncatingMiddle
        serverLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        serverLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let gear = WTTheme.smallButton("设置", color: WTTheme.field)
        gear.heightAnchor.constraint(equalToConstant: 28).isActive = true
        gear.setContentCompressionResistancePriority(.required, for: .horizontal)
        gear.addAction(UIAction { [weak self] _ in self?.openSettings() }, for: .touchUpInside)

        let row1 = UIStackView(arrangedSubviews: [title, UIView(), serverDot, serverLabel, gear])
        row1.translatesAutoresizingMaskIntoConstraints = false
        row1.axis = .horizontal
        row1.alignment = .center
        row1.spacing = 6
        runLabel.font = WTTheme.mono(10.5)
        runLabel.lineBreakMode = .byTruncatingTail
        runLabel.textColor = WTTheme.muted

        let stack = WTTheme.vstack([row1, runLabel], spacing: 3)
        header.addSubview(stack)
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            header.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            header.heightAnchor.constraint(equalToConstant: 62),
            stack.topAnchor.constraint(equalTo: header.topAnchor, constant: 4),
            stack.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -12),
            serverDot.widthAnchor.constraint(equalToConstant: 8),
            serverDot.heightAnchor.constraint(equalToConstant: 8),
            row1.heightAnchor.constraint(equalToConstant: 32)
        ])
    }

    private func buildTabs() {
        seg = UISegmentedControl(items: ["Web", "日志", "调试"])
        seg.translatesAutoresizingMaskIntoConstraints = false
        seg.selectedSegmentIndex = 0
        seg.selectedSegmentTintColor = WTTheme.gold
        seg.backgroundColor = WTTheme.field
        seg.setTitleTextAttributes([.foregroundColor: WTTheme.muted,
                                    .font: UIFont.systemFont(ofSize: 13, weight: .semibold)], for: .normal)
        seg.setTitleTextAttributes([.foregroundColor: UIColor.black,
                                    .font: UIFont.systemFont(ofSize: 13, weight: .heavy)], for: .selected)
        seg.addTarget(self, action: #selector(tabChanged(_:)), for: .valueChanged)
        view.addSubview(seg)
        NSLayoutConstraint.activate([
            seg.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 2),
            seg.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 10),
            seg.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -10),
            seg.heightAnchor.constraint(equalToConstant: 34)
        ])
    }

    private func buildContainer() {
        container.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(container)
        NSLayoutConstraint.activate([
            container.topAnchor.constraint(equalTo: seg.bottomAnchor, constant: 4),
            container.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            container.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            container.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
    }

    @objc private func tabChanged(_ sender: UISegmentedControl) {
        selectTab(sender.selectedSegmentIndex)
    }

    private func selectTab(_ idx: Int) {
        guard idx >= 0, idx < controllers.count else { return }
        if idx != selectedIndex {
            let old = controllers[selectedIndex]
            let new = controllers[idx]
            old.beginAppearanceTransition(false, animated: false)
            new.beginAppearanceTransition(true, animated: false)
            old.view.isHidden = true
            new.view.isHidden = false
            old.endAppearanceTransition()
            new.endAppearanceTransition()
            selectedIndex = idx
            if seg.selectedSegmentIndex != idx { seg.selectedSegmentIndex = idx }
        }
    }

    private func updateHeader() {
        let online = ServerClient.shared.online
        serverDot.backgroundColor = online ? WTTheme.green : WTTheme.red
        let host = URL(string: ServerClient.shared.baseURL)?.host ?? ServerClient.shared.baseURL
        if online {
            serverLabel.text = host
            serverLabel.textColor = WTTheme.green
        } else {
            serverLabel.text = "offline · \(host)"
            serverLabel.textColor = WTTheme.red
        }
        if let doc = ServerClient.shared.stateDoc {
            let p = doc["params"] as? [String: Any] ?? [:]
            let runs = doc["runs"] as? [[String: Any]] ?? []
            let devs = doc["devices"] as? [[String: Any]] ?? []
            if let r = runs.first {
                let tag = (r["tag"] as? String) ?? "?"
                let st = (r["stateLabel"] as? String) ?? (r["state"] as? String) ?? "?"
                let d = r["D"].map { "\($0)" } ?? "—"
                let lvl = (r["level"] as? String) ?? ""
                runLabel.text = "最近运行 \(tag) · \(st) · D=\(d) · 设备 \(devs.count) · 运行 \(runs.count)"
                switch lvl {
                case "ok": runLabel.textColor = WTTheme.green
                case "bad": runLabel.textColor = WTTheme.red
                case "warn": runLabel.textColor = WTTheme.orange
                case "run": runLabel.textColor = WTTheme.cyan
                default: runLabel.textColor = WTTheme.text
                }
            } else {
                let model = (p["model"] as? String) ?? "?"
                let os = (p["os"] as? String) ?? "?"
                let build = (p["build"] as? String) ?? ""
                runLabel.text = "target \(model) · iOS \(os) \(build) · 暂无运行"
                runLabel.textColor = WTTheme.muted
            }
        } else {
            runLabel.text = online ? "等待服务器状态…" : "服务器离线：调试/设置 里检查地址"
            runLabel.textColor = WTTheme.muted
        }
    }

    private func openSettings() {
        let vc = UINavigationController(rootViewController: SettingsViewController())
        vc.modalPresentationStyle = .formSheet
        present(vc, animated: true)
    }
}
