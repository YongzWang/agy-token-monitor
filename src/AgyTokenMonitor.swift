import AppKit
import Darwin
import Foundation

// MARK: - Configuration Model

struct MenuBarConfig: Codable {
    var refreshIntervalSec: Int = 10
    var showContext: Bool = true
    var show5h: Bool = true
    var showWeekly: Bool = false
    var contextWarn: Double = 0.6
    var contextDanger: Double = 0.85
    var quotaWarn: Double = 0.5
    var quotaDanger: Double = 0.2

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let rawSec = (try? c.decodeIfPresent(Int.self, forKey: .refreshIntervalSec)) ?? 10
        refreshIntervalSec = min(300, max(3, rawSec))
        showContext = (try? c.decodeIfPresent(Bool.self, forKey: .showContext)) ?? true
        show5h = (try? c.decodeIfPresent(Bool.self, forKey: .show5h)) ?? true
        showWeekly = (try? c.decodeIfPresent(Bool.self, forKey: .showWeekly)) ?? false
        contextWarn = (try? c.decodeIfPresent(Double.self, forKey: .contextWarn)) ?? 0.6
        contextDanger = (try? c.decodeIfPresent(Double.self, forKey: .contextDanger)) ?? 0.85
        quotaWarn = (try? c.decodeIfPresent(Double.self, forKey: .quotaWarn)) ?? 0.5
        quotaDanger = (try? c.decodeIfPresent(Double.self, forKey: .quotaDanger)) ?? 0.2
    }

    mutating func clamped() {
        refreshIntervalSec = min(300, max(3, refreshIntervalSec))
    }
}

// MARK: - Snapshot Model

struct QuotaBucket {
    let window: String
    let label: String
    let remaining: Double
    let resetTime: Date?
}

struct QuotaGroup {
    let name: String
    let buckets: [QuotaBucket]
}

struct MonitorSnapshot {
    let title: String
    let model: String
    let used: Double
    let max: Double
    let calls: Int
    let groups: [QuotaGroup]
    let fetchedAt: Date
    let error: String?
    let isOffline: Bool

    var contextFraction: Double {
        max > 0 ? min(1.0, used / max) : 0.0
    }

    var primary5hBucket: (group: String, bucket: QuotaBucket)? {
        let lowerModel = model.lowercased()
        let preferClaude = lowerModel.contains("claude") || lowerModel.contains("gpt")
        let preferGemini = lowerModel.contains("gemini")
        var fallback: (String, QuotaBucket)?
        for g in groups {
            guard let b = g.buckets.first(where: { $0.window == "5h" }) else { continue }
            let gLower = g.name.lowercased()
            if preferClaude && (gLower.contains("claude") || gLower.contains("gpt")) {
                return (g.name, b)
            }
            if preferGemini && gLower.contains("gemini") {
                return (g.name, b)
            }
            if fallback == nil || b.remaining < fallback!.1.remaining {
                fallback = (g.name, b)
            }
        }
        return fallback
    }

    var primaryWeeklyBucket: (group: String, bucket: QuotaBucket)? {
        let lowerModel = model.lowercased()
        let preferClaude = lowerModel.contains("claude") || lowerModel.contains("gpt")
        let preferGemini = lowerModel.contains("gemini")
        var fallback: (String, QuotaBucket)?
        for g in groups {
            guard let b = g.buckets.first(where: { $0.window == "weekly" }) else { continue }
            let gLower = g.name.lowercased()
            if preferClaude && (gLower.contains("claude") || gLower.contains("gpt")) {
                return (g.name, b)
            }
            if preferGemini && gLower.contains("gemini") {
                return (g.name, b)
            }
            if fallback == nil || b.remaining < fallback!.1.remaining {
                fallback = (g.name, b)
            }
        }
        return fallback
    }
}

// MARK: - Formatting Helpers

enum FormatterUtil {
    static let isoWithFrac: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    static let isoPlain: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    static func parseISO(_ str: String?) -> Date? {
        guard let str = str, !str.isEmpty else { return nil }
        return isoWithFrac.date(from: str) ?? isoPlain.date(from: str)
    }

    static func tokens(_ n: Double) -> String {
        if n >= 1_000_000 { return String(format: "%.2fM", n / 1_000_000) }
        if n >= 1_000 { return String(format: "%.1fk", n / 1_000) }
        return String(format: "%.0f", n)
    }

    static func percent(_ ratio: Double) -> String {
        let clamped = max(0, min(1, ratio))
        if clamped > 0 && clamped < 0.1 {
            return String(format: "%.1f%%", clamped * 100)
        }
        return String(format: "%.0f%%", clamped * 100)
    }

    static func truncate(_ text: String, maxLength: Int = 42) -> String {
        guard text.count > maxLength else { return text }
        return String(text.prefix(maxLength)) + "…"
    }

    static let timeOnlyFmt: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    static let dateTimeFmt: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "M/d HH:mm"
        return f
    }()

    static func fullResetTime(_ date: Date?) -> String {
        guard let date = date else { return "未使用 · 满额" }
        if date.timeIntervalSinceNow <= 0 { return "即将重置" }
        if Calendar.current.isDateInToday(date) {
            return "\(timeOnlyFmt.string(from: date)) 重置"
        }
        return "\(dateTimeFmt.string(from: date)) 重置"
    }
}

// MARK: - Language Server Client

final class LanguageServerClient {
    private static let offlineErrorCode = 1001

    private let appDir: URL
    private let session: URLSession
    private let cacheLock = NSLock()
    private var cachedEndpoint: (port: Int, csrf: String)?

    init() {
        let envDir = ProcessInfo.processInfo.environment["ANTIGRAVITY_APP_DATA_DIR"]
        if let envDir = envDir, !envDir.isEmpty {
            self.appDir = URL(fileURLWithPath: envDir)
        } else {
            self.appDir = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent(".gemini/antigravity")
        }
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 5
        cfg.timeoutIntervalForResource = 8
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        self.session = URLSession(configuration: cfg)
    }

    func invalidateCache() {
        cacheLock.lock()
        cachedEndpoint = nil
        cacheLock.unlock()
    }

    private func getCachedEndpoint() -> (port: Int, csrf: String)? {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        return cachedEndpoint
    }

    private func setCachedEndpoint(_ ep: (port: Int, csrf: String)?) {
        cacheLock.lock()
        cachedEndpoint = ep
        cacheLock.unlock()
    }

    private func clearCachedEndpointIfMatches(_ ep: (port: Int, csrf: String)) {
        cacheLock.lock()
        if let cached = cachedEndpoint, cached.port == ep.port && cached.csrf == ep.csrf {
            cachedEndpoint = nil
        }
        cacheLock.unlock()
    }

    private func isProcessAlive(_ pid: Int) -> Bool {
        if pid <= 0 { return true }
        if kill(pid_t(pid), 0) == 0 { return true }
        return errno == EPERM
    }

    private func resolveEndpoints() throws -> (candidates: [(port: Int, csrf: String)], hasAlivePid: Bool) {
        let daemonDir = appDir.appendingPathComponent("daemon")
        let files = (try? FileManager.default.contentsOfDirectory(
            at: daemonDir,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        )) ?? []

        let hubFiles = files
            .filter { $0.lastPathComponent.hasPrefix("hub_") && $0.pathExtension == "json" }
            .sorted { a, b in
                let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return da > db
            }

        var alive: [(port: Int, csrf: String)] = []
        var fallback: [(port: Int, csrf: String)] = []
        var seen = Set<String>()

        for file in hubFiles {
            if let data = try? Data(contentsOf: file),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let port = obj["httpPort"] as? Int, port > 0,
               let csrf = obj["csrfToken"] as? String, !csrf.isEmpty {
                let key = "\(port):\(csrf)"
                if seen.contains(key) { continue }
                seen.insert(key)
                if let pid = obj["pid"] as? Int, pid > 0, !isProcessAlive(pid) {
                    fallback.append((port, csrf))
                } else {
                    alive.append((port, csrf))
                }
            }
        }

        var candidates = alive.isEmpty ? fallback : alive

        // Env vars are appended ONLY as a final fallback (never short-circuiting hub_*.json scan).
        let env = ProcessInfo.processInfo.environment
        if let addr = env["ANTIGRAVITY_LS_ADDRESS"],
           let csrf = env["ANTIGRAVITY_CSRF_TOKEN"],
           !csrf.isEmpty,
           let portStr = addr.split(separator: ":").last,
           let port = Int(portStr), port > 0 {
            let key = "\(port):\(csrf)"
            if !seen.contains(key) {
                candidates.append((port, csrf))
            }
        }

        if candidates.isEmpty {
            throw NSError(
                domain: "AgyTokenMonitor",
                code: Self.offlineErrorCode,
                userInfo: [NSLocalizedDescriptionKey: "未找到运行中的 Antigravity 服务"]
            )
        }
        return (candidates, !alive.isEmpty)
    }

    private func callRPC(_ method: String, body: [String: Any], endpoint: (port: Int, csrf: String)) -> [String: Any]? {
        guard let url = URL(string: "http://127.0.0.1:\(endpoint.port)/exa.language_server_pb.LanguageServerService/\(method)") else {
            return nil
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(endpoint.csrf, forHTTPHeaderField: "x-codeium-csrf-token")
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)

        let sem = DispatchSemaphore(value: 0)
        var result: [String: Any]?
        session.dataTask(with: req) { data, resp, _ in
            defer { sem.signal() }
            guard let http = resp as? HTTPURLResponse, http.statusCode == 200, let data = data else {
                return
            }
            result = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        }.resume()
        if sem.wait(timeout: .now() + 8) == .timedOut {
            return nil
        }
        return result
    }

    func fetchSnapshot() -> MonitorSnapshot {
        do {
            let resolved = try resolveEndpoints()
            var candidates: [(port: Int, csrf: String)] = []
            if let cached = getCachedEndpoint() {
                candidates.append(cached)
            }
            for ep in resolved.candidates {
                if !candidates.contains(where: { $0.port == ep.port && $0.csrf == ep.csrf }) {
                    candidates.append(ep)
                }
            }

            var activeEndpoint: (port: Int, csrf: String)?
            var quotaRaw: [String: Any]?
            for ep in candidates {
                if let res = callRPC("RetrieveUserQuotaSummary", body: [:], endpoint: ep) {
                    activeEndpoint = ep
                    quotaRaw = res
                    break
                }
                clearCachedEndpointIfMatches(ep)
            }

            guard let ep = activeEndpoint else {
                invalidateCache()
                return MonitorSnapshot(
                    title: "未连接",
                    model: "",
                    used: 0,
                    max: 0,
                    calls: 0,
                    groups: [],
                    fetchedAt: Date(),
                    error: resolved.hasAlivePid ? "无法连接到 Antigravity 服务" : "Antigravity 客户端未运行",
                    isOffline: !resolved.hasAlivePid
                )
            }
            setCachedEndpoint(ep)

            let groups = parseQuota(quotaRaw)
            let convsRaw = callRPC("GetAllCascadeTrajectories", body: [:], endpoint: ep)
            let target = pickActiveConversation(convsRaw)

            var used = 0.0
            var maxCtx = 0.0
            var model = ""
            var calls = 0

            if let target = target,
               let metaRaw = callRPC("GetCascadeTrajectoryGeneratorMetadata", body: ["cascadeId": target.id], endpoint: ep) {
                let parsed = parseContext(metaRaw)
                used = parsed.used
                maxCtx = parsed.max
                model = parsed.model
                calls = parsed.calls
            }

            return MonitorSnapshot(
                title: target?.title ?? "无活跃对话",
                model: model,
                used: used,
                max: maxCtx,
                calls: calls,
                groups: groups,
                fetchedAt: Date(),
                error: nil,
                isOffline: false
            )
        } catch let nsErr as NSError {
            invalidateCache()
            let offline = (nsErr.domain == "AgyTokenMonitor" && nsErr.code == Self.offlineErrorCode)
            return MonitorSnapshot(
                title: offline ? "离线" : "未连接",
                model: "",
                used: 0,
                max: 0,
                calls: 0,
                groups: [],
                fetchedAt: Date(),
                error: nsErr.localizedDescription,
                isOffline: offline
            )
        }
    }

    private func numVal(_ v: Any?) -> Double {
        if let d = v as? Double { return d }
        if let i = v as? Int { return Double(i) }
        if let n = v as? NSNumber { return n.doubleValue }
        if let s = v as? String, let d = Double(s) { return d }
        return 0
    }

    private func parseQuota(_ raw: [String: Any]?) -> [QuotaGroup] {
        guard let resp = raw?["response"] as? [String: Any],
              let list = resp["groups"] as? [[String: Any]] else { return [] }
        return list.map { g in
            let name = (g["displayName"] as? String) ?? "Models"
            let rawBuckets = (g["buckets"] as? [[String: Any]]) ?? []
            let buckets = rawBuckets.map { b -> QuotaBucket in
                let window = (b["window"] as? String) ?? ""
                let label = (b["displayName"] as? String) ?? window
                let remVal = b["remainingFraction"]
                let rem: Double = (remVal == nil || remVal is NSNull) ? 1.0 : numVal(remVal)
                let reset = FormatterUtil.parseISO(b["resetTime"] as? String)
                return QuotaBucket(window: window, label: label, remaining: rem, resetTime: reset)
            }
            return QuotaGroup(name: name, buckets: buckets)
        }
    }

    private func pickActiveConversation(_ raw: [String: Any]?) -> (id: String, title: String)? {
        guard let summaries = raw?["trajectorySummaries"] as? [String: [String: Any]] else { return nil }
        struct Item { let id: String; let title: String; let running: Bool; let modified: String }
        let items: [Item] = summaries.compactMap { (id, s) in
            if let type = s["trajectoryType"] as? String, type != "CORTEX_TRAJECTORY_TYPE_CASCADE" {
                return nil
            }
            let ann = s["annotations"] as? [String: Any]
            let title = (ann?["title"] as? String) ?? (s["summary"] as? String) ?? String(id.prefix(8))
            let status = (s["status"] as? String) ?? ""
            let modified = (s["lastModifiedTime"] as? String) ?? ""
            return Item(id: id, title: title, running: status.contains("RUNNING"), modified: modified)
        }
        let sorted = items.sorted { $0.modified > $1.modified }
        if let running = sorted.first(where: { $0.running }) {
            return (running.id, running.title)
        }
        return sorted.first.map { ($0.id, $0.title) }
    }

    private func parseContext(_ raw: [String: Any]) -> (used: Double, max: Double, model: String, calls: Int) {
        let gens = (raw["generatorMetadata"] as? [[String: Any]]) ?? []
        var estimated = 0.0
        var maxCtx = 0.0
        var model = ""
        var calls = 0
        var lastTotal = 0.0

        for g in gens {
            guard let cm = g["chatModel"] as? [String: Any] else { continue }
            if let md = cm["modelDisplayName"] as? String { model = md }
            if let start = cm["chatStartMetadata"] as? [String: Any],
               let cw = start["contextWindowMetadata"] as? [String: Any] {
                estimated = numVal(cw["estimatedTokensUsed"])
                maxCtx = numVal(cw["maxContextTokens"])
            }
            if let usage = cm["usage"] as? [String: Any] {
                calls += 1
                let inp = numVal(usage["inputTokens"])
                let out = numVal(usage["outputTokens"])
                let cr = numVal(usage["cacheReadTokens"])
                let cw = numVal(usage["cacheWriteTokens"] ?? usage["cacheCreationTokens"])
                lastTotal = inp + cr + cw + out
            }
        }
        return (max(estimated, lastTotal), maxCtx, model, calls)
    }
}

// MARK: - Menu Bar Controller

final class MenuBarController: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let configDir: URL
    private let configURL: URL
    private let pidURL: URL
    private let daemonDir: URL
    private let client = LanguageServerClient()

    private var config = MenuBarConfig()
    private var configMtime: Date = .distantPast
    private var lastSnapshot: MonitorSnapshot?

    private var statusItem: NSStatusItem!
    private let menu = NSMenu()
    private var pollTimer: Timer?
    private var daemonDebounceWork: DispatchWorkItem?
    private var daemonSource: DispatchSourceFileSystemObject?
    private var daemonFD: Int32 = -1
    private var sigUsr1Source: DispatchSourceSignal?
    private var sigTermSource: DispatchSourceSignal?
    private var sigIntSource: DispatchSourceSignal?

    private let fetchLock = NSLock()
    private var isFetching = false

    init(configDir: URL) {
        self.configDir = configDir
        self.configURL = configDir.appendingPathComponent("config.json")
        self.pidURL = configDir.appendingPathComponent("agy-token-monitor.pid")
        let envDir = ProcessInfo.processInfo.environment["ANTIGRAVITY_APP_DATA_DIR"]
        if let envDir = envDir, !envDir.isEmpty {
            self.daemonDir = URL(fileURLWithPath: envDir).appendingPathComponent("daemon")
        } else {
            self.daemonDir = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent(".gemini/antigravity/daemon")
        }
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        writePidFile()
        installSignalHandlers()
        setupStatusItem()
        reloadConfig(force: true)
        startDaemonWatcher()
        observeWorkspaceEvents()
        refreshNow()
    }

    func applicationWillTerminate(_ notification: Notification) {
        stopDaemonWatcher()
        try? FileManager.default.removeItem(at: pidURL)
    }

    private func writePidFile() {
        try? FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)
        let pidStr = "\(ProcessInfo.processInfo.processIdentifier)\n"
        try? pidStr.write(to: pidURL, atomically: true, encoding: .utf8)
    }

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        statusItem.button?.attributedTitle = NSAttributedString(
            string: "● AGY --",
            attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
                .foregroundColor: NSColor.secondaryLabelColor,
            ]
        )
        menu.delegate = self
        menu.autoenablesItems = false
        statusItem.menu = menu
    }

    private func installSignalHandlers() {
        signal(SIGUSR1, SIG_IGN)
        let usr1 = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)
        usr1.setEventHandler { [weak self] in
            self?.client.invalidateCache()
            self?.reloadConfig(force: true)
            self?.refreshNow()
        }
        usr1.resume()
        sigUsr1Source = usr1

        signal(SIGTERM, SIG_IGN)
        let term = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        term.setEventHandler {
            NSApp.terminate(nil)
        }
        term.resume()
        sigTermSource = term

        signal(SIGINT, SIG_IGN)
        let sigint = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
        sigint.setEventHandler {
            NSApp.terminate(nil)
        }
        sigint.resume()
        sigIntSource = sigint
    }

    private func startDaemonWatcher() {
        stopDaemonWatcher()
        let fd = open(daemonDir.path, O_EVTONLY)
        guard fd >= 0 else { return }
        daemonFD = fd

        let src = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .rename, .delete, .extend],
            queue: .main
        )
        src.setEventHandler { [weak self] in
            guard let self = self else { return }
            let flags = src.data
            if flags.contains(.delete) || flags.contains(.rename) {
                self.stopDaemonWatcher()
            }
            self.client.invalidateCache()
            self.scheduleDebouncedDaemonRefresh()
        }
        src.setCancelHandler { [fd] in
            close(fd)
        }
        src.resume()
        daemonSource = src
    }

    private func stopDaemonWatcher() {
        if let src = daemonSource {
            daemonSource = nil
            daemonFD = -1
            src.cancel()
        } else if daemonFD >= 0 {
            close(daemonFD)
            daemonFD = -1
        }
    }

    private func scheduleDebouncedDaemonRefresh() {
        daemonDebounceWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            if self.daemonSource == nil {
                self.startDaemonWatcher()
            }
            self.client.invalidateCache()
            self.refreshNow()
        }
        daemonDebounceWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
    }

    private func observeWorkspaceEvents() {
        let nc = NSWorkspace.shared.notificationCenter
        nc.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            guard app?.bundleIdentifier == "com.google.antigravity" else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                guard let self = self else { return }
                self.startDaemonWatcher()
                self.client.invalidateCache()
                self.refreshNow()
            }
        }
        nc.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            guard app?.bundleIdentifier == "com.google.antigravity" else { return }
            guard let self = self else { return }
            self.client.invalidateCache()
            self.refreshNow()
        }
    }

    private func reloadConfig(force: Bool = false) {
        let mtime = (try? FileManager.default.attributesOfItem(atPath: configURL.path)[.modificationDate] as? Date) ?? .distantPast
        if !force && mtime <= configMtime { return }
        configMtime = mtime

        if let data = try? Data(contentsOf: configURL),
           var decoded = try? JSONDecoder().decode(MenuBarConfig.self, from: data) {
            decoded.clamped()
            config = decoded
        } else if !FileManager.default.fileExists(atPath: configURL.path) {
            persistConfig()
        }

        rescheduleTimer()
        if let snap = lastSnapshot {
            renderTitle(snap)
        }
    }

    private func persistConfig() {
        config.clamped()
        try? FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? enc.encode(config) else { return }
        let tmp = configDir.appendingPathComponent("config.json.tmp.\(ProcessInfo.processInfo.processIdentifier)")
        try? data.write(to: tmp)
        _ = try? FileManager.default.replaceItemAt(configURL, withItemAt: tmp)
        configMtime = (try? FileManager.default.attributesOfItem(atPath: configURL.path)[.modificationDate] as? Date) ?? Date()
    }

    private func rescheduleTimer() {
        pollTimer?.invalidate()
        let sec = Double(min(300, max(3, config.refreshIntervalSec)))
        pollTimer = Timer.scheduledTimer(withTimeInterval: sec, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            if self.daemonSource == nil {
                self.startDaemonWatcher()
            }
            self.reloadConfig(force: false)
            self.refreshNow()
        }
    }

    @objc private func refreshNow() {
        fetchLock.lock()
        if isFetching {
            fetchLock.unlock()
            return
        }
        isFetching = true
        fetchLock.unlock()

        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self = self else { return }
            let snap = self.client.fetchSnapshot()
            DispatchQueue.main.async {
                self.fetchLock.lock()
                self.isFetching = false
                self.fetchLock.unlock()

                self.lastSnapshot = snap
                self.renderTitle(snap)
            }
        }
    }

    private func renderTitle(_ snap: MonitorSnapshot) {
        statusItem.button?.attributedTitle = buildStatusTitle(snap)
    }

    private func buildStatusTitle(_ snap: MonitorSnapshot) -> NSAttributedString {
        let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        if snap.error != nil {
            let text = snap.isOffline ? "● AGY 离线" : "● AGY --"
            return NSAttributedString(
                string: text,
                attributes: [.font: font, .foregroundColor: NSColor.secondaryLabelColor]
            )
        }

        let cFrac = snap.contextFraction
        var dotColor: NSColor = .systemGreen
        if cFrac >= config.contextDanger { dotColor = .systemRed }
        else if cFrac >= config.contextWarn { dotColor = .systemOrange }

        if let b5 = snap.primary5hBucket?.bucket {
            if b5.remaining <= config.quotaDanger { dotColor = .systemRed }
            else if b5.remaining <= config.quotaWarn && dotColor != .systemRed { dotColor = .systemOrange }
        }

        var parts: [String] = []
        if config.showContext {
            parts.append("Ctx \(FormatterUtil.percent(cFrac))")
        }
        if config.show5h, let b5 = snap.primary5hBucket?.bucket {
            parts.append("5h \(FormatterUtil.percent(b5.remaining))")
        }
        if config.showWeekly, let wk = snap.primaryWeeklyBucket?.bucket {
            parts.append("Wk \(FormatterUtil.percent(wk.remaining))")
        }
        if parts.isEmpty { parts.append("AGY") }

        let result = NSMutableAttributedString(
            string: "● ",
            attributes: [.font: font, .foregroundColor: dotColor]
        )
        result.append(NSAttributedString(
            string: parts.joined(separator: " · "),
            attributes: [.font: font, .foregroundColor: NSColor.labelColor]
        ))
        return result
    }

    // MARK: - NSMenuDelegate

    func menuWillOpen(_ menu: NSMenu) {
        populateMenu(menu)
    }

    private func populateMenu(_ menu: NSMenu) {
        menu.removeAllItems()

        if let snap = lastSnapshot {
            if let err = snap.error {
                let statusStr = snap.isOffline ? "状态: Antigravity 客户端未运行" : "状态: \(err)"
                let errItem = NSMenuItem(title: statusStr, action: nil, keyEquivalent: "")
                errItem.isEnabled = false
                menu.addItem(errItem)
            } else {
                let titleItem = NSMenuItem(
                    title: "对话: \(FormatterUtil.truncate(snap.title))",
                    action: nil,
                    keyEquivalent: ""
                )
                titleItem.isEnabled = false
                menu.addItem(titleItem)

                let ctxItem = NSMenuItem(
                    title: "上下文: \(FormatterUtil.tokens(snap.used)) / \(FormatterUtil.tokens(snap.max)) (\(FormatterUtil.percent(snap.contextFraction)))",
                    action: nil,
                    keyEquivalent: ""
                )
                ctxItem.isEnabled = false
                menu.addItem(ctxItem)

                if !snap.model.isEmpty {
                    let modelItem = NSMenuItem(
                        title: "模型: \(snap.model) · \(snap.calls) 次调用",
                        action: nil,
                        keyEquivalent: ""
                    )
                    modelItem.isEnabled = false
                    menu.addItem(modelItem)
                }

                menu.addItem(.separator())

                for g in snap.groups {
                    let header = NSMenuItem(title: g.name, action: nil, keyEquivalent: "")
                    header.isEnabled = false
                    menu.addItem(header)
                    let sortedBuckets = g.buckets.sorted { ($0.window == "5h" ? 0 : 1) < ($1.window == "5h" ? 0 : 1) }
                    for b in sortedBuckets {
                        let wLabel = b.window == "5h" ? "5 小时" : (b.window == "weekly" ? "每周" : b.label)
                        let line = "  \(wLabel): 剩 \(FormatterUtil.percent(b.remaining)) · \(FormatterUtil.fullResetTime(b.resetTime))"
                        let item = NSMenuItem(title: line, action: nil, keyEquivalent: "")
                        item.isEnabled = false
                        menu.addItem(item)
                    }
                }
            }
        } else {
            let loadingItem = NSMenuItem(title: "正在读取 Antigravity 状态…", action: nil, keyEquivalent: "")
            loadingItem.isEnabled = false
            menu.addItem(loadingItem)
        }

        menu.addItem(.separator())

        let ctxToggle = NSMenuItem(title: "显示上下文 (Ctx)", action: #selector(toggleContextAction), keyEquivalent: "")
        ctxToggle.target = self
        ctxToggle.state = config.showContext ? .on : .off
        menu.addItem(ctxToggle)

        let q5Toggle = NSMenuItem(title: "显示 5 小时额度 (5h)", action: #selector(toggle5hAction), keyEquivalent: "")
        q5Toggle.target = self
        q5Toggle.state = config.show5h ? .on : .off
        menu.addItem(q5Toggle)

        let wkToggle = NSMenuItem(title: "显示每周额度 (Wk)", action: #selector(toggleWeeklyAction), keyEquivalent: "")
        wkToggle.target = self
        wkToggle.state = config.showWeekly ? .on : .off
        menu.addItem(wkToggle)

        let intervalRoot = NSMenuItem(title: "刷新频率", action: nil, keyEquivalent: "")
        let intervalSubmenu = NSMenu()
        intervalSubmenu.autoenablesItems = false
        for sec in [3, 5, 10, 30] {
            let opt = NSMenuItem(title: "\(sec) 秒", action: #selector(selectIntervalAction(_:)), keyEquivalent: "")
            opt.target = self
            opt.tag = sec
            opt.state = (config.refreshIntervalSec == sec) ? .on : .off
            intervalSubmenu.addItem(opt)
        }
        intervalRoot.submenu = intervalSubmenu
        menu.addItem(intervalRoot)

        let refreshItem = NSMenuItem(title: "立即刷新", action: #selector(forceRefreshAction), keyEquivalent: "r")
        refreshItem.target = self
        menu.addItem(refreshItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "退出菜单栏监视器", action: #selector(quitAction), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
    }

    @objc private func toggleContextAction() {
        config.showContext.toggle()
        persistConfig()
        if let snap = lastSnapshot { renderTitle(snap) }
    }

    @objc private func toggle5hAction() {
        config.show5h.toggle()
        persistConfig()
        if let snap = lastSnapshot { renderTitle(snap) }
    }

    @objc private func toggleWeeklyAction() {
        config.showWeekly.toggle()
        persistConfig()
        if let snap = lastSnapshot { renderTitle(snap) }
    }

    @objc private func selectIntervalAction(_ sender: NSMenuItem) {
        config.refreshIntervalSec = sender.tag
        persistConfig()
        rescheduleTimer()
    }

    @objc private func forceRefreshAction() {
        client.invalidateCache()
        refreshNow()
    }

    @objc private func quitAction() {
        NSApp.terminate(nil)
    }
}

// MARK: - Entrypoint

func existingRunningPid(at pidURL: URL) -> pid_t? {
    guard let text = try? String(contentsOf: pidURL, encoding: .utf8)
        .trimmingCharacters(in: .whitespacesAndNewlines),
          let pid = pid_t(text), pid > 0 else { return nil }
    if kill(pid, 0) == 0 || errno == EPERM {
        return pid
    }
    return nil
}

let configDir = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent(".config/agy-token-monitor")
let pidURL = configDir.appendingPathComponent("agy-token-monitor.pid")

if let running = existingRunningPid(at: pidURL) {
    kill(running, SIGUSR1)
    exit(0)
}

let app = NSApplication.shared
let controller = MenuBarController(configDir: configDir)
app.delegate = controller
app.run()
