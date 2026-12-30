import Foundation

enum WTSettings {
    private static let d = UserDefaults.standard

    /// Filled by the user from the sl0web startup log (the server detects
    /// the current machine IPv4 itself). Empty until configured - no fixed IP.
    static var serverBase: String {
        get { d.string(forKey: "wt.serverBase") ?? "" }
        set { d.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "wt.serverBase") }
    }

    static var landingURL: String {
        get {
            if let v = d.string(forKey: "wt.landingURL"),
               !v.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return v.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            var b = serverBase.trimmingCharacters(in: .whitespacesAndNewlines)
            while b.hasSuffix("/") { b.removeLast() }
            return b.isEmpty ? "" : b + "/"
        }
        set { d.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "wt.landingURL") }
    }

    /// Inject a tiny console/error hook at document start. OFF by default:
    /// any script injected before the chain page runs can perturb its heap
    /// layout, so turn it on only while debugging.
    static var consoleHook: Bool {
        get {
            if d.object(forKey: "wt.consoleHook") == nil { return false }
            return d.bool(forKey: "wt.consoleHook")
        }
        set { d.set(newValue, forKey: "wt.consoleHook") }
    }

    /// Poll the page for window.__log / #result / #w18ui / localStorage c43aim.
    static var pagePoll: Bool {
        get {
            if d.object(forKey: "wt.pagePoll") == nil { return true }
            return d.bool(forKey: "wt.pagePoll")
        }
        set { d.set(newValue, forKey: "wt.pagePoll") }
    }

    /// Seconds between server log-file tail polls.
    static var pollInterval: Double {
        get {
            let v = d.double(forKey: "wt.pollInterval")
            return v >= 0.25 ? min(v, 5.0) : 0.6
        }
        set { d.set(max(0.25, min(newValue, 5.0)), forKey: "wt.pollInterval") }
    }

    static var pagePollInterval: Double {
        get {
            let v = d.double(forKey: "wt.pagePollInterval")
            return v >= 0.5 ? min(v, 10.0) : 1.0
        }
        set { d.set(max(0.5, min(newValue, 10.0)), forKey: "wt.pagePollInterval") }
    }
}

extension Notification.Name {
    static let wtServerState = Notification.Name("wt.server.state")
    static let wtServerOnline = Notification.Name("wt.server.online")
    static let wtSelectTab = Notification.Name("wt.select.tab")
    static let wtSettingsChanged = Notification.Name("wt.settings.changed")
}
