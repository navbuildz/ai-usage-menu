// Claude Code provider: the code that touches your Claude data.
// Reads:  the claude binary's location, and one field of ~/.claude.json, cachedUsageUtilization,
//         which Claude Code refreshes during /usage (no other field is decoded). From it: the session
//         and weekly figures, and the usage credits spent and cap on accounts with credits.
// Runs:   your own `claude -p /usage` (and `claude --version` once), from
//         ~/Library/Application Support/AI Usage Menu/claude-workdir, with no MCP servers,
//         no user settings, hooks or plugins, and Claude Code's update check off.
// Writes: nothing itself. Claude Code may update its own files under ~/.claude.
// Sends:  nothing itself. Claude Code contacts Anthropic to fetch your usage, as /usage does.

import Foundation
import Darwin

struct CommandOutput {
    var status: Int32
    var stdout: String
    var stderr: String
}

// Drain both pipes while the child runs, including when a verbose CLI fills stderr.
enum LocalCommand {
    enum Failure: Error { case timedOut, oversized }
    /// True for a regular executable file. FileManager.isExecutableFile is also true for directories
    /// (an .app bundle has its x bit set), and running one fails with "Permission denied".
    static func isRunnable(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && !isDirectory.boolValue
            && FileManager.default.isExecutableFile(atPath: path)
    }
    static func run(_ binary: URL, _ arguments: [String], in directory: URL, timeout: TimeInterval = 20, extraEnvironment: [String: String] = [:]) throws -> CommandOutput {
        let process = Process(), output = Pipe(), errors = Pipe()
        process.executableURL = binary
        process.arguments = arguments
        process.currentDirectoryURL = directory
        if !extraEnvironment.isEmpty {
            process.environment = ProcessInfo.processInfo.environment.merging(extraEnvironment) { _, new in new }
        }
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = errors
        let handles = [output.fileHandleForReading, errors.fileHandleForReading]
        for handle in handles {
            let fd = handle.fileDescriptor
            guard fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK) == 0 else { throw POSIXError(.EIO) }
        }
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        try process.run()
        defer {
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            process.waitUntilExit()
        }
        var buffers = [Data(), Data()]
        var bytes = [UInt8](repeating: 0, count: 16384)
        var finished = [false,false]
        while process.isRunning || finished.contains(false) {
            guard ProcessInfo.processInfo.systemUptime < deadline else { throw Failure.timedOut }
            for index in handles.indices where !finished[index] {
                let count = Darwin.read(handles[index].fileDescriptor, &bytes, bytes.count)
                if count > 0 {
                    buffers[index].append(contentsOf: bytes.prefix(count))
                    if buffers[index].count > 4 * 1024 * 1024 { throw Failure.oversized }
                } else if count == 0 { finished[index] = true }
                else if errno != EWOULDBLOCK && errno != EINTR { throw POSIXError(.EIO) }
            }
            if process.isRunning || finished.contains(false) { Thread.sleep(forTimeInterval: 0.005) }
        }
        return .init(status: process.terminationStatus, stdout: String(decoding: buffers[0], as: UTF8.self), stderr: String(decoding: buffers[1], as: UTF8.self))
    }
    /// Runs the command on a utility dispatch thread so a slow child (up to the timeout)
    /// never occupies a thread from Swift's small cooperative pool.
    static func runOffPool(_ binary: URL, _ arguments: [String], in directory: URL, timeout: TimeInterval = 20, extraEnvironment: [String: String] = [:]) async throws -> CommandOutput {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(with: Result { try run(binary, arguments, in: directory, timeout: timeout, extraEnvironment: extraEnvironment) })
            }
        }
    }
}

actor ClaudeCodeProvider: Provider {
    let id = "claude", displayName = "Claude Code", glyph = "provider-claude-code"
    private var cached: URL?
    private var resolvedTarget: String?
    private var version: String?
    private var attemptedShell = false
    private var lastOverride: String?
    /// Claude Code skips its own update check during the read. Do NOT add
    /// CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC: it stops /usage from fetching usage at all, so Claude
    /// Code prints its cache, and prints no limits once that cache is about an hour old (found 2026-11-23).
    static let quietEnvironment = ["DISABLE_AUTOUPDATER": "1"]
    /// `/usage` scans up to 7 days of local session logs for the breakdown, which can take ~55 s on
    /// heavy histories (14,858 requests across 17 sessions, measured 2026-12-28). Runs off the
    /// cooperative pool under single-flight protection, so a generous timeout never blocks the app.
    static let usageTimeout: TimeInterval = 90
    private let workdir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/AI Usage Menu/claude-workdir")

    func resolve() async -> URL? {
        let override = UserDefaults.standard.string(forKey: "claudePath")
        if override != lastOverride || cached.map({ !LocalCommand.isRunnable($0.path) }) == true {
            cached = nil; resolvedTarget = nil; version = nil; attemptedShell = false; lastOverride = override
        }
        if let cached {
            let target = cached.resolvingSymlinksInPath().path
            if target != resolvedTarget { resolvedTarget = target; version = nil }
            return cached
        }
        var paths = [override, "~/.local/bin/claude", "~/.claude/local/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude"].compactMap { $0 }
        paths = paths.map { ($0 as NSString).expandingTildeInPath }
        if let found = paths.first(where: LocalCommand.isRunnable) {
            cached = URL(fileURLWithPath: found)
        } else if !attemptedShell {
            attemptedShell = true
            // The login shell runs the user's profile, so it gets a short timeout and runs once per launch.
            if let shell = try? await LocalCommand.runOffPool(URL(fileURLWithPath: "/bin/zsh"), ["-lc","command -v claude"], in: URL(fileURLWithPath: "/"), timeout: 5),
               let path = shell.stdout.split(separator: "\n").last.map(String.init), path.hasPrefix("/"), LocalCommand.isRunnable(path) { cached = URL(fileURLWithPath: path) }
        }
        // Last, the desktop app's own copy, so a Claude Code on the user's PATH always wins.
        if cached == nil, let bundled = Self.desktopBundledCLIs().first(where: LocalCommand.isRunnable) {
            cached = URL(fileURLWithPath: bundled)
        }
        resolvedTarget = cached?.resolvingSymlinksInPath().path
        return cached
    }

    /// The Claude desktop app keeps its own Claude Code CLI under
    /// ~/Library/Application Support/Claude/claude-code/<version>/<build>/claude.app/Contents/MacOS/claude.
    /// Newest version first, so a Mac with only the desktop app still finds a CLI.
    static func desktopBundledCLIs(root: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Claude/claude-code")) -> [String] {
        let fm = FileManager.default
        let versions = ((try? fm.contentsOfDirectory(atPath: root.path)) ?? [])
            .sorted { $0.compare($1, options: .numeric) == .orderedDescending }
        return versions.flatMap { version -> [String] in
            let dir = root.appendingPathComponent(version)
            return ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).sorted()
                .map { dir.appendingPathComponent($0).appendingPathComponent("claude.app/Contents/MacOS/claude").path }
        }
    }

    /// True only when `claude auth status` answers loggedIn: false with authMethod "none".
    /// Any other answer (an API key, Bedrock, Vertex, an error) keeps the reading as it was.
    private func isSignedOut(_ binary: URL) async -> Bool {
        guard let result = try? await LocalCommand.runOffPool(binary, ["auth", "status"], in: workdir, timeout: 5, extraEnvironment: Self.quietEnvironment) else { return false }
        return Self.signedOut(authStatus: result.stdout)
    }

    /// Reads only loggedIn and authMethod from `claude auth status`; every other field is ignored.
    static func signedOut(authStatus json: String) -> Bool {
        struct Status: Decodable { let loggedIn: Bool; let authMethod: String? }
        guard let status = try? JSONDecoder().decode(Status.self, from: Data(json.utf8)) else { return false }
        return !status.loggedIn && status.authMethod == "none"
    }

    /// `claude` for the usual install locations, otherwise the full path, so the command works as shown.
    static func loginCommand(for binary: URL) -> String {
        let usual = ["~/.local/bin/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude"].map { ($0 as NSString).expandingTildeInPath }
        if usual.contains(binary.path) { return "claude auth login" }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let path = binary.path.hasPrefix(home + "/") ? "$HOME" + binary.path.dropFirst(home.count) : binary.path
        return "\"" + path + "\" auth login"
    }

    func isAvailable() async -> Bool { await resolve() != nil }
    func read() async -> ProviderSnapshot {
        guard let binary = await resolve() else { return .init(asOf: Date(), state: .notInstalled) }
        let started = Date()
        do {
            try FileManager.default.createDirectory(at: workdir, withIntermediateDirectories: true)
            let output = try await LocalCommand.runOffPool(binary, ["-p","/usage","--output-format","json","--no-session-persistence","--strict-mcp-config","--mcp-config",#"{"mcpServers":{}}"#,"--setting-sources","project,local"], in: workdir, timeout: Self.usageTimeout, extraEnvironment: Self.quietEnvironment)
            struct Envelope: Decodable { let result: String }
            let body = (try? JSONDecoder().decode(Envelope.self, from: Data(output.stdout.utf8)))?.result ?? output.stdout
            var snapshot = ClaudeParser.parse(body.isEmpty ? output.stderr : body, now: Date())
            // /usage prints Claude Code's cached figures, then refreshes the cache. Use the refreshed
            // session and weekly numbers when this run wrote them, so the app is never one read behind.
            let fresh = ClaudeUsageCache.read().flatMap { $0.fetchedAt >= started.addingTimeInterval(-1) ? $0 : nil }
            // Claude Code's cache is the main source for the session and weekly figures: it is the data
            // /usage draws, and its shape has held while the printed text changed (2.1.340, 2026-12-11).
            // When the text isn't understood at all but this run refreshed the cache, the limits come
            // from the cache and the panel says the format changed.
            if let fresh { snapshot = ClaudeUsageCache.recover(snapshot, from: fresh) }
            if let cache = fresh {
                snapshot.limits = ClaudeUsageCache.apply(cache, to: snapshot.limits)
                // A Pro or Max plan with usage credits turned on spends dollars once a limit runs out:
                // show the credits as one more row under the plan limits (Nav, 2026-12-07). The menu bar
                // and Dock keep showing the session and weekly numbers.
                if !snapshot.limits.isEmpty, let cap = cache.spend {
                    snapshot.limits.append(ClaudeUsageCache.creditsWindow(cap, resetsAt: cache.spendResetsAt, now: Date()))
                }
            }
            // Work and enterprise accounts can have no session or weekly limits, only usage credits with
            // a dollar cap. /usage leaves the credits out of its printed text, but Claude Code caches them
            // with the rest of the usage; a cache from the last day is used (Nav's work laptop, 2026-12-07).
            if snapshot.limits.isEmpty, snapshot.state == .noLimits || snapshot.state == .unknownFormat,
               let cache = ClaudeUsageCache.read(), let cap = cache.spend, Date().timeIntervalSince(cache.fetchedAt) < 86_400 {
                snapshot.limits = [ClaudeUsageCache.creditsWindow(cap, resetsAt: cache.spendResetsAt, now: Date())]
                snapshot.state = cap.percent >= 100 ? .limitReached("Usage credits spent") : .ready
                snapshot.details = [.init(label: "Plan", value: "Usage credits")]
                snapshot.rawText = nil
            }
            // A Claude Code that isn't signed in also prints the pay-per-use cost summary, which reads as
            // an API-key sign-in. Ask Claude Code which it is (seen with the desktop app's bundled CLI).
            if snapshot.state == .nonSubscription, await isSignedOut(binary) {
                snapshot.state = .signedOut
            }
            // The sign-in screen shows rawText as the command to run.
            if snapshot.state == .signedOut { snapshot.rawText = Self.loginCommand(for: binary) }
            if output.status != 0, snapshot.state != .signedOut, !(snapshot.state == .nonSubscription && !body.isEmpty && output.stderr.isEmpty) {
                return .init(asOf: Date(), state: .failed(output.stderr.isEmpty ? body : output.stderr))
            }
            if version == nil, let result = try? await LocalCommand.runOffPool(binary, ["--version"], in: workdir, timeout: 5), result.status == 0 {
                version = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if let version { snapshot.details.append(.init(label: "Claude Code", value: version)) }
            return ClaudeUsageCache.flagPartial(snapshot)
        } catch LocalCommand.Failure.timedOut { return .init(asOf: Date(), state: .timedOut) }
        catch { return .init(asOf: Date(), state: .failed(error.localizedDescription)) }
    }
}

/// The usage figures Claude Code caches in ~/.claude.json after fetching them from Anthropic.
/// Only the cachedUsageUtilization field is decoded; the rest of the file is never read into memory as values.
struct ClaudeUsageCache: Equatable {
    struct Window: Equatable { let percent: Double; let resetsAt: Date? }
    struct Scoped: Equatable { let label: String; let window: Window }
    let fetchedAt: Date
    let session: Window?
    let weekly: Window?
    /// Per-model weekly windows from utilization.limits (Claude Code 2.1.358+, 2026-12-28).
    var scoped: [Scoped] = []
    /// Usage credits with a cap (work and enterprise accounts), and when the cap resets.
    var spend: SpendCap? = nil
    var spendResetsAt: Date? = nil

    static func read(from file: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude.json")) -> ClaudeUsageCache? {
        guard let data = try? Data(contentsOf: file, options: .mappedIfSafe) else { return nil }
        return decode(data)
    }

    static func decode(_ data: Data) -> ClaudeUsageCache? {
        struct Raw: Decodable { let utilization: Double?; let resets_at: String? }
        struct LimitItem: Decodable {
            struct Scope: Decodable {
                struct Model: Decodable { let display_name: String? }
                let model: Model?
            }
            let kind: String?
            let percent: Double?
            let resets_at: String?
            let scope: Scope?
        }
        struct Utilization: Decodable {
            let five_hour: Raw?; let seven_day: Raw?
            let limits: [LimitItem]?
            let spend: Spend?; let extra_usage: ExtraUsage?
            // A block whose shape changed must not throw away the session and weekly figures.
            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                five_hour = try? c.decodeIfPresent(Raw.self, forKey: .five_hour)
                seven_day = try? c.decodeIfPresent(Raw.self, forKey: .seven_day)
                limits = try? c.decodeIfPresent([LimitItem].self, forKey: .limits)
                spend = try? c.decodeIfPresent(Spend.self, forKey: .spend)
                extra_usage = try? c.decodeIfPresent(ExtraUsage.self, forKey: .extra_usage)
            }
            enum CodingKeys: String, CodingKey { case five_hour, seven_day, limits, spend, extra_usage }
        }
        struct Cache: Decodable { let fetchedAtMs: Double; let utilization: Utilization }
        struct File: Decodable { let cachedUsageUtilization: Cache? }
        guard let cache = (try? JSONDecoder().decode(File.self, from: data))?.cachedUsageUtilization else { return nil }
        func window(_ value: Double?, _ resetsAt: String?) -> Window? {
            guard let value, value >= 0, value.isFinite else { return nil }
            return Window(percent: min(value, 100), resetsAt: resetsAt.flatMap(date))
        }
        let items = cache.utilization.limits ?? []
        let session = window(cache.utilization.five_hour?.utilization, cache.utilization.five_hour?.resets_at)
            ?? items.first { $0.kind == "session" }.flatMap { window($0.percent, $0.resets_at) }
        let weekly = window(cache.utilization.seven_day?.utilization, cache.utilization.seven_day?.resets_at)
            ?? items.first { $0.kind == "weekly_all" }.flatMap { window($0.percent, $0.resets_at) }
        let scoped: [Scoped] = items.compactMap { item in
            guard item.kind == "weekly_scoped",
                  let name = item.scope?.model?.display_name, !name.isEmpty,
                  let win = window(item.percent, item.resets_at) else { return nil }
            return Scoped(label: "Current week (\(name))", window: win)
        }
        var result = ClaudeUsageCache(fetchedAt: Date(timeIntervalSince1970: cache.fetchedAtMs / 1000),
                                      session: session, weekly: weekly, scoped: scoped)
        if let (cap, reset) = spendCap(spend: cache.utilization.spend, extra: cache.utilization.extra_usage) {
            result.spend = cap
            result.spendResetsAt = reset
        }
        return result
    }

    /// An amount as Claude Code caches it: an object with minor units and an exponent, or a plain number.
    struct Money: Decodable {
        let minor: Double?
        let currency: String?
        let exponent: Int?
        init(from decoder: Decoder) throws {
            if let number = try? decoder.singleValueContainer().decode(Double.self) {
                minor = number; currency = nil; exponent = nil; return
            }
            let c = try decoder.container(keyedBy: CodingKeys.self)
            minor = (try? c.decodeIfPresent(Double.self, forKey: .amount_minor)) ?? (try? c.decodeIfPresent(Double.self, forKey: .amount_minor_units)) ?? nil
            currency = try? c.decodeIfPresent(String.self, forKey: .currency)
            exponent = try? c.decodeIfPresent(Int.self, forKey: .exponent)
        }
        enum CodingKeys: String, CodingKey { case amount_minor, amount_minor_units, currency, exponent }
        func amount(defaultExponent: Int) -> Double? {
            guard let minor, minor.isFinite, minor >= 0 else { return nil }
            return minor / pow(10, Double(exponent ?? defaultExponent))
        }
    }
    struct Spend: Decodable {
        let used: Money?; let limit: Money?; let cap: Money?
        let enabled: Bool?; let resets_at: String?
    }
    struct ExtraUsage: Decodable {
        let is_enabled: Bool?; let monthly_limit: Double?; let used_credits: Double?
        let currency: String?; let decimal_places: Int?; let resets_at: String?
    }

    /// The credits cap, from the `spend` block when it has a limit, else from `extra_usage`.
    /// Nil when credits are off or have no cap (a subscription with credits off, an API key).
    static func spendCap(spend: Spend?, extra: ExtraUsage?) -> (SpendCap, Date?)? {
        if let spend, spend.enabled != false, let used = spend.used?.amount(defaultExponent: 2),
           let capMoney = spend.limit ?? spend.cap, let cap = capMoney.amount(defaultExponent: spend.used?.exponent ?? 2), cap > 0 {
            let currency = spend.used?.currency ?? capMoney.currency ?? "USD"
            return (SpendCap(spent: used, cap: cap, currency: currency), spend.resets_at.flatMap(date))
        }
        if let extra, extra.is_enabled == true, let limit = extra.monthly_limit, limit > 0, limit.isFinite {
            let scale = pow(10, Double(extra.decimal_places ?? 2))
            let used = max(0, (extra.used_credits ?? 0) / scale)
            return (SpendCap(spent: used, cap: limit / scale, currency: extra.currency ?? "USD"), extra.resets_at.flatMap(date))
        }
        return nil
    }

    /// The credits limit as a window. Without a reset time from Claude Code it resets on the first of
    /// next month, since the cap is monthly; the window runs from the first of this month.
    static func creditsWindow(_ cap: SpendCap, resetsAt: Date?, now: Date, calendar: Calendar = .current) -> LimitWindow {
        let reset = resetsAt ?? calendar.date(byAdding: .month, value: 1, to: calendar.dateInterval(of: .month, for: now)?.start ?? now) ?? now
        let start = calendar.date(byAdding: .month, value: -1, to: reset) ?? now
        let minutes = max(1, Int(reset.timeIntervalSince(start) / 60))
        return LimitWindow(label: "Usage credits", usedPercent: cap.percent, resetsAt: reset, windowMinutes: minutes, source: "Claude Code", spend: cap)
    }

    /// Accepts "2026-11-24T03:10:00.253520+00:00" (microseconds) by dropping the fraction.
    static func date(_ text: String) -> Date? {
        let trimmed = text.replacingOccurrences(of: #"\.\d+"#, with: "", options: .regularExpression)
        return ISO8601DateFormatter().date(from: trimmed)
    }

    /// Text the app doesn't understand, from a run that refreshed the cache: the limits come from the
    /// cache and the panel says the format changed. Any other snapshot is returned unchanged.
    static func recover(_ snapshot: ProviderSnapshot, from cache: ClaudeUsageCache) -> ProviderSnapshot {
        guard snapshot.limits.isEmpty, snapshot.state == .unknownFormat, cache.session != nil || cache.weekly != nil else { return snapshot }
        var result = snapshot
        result.formatNotice = snapshot.formatNotice ?? snapshot.rawText ?? ""
        result.limits = apply(cache, to: [], fillMissing: true)
        result.state = .ready
        result.rawText = nil
        result.details = [.init(label: "Plan", value: "Claude subscription")]
        return result
    }

    /// Per-model rows with no session or weekly row from the text or the cache: a partial read.
    static func flagPartial(_ snapshot: ProviderSnapshot) -> ProviderSnapshot {
        let labels = snapshot.limits.map { $0.label.lowercased() }
        guard snapshot.formatNotice == nil, !labels.contains("current session"), !labels.contains("current week (all models)"),
              labels.contains(where: { $0.hasPrefix("current week (") }) else { return snapshot }
        var result = snapshot
        result.formatNotice = snapshot.rawText ?? ""
        return result
    }

    /// Replaces the session and all-models weekly figures; per-model windows keep the printed values.
    /// A session or weekly row the printed text lost (a format change, 2026-12-11) comes from the cache,
    /// so the menu bar and Dock never go blank while the panel still shows a per-model row.
    /// With no printed limits, rows are added only when `fillMissing` is set: an empty list also means
    /// a plan with no session or weekly limits, which must stay that way.
    static func apply(_ cache: ClaudeUsageCache, to limits: [LimitWindow], fillMissing: Bool = false) -> [LimitWindow] {
        var missing: [LimitWindow] = []
        let labels = Set(limits.map { $0.label.lowercased() })
        let fill = fillMissing || !limits.isEmpty
        if fill, !labels.contains("current session"), let s = cache.session {
            missing.append(LimitWindow(label: "Current session", usedPercent: s.percent, resetsAt: s.resetsAt, windowMinutes: nil, source: "Claude Code"))
        }
        if fill, !labels.contains("current week (all models)"), let w = cache.weekly {
            missing.append(LimitWindow(label: "Current week (all models)", usedPercent: w.percent, resetsAt: w.resetsAt, windowMinutes: nil, source: "Claude Code"))
        }
        let scopedByLabel = Dictionary(uniqueKeysWithValues: cache.scoped.map { ($0.label.lowercased(), $0.window) })
        let updated = limits.map { limit -> LimitWindow in
            let label = limit.label.lowercased()
            let fresh: Window? = label == "current session" ? cache.session
                : label == "current week (all models)" ? cache.weekly : scopedByLabel[label]
            guard let fresh else { return limit }
            return LimitWindow(label: limit.label, usedPercent: fresh.percent, resetsAt: fresh.resetsAt ?? limit.resetsAt,
                               windowMinutes: limit.windowMinutes, source: limit.source)
        }
        let missingScoped = fill ? cache.scoped.filter { !labels.contains($0.label.lowercased()) }.map {
            LimitWindow(label: $0.label, usedPercent: $0.window.percent, resetsAt: $0.window.resetsAt, windowMinutes: nil, source: "Claude Code")
        } : []
        return missing + updated + missingScoped
    }
}
