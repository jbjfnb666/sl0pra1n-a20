import UIKit

/// Side-by-side (stacked) live log viewer:
///   upper pane = DEVICE (WebView local logs | Agent page logs via server)
///   lower pane = SERVER (server.log | decoded beacons)
final class LogsViewController: UIViewController, UITextFieldDelegate {
    private final class Pane {
        let title: String
        let sources: [LogSource]
        var active: Int = 0
        var header: UILabel!
        var segmented: UISegmentedControl!
        var count: UILabel!
        var textView: UITextView!
        var container: UIView!
        var source: LogSource { sources[active] }
        init(title: String, sources: [LogSource]) {
            self.title = title
            self.sources = sources
        }
    }

    private let devicePane = Pane(title: "设备端 DEVICE", sources: [.deviceWeb, .deviceAgent])
    private let serverPane = Pane(title: "服务端 SERVER", sources: [.serverLog, .beacons])

    private let searchField = WTTheme.fieldBox("过滤当前两栏日志（不区分大小写）…")
    private var pauseBtn: UIButton!
    private var autoBtn: UIButton!
    private var clearBtn: UIButton!
    private var paused = false
    private var autoScroll = true
    private var query = ""
    private var refreshWork: DispatchWorkItem?
    private var lastRefresh = Date.distantPast
    private var observers: [NSObjectProtocol] = []

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = WTTheme.bg
        buildUI()
        observers.append(NotificationCenter.default.addObserver(forName: LogStore.didAppend, object: nil, queue: .main) { [weak self] _ in
            self?.scheduleRefresh()
        })
        observers.append(NotificationCenter.default.addObserver(forName: LogStore.didClearView, object: nil, queue: .main) { [weak self] _ in
            self?.scheduleRefresh(force: true)
        })
        observers.append(NotificationCenter.default.addObserver(forName: LogStore.didReset, object: nil, queue: .main) { [weak self] _ in
            self?.scheduleRefresh(force: true)
        })
    }

    deinit {
        for o in observers { NotificationCenter.default.removeObserver(o) }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        refreshNow()
    }

    // MARK: - UI

    private func buildUI() {
        pauseBtn = WTTheme.smallButton("⏸ 暂停视图")
        pauseBtn.addAction(UIAction { [weak self] _ in self?.togglePause() }, for: .touchUpInside)
        autoBtn = WTTheme.smallButton("⤓ 自动滚动：开")
        autoBtn.addAction(UIAction { [weak self] _ in self?.toggleAutoScroll() }, for: .touchUpInside)
        clearBtn = WTTheme.smallButton("清空视图")
        clearBtn.addAction(UIAction { [weak self] _ in self?.clearView() }, for: .touchUpInside)

        searchField.delegate = self
        searchField.addTarget(self, action: #selector(searchChanged), for: .editingChanged)
        searchField.returnKeyType = .search

        let controls = WTTheme.row([pauseBtn, autoBtn, clearBtn], spacing: 6)
        let top = WTTheme.vstack([searchField, controls], spacing: 6)

        buildPane(devicePane)
        buildPane(serverPane)

        let outer = WTTheme.vstack([top, devicePane.container, serverPane.container], spacing: 8)
        outer.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(outer)
        NSLayoutConstraint.activate([
            outer.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
            outer.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 8),
            outer.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8),
            outer.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -6),
            devicePane.container.heightAnchor.constraint(equalTo: serverPane.container.heightAnchor)
        ])
    }

    private func buildPane(_ pane: Pane) {
        let box = UIView()
        box.translatesAutoresizingMaskIntoConstraints = false
        box.backgroundColor = WTTheme.panel
        box.layer.cornerRadius = 13
        box.layer.borderWidth = 1
        box.layer.borderColor = WTTheme.line.cgColor

        pane.header = WTTheme.label(pane.title, size: 12, color: WTTheme.cyan, mono: false)
        pane.header.font = UIFont.systemFont(ofSize: 12, weight: .heavy)
        pane.header.setContentHuggingPriority(.defaultLow, for: .horizontal)
        pane.header.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let seg = UISegmentedControl(items: pane.sources.map { $0.title })
        seg.selectedSegmentIndex = 0
        seg.translatesAutoresizingMaskIntoConstraints = false
        seg.selectedSegmentTintColor = WTTheme.gold
        seg.backgroundColor = WTTheme.field
        seg.setTitleTextAttributes([.foregroundColor: WTTheme.muted,
                                    .font: UIFont.systemFont(ofSize: 11.5, weight: .semibold)], for: .normal)
        seg.setTitleTextAttributes([.foregroundColor: UIColor.black,
                                    .font: UIFont.systemFont(ofSize: 11.5, weight: .bold)], for: .selected)
        seg.addTarget(self, action: #selector(segChanged(_:)), for: .valueChanged)
        seg.setContentHuggingPriority(.required, for: .horizontal)
        seg.setContentCompressionResistancePriority(.required, for: .horizontal)
        pane.segmented = seg

        pane.count = WTTheme.label("0", size: 11, color: WTTheme.muted, mono: true)
        pane.count.textAlignment = .right
        pane.count.setContentHuggingPriority(.required, for: .horizontal)
        pane.count.setContentCompressionResistancePriority(.required, for: .horizontal)

        let head = WTTheme.row([pane.header, seg, pane.count], spacing: 7)

        let tv = UITextView()
        tv.translatesAutoresizingMaskIntoConstraints = false
        tv.backgroundColor = WTTheme.console
        tv.isEditable = false
        tv.isSelectable = true
        tv.alwaysBounceVertical = true
        tv.showsVerticalScrollIndicator = true
        tv.layer.cornerRadius = 9
        tv.layer.borderWidth = 1
        tv.layer.borderColor = WTTheme.line.cgColor
        tv.textContainerInset = UIEdgeInsets(top: 7, left: 5, bottom: 7, right: 5)
        tv.font = WTTheme.mono(10.2)
        pane.textView = tv

        box.addSubview(head)
        box.addSubview(tv)
        NSLayoutConstraint.activate([
            head.topAnchor.constraint(equalTo: box.topAnchor, constant: 8),
            head.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 9),
            head.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -9),
            head.heightAnchor.constraint(equalToConstant: 30),
            tv.topAnchor.constraint(equalTo: head.bottomAnchor, constant: 6),
            tv.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 7),
            tv.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -7),
            tv.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -7)
        ])
        pane.container = box
    }

    // MARK: - actions

    @objc private func segChanged(_ sender: UISegmentedControl) {
        if sender === devicePane.segmented {
            devicePane.active = sender.selectedSegmentIndex
        } else if sender === serverPane.segmented {
            serverPane.active = sender.selectedSegmentIndex
        }
        refreshNow()
    }

    @objc private func searchChanged() {
        query = (searchField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        scheduleRefresh(force: true)
    }

    private func togglePause() {
        paused.toggle()
        pauseBtn.configuration?.title = paused ? "▶ 继续视图" : "⏸ 暂停视图"
        pauseBtn.configuration?.baseForegroundColor = paused ? WTTheme.gold : WTTheme.text
        if !paused { refreshNow() }
    }

    private func toggleAutoScroll() {
        autoScroll.toggle()
        autoBtn.configuration?.title = "⤓ 自动滚动：\(autoScroll ? "开" : "关")"
        if autoScroll { refreshNow() }
    }

    private func clearView() {
        LogStore.shared.clearView(devicePane.source)
        LogStore.shared.clearView(serverPane.source)
        refreshNow()
    }

    // MARK: - refresh

    private func scheduleRefresh(force: Bool = false) {
        if paused && !force { return }
        let now = Date()
        let wait = max(0, 0.22 - now.timeIntervalSince(lastRefresh))
        refreshWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.refreshNow() }
        refreshWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: w)
    }

    private func refreshNow() {
        lastRefresh = Date()
        render(devicePane)
        render(serverPane)
    }

    private func lineColor(_ line: LogLine) -> UIColor {
        switch line.level {
        case "error": return WTTheme.red
        case "warn": return WTTheme.orange
        case "ok": return WTTheme.green
        case "beacon": return WTTheme.gold
        case "debug": return WTTheme.purple
        default:
            switch line.source {
            case .deviceWeb: return UIColor(red: 0.86, green: 0.92, blue: 1.0, alpha: 1)
            case .serverLog: return UIColor(red: 0.78, green: 0.88, blue: 0.86, alpha: 1)
            case .deviceAgent: return UIColor(red: 0.89, green: 0.84, blue: 1.0, alpha: 1)
            case .beacons: return WTTheme.gold
            }
        }
    }

    private func render(_ pane: Pane) {
        guard pane.textView != nil else { return }
        let source = pane.source
        let all = LogStore.shared.snapshot(source)
        let q = query.lowercased()
        var filtered = all
        if !q.isEmpty {
            filtered = all.filter { $0.text.lowercased().contains(q) }
        }
        let shown = filtered.count > 650 ? Array(filtered.suffix(650)) : filtered
        pane.count.text = q.isEmpty ? "\(all.count) 行" : "\(filtered.count)/\(all.count) 行"

        let font = WTTheme.mono(10.2)
        let stampFont = WTTheme.mono(10.2)
        let dim = UIColor(red: 0.38, green: 0.44, blue: 0.60, alpha: 1)
        let stampAttrs: [NSAttributedString.Key: Any] = [.font: stampFont, .foregroundColor: dim]

        let out = NSMutableAttributedString()
        if shown.isEmpty {
            let msg = all.isEmpty ? "等待\(pane.title)日志…" : "没有匹配过滤条件的日志"
            out.append(NSAttributedString(string: msg, attributes: [.font: font, .foregroundColor: WTTheme.dim]))
        } else {
            for line in shown {
                out.append(NSAttributedString(string: line.time + " ", attributes: stampAttrs))
                out.append(NSAttributedString(string: line.text + "\n",
                                              attributes: [.font: font, .foregroundColor: lineColor(line)]))
            }
        }
        let tv = pane.textView!
        let oldOffset = tv.contentOffset
        let wasNearBottom: Bool = {
            let maxY = max(0, tv.contentSize.height - tv.bounds.height)
            return maxY - tv.contentOffset.y < 40
        }()
        tv.attributedText = out
        if autoScroll && (wasNearBottom || tv.contentOffset.y == 0) {
            let end = max(0, out.length - 1)
            tv.scrollRangeToVisible(NSRange(location: end, length: 0))
            tv.setContentOffset(CGPoint(x: 0, y: max(0, tv.contentSize.height - tv.bounds.height)), animated: false)
        } else {
            tv.setContentOffset(oldOffset, animated: false)
        }
    }

    // MARK: - UITextFieldDelegate

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        textField.resignFirstResponder()
        return true
    }
}
