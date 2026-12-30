import Foundation

/// Talks to sl0web over HTTPS/HTTP: tails the three server-side log streams
/// (`server`, `decoded`, `page`), polls `/sl0/api/state`, starts runs and
/// drives remote agent commands (eval/chainlog/status/...).
final class ServerClient: NSObject, URLSessionDelegate {
    static let shared = ServerClient()

    private var session: URLSession!
    private var logTimer: Timer?
    private var stateTimer: Timer?
    private var offsets: [String: Int] = [:]
    private(set) var started = false
    private(set) var online = false
    private(set) var stateDoc: [String: Any]?
    private var logInFlight = false
    private var stateInFlight = false
    private var failCount = 0

    var baseURL: String {
        var s = WTSettings.serverBase.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasSuffix("/") { s.removeLast() }
        return s
    }

    override init() {
        super.init()
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 6
        cfg.timeoutIntervalForResource = 10
        cfg.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        cfg.httpCookieStorage = nil
        cfg.urlCache = nil
        session = URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        if let trust = challenge.protectionSpace.serverTrust {
            completionHandler(.useCredential, URLCredential(trust: trust))
        } else {
            completionHandler(.performDefaultHandling, nil)
        }
    }

    // MARK: - lifecycle

    func start() {
        guard !started else { return }
        started = true
        offsets = [:]
        pollLogs()
        fetchState()
        stateTimer = Timer.scheduledTimer(withTimeInterval: 1.2, repeats: true) { [weak self] _ in
            self?.fetchState()
        }
        let iv = WTSettings.pollInterval
        logTimer = Timer.scheduledTimer(withTimeInterval: iv, repeats: true) { [weak self] _ in
            self?.pollLogs()
        }
    }

    func stop() {
        started = false
        logTimer?.invalidate()
        stateTimer?.invalidate()
        logTimer = nil
        stateTimer = nil
    }

    func restart() {
        stop()
        offsets = [:]
        failCount = 0
        if online {
            setOnline(false, note: "restart")
        }
        start()
    }

    private func makeURL(_ path: String, query: [String: String] = [:]) -> URL? {
        guard var comp = URLComponents(string: baseURL + path) else { return nil }
        if !query.isEmpty {
            comp.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        }
        return comp.url
    }

    private func getJSON(_ path: String, query: [String: String] = [:], timeout: TimeInterval = 6,
                         _ completion: @escaping ([String: Any]?, String?) -> Void) {
        guard let url = makeURL(path, query: query) else {
            DispatchQueue.main.async { completion(nil, "bad server URL") }
            return
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = timeout
        req.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        session.dataTask(with: req) { data, _, err in
            if let err = err {
                DispatchQueue.main.async { completion(nil, err.localizedDescription) }
                return
            }
            guard let data = data,
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                DispatchQueue.main.async { completion(nil, "invalid JSON reply") }
                return
            }
            DispatchQueue.main.async { completion(obj, nil) }
        }.resume()
    }

    private func postJSON(_ path: String, _ body: [String: Any],
                          _ completion: @escaping ([String: Any]?, String?) -> Void) {
        guard let url = makeURL(path) else {
            completion(nil, "bad server URL")
            return
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 8
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        session.dataTask(with: req) { data, _, err in
            if let err = err {
                DispatchQueue.main.async { completion(nil, err.localizedDescription) }
                return
            }
            guard let data = data,
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                DispatchQueue.main.async { completion(nil, "invalid JSON reply") }
                return
            }
            DispatchQueue.main.async { completion(obj, nil) }
        }.resume()
    }

    // MARK: - connection state

    private func markSuccess() {
        failCount = 0
        if !online { setOnline(true, note: "connected") }
    }

    private func markFailure() {
        failCount += 1
        if online && failCount >= 4 {
            setOnline(false, note: "offline")
        }
    }

    private func setOnline(_ on: Bool, note: String) {
        online = on
        NotificationCenter.default.post(name: .wtServerOnline, object: nil)
        if note != "restart" || !on {
            LogStore.shared.append(.deviceWeb, level: on ? "ok" : "error",
                                   "[SERVER] \(on ? "connected" : "offline") \(baseURL)")
        }
    }

    // MARK: - state

    func fetchState() {
        guard started, !stateInFlight else { return }
        stateInFlight = true
        getJSON("/sl0/api/state", query: ["feed": "0", "runs": "80"]) { [weak self] doc, _ in
            guard let self = self else { return }
            self.stateInFlight = false
            if let doc = doc, (doc["ok"] as? Bool) == true {
                self.stateDoc = doc
                self.markSuccess()
                NotificationCenter.default.post(name: .wtServerState, object: nil)
            } else {
                self.markFailure()
            }
        }
    }

    func params() -> [String: Any] {
        return (stateDoc?["params"] as? [String: Any]) ?? [:]
    }

    func runs() -> [[String: Any]] {
        return (stateDoc?["runs"] as? [[String: Any]]) ?? []
    }

    func devices() -> [[String: Any]] {
        return (stateDoc?["devices"] as? [[String: Any]]) ?? []
    }

    func stats() -> [String: Any] {
        return (stateDoc?["stats"] as? [String: Any]) ?? [:]
    }

    // MARK: - log tails

    func pollLogs() {
        guard started, !logInFlight else { return }
        logInFlight = true
        let map: [(String, LogSource)] = [("server", .serverLog), ("decoded", .beacons), ("page", .deviceAgent)]
        let group = DispatchGroup()
        var anyOK = false
        for (src, target) in map {
            var q: [String: String] = ["src": src, "max": "400"]
            if let off = offsets[src] {
                q["offset"] = String(off)
            } else {
                q["tail"] = "1"
            }
            group.enter()
            getJSON("/sl0/api/logs", query: q) { [weak self] doc, _ in
                if let doc = doc, (doc["ok"] as? Bool) == true {
                    if let next = doc["offset"] as? NSNumber {
                        self?.offsets[src] = next.intValue
                    }
                    let lines = (doc["lines"] as? [String]) ?? []
                    if !lines.isEmpty {
                        for line in lines {
                            // Hide the app's own API polling / command requests
                            // from the server log pane (old log lines may still
                            // contain them before sl0web suppressed them).
                            if target == .serverLog && (line.contains("\"GET /sl0/api/") || line.contains("\"POST /sl0/api/")) {
                                continue
                            }
                            LogStore.shared.append(target,
                                                   level: ServerClient.levelFor(target, line),
                                                   line)
                        }
                    }
                    anyOK = true
                }
                group.leave()
            }
        }
        group.notify(queue: .main) { [weak self] in
            guard let self = self else { return }
            self.logInFlight = false
            if anyOK { self.markSuccess() } else { self.markFailure() }
        }
    }

    static func levelFor(_ target: LogSource, _ line: String) -> String {
        let low = line.lowercased()
        switch target {
        case .serverLog:
            if low.contains("traceback") || low.contains("error") || low.contains("failed") || low.contains("exception") {
                return "error"
            }
            if low.contains("warn") { return "warn" }
            return "info"
        case .deviceAgent:
            if low.contains("/error ") || low.contains("error]") || low.contains("/js ") || low.contains("exception") || low.contains("unhandledrejection") {
                return "error"
            }
            if low.contains("/warn ") || low.contains("warn]") { return "warn" }
            if low.contains("/panel") || low.contains("/chain") { return "ok" }
            return "info"
        case .beacons:
            if low.contains("nofake") || low.contains("abort") || low.contains("xerr") || low.contains("dxerr") || low.contains("done ") && low.contains("err") {
                return "error"
            }
            if low.contains(" pl/") || low.contains(" d=") || low.contains(" pl/install") { return "ok" }
            if low.contains("probed") || low.contains(" d \"") || low.contains(" d=") { return "beacon" }
            return "beacon"
        case .deviceWeb:
            if low.contains("error") || low.contains("fail") || low.contains("terminated") {
                return "error"
            }
            if low.contains("warn") { return "warn" }
            return "info"
        }
    }

    // MARK: - run control

    func startRun(mode: String, extra: String = "",
                  completion: @escaping ([String: Any]?, String?) -> Void) {
        var body: [String: Any] = ["mode": mode]
        if !extra.isEmpty { body["extra"] = extra }
        postJSON("/sl0/api/run/start", body) { [weak self] doc, err in
            guard let doc = doc, (doc["ok"] as? Bool) == true else {
                let msg = err ?? (doc?["error"] as? String) ?? "run/start failed"
                LogStore.shared.append(.deviceWeb, level: "error", "[RUN] start \(mode) failed: \(msg)")
                completion(nil, msg)
                return
            }
            let tag = (doc["tag"] as? String) ?? "?"
            let url = (doc["url"] as? String) ?? ""
            LogStore.shared.append(.deviceWeb, level: "ok", "[RUN] started mode=\(mode)\(extra.isEmpty ? "" : " extra=\(extra)") tag=\(tag) url=\(url)")
            self?.pollLogs()
            self?.fetchState()
            completion(doc, nil)
        }
    }

    // MARK: - remote agent commands

    func sendCommand(deviceId: String, type: String, args: [String: Any] = [:],
                     timeout: TimeInterval = 25,
                     completion: @escaping ([String: Any]?, String?) -> Void) {
        LogStore.shared.append(.deviceWeb, level: "info",
                               "[AGENT] → \(type) \(ServerClient.compactJSON(args)) device=\(deviceId)")
        postJSON("/sl0/api/device/\(deviceId)/cmd", ["type": type, "args": args]) { [weak self] doc, err in
            guard let doc = doc, (doc["ok"] as? Bool) == true, let cid = doc["cid"] as? String else {
                let msg = err ?? (doc?["error"] as? String) ?? "command enqueue failed"
                LogStore.shared.append(.deviceWeb, level: "error", "[AGENT] ✗ \(msg)")
                completion(nil, msg)
                return
            }
            self?.waitCommand(cid: cid, deadline: Date().addingTimeInterval(timeout), completion: completion)
        }
    }

    private func waitCommand(cid: String, deadline: Date,
                             completion: @escaping ([String: Any]?, String?) -> Void) {
        if Date() > deadline {
            LogStore.shared.append(.deviceWeb, level: "error", "[AGENT] command \(cid) timed out")
            completion(nil, "command timeout")
            return
        }
        getJSON("/sl0/api/cmd", query: ["cid": cid]) { [weak self] doc, _ in
            if let cmd = doc?["command"] as? [String: Any],
               let status = cmd["status"] as? String, status == "done" || status == "error" {
                let ok = (cmd["ok"] as? Bool) ?? (status == "done")
                let text = ServerClient.prettyCommand(cmd)
                LogStore.shared.append(.deviceWeb, level: ok ? "ok" : "error", "[AGENT] ← \(text)")
                completion(cmd, nil)
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                self?.waitCommand(cid: cid, deadline: deadline, completion: completion)
            }
        }
    }

    static func prettyCommand(_ cmd: [String: Any]) -> String {
        let ok = (cmd["ok"] as? Bool) ?? false
        let ms = cmd["ms"].map { "\($0)" } ?? "-"
        if !ok {
            return "FAILED (\(ms)ms): " + ((cmd["error"] as? String) ?? "")
        }
        if let result = cmd["result"] as? [String: Any] {
            if let vs = result["valueString"] as? String, (cmd["type"] as? String) == "eval" {
                return vs
            }
            if let d = try? JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]),
               let s = String(data: d, encoding: .utf8) {
                return s
            }
        }
        if let r = cmd["result"] {
            return "\(r)"
        }
        return "ok"
    }

    static func prettyJSON(_ obj: Any?) -> String {
        guard let obj = obj else { return "null" }
        if let s = obj as? String { return s }
        if JSONSerialization.isValidJSONObject(obj),
           let d = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]),
           let s = String(data: d, encoding: .utf8) {
            return s
        }
        return "\(obj)"
    }

    static func compactJSON(_ obj: Any?) -> String {
        guard let obj = obj else { return "{}" }
        if JSONSerialization.isValidJSONObject(obj),
           let d = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]),
           let s = String(data: d, encoding: .utf8) {
            return s
        }
        return "\(obj)"
    }
}
