import UIKit
import WebKit

extension WTSettings {
    static let consoleHookScript = """
    (function(){
      if (window.__wtHook) return; window.__wtHook = 1;
      function fmt(a){
        try {
          if (typeof a === 'string') return a;
          if (a instanceof Error) return (a.stack || a.message || String(a));
          if (typeof a === 'bigint') return '0x' + a.toString(16);
          if (typeof a === 'undefined') return 'undefined';
          if (typeof a === 'function') return '[Function ' + (a.name || 'anonymous') + ']';
          return JSON.stringify(a);
        } catch (e) { try { return String(a); } catch (e2) { return '[unprintable]'; } }
      }
      function send(level, args){
        try {
          var parts = [];
          for (var i = 0; i < args.length; i++) parts.push(fmt(args[i]));
          window.webkit.messageHandlers.wtlog.postMessage({ level: level, msg: parts.join(' '), ts: Date.now() });
        } catch (e) {}
      }
      ['log','info','warn','error','debug'].forEach(function(k){
        var o = console[k];
        if (typeof o !== 'function') return;
        console[k] = function(){
          try { send(k === 'warn' ? 'warn' : (k === 'error' ? 'error' : (k === 'debug' ? 'debug' : 'info')), arguments); } catch (e) {}
          return o.apply(console, arguments);
        };
      });
      window.addEventListener('error', function(e){
        send('error', ['[window.onerror] ' + (e.message || '') + ' @ ' + (e.filename || '') + ':' + (e.lineno || 0) + ':' + (e.colno || 0) + (e.error && e.error.stack ? '\\n' + e.error.stack : '')]);
      });
      window.addEventListener('unhandledrejection', function(e){
        var r = e.reason;
        send('error', ['[unhandledrejection] ' + ((r && (r.stack || r.message)) || String(r))]);
      });
    })();
    """
}

/// Shared handle so Debug/Logs/Settings can talk to the one WKWebView.
final class WebSession {
    static let shared = WebSession()
    weak var webView: WKWebView?
    weak var controller: WebViewController?

    func runJS(_ body: String, completion: @escaping (String) -> Void) {
        guard let wv = webView else {
            LogStore.shared.append(.deviceWeb, level: "error", "[EVAL] no WKWebView")
            completion("ERROR: no WKWebView")
            return
        }
        let oneLine = body.replacingOccurrences(of: "\n", with: " ⏎ ")
        LogStore.shared.append(.deviceWeb, level: "info", "[EVAL] → \(oneLine.prefix(600))")
        wv.callAsyncJavaScript(body, arguments: [:], in: nil, in: .page) { result in
            DispatchQueue.main.async {
                switch result {
                case .success(let value):
                    let s = WebSession.stringify(value)
                    LogStore.shared.append(.deviceWeb, level: "info", "[EVAL] ← \(s.prefix(6000))")
                    completion(s)
                case .failure(let error):
                    let s = "ERROR: \(error.localizedDescription)"
                    LogStore.shared.append(.deviceWeb, level: "error", "[EVAL] ✗ \(s)")
                    completion(s)
                }
            }
        }
    }

    static func stringify(_ v: Any?) -> String {
        guard let v = v else { return "undefined" }
        if let s = v as? String { return s }
        if let n = v as? NSNumber { return n.stringValue }
        if let d = v as? [String: Any], JSONSerialization.isValidJSONObject(d),
           let data = try? JSONSerialization.data(withJSONObject: d, options: [.prettyPrinted, .sortedKeys]),
           let s = String(data: data, encoding: .utf8) {
            return s
        }
        if let a = v as? [Any], JSONSerialization.isValidJSONObject(a),
           let data = try? JSONSerialization.data(withJSONObject: a, options: [.prettyPrinted, .sortedKeys]),
           let s = String(data: data, encoding: .utf8) {
            return s
        }
        return String(describing: v)
    }
}

final class WebViewController: UIViewController, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
    private var webView: WKWebView!
    private let urlField = UITextField()
    private var pollTimer: Timer?
    private var pollInFlight = false
    private var didAutoLoad = false
    private var webContentTerminated = false
    private var builtConsoleHook = false

    // page-poll diff state
    private var lastHref = ""
    private var lastLogTotal = -1
    private var seenRes = Set<String>()
    private var seenPanel = Set<String>()
    private var lastUI = ""
    private var lastAimTag = ""
    private var lastAimCount = 0
    private var lastMeta = ""
    private var lastPollError = ""

    private let pollScript = """
    (function(){
      try {
        var log = Array.isArray(window.__log) ? window.__log : [];
        var resEl = document.getElementById('result');
        var uiEl = document.getElementById('w18ui');
        var aim = '';
        try { aim = localStorage.getItem('c43aim') || ''; } catch (e) {}
        return JSON.stringify({
          href: String(location.href || ''),
          title: String(document.title || ''),
          ready: !!window.w18ready,
          status: (typeof window.w18status !== 'undefined' && window.w18status !== null) ? String(window.w18status) : '',
          sys: !!(window.sys || window.NCSYS),
          hb: !!window.__halfHost,
          gate: !!(window.__pg && window.__pg.g === 1),
          logTotal: log.length,
          logTail: log.slice(-200).map(function(x){ return String(x); }),
          res: resEl && resEl.textContent ? String(resEl.textContent).slice(-8000) : '',
          ui: uiEl && uiEl.textContent ? String(uiEl.textContent).slice(-5000) : '',
          aim: String(aim)
        });
      } catch (e) { return JSON.stringify({ error: String(e && e.message || e) }); }
    })()
    """

    // MARK: - UI

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = WTTheme.bg
        buildBar()
        buildWebView()
        urlField.text = WTSettings.landingURL
        startPollTimer()
        NotificationCenter.default.addObserver(self, selector: #selector(settingsChanged),
                                               name: .wtSettingsChanged, object: nil)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if !didAutoLoad {
            didAutoLoad = true
            load(urlField.text ?? WTSettings.landingURL)
        }
    }

    private func buildBar() {
        let bar = UIView()
        bar.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(bar)

        urlField.translatesAutoresizingMaskIntoConstraints = false
        urlField.backgroundColor = WTTheme.field
        urlField.textColor = WTTheme.text
        urlField.font = UIFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        urlField.layer.cornerRadius = 9
        urlField.layer.borderWidth = 1
        urlField.layer.borderColor = WTTheme.line.cgColor
        urlField.autocapitalizationType = .none
        urlField.autocorrectionType = .no
        urlField.keyboardType = .URL
        urlField.returnKeyType = .go
        urlField.clearButtonMode = .whileEditing
        urlField.delegate = self
        urlField.leftView = UIView(frame: CGRect(x: 0, y: 0, width: 8, height: 1))
        urlField.leftViewMode = .always
        bar.addSubview(urlField)

        let go = WTTheme.smallButton("加载", color: WTTheme.gold, textColor: .black)
        go.addAction(UIAction { [weak self] _ in
            self?.load(self?.urlField.text ?? "")
            self?.urlField.resignFirstResponder()
        }, for: .touchUpInside)
        let reload = WTTheme.smallButton("刷新", color: WTTheme.field)
        reload.addAction(UIAction { [weak self] _ in self?.reloadPage() }, for: .touchUpInside)
        let safari = WTTheme.smallButton("外部", color: WTTheme.field)
        safari.addAction(UIAction { [weak self] _ in self?.openInSafari() }, for: .touchUpInside)

        let row = UIStackView(arrangedSubviews: [urlField, go, reload, safari])
        row.translatesAutoresizingMaskIntoConstraints = false
        row.axis = .horizontal
        row.spacing = 6
        row.alignment = .fill
        bar.addSubview(row)

        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            bar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            bar.heightAnchor.constraint(equalToConstant: 46),
            row.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 8),
            row.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -8),
            row.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            row.heightAnchor.constraint(equalToConstant: 34),
            go.widthAnchor.constraint(equalToConstant: 50),
            reload.widthAnchor.constraint(equalToConstant: 50),
            safari.widthAnchor.constraint(equalToConstant: 50)
        ])
        self.topBar = bar
    }

    private var topBar: UIView?

    private func buildWebView() {
        webView?.removeFromSuperview()
        builtConsoleHook = WTSettings.consoleHook
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .default()
        cfg.defaultWebpagePreferences.allowsContentJavaScript = true
        cfg.preferences.javaScriptCanOpenWindowsAutomatically = true
        let ucc = cfg.userContentController
        ucc.add(self, name: "wtlog")
        if WTSettings.consoleHook {
            let script = WKUserScript(source: WTSettings.consoleHookScript,
                                      injectionTime: .atDocumentStart, forMainFrameOnly: true)
            ucc.addUserScript(script)
        }
        let wv = WKWebView(frame: .zero, configuration: cfg)
        wv.translatesAutoresizingMaskIntoConstraints = false
        wv.navigationDelegate = self
        wv.uiDelegate = self
        wv.allowsBackForwardNavigationGestures = true
        wv.scrollView.keyboardDismissMode = .onDrag
        wv.isOpaque = true
        wv.backgroundColor = WTTheme.bg
        wv.scrollView.backgroundColor = WTTheme.bg
        view.addSubview(wv)
        NSLayoutConstraint.activate([
            wv.topAnchor.constraint(equalTo: topBar!.bottomAnchor),
            wv.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            wv.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            wv.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        webView = wv
        WebSession.shared.webView = wv
        WebSession.shared.controller = self
        LogStore.shared.append(.deviceWeb, level: "info",
                               "[WEB] WKWebView created consoleHook=\(WTSettings.consoleHook) pagePoll=\(WTSettings.pagePoll)")
    }

    @objc private func settingsChanged() {
        startPollTimer()
        if builtConsoleHook != WTSettings.consoleHook {
            let target = webView.url?.absoluteString ?? urlField.text ?? WTSettings.landingURL
            LogStore.shared.append(.deviceWeb, level: "info",
                                   "[WEB] consoleHook changed (\(builtConsoleHook) → \(WTSettings.consoleHook)); rebuilding WKWebView")
            buildWebView()
            resetPageTracking()
            webContentTerminated = false
            urlField.text = target
            if let u = URL(string: target) {
                webView.load(URLRequest(url: u))
            }
        }
    }

    private func startPollTimer() {
        pollTimer?.invalidate()
        pollTimer = Timer.scheduledTimer(withTimeInterval: WTSettings.pagePollInterval, repeats: true) { [weak self] _ in
            self?.pollPage()
        }
    }

    // MARK: - actions

    @discardableResult
    func load(_ raw: String) -> Bool {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { return false }
        if !s.contains("://") { s = "https://" + s }
        guard let url = URL(string: s) else {
            LogStore.shared.append(.deviceWeb, level: "error", "[WEB] bad URL: \(raw)")
            return false
        }
        urlField.text = s
        webContentTerminated = false
        resetPageTracking()
        LogStore.shared.append(.deviceWeb, level: "info", "[WEB] load \(s)")
        webView.load(URLRequest(url: url))
        return true
    }

    func reloadPage() {
        webContentTerminated = false
        resetPageTracking()
        let target = webView.url ?? URL(string: WTSettings.landingURL)
        LogStore.shared.append(.deviceWeb, level: "info", "[WEB] reload \(target?.absoluteString ?? "")")
        if webView.url != nil {
            webView.reload()
        } else if let u = target {
            webView.load(URLRequest(url: u))
        }
    }

    func openInSafari() {
        let s = (urlField.text ?? WTSettings.landingURL).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: s) else { return }
        LogStore.shared.append(.deviceWeb, level: "info", "[WEB] open in Safari \(s)")
        UIApplication.shared.open(url, options: [:], completionHandler: nil)
    }

    func clearWebsiteData(completion: (() -> Void)? = nil) {
        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        WKWebsiteDataStore.default().removeData(ofTypes: types, modifiedSince: .distantPast) {
            LogStore.shared.append(.deviceWeb, level: "ok", "[WEB] website data cleared")
            DispatchQueue.main.async { completion?() }
        }
    }

    private func resetPageTracking() {
        lastHref = ""
        lastLogTotal = -1
        seenRes.removeAll()
        seenPanel.removeAll()
        lastUI = ""
        lastAimTag = ""
        lastAimCount = 0
        lastMeta = ""
        lastPollError = ""
    }

    // MARK: - page polling

    private func pollPage() {
        guard WTSettings.pagePoll, !pollInFlight, !webContentTerminated, let wv = webView, wv.url != nil else { return }
        pollInFlight = true
        wv.evaluateJavaScript(pollScript) { [weak self] result, error in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.pollInFlight = false
                if let error = error {
                    self.notePollError(error.localizedDescription)
                    return
                }
                guard let json = result as? String,
                      let data = json.data(using: .utf8),
                      let doc = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
                self.processPoll(doc)
            }
        }
    }

    private func notePollError(_ msg: String) {
        if msg != lastPollError {
            lastPollError = msg
            LogStore.shared.append(.deviceWeb, level: "warn", "[PAGE] poll error: \(msg)")
        }
    }

    private func processPoll(_ doc: [String: Any]) {
        if let e = doc["error"] as? String {
            notePollError(e)
            return
        }
        lastPollError = ""
        let href = (doc["href"] as? String) ?? ""
        if href != lastHref {
            lastHref = href
            lastLogTotal = -1
            seenRes.removeAll()
            seenPanel.removeAll()
            lastUI = ""
            lastAimTag = ""
            lastAimCount = 0
            LogStore.shared.append(.deviceWeb, level: "info",
                                   "[PAGE] document \(href) title=\(doc["title"] as? String ?? "")")
        }
        let ready = (doc["ready"] as? Bool) ?? false
        let status = (doc["status"] as? String) ?? ""
        let sys = (doc["sys"] as? Bool) ?? false
        let hb = (doc["hb"] as? Bool) ?? false
        let gate = (doc["gate"] as? Bool) ?? false
        let meta = "ready=\(ready) status=\(status) sys=\(sys) halfHost=\(hb) gate=\(gate)"
        if meta != lastMeta {
            if !lastMeta.isEmpty || sys || ready || hb || gate {
                LogStore.shared.append(.deviceWeb, level: (sys || ready || hb) ? "ok" : "info",
                                       "[PAGE] \(meta) title=\(doc["title"] as? String ?? "")")
            }
            lastMeta = meta
        }

        // window.__log
        let total = (doc["logTotal"] as? NSNumber)?.intValue ?? 0
        let tail = (doc["logTail"] as? [String]) ?? []
        if total != lastLogTotal {
            var start = 0
            if lastLogTotal >= 0 && total > lastLogTotal {
                let fresh = total - lastLogTotal
                if fresh <= tail.count { start = tail.count - fresh }
            }
            if start < tail.count {
                var n = 0
                for line in tail[start...] {
                    if n >= 120 { break }
                    LogStore.shared.append(.deviceWeb, level: "info", "[LOG] \(line)")
                    n += 1
                }
            }
            lastLogTotal = total
        }

        // #result
        let res = (doc["res"] as? String) ?? ""
        if !res.isEmpty {
            let lines = res.components(separatedBy: "\n")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            var emitted = 0
            for line in lines where !seenRes.contains(line) {
                if emitted >= 80 { break }
                seenRes.insert(line)
                LogStore.shared.append(.deviceWeb, level: line.hasPrefix("==") ? "ok" : "info", "[RESULT] \(line)")
                emitted += 1
            }
            if seenRes.count > 5000 { seenRes.removeAll() }
        }

        // #w18ui panel
        let ui = (doc["ui"] as? String) ?? ""
        if ui != lastUI {
            lastUI = ui
            if !ui.isEmpty {
                let lines = ui.components(separatedBy: "\n")
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }
                var emitted = 0
                for line in lines where !seenPanel.contains(line) {
                    if emitted >= 80 { break }
                    seenPanel.insert(line)
                    LogStore.shared.append(.deviceWeb, level: "ok", "[PANEL] \(line.prefix(2000))")
                    emitted += 1
                }
                if seenPanel.count > 5000 { seenPanel.removeAll() }
            }
        }

        // localStorage c43aim (page's own saved aim log)
        let aim = (doc["aim"] as? String) ?? ""
        if !aim.isEmpty, let data = aim.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let tag = (obj["u"] as? String) ?? ""
            let alog = (obj["log"] as? [String]) ?? []
            if tag != lastAimTag || alog.count < lastAimCount {
                lastAimTag = tag
                lastAimCount = 0
            }
            if alog.count > lastAimCount {
                for line in alog[lastAimCount...] {
                    LogStore.shared.append(.deviceWeb, level: "info", "[AIM] \(line)")
                }
                lastAimCount = alog.count
            }
        }
    }

    // MARK: - WKNavigationDelegate

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        LogStore.shared.append(.deviceWeb, level: "info",
                               "[NAV] start \(webView.url?.absoluteString ?? "?")")
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        LogStore.shared.append(.deviceWeb, level: "info",
                               "[NAV] commit \(webView.url?.absoluteString ?? "?")")
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        resetPageTracking()
        LogStore.shared.append(.deviceWeb, level: "ok",
                               "[NAV] finish \(webView.url?.absoluteString ?? "?") title=\(webView.title ?? "")")
        // poll immediately so the initial page log lands without waiting
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.pollPage() }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        LogStore.shared.append(.deviceWeb, level: "error",
                               "[NAV] FAIL \(webView.url?.absoluteString ?? "?") : \(error.localizedDescription)")
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        LogStore.shared.append(.deviceWeb, level: "error",
                               "[NAV] FAIL(provisional) \(webView.url?.absoluteString ?? "?") : \(error.localizedDescription)")
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        webContentTerminated = true
        LogStore.shared.append(.deviceWeb, level: "error",
                               "[WEB] WebContent process terminated (crash/jetsam) url=\(webView.url?.absoluteString ?? "?")")
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        if navigationResponse.isForMainFrame, let http = navigationResponse.response as? HTTPURLResponse {
            LogStore.shared.append(.deviceWeb, level: http.statusCode >= 400 ? "warn" : "info",
                                   "[HTTP] \(http.statusCode) \(http.url?.absoluteString ?? "?")")
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didReceive challenge: URLAuthenticationChallenge,
                 completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        if let trust = challenge.protectionSpace.serverTrust {
            completionHandler(.useCredential, URLCredential(trust: trust))
        } else {
            completionHandler(.performDefaultHandling, nil)
        }
    }

    // MARK: - WKUIDelegate

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        LogStore.shared.append(.deviceWeb, level: "warn", "[ALERT] \(message)")
        let a = UIAlertController(title: "页面提示", message: message, preferredStyle: .alert)
        a.addAction(UIAlertAction(title: "好", style: .default) { _ in completionHandler() })
        present(a, animated: true)
    }

    // MARK: - WKScriptMessageHandler (console hook)

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "wtlog", let body = message.body as? [String: Any] else { return }
        let level = (body["level"] as? String) ?? "info"
        let msg = (body["msg"] as? String) ?? ""
        let lvl: String
        switch level {
        case "error": lvl = "error"
        case "warn": lvl = "warn"
        case "debug": lvl = "debug"
        default: lvl = "info"
        }
        LogStore.shared.append(.deviceWeb, level: lvl, "[CONSOLE:\(level)] \(msg)")
    }
}

extension WebViewController: UITextFieldDelegate {
    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        load(textField.text ?? "")
        textField.resignFirstResponder()
        return true
    }
}
