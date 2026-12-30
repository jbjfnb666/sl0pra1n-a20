import Foundation
import UIKit

enum LogSource: String, CaseIterable {
    case deviceWeb
    case deviceAgent
    case serverLog
    case beacons

    var title: String {
        switch self {
        case .deviceWeb: return "WebView"
        case .deviceAgent: return "Agent 页"
        case .serverLog: return "服务端"
        case .beacons: return "Beacon"
        }
    }

    var fileName: String {
        switch self {
        case .deviceWeb: return "device-web.log"
        case .deviceAgent: return "device-agent.log"
        case .serverLog: return "server.log"
        case .beacons: return "beacons.log"
        }
    }
}

struct LogLine {
    let seq: Int
    let source: LogSource
    let level: String
    let time: String
    let text: String
}

/// Thread-safe in-memory ring buffer + append-only session recorder.
///
/// Every line is written to Documents/Sessions/<timestamp>/<source>.log and
/// to all.log, so the session survives a WebContent crash and can be shared
/// or pulled off the device with the Files app / Finder file sharing.
final class LogStore {
    static let shared = LogStore()
    static let didAppend = Notification.Name("wt.logstore.didAppend")
    static let didReset = Notification.Name("wt.logstore.didReset")
    static let didClearView = Notification.Name("wt.logstore.didClearView")

    private let queue = DispatchQueue(label: "wt.logstore")
    private var storage: [LogSource: [LogLine]] = [:]
    private var seq = 0
    private let maxLines = 6000
    private(set) var sessionDir: URL
    private var handles: [LogSource: FileHandle] = [:]
    private var allHandle: FileHandle?
    private let isoFmt: ISO8601DateFormatter
    private let timeFmt: DateFormatter
    private let dateFmt: DateFormatter
    private var clearedSeq: [LogSource: Int] = [:]

    private init() {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        isoFmt = iso

        let tf = DateFormatter()
        tf.locale = Locale(identifier: "en_US_POSIX")
        tf.dateFormat = "HH:mm:ss.SSS"
        timeFmt = tf

        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyyMMdd-HHmmss"
        dateFmt = df

        sessionDir = LogStore.makeSessionDir(dateFmt: df)
        for s in LogSource.allCases {
            storage[s] = []
            clearedSeq[s] = 0
        }
        openFiles()
    }

    private static func makeSessionDir(dateFmt: DateFormatter) -> URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        let root = docs.appendingPathComponent("Sessions", isDirectory: true)
        let name = "session-" + dateFmt.string(from: Date())
        var url = root.appendingPathComponent(name, isDirectory: true)
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = root.appendingPathComponent("\(name)-\(n)", isDirectory: true)
            n += 1
        }
        return url
    }

    private func openFiles() {
        let fm = FileManager.default
        try? fm.createDirectory(at: sessionDir, withIntermediateDirectories: true)
        for s in LogSource.allCases {
            let u = sessionDir.appendingPathComponent(s.fileName)
            fm.createFile(atPath: u.path, contents: nil)
            if let h = try? FileHandle(forWritingTo: u) {
                handles[s] = h
            }
        }
        let allURL = sessionDir.appendingPathComponent("all.log")
        fm.createFile(atPath: allURL.path, contents: nil)
        allHandle = try? FileHandle(forWritingTo: allURL)
        let meta: [String: Any] = [
            "created": isoFmt.string(from: Date()),
            "bundle": Bundle.main.bundleIdentifier ?? "",
            "device": UIDevice.current.name,
            "iOS": UIDevice.current.systemVersion,
            "serverBase": WTSettings.serverBase,
            "landingURL": WTSettings.landingURL,
            "consoleHook": WTSettings.consoleHook,
            "pagePoll": WTSettings.pagePoll
        ]
        if let data = try? JSONSerialization.data(withJSONObject: meta, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: sessionDir.appendingPathComponent("meta.json"))
        }
    }

    func append(_ source: LogSource, level: String = "info", _ text: String) {
        let now = Date()
        let iso = isoFmt.string(from: now)
        let stamp = timeFmt.string(from: now)
        let parts = text.replacingOccurrences(of: "\r", with: "").components(separatedBy: "\n")
        queue.async {
            var lines: [LogLine] = []
            var out = ""
            for p in parts {
                if p.isEmpty && parts.count > 1 { continue }
                self.seq += 1
                lines.append(LogLine(seq: self.seq, source: source, level: level, time: stamp, text: p))
                out += "\(iso) [\(source.rawValue)] [\(level)] \(p)\n"
            }
            guard !lines.isEmpty else { return }
            var arr = self.storage[source] ?? []
            arr.append(contentsOf: lines)
            if arr.count > self.maxLines {
                arr.removeFirst(arr.count - self.maxLines)
            }
            self.storage[source] = arr
            if let data = out.data(using: .utf8) {
                try? self.handles[source]?.write(contentsOf: data)
                try? self.allHandle?.write(contentsOf: data)
            }
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: LogStore.didAppend, object: nil,
                                                userInfo: ["source": source.rawValue])
            }
        }
    }

    func snapshot(_ source: LogSource) -> [LogLine] {
        return queue.sync {
            let arr = storage[source] ?? []
            let cut = clearedSeq[source] ?? 0
            return arr.filter { $0.seq > cut }
        }
    }

    func count(_ source: LogSource) -> Int {
        return queue.sync {
            let arr = storage[source] ?? []
            let cut = clearedSeq[source] ?? 0
            return arr.reduce(0) { $0 + ($1.seq > cut ? 1 : 0) }
        }
    }

    func clearView(_ source: LogSource) {
        queue.sync {
            clearedSeq[source] = seq
        }
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: LogStore.didClearView, object: nil,
                                            userInfo: ["source": source.rawValue])
        }
    }

    func flush() {
        queue.sync {
            for (_, h) in handles { try? h.synchronize() }
            try? allHandle?.synchronize()
        }
    }

    func sessionFiles() -> [URL] {
        flush()
        var urls: [URL] = []
        let all = sessionDir.appendingPathComponent("all.log")
        if FileManager.default.fileExists(atPath: all.path) { urls.append(all) }
        for s in LogSource.allCases {
            let u = sessionDir.appendingPathComponent(s.fileName)
            if FileManager.default.fileExists(atPath: u.path) { urls.append(u) }
        }
        let meta = sessionDir.appendingPathComponent("meta.json")
        if FileManager.default.fileExists(atPath: meta.path) { urls.append(meta) }
        return urls
    }

    func combinedText() -> String {
        var all: [LogLine] = []
        for s in LogSource.allCases {
            all.append(contentsOf: snapshot(s))
        }
        all.sort { $0.seq < $1.seq }
        return all.map { "\($0.time) [\($0.source.rawValue)] [\($0.level)] \($0.text)" }.joined(separator: "\n")
    }

    func newSession() {
        queue.sync {
            for (_, h) in handles {
                try? h.synchronize()
                try? h.close()
            }
            handles.removeAll()
            try? allHandle?.synchronize()
            try? allHandle?.close()
            allHandle = nil
            sessionDir = LogStore.makeSessionDir(dateFmt: dateFmt)
            for s in LogSource.allCases {
                storage[s] = []
                clearedSeq[s] = 0
            }
            seq = 0
            openFiles()
        }
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: LogStore.didReset, object: nil)
        }
    }
}
