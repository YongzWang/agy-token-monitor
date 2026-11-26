import AppKit
import Foundation

// MARK: - Configuration Model (matches src/config.mjs)

struct PanelConfig: Codable {
    var mode: String = "auto"
    var compactThresholdPx: Int = 320
}

struct MenubarConfig: Codable {
    var enabled: Bool = true
    var showContext: Bool = true
    var show5h: Bool = true
    var showWeekly: Bool = false
}

struct OverlayConfig: Codable {
    var enabled: Bool = false
    var showContext: Bool = true
    var show5h: Bool = true
    var showWeekly: Bool = true
    var opacity: Double = 0.92
    var onlyWhenAntigravityActive: Bool = false
    var x: Double? = nil
    var y: Double? = nil

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = (try? c.decodeIfPresent(Bool.self, forKey: .enabled)) ?? false
        showContext = (try? c.decodeIfPresent(Bool.self, forKey: .showContext)) ?? true
        show5h = (try? c.decodeIfPresent(Bool.self, forKey: .show5h)) ?? true
        showWeekly = (try? c.decodeIfPresent(Bool.self, forKey: .showWeekly)) ?? true
        opacity = (try? c.decodeIfPresent(Double.self, forKey: .opacity)) ?? 0.92
        onlyWhenAntigravityActive = (try? c.decodeIfPresent(Bool.self, forKey: .onlyWhenAntigravityActive)) ?? false
        x = try? c.decodeIfPresent(Double.self, forKey: .x)
        y = try? c.decodeIfPresent(Double.self, forKey: .y)
    }
}

struct ThresholdsConfig: Codable {
    var contextWarn: Double = 0.6
    var contextDanger: Double = 0.85
    var quotaWarn: Double = 0.5
    var quotaDanger: Double = 0.2
}

struct MonitorConfig: Codable {
    var refreshIntervalMs: Int = 10000
    var panel: PanelConfig = PanelConfig()
    var menubar: MenubarConfig = MenubarConfig()
    var overlay: OverlayConfig = OverlayConfig()
    var thresholds: ThresholdsConfig = ThresholdsConfig()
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

    static func shortResetTime(_ date: Date?) -> String {
        guard let date = date else { return "满额" }
        if date.timeIntervalSinceNow <= 0 { return "即将" }
        return timeOnlyFmt.string(from: date)
    }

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
    private let appDir: URL
    private let session: URLSession

    init() {
        let envDir = ProcessInfo.processInfo.environment["ANTIGRAVITY_APP_DATA_DIR"]
        if let envDir = envDir, !envDir.isEmpty {
            self.appDir = URL(fileURLWithPath: envDir)
        } else {
            self.appDir = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent(".gemini/antigravity")
        }
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 10
        cfg.timeoutIntervalForResource = 12
        self.session = URLSession(configuration: cfg)
    }

    private func resolveEndpoint() throws -> (port: Int, csrf: String) {
        let env = ProcessInfo.processInfo.environment
        if let addr = env["ANTIGRAVITY_LS_ADDRESS"], let csrf = env["ANTIGRAVITY_CSRF_TOKEN"],
           let portStr = addr.split(separator: ":").last, let port = Int(portStr) {
            return (port, csrf)
        }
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

        for file in hubFiles {
            if let data = try? Data(contentsOf: file),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let port = obj["httpPort"] as? Int,
               let csrf = obj["csrfToken"] as? String {
                return (port, csrf)
            }
        }
        throw NSError(domain: "TokenMonitor", code: 1, userInfo: [NSLocalizedDescriptionKey: "未找到运行中的 Antigravity 服务"])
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
            guard let http = resp as? HTTPURLResponse, http.statusCode == 200, let data = data else { return }
            result = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        }.resume()
        _ = sem.wait(timeout: .now() + 10)
        return result
    }

    func fetchSnapshot() -> MonitorSnapshot {
        do {
            let ep = try resolveEndpoint()
            let quotaRaw = callRPC("RetrieveUserQuotaSummary", body: [:], endpoint: ep)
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
                error: nil
            )
        } catch {
            return MonitorSnapshot(
                title: "未连接",
                model: "",
                used: 0,
                max: 0,
                calls: 0,
                groups: [],
                fetchedAt: Date(),
                error: error.localizedDescription
            )
        }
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
                let rem = (b["remainingFraction"] as? Double) ?? 1.0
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

    private func numVal(_ v: Any?) -> Double {
        if let d = v as? Double { return d }
        if let i = v as? Int { return Double(i) }
        if let s = v as? String, let d = Double(s) { return d }
        return 0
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

// MARK: - Floating Always-on-Top Mini Bar

final class MiniProgressBar: NSView {
    var progress: Double = 0 { didSet { needsDisplay = true } }
    var fillColor: NSColor = .systemGreen { didSet { needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let bgPath = NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2)
        NSColor.labelColor.withAlphaComponent(0.16).setFill()
        bgPath.fill()

        let w = max(2, bounds.width * CGFloat(max(0, min(1, progress))))
        let fgRect = NSRect(x: 0, y: 0, width: w, height: bounds.height)
        let fgPath = NSBezierPath(roundedRect: fgRect, xRadius: bounds.height / 2, yRadius: bounds.height / 2)
        fillColor.setFill()
        fgPath.fill()
    }
}

final class FloatingOverlayPanel: NSPanel {
    private let effect = NSVisualEffectView()
    private let dotView = NSView()

    private let ctxLabel = NSTextField(labelWithString: "Ctx --%")
    private let ctxBar = MiniProgressBar()

    private let div1 = NSView()
    private let q5Label = NSTextField(labelWithString: "5h --%")
    private let q5Bar = MiniProgressBar()
    private let q5Reset = NSTextField(labelWithString: "--:--")

    private let div2 = NSView()
    private let wkLabel = NSTextField(labelWithString: "周 --%")
    private let wkBar = MiniProgressBar()

    var onPositionChanged: ((Double, Double) -> Void)?
    var contextMenuProvider: (() -> NSMenu)?

    init() {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 392, height: 34),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        level = .floating
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isMovableByWindowBackground = true
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        setupUI()
    }

    private func setupUI() {
        effect.frame = NSRect(x: 0, y: 0, width: 392, height: 34)
        effect.autoresizingMask = [.width, .height]
        effect.material = .hudWindow
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = 11
        effect.layer?.masksToBounds = true
        effect.layer?.borderWidth = 0.75
        effect.layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.45).cgColor

        dotView.wantsLayer = true
        dotView.layer?.cornerRadius = 4
        dotView.layer?.backgroundColor = NSColor.systemGreen.cgColor
        effect.addSubview(dotView)

        let monoFont = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold)
        let subFont = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)

        for lbl in [ctxLabel, q5Label, wkLabel] {
            lbl.font = monoFont
            lbl.textColor = .labelColor
            effect.addSubview(lbl)
        }
        q5Reset.font = subFont
        q5Reset.textColor = .secondaryLabelColor
        q5Reset.alignment = .right
        effect.addSubview(q5Reset)

        for bar in [ctxBar, q5Bar, wkBar] {
            effect.addSubview(bar)
        }
        for d in [div1, div2] {
            d.wantsLayer = true
            d.layer?.backgroundColor = NSColor.separatorColor.withAlphaComponent(0.5).cgColor
            effect.addSubview(d)
        }

        contentView = effect
        layoutSections(showCtx: true, show5h: true, showWk: true)
    }

    private func layoutSections(showCtx: Bool, show5h: Bool, showWk: Bool) {
        let sCtx = showCtx || (!show5h && !showWk)
        var x: CGFloat = 11
        dotView.frame = NSRect(x: x, y: 13, width: 8, height: 8)
        x += 13

        ctxLabel.isHidden = !sCtx
        ctxBar.isHidden = !sCtx
        if sCtx {
            ctxLabel.frame = NSRect(x: x, y: 10, width: 58, height: 15)
            x += 60
            ctxBar.frame = NSRect(x: x, y: 14, width: 34, height: 6)
            x += 40
        }

        div1.isHidden = !(sCtx && (show5h || showWk))
        if !div1.isHidden {
            div1.frame = NSRect(x: x, y: 9, width: 1, height: 16)
            x += 9
        }

        q5Label.isHidden = !show5h
        q5Bar.isHidden = !show5h
        q5Reset.isHidden = !show5h
        if show5h {
            q5Label.frame = NSRect(x: x, y: 10, width: 52, height: 15)
            x += 54
            q5Bar.frame = NSRect(x: x, y: 14, width: 34, height: 6)
            x += 38
            q5Reset.frame = NSRect(x: x, y: 10, width: 40, height: 14)
            x += 46
        }

        div2.isHidden = !(show5h && showWk)
        if !div2.isHidden {
            div2.frame = NSRect(x: x, y: 9, width: 1, height: 16)
            x += 9
        }

        wkLabel.isHidden = !showWk
        wkBar.isHidden = !showWk
        if showWk {
            wkLabel.frame = NSRect(x: x, y: 10, width: 52, height: 15)
            x += 54
            wkBar.frame = NSRect(x: x, y: 14, width: 34, height: 6)
            x += 40
        }

        let targetWidth = max(140, x + 8)
        if abs(frame.width - targetWidth) > 1 {
            setContentSize(NSSize(width: targetWidth, height: 34))
        }
    }

    func update(snapshot: MonitorSnapshot, overlay: OverlayConfig, thresholds: ThresholdsConfig) {
        layoutSections(showCtx: overlay.showContext, show5h: overlay.show5h, showWk: overlay.showWeekly)

        if snapshot.error != nil {
            dotView.layer?.backgroundColor = NSColor.systemGray.cgColor
            ctxLabel.stringValue = "未连接"
            ctxBar.progress = 0
            q5Label.stringValue = "5h --"
            q5Bar.progress = 0
            q5Reset.stringValue = ""
            wkLabel.stringValue = "周 --"
            wkBar.progress = 0
            return
        }

        let cFrac = snapshot.contextFraction
        let cColor: NSColor = cFrac >= thresholds.contextDanger ? .systemRed : (cFrac >= thresholds.contextWarn ? .systemOrange : .systemGreen)
        ctxLabel.stringValue = "Ctx \(FormatterUtil.percent(cFrac))"
        ctxBar.progress = cFrac
        ctxBar.fillColor = cColor

        var q5Color: NSColor = .systemGreen
        if let primary = snapshot.primary5hBucket {
            let rem = primary.bucket.remaining
            q5Color = rem <= thresholds.quotaDanger ? .systemRed : (rem <= thresholds.quotaWarn ? .systemOrange : .systemGreen)
            q5Label.stringValue = "5h \(FormatterUtil.percent(rem))"
            q5Bar.progress = rem
            q5Bar.fillColor = q5Color
            q5Reset.stringValue = FormatterUtil.shortResetTime(primary.bucket.resetTime)
        } else {
            q5Label.stringValue = "5h --"
            q5Bar.progress = 0
            q5Reset.stringValue = ""
        }

        var wkColor: NSColor = .systemGreen
        var wkTip = ""
        if let weekly = snapshot.primaryWeeklyBucket {
            let rem = weekly.bucket.remaining
            wkColor = rem <= thresholds.quotaDanger ? .systemRed : (rem <= thresholds.quotaWarn ? .systemOrange : .systemGreen)
            wkLabel.stringValue = "周 \(FormatterUtil.percent(rem))"
            wkBar.progress = rem
            wkBar.fillColor = wkColor
            wkTip = "\n每周剩余: \(FormatterUtil.percent(rem)) (\(FormatterUtil.fullResetTime(weekly.bucket.resetTime)))"
        } else {
            wkLabel.stringValue = "周 --"
            wkBar.progress = 0
        }

        let colors = [cColor, q5Color, wkColor]
        if colors.contains(.systemRed) {
            dotView.layer?.backgroundColor = NSColor.systemRed.cgColor
        } else if colors.contains(.systemOrange) {
            dotView.layer?.backgroundColor = NSColor.systemOrange.cgColor
        } else {
            dotView.layer?.backgroundColor = NSColor.systemGreen.cgColor
        }

        contentView?.toolTip = "\(snapshot.title)\n上下文: \(FormatterUtil.tokens(snapshot.used)) / \(FormatterUtil.tokens(snapshot.max))\(wkTip)"
    }

    override func mouseUp(with event: NSEvent) {
        super.mouseUp(with: event)
        onPositionChanged?(Double(frame.origin.x), Double(frame.origin.y))
    }

    override func rightMouseDown(with event: NSEvent) {
        if let menu = contextMenuProvider?() {
            NSMenu.popUpContextMenu(menu, with: event, for: contentView ?? self.contentView!)
        }
    }
}

// MARK: - App Controller

final class TokenMonitorController: NSObject, NSApplicationDelegate {
    private let dataDir: URL
    private let configURL: URL
    private let pidURL: URL
    private let client = LanguageServerClient()

    private var config = MonitorConfig()
    private var configMtime: Date = .distantPast
    private var lastSnapshot: MonitorSnapshot?

    private var statusItem: NSStatusItem?
    private var overlayPanel: FloatingOverlayPanel?
    private var pollTimer: Timer?
    private var sigSource: DispatchSourceSignal?
    private var antigravityFrontmost = false

    init(dataDir: URL) {
        self.dataDir = dataDir
        self.configURL = dataDir.appendingPathComponent("config.json")
        self.pidURL = dataDir.appendingPathComponent("hud.pid")
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        writePidFile()
        installSignalHandlers()
        observeActiveApp()
        reloadConfig(force: true)
        refreshNow()
    }

    func applicationWillTerminate(_ notification: Notification) {
        try? FileManager.default.removeItem(at: pidURL)
    }

    private func writePidFile() {
        try? FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
        let pidStr = "\(ProcessInfo.processInfo.processIdentifier)\n"
        try? pidStr.write(to: pidURL, atomically: true, encoding: .utf8)
    }

    private func installSignalHandlers() {
        signal(SIGUSR1, SIG_IGN)
        let src = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)
        src.setEventHandler { [weak self] in
            self?.reloadConfig(force: true)
            self?.refreshNow()
        }
        src.resume()
        sigSource = src
    }

    private func observeActiveApp() {
        let current = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? ""
        antigravityFrontmost = (current == "com.google.antigravity")
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let self = self else { return }
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            self.antigravityFrontmost = (app?.bundleIdentifier == "com.google.antigravity")
            self.applyOverlayVisibility()
        }
    }

    private func reloadConfig(force: Bool = false) {
        let mtime = (try? FileManager.default.attributesOfItem(atPath: configURL.path)[.modificationDate] as? Date) ?? .distantPast
        if !force && mtime <= configMtime { return }
        configMtime = mtime

        if let data = try? Data(contentsOf: configURL),
           let decoded = try? JSONDecoder().decode(MonitorConfig.self, from: data) {
            config = decoded
        }

        if !config.menubar.enabled && !config.overlay.enabled {
            NSApp.terminate(nil)
            return
        }

        applyMenubarState()
        applyOverlayState()
        rescheduleTimer()
        if let snap = lastSnapshot {
            render(snap)
        }
    }

    private func persistConfig() {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? enc.encode(config) else { return }
        let tmp = dataDir.appendingPathComponent("config.json.tmp.\(ProcessInfo.processInfo.processIdentifier)")
        try? data.write(to: tmp)
        _ = try? FileManager.default.replaceItemAt(configURL, withItemAt: tmp)
        configMtime = (try? FileManager.default.attributesOfItem(atPath: configURL.path)[.modificationDate] as? Date) ?? Date()
    }

    private func applyMenubarState() {
        if config.menubar.enabled {
            if statusItem == nil {
                statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
                statusItem?.button?.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
            }
        } else if let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
        }
    }

    private func applyOverlayState() {
        if config.overlay.enabled {
            if overlayPanel == nil {
                let panel = FloatingOverlayPanel()
                panel.onPositionChanged = { [weak self] x, y in
                    guard let self = self else { return }
                    self.config.overlay.x = x
                    self.config.overlay.y = y
                    self.persistConfig()
                }
                panel.contextMenuProvider = { [weak self] in
                    self?.buildMenu() ?? NSMenu()
                }
                if let x = config.overlay.x, let y = config.overlay.y {
                    panel.setFrameOrigin(NSPoint(x: x, y: y))
                } else if let screen = NSScreen.main {
                    let vis = screen.visibleFrame
                    panel.setFrameOrigin(NSPoint(x: vis.maxX - 410, y: vis.minY + 18))
                }
                overlayPanel = panel
            }
            overlayPanel?.alphaValue = CGFloat(max(0.4, min(1.0, config.overlay.opacity)))
            applyOverlayVisibility()
        } else {
            overlayPanel?.orderOut(nil)
            overlayPanel = nil
        }
    }

    private func applyOverlayVisibility() {
        guard let panel = overlayPanel, config.overlay.enabled else { return }
        if config.overlay.onlyWhenAntigravityActive {
            if antigravityFrontmost {
                panel.orderFrontRegardless()
            } else {
                panel.orderOut(nil)
            }
        } else {
            panel.orderFrontRegardless()
        }
    }

    private func rescheduleTimer() {
        pollTimer?.invalidate()
        let sec = max(3.0, Double(config.refreshIntervalMs) / 1000.0)
        pollTimer = Timer.scheduledTimer(withTimeInterval: sec, repeats: true) { [weak self] _ in
            self?.reloadConfig(force: false)
            self?.refreshNow()
        }
    }

    @objc private func refreshNow() {
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self = self else { return }
            let snap = self.client.fetchSnapshot()
            DispatchQueue.main.async {
                self.lastSnapshot = snap
                self.render(snap)
            }
        }
    }

    private func render(_ snap: MonitorSnapshot) {
        if let item = statusItem {
            item.button?.attributedTitle = buildStatusTitle(snap)
            item.menu = buildMenu()
        }
        if let panel = overlayPanel {
            panel.update(snapshot: snap, overlay: config.overlay, thresholds: config.thresholds)
        }
    }

    private func buildStatusTitle(_ snap: MonitorSnapshot) -> NSAttributedString {
        let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        if snap.error != nil {
            return NSAttributedString(string: "● AGY --", attributes: [.font: font, .foregroundColor: NSColor.secondaryLabelColor])
        }

        let cFrac = snap.contextFraction
        let t = config.thresholds
        var dotColor: NSColor = .systemGreen
        if cFrac >= t.contextDanger { dotColor = .systemRed }
        else if cFrac >= t.contextWarn { dotColor = .systemOrange }

        if let b5 = snap.primary5hBucket?.bucket {
            if b5.remaining <= t.quotaDanger { dotColor = .systemRed }
            else if b5.remaining <= t.quotaWarn && dotColor != .systemRed { dotColor = .systemOrange }
        }

        var parts: [String] = []
        if config.menubar.showContext {
            parts.append("Ctx \(FormatterUtil.percent(cFrac))")
        }
        if config.menubar.show5h, let b5 = snap.primary5hBucket?.bucket {
            parts.append("5h \(FormatterUtil.percent(b5.remaining))")
        }
        if config.menubar.showWeekly, let wk = snap.primaryWeeklyBucket?.bucket {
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

    private func buildMenu() -> NSMenu {
        let menu = NSMenu()
        if let snap = lastSnapshot {
            if let err = snap.error {
                let errItem = NSMenuItem(title: "状态: \(err)", action: nil, keyEquivalent: "")
                errItem.isEnabled = false
                menu.addItem(errItem)
            } else {
                let titleItem = NSMenuItem(title: "对话: \(snap.title)", action: nil, keyEquivalent: "")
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
                    let modelItem = NSMenuItem(title: "模型: \(snap.model) · \(snap.calls) 次调用", action: nil, keyEquivalent: "")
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
        }

        menu.addItem(.separator())

        let toggleOverlay = NSMenuItem(title: "显示置顶迷你悬浮条", action: #selector(toggleOverlayAction), keyEquivalent: "")
        toggleOverlay.target = self
        toggleOverlay.state = config.overlay.enabled ? .on : .off
        menu.addItem(toggleOverlay)

        let toggleActiveOnly = NSMenuItem(title: "仅在 Antigravity 前台显示悬浮条", action: #selector(toggleActiveOnlyAction), keyEquivalent: "")
        toggleActiveOnly.target = self
        toggleActiveOnly.state = config.overlay.onlyWhenAntigravityActive ? .on : .off
        toggleActiveOnly.isEnabled = config.overlay.enabled
        menu.addItem(toggleActiveOnly)

        let refreshItem = NSMenuItem(title: "立即刷新", action: #selector(refreshNow), keyEquivalent: "r")
        refreshItem.target = self
        menu.addItem(refreshItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "退出常驻监视器", action: #selector(quitAction), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        return menu
    }

    @objc private func toggleOverlayAction() {
        config.overlay.enabled.toggle()
        persistConfig()
        applyOverlayState()
        if let snap = lastSnapshot { render(snap) }
    }

    @objc private func toggleActiveOnlyAction() {
        config.overlay.onlyWhenAntigravityActive.toggle()
        persistConfig()
        applyOverlayVisibility()
    }

    @objc private func quitAction() {
        NSApp.terminate(nil)
    }
}

// MARK: - Entrypoint

func resolveDataDir() -> URL {
    let args = CommandLine.arguments
    for i in 0..<args.count {
        if args[i] == "--data-dir", i + 1 < args.count {
            return URL(fileURLWithPath: args[i + 1])
        }
        if args[i].hasPrefix("--data-dir=") {
            return URL(fileURLWithPath: String(args[i].dropFirst("--data-dir=".count)))
        }
    }
    if let env = ProcessInfo.processInfo.environment["TOKEN_MONITOR_DATA_DIR"], !env.isEmpty {
        return URL(fileURLWithPath: env)
    }
    return FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".gemini/antigravity/plugin_data/agy-token-monitor")
}

func existingRunningPid(at pidURL: URL) -> pid_t? {
    guard let text = try? String(contentsOf: pidURL, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
          let pid = pid_t(text), pid > 0 else { return nil }
    return kill(pid, 0) == 0 ? pid : nil
}

let dataDir = resolveDataDir()
let pidURL = dataDir.appendingPathComponent("hud.pid")
if let running = existingRunningPid(at: pidURL) {
    // Already running: signal it to reload config and exit.
    kill(running, SIGUSR1)
    exit(0)
}

let app = NSApplication.shared
let controller = TokenMonitorController(dataDir: dataDir)
app.delegate = controller
app.run()
