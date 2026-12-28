import AppKit
import XCTest
@testable import AI_Usage_Menu

final class ProviderTests: XCTestCase {
    private let now = ISO8601DateFormatter().date(from: "2026-11-22T16:00:00Z")!
    private func fixture(_ name: String, _ ext: String) throws -> String {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: name, withExtension: ext))
        return try String(contentsOf: url, encoding: .utf8)
    }

    func testClaudeFixture() throws {
        let s = ClaudeParser.parse(try fixture("subscription","txt"), now: now)
        XCTAssertEqual(s.limits.compactMap(\.usedPercent), [94,57,90])
        XCTAssertNil(s.rawText)
        XCTAssertEqual(s.breakdown?.map(\.requests), [2446,9769])
        XCTAssertEqual(s.breakdown?.map(\.sessions), [16,18])
        XCTAssertEqual(s.breakdown?.map { $0.tips.count }, [4,4])
        XCTAssertEqual(s.breakdown?.first?.groups["skills"]?.first?.name, "/claude-api")
        XCTAssertEqual(s.breakdown?.last?.groups["MCP servers"]?.last?.percent, 1)
        XCTAssertEqual(s.breakdown?.first?.groups["subagents"]?.first?.name, "general-purpose")
    }

    func testClaudeVariants() {
        let line = "New budget: 0% used · resets Jan 2 at 7am (Asia/Tokyo)"
        let bad = "Current session: ?% used · resets tomorrow"
        let s = ClaudeParser.parse([line,bad,"extra text"].joined(separator: "\n"), now: now)
        XCTAssertEqual(s.state,.ready)
        XCTAssertEqual(s.limits.first?.label,"New budget")
        XCTAssertEqual(s.limits.first?.resetsAt,ISO8601DateFormatter().date(from:"2027-01-01T22:00:00Z"))
        XCTAssertEqual(s.rawText,bad+"\nextra text")
        XCTAssertNil(s.breakdown)
        for (text,state) in [("Please log in",ProviderState.signedOut),("Signed in with an API key",.unknownFormat),("Bedrock",.unknownFormat),("garbage",.unknownFormat),("Error: connect ETIMEDOUT",.unknownFormat),("You are currently using your subscription to power your Claude Code usage",.unknownFormat)] {
            let parsed = ClaudeParser.parse(text, now: now)
            XCTAssertEqual(parsed.state,state)
            XCTAssertTrue(parsed.limits.isEmpty)
            if state == .unknownFormat { XCTAssertEqual(parsed.rawText,text) }
        }
    }

    func testPlanCompatibilityFixtures() async throws {
        // Real /usage output captured 2026-11-23 from Claude Code 2.1.330 with API-key and Bedrock auth.
        for name in ["claude-api-key", "claude-bedrock"] {
            let text = try fixture(name, "txt")
            let claude = ClaudeParser.parse(text, now: now)
            XCTAssertEqual(claude.state, .nonSubscription, name)
            XCTAssertEqual(claude.rawText, text)
            XCTAssertTrue(claude.limits.isEmpty)
        }
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let sessions = home.appendingPathComponent("sessions")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let auth = home.appendingPathComponent("auth.json")
        try fixture("auth-apikey","json").write(to: auth, atomically: true, encoding: .utf8)
        let mode: String? = try CodexProvider.authMode(in: auth)
        XCTAssertEqual(mode, "apikey")
        let file = sessions.appendingPathComponent("rollout-test.jsonl")
        try fixture("rate-limits","jsonl").write(to: file, atomically: true, encoding: .utf8)
        let provider = CodexProvider(home: home)
        let api = await provider.read()
        XCTAssertEqual(api.state, .nonSubscription)
        XCTAssertTrue(api.limits.isEmpty)
        try Data(#"{"auth_mode":"chatgpt"}"#.utf8).write(to: auth)
        let lines = try fixture("rate-limits","jsonl") + "\n" + fixture("null-limits","jsonl")
        try lines.write(to: file, atomically: true, encoding: .utf8)
        let waiting = await provider.read()
        XCTAssertEqual(waiting.state, .noSessions)
        XCTAssertEqual(waiting.onboardingStatus, "Plan: subscription")
        XCTAssertTrue(waiting.limits.isEmpty)
    }

    func testResetMath() {
        let iso = ISO8601DateFormatter()
        let zone = "America/New_York"
        let winter = iso.date(from:"2026-01-01T00:00:00Z")!
        XCTAssertEqual(ClaudeParser.reset("Mar 8 at 3:01am", zone: zone, after: winter),iso.date(from:"2026-03-08T07:01:00Z"))
        XCTAssertNil(ClaudeParser.reset("Mar 8 at 2:30am", zone: zone, after: winter))
        XCTAssertEqual(ClaudeParser.reset("Nov 1 at 1:30am",zone: zone, after: iso.date(from:"2026-11-01T05:45:00Z")!),iso.date(from:"2026-11-01T06:30:00Z"))
        XCTAssertNil(ClaudeParser.reset("Feb 31 at 7am",zone: zone,after: winter))
        XCTAssertNil(ClaudeParser.reset("Apr 1 at 7am",zone: "invalid",after: winter))
        // Explicit year when a reset crosses New Year's (Claude Code 2.1.358, 2026-12-28).
        let dec28 = iso.date(from: "2026-12-28T20:20:00Z")!
        XCTAssertEqual(ClaudeParser.reset("Jan 2, 2027 at 7am", zone: "America/Los_Angeles", after: dec28), iso.date(from: "2027-01-02T15:00:00Z"))
        XCTAssertNil(ClaudeParser.reset("Feb 29, 2027 at 7am", zone: "America/Los_Angeles", after: dec28))
    }

    /// Codex refuses a turn at the limit without logging a new reading (2026-12-02: last reading 99%,
    /// Codex said 0% left). A refusal after the reading fills that window; one before it does not.
    func testCodexRefusalAfterLastReadingMeansFull() throws {
        let reading = #"{"timestamp":"2026-12-03T02:23:09.567Z","type":"event_msg","payload":{"type":"token_count","info":null,"rate_limits":{"limit_id":"codex","primary":{"used_percent":99.0,"window_minutes":300,"resets_at":1796275639},"secondary":{"used_percent":48.0,"window_minutes":10080,"resets_at":1796791627},"credits":{"has_credits":false,"unlimited":false,"balance":"0"},"plan_type":"plus","rate_limit_reached_type":null}}}"#
        let refusal = #"{"timestamp":"2026-12-03T02:23:09.836Z","type":"event_msg","payload":{"type":"task_complete","turn_id":"t","last_agent_message":null,"error":{"message":"You've hit your usage limit. Try again at 9:27 PM.","codex_error_info":"usage_limit_exceeded"}}}"#
        let other = #"{"timestamp":"2026-12-03T02:23:13.201Z","type":"event_msg","payload":{"type":"item_completed"}}"#
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("codex-refusal-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let after = folder.appendingPathComponent("rollout-after.jsonl"), before = folder.appendingPathComponent("rollout-before.jsonl")
        try [reading, refusal, other].joined(separator: "\n").appending("\n").write(to: after, atomically: true, encoding: .utf8)
        try [refusal, reading, other].joined(separator: "\n").appending("\n").write(to: before, atomically: true, encoding: .utf8)
        let full = try XCTUnwrap(CodexProvider.latest(in: after))
        XCTAssertEqual(full.limits.map(\.usedPercent), [100, 48])
        XCTAssertEqual(full.state, .limitReached("session"))
        let stale = try XCTUnwrap(CodexProvider.latest(in: before))
        XCTAssertEqual(stale.limits.map(\.usedPercent), [99, 48])
        XCTAssertEqual(stale.state, .ready)
        // Another session's newer 99% (its reset a second later) still merges to full.
        var newer = stale; newer.asOf = full.asOf.addingTimeInterval(30)
        newer.limits[0] = LimitWindow(label: "Session", usedPercent: 99, resetsAt: Date(timeIntervalSince1970: 1796275640), windowMinutes: 300, source: "Last Codex activity")
        let merged = try XCTUnwrap(CodexProvider.merge([newer, full]))
        XCTAssertEqual(merged.limits.first?.usedPercent, 100)
        XCTAssertEqual(merged.state, .limitReached("session"))
    }

    // 2026-12-12: with a group's weekly limit used up, agy marks its 5-hour bucket "disabled".
    func testAntigravityPausedFiveHour() {
        let json = #"{"command":{"name":"usage","data":{"groups":[{"name":"Claude and GPT models","buckets":[{"id":"3p-weekly","window":"weekly","remaining_fraction":0,"reset_time":"2026-12-15T18:24:43Z"},{"id":"3p-5h","window":"5h","disabled":true,"remaining_fraction":1}]},{"name":"Gemini Models","buckets":[{"id":"gemini-5h","window":"5h","remaining_fraction":1,"reset_time":"2026-12-12T21:18:49Z"}]}]}}}"#
        let limits = AntigravityParser.parse(json, now: ISO8601DateFormatter().date(from: "2026-12-12T16:18:49Z")!).limits
        XCTAssertEqual(limits.map(\.label), ["Claude and GPT models · Weekly", "Claude and GPT models · 5-hour", "Gemini models · 5-hour"])
        XCTAssertEqual(limits.map { $0.paused == true }, [false, true, false])
        XCTAssertEqual(limits[0].usedPercent, 100)
    }

    /// Antigravity's own /usage answer (agy 1.5.24, 2026-12-05): two groups, each a 5-hour and a weekly
    /// window as fraction LEFT; a 1970 reset time means the window has not started.
    func testAntigravityUsage() throws {
        let text = try fixture("antigravity-usage", "json")
        let s = AntigravityParser.parse(text, now: Date(timeIntervalSince1970: 1796500000))
        XCTAssertEqual(s.state, .ready)
        XCTAssertEqual(s.limits.map(\.label), ["Gemini models · Weekly", "Gemini models · 5-hour", "Claude and GPT models · Weekly", "Claude and GPT models · 5-hour"])
        XCTAssertEqual(s.limits[0].usedPercent ?? 0, 51.06, accuracy: 0.01)
        XCTAssertEqual(s.limits[1].usedPercent ?? 0, 10, accuracy: 0.001)
        XCTAssertEqual(s.limits[0].windowMinutes, 10080)
        XCTAssertEqual(s.limits[1].windowMinutes, 300)
        XCTAssertEqual(s.limits[0].resetsAt, ISO8601DateFormatter().date(from: "2026-12-11T16:44:07Z"))
        XCTAssertNil(s.limits[2].resetsAt, "a window that has not started has no reset time")
        XCTAssertEqual(s.limits[3].usedPercent, 0)
        XCTAssertTrue(WindowChoice.session.includes(s.limits[1]))
        XCTAssertTrue(WindowChoice.weekly.includes(s.limits[0]))
        // Text before the JSON (a shell banner) is skipped; sign-in and unknown answers get their own states.
        XCTAssertEqual(AntigravityParser.parse("Welcome\n" + text).limits.count, 4)
        XCTAssertEqual(AntigravityParser.parse("Please sign in to Antigravity to continue").state, .signedOut)
        XCTAssertEqual(AntigravityParser.parse(#"{"status":"ERROR","response":"You are not authenticated. Run agy to log in."}"#).state, .signedOut)
        XCTAssertEqual(AntigravityParser.parse("something new").state, .unknownFormat)
        XCTAssertEqual(AntigravityParser.parse(#"{"status":"SUCCESS","command":{"name":"usage","data":{"groups":[]}}}"#).state, .unknownFormat)
    }

    func testCodexWindowsAndNulls() throws {
        let text = try fixture("rate-limits","jsonl")
        let s = try XCTUnwrap(CodexParser.parse(Data(text.utf8)))
        XCTAssertEqual(s.limits.map(\.label),["Session","Weekly"])
        XCTAssertEqual(s.details.first?.value,"Plus")
        XCTAssertEqual(s.details.count,1)
        XCTAssertEqual(s.limits.first?.percent(at: Date(timeIntervalSince1970:1795345015)),0)
        XCTAssertEqual(s.limits.last?.percent(at: now),14)
        let variant = text.replacingOccurrences(of: "300,", with: "240,").replacingOccurrences(of: "0.0,", with: "null,").replacingOccurrences(of: "\"rate_limit_reached_type\":null", with: "\"rate_limit_reached_type\":\"weekly\"").replacingOccurrences(of: "\"unlimited\":false",with:"\"unlimited\":true")
        let reached = try XCTUnwrap(CodexParser.parse(Data(variant.utf8)))
        XCTAssertEqual(reached.state,.limitReached("weekly"))
        XCTAssertEqual(reached.limits.first?.label,"240 min")
        XCTAssertNil(reached.limits.first?.percent(at:now))
        XCTAssertEqual(reached.details.last?.value,"Unlimited")
        XCTAssertNil(CodexParser.parse(Data(text.replacingOccurrences(of: "token_count", with:"other").utf8)))
        // Codex schema alias: primary_window / secondary_window.
        let aliased = text.replacingOccurrences(of: "\"primary\":", with: "\"primary_window\":").replacingOccurrences(of: "\"secondary\":", with: "\"secondary_window\":")
        let fromAlias = try XCTUnwrap(CodexParser.parse(Data(aliased.utf8)))
        XCTAssertEqual(fromAlias.limits.map(\.label), ["Session", "Weekly"])
        XCTAssertEqual(fromAlias.limits.last?.percent(at: now), 14)
    }

    func testAuxiliaryQuotaDoesNotHideCodexWindows() throws {
        let base = try fixture("rate-limits","jsonl")
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let auxiliary = #"{"timestamp":"2026-11-23T10:00:00Z","type":"event_msg","payload":{"type":"token_count","rate_limits":{"limit_id":"premium","plan_type":"plus","primary":null,"secondary":null}}}"#
        try (base + "\n" + auxiliary).write(to: file, atomically: true, encoding: .utf8)
        XCTAssertEqual(try CodexProvider.latest(in: file)?.limits.count, 2)
    }

    func testLargeTail() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let event = try fixture("rate-limits","jsonl")
        try Data(event.utf8).write(to:url)
        let file = try FileHandle(forWritingTo:url)
        try file.seek(toOffset: 50 * 1024 * 1024)
        try file.write(contentsOf: Data(("\n"+event.replacingOccurrences(of:"14.0",with:"38.0")+"{partial").utf8))
        try file.close()
        let start = ProcessInfo.processInfo.systemUptime
        let latest = try CodexProvider.latest(in:url)
        let ms = (ProcessInfo.processInfo.systemUptime-start)*1000
        print("50 MiB tail read: \(ms) ms")
        XCTAssertLessThan(ms,50)
        XCTAssertEqual(latest?.limits.last?.usedPercent,38)
    }

    func testCodexFileStates() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let provider = CodexProvider(home: home)
        let missing = await provider.read()
        XCTAssertEqual(missing.state,.notInstalled)
        let folder = home.appendingPathComponent("sessions/2026/11/22")
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:home) }
        let empty = await provider.read()
        XCTAssertEqual(empty.state,.noSessions)
        try Data("unknown".utf8).write(to:folder.appendingPathComponent("rollout-test.jsonl"))
        let unknown = await provider.read()
        XCTAssertEqual(unknown.state,.noSessions, "unreadable sessions without auth.json never mean 'API key'")
    }

    func testChildIOAndTimeout() throws {
        let dir = URL(fileURLWithPath:"/")
        let output = try LocalCommand.run(URL(fileURLWithPath:"/bin/sh"),["-c","printf usage; printf diagnostic >&2; exit 1"],in:dir)
        XCTAssertEqual(output.stdout,"usage")
        XCTAssertEqual(output.stderr,"diagnostic")
        XCTAssertEqual(output.status,1)
        XCTAssertThrowsError(try LocalCommand.run(URL(fileURLWithPath:"/bin/sleep"),["3"],in:dir,timeout:0.1)) { XCTAssertTrue($0 is LocalCommand.Failure) }
    }

    func testNoNetworkCodeOutsideUpdater() throws {
        let dir = URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Sources")
        let files = try XCTUnwrap(FileManager.default.enumerator(at:dir,includingPropertiesForKeys:nil))
        let pattern = #"\b(URLSession\w*|NWConnection\w*|CFStream\w*|CF(Read|Write)StreamCreatePairWithSocket\w*|socket|connect|getaddrinfo|WKWebView|NSURLConnection)\b|import\s+(Network|CFNetwork|WebKit)\b"#
        // Comments may mention these words (the provider headers do), so strip them first.
        func code(_ text: String) -> String {
            text.replacingOccurrences(of: #"/\*[\s\S]*?\*/"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: #"//[^\n]*"#, with: "", options: .regularExpression)
        }
        // Prove the check can fail: a planted violation must match.
        XCTAssertNotNil(code("import WebKit\nlet s = URLSession.shared // fine").range(of: pattern, options: .regularExpression))
        XCTAssertNil(code("// URLSession in a comment is fine").range(of: pattern, options: .regularExpression))
        var checked = 0
        for case let file as URL in files where file.pathExtension == "swift" && !file.pathComponents.contains("Updater") {
            let text = code(try String(contentsOf:file,encoding:.utf8))
            checked += 1
            XCTAssertNil(text.range(of: pattern, options: .regularExpression), file.lastPathComponent)
        }
        XCTAssertGreaterThan(checked, 8, "the scan must actually see the source files")
    }

    func testLiveProviders() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["AI_USAGE_MENU_LIVE"] == "1")
        for provider: any Provider in [ClaudeCodeProvider(),CodexProvider(),AntigravityProvider()] {
            let snapshot = await provider.read()
            if provider.id != "claude" { print("\(provider.displayName) read state: \(snapshot.state) \(snapshot.limits.map { "\($0.label) \($0.usedPercent ?? -1)" })") }
            XCTAssertFalse(snapshot.limits.isEmpty,"\(provider.displayName) returned no windows")
            print("\(provider.displayName): \(snapshot.limits.count) parsed windows")
        }
    }
}

// Work and enterprise accounts: no session or weekly limits, usage credits with a dollar cap (2026-12-07).
extension ProviderTests {
    /// Nav's work laptop, 2026-12-07: a plan with a breakdown but no limits.
    static let enterpriseUsage = """
    You are currently using your subscription to power your Claude Code usage

    What's contributing to your usage?
    Approximate · sessions on this machine only · shares overlap

    Last 24h · 146 requests · 2 sessions
      76%  Start fresh when you switch tasks · run /clear
      Top plugins: chiron-second-brain 12%
    """

    func testEnterprisePlanWithoutLimitsIsNotAnError() {
        let snapshot = ClaudeParser.parse(Self.enterpriseUsage, now: now)
        XCTAssertEqual(snapshot.state, .noLimits)
        XCTAssertTrue(snapshot.limits.isEmpty)
        XCTAssertFalse(snapshot.state.isProblem)
        XCTAssertEqual(snapshot.state.detectionLabel, "No limits on this plan")
        // A Pro or Max reading that loses its limits for a read or two keeps showing them.
        let plan = ProviderSnapshot(limits: [.init(label: "Current session", usedPercent: 40, resetsAt: nil, windowMinutes: nil, source: "Claude Code")], asOf: now, state: .ready)
        let once = try? XCTUnwrap(plan.keepingReading(after: snapshot))
        XCTAssertEqual(once?.failedReads, 1)
        var twice = plan; twice.failedReads = 2
        XCTAssertNil(twice.keepingReading(after: snapshot), "the third in a row is believed")
    }

    func testCreditsFromTheSpendBlock() throws {
        let json = #"{"cachedUsageUtilization":{"fetchedAtMs":1796670980240,"utilization":{"five_hour":null,"seven_day":null,"#
            + #""spend":{"used":{"amount_minor":17952,"currency":"USD","exponent":2},"limit":{"amount_minor":200000,"currency":"USD","exponent":2},"enabled":true}}}}"#
        let cache = try XCTUnwrap(ClaudeUsageCache.decode(Data(json.utf8)))
        let cap = try XCTUnwrap(cache.spend)
        XCTAssertEqual(cap.spent, 179.52, accuracy: 0.001)
        XCTAssertEqual(cap.cap, 2000)
        XCTAssertEqual(cap.percent, 8.976, accuracy: 0.001)
        XCTAssertNil(cache.session)
    }

    /// The real cache from Nav's work laptop, 2026-12-07 (usage numbers only, no account ids).
    func testRealWorkAccountCreditsCache() throws {
        let data = try Data(contentsOf: XCTUnwrap(Bundle(for: Self.self).url(forResource: "claude-credits-cache", withExtension: "json")))
        let cache = try XCTUnwrap(ClaudeUsageCache.decode(data))
        let cap = try XCTUnwrap(cache.spend)
        XCTAssertNil(cache.session)
        XCTAssertNil(cache.weekly)
        XCTAssertEqual(cap.spent, 179.60, accuracy: 0.001)
        XCTAssertEqual(cap.cap, 2000)
        XCTAssertEqual(cap.currency, "USD")
        XCTAssertNil(cache.spendResetsAt, "the cache has no reset; the window falls back to the first of next month")
        XCTAssertEqual(cap.shown(left: false), "$180")
        XCTAssertEqual(cap.shown(left: true), "$1.8k")
        XCTAssertEqual(cap.shown(left: true, symbol: false), "1.8k")
        XCTAssertEqual(cap.shown(left: false, symbol: false), "180")
        XCTAssertEqual(cap.full(cap.spent), "$179.60")
        // Without the limit object, the cap still comes from extra_usage.
        let text = try XCTUnwrap(String(data: data, encoding: .utf8))
            .replacingOccurrences(of: #""limit":{"amount_minor":200000,"currency":"USD","exponent":2},"#, with: "")
        XCTAssertEqual(ClaudeUsageCache.decode(Data(text.utf8))?.spend?.cap, 2000)
    }

    /// A Pro or Max plan with usage credits on: the credits are one more row, and the menu bar, Dock
    /// and plan label stay on the plan limits.
    @MainActor func testPlanWithCreditsRow() throws {
        struct Claude: Provider { let id = "claude"; let displayName = "Claude"; let glyph = "provider-claude-code"; func isAvailable() async -> Bool { true }; func read() async -> ProviderSnapshot { .init(asOf: .now, state: .ready) } }
        let cap = SpendCap(spent: 50, cap: 100, currency: "USD")
        let snapshot = ProviderSnapshot(limits: [
            .init(label: "Current session", usedPercent: 20, resetsAt: nil, windowMinutes: nil, source: "Claude Code"),
            .init(label: "Current week (all models)", usedPercent: 30, resetsAt: nil, windowMinutes: nil, source: "Claude Code"),
            ClaudeUsageCache.creditsWindow(cap, resetsAt: nil, now: .now)], asOf: .now, state: .ready)
        XCTAssertNil(snapshot.spendCap)
        XCTAssertEqual(snapshot.usageCredits, cap)
        XCTAssertEqual(snapshot.onboardingStatus, "Plan: subscription")
        let snapshots = ["claude": snapshot]
        XCTAssertEqual(Indicator.select(providers: [Claude()], snapshots: snapshots, window: .session, at: .now).percent, 20)
        XCTAssertEqual(Indicator.select(providers: [Claude()], snapshots: snapshots, window: .weekly, at: .now).percent, 30)
        let dock = DockSnapshot.resolve(providers: [Claude()], snapshots: snapshots, options: DisplayOptions(), now: .now)
        XCTAssertNil(dock.spend)
        XCTAssertEqual(dock.session, 20)
        XCTAssertEqual(dock.weekly, 30)
        var ledger: [String: Double] = [:]
        let reset = Date().addingTimeInterval(86_400 * 10)
        let notes = AppServices.notices(for: snapshot.limits[2], providerID: "claude", reset: reset, now: .now, thresholds: [50, 90], resetsEnabled: false, ledger: &ledger)
        XCTAssertEqual(notes.map(\.body), ["Usage credits: $50.00 of $100.00 spent (50%)."])
    }

    func testCreditsFromExtraUsage() throws {
        let json = #"{"cachedUsageUtilization":{"fetchedAtMs":1796670980240,"utilization":{"five_hour":null,"seven_day":null,"#
            + #""spend":{"used":{"amount_minor":17952,"currency":"USD","exponent":2},"limit":null,"enabled":true},"#
            + #""extra_usage":{"is_enabled":true,"monthly_limit":200000,"used_credits":17952,"currency":"USD","decimal_places":2}}}}"#
        let cap = try XCTUnwrap(ClaudeUsageCache.decode(Data(json.utf8))?.spend)
        XCTAssertEqual(cap.spent, 179.52, accuracy: 0.001)
        XCTAssertEqual(cap.cap, 2000)
    }

    func testCreditsOffMeansNoCap() throws {
        // This Mac's own cache on 2026-12-07: a Max plan with credits turned off.
        let json = #"{"cachedUsageUtilization":{"fetchedAtMs":1796670980240,"utilization":{"five_hour":{"utilization":18,"resets_at":"2026-12-07T19:40:00.055294+00:00"},"seven_day":null,"#
            + #""spend":{"used":{"amount_minor":0,"currency":"USD","exponent":2},"limit":null,"enabled":false,"cap":null},"#
            + #""extra_usage":{"is_enabled":false,"monthly_limit":null,"used_credits":null,"currency":null,"decimal_places":null}}}}"#
        let cache = try XCTUnwrap(ClaudeUsageCache.decode(Data(json.utf8)))
        XCTAssertNil(cache.spend)
        XCTAssertEqual(cache.session?.percent, 18)
    }

    func testAStrangeCreditsBlockKeepsTheLimits() throws {
        let json = #"{"cachedUsageUtilization":{"fetchedAtMs":1796670980240,"utilization":{"five_hour":{"utilization":18},"seven_day":null,"spend":"new shape","extra_usage":[1,2]}}}"#
        let cache = try XCTUnwrap(ClaudeUsageCache.decode(Data(json.utf8)))
        XCTAssertEqual(cache.session?.percent, 18)
        XCTAssertNil(cache.spend)
    }

    func testCacheLimitsArrayFallbackAndScopedModel() throws {
        let json = #"{"cachedUsageUtilization":{"fetchedAtMs":1798489233779,"utilization":{"five_hour":null,"seven_day":null,"limits":["#
            + #"{"kind":"session","percent":61,"resets_at":"2026-12-28T20:40:00+00:00"},"#
            + #"{"kind":"weekly_all","percent":33,"resets_at":"2027-01-02T15:00:00+00:00"},"#
            + #"{"kind":"weekly_scoped","percent":44,"resets_at":"2027-01-02T15:00:00+00:00","scope":{"model":{"display_name":"Fable"}}}]}}}"#
        let cache = try XCTUnwrap(ClaudeUsageCache.decode(Data(json.utf8)))
        XCTAssertEqual(cache.session?.percent, 61)
        XCTAssertEqual(cache.weekly?.percent, 33)
        XCTAssertEqual(cache.scoped.count, 1)
        XCTAssertEqual(cache.scoped.first?.label, "Current week (Fable)")
        XCTAssertEqual(cache.scoped.first?.window.percent, 44)
        XCTAssertEqual(cache.scoped.first?.window.resetsAt, ISO8601DateFormatter().date(from: "2027-01-02T15:00:00Z"))
        let filled = ClaudeUsageCache.apply(cache, to: [], fillMissing: true)
        XCTAssertEqual(filled.map(\.label), ["Current session", "Current week (all models)", "Current week (Fable)"])
        XCTAssertEqual(filled.map(\.usedPercent), [61, 33, 44])
        XCTAssertGreaterThanOrEqual(ClaudeCodeProvider.usageTimeout, 60)
    }

    func testCreditsWindowAndMoney() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        let dec5 = ISO8601DateFormatter().date(from: "2026-12-05T18:00:00Z")!
        let cap = SpendCap(spent: 179.52, cap: 2000, currency: "USD")
        let window = ClaudeUsageCache.creditsWindow(cap, resetsAt: nil, now: dec5, calendar: calendar)
        XCTAssertEqual(window.resetsAt, ISO8601DateFormatter().date(from: "2027-01-01T08:00:00Z"))
        XCTAssertEqual(window.lengthMinutes, 31 * 24 * 60)
        XCTAssertEqual(window.usedPercent ?? 0, 8.976, accuracy: 0.001)
        XCTAssertEqual(cap.shown(left: false), "$180")
        XCTAssertEqual(cap.shown(left: true), "$1.8k")
        XCTAssertEqual(cap.short(2000), "$2k")
        XCTAssertEqual(cap.short(12_400), "$12k")
        XCTAssertEqual(cap.short(999.6), "$1k")
        XCTAssertEqual(cap.full(179.52), "$179.52")
        XCTAssertEqual(cap.full(2000), "$2,000.00")
        // A credits reading survives a relaunch with its money.
        let snapshot = ProviderSnapshot(limits: [window], details: [], asOf: dec5, state: .ready)
        let restored = try XCTUnwrap(SavedReading(snapshot)).snapshot
        XCTAssertEqual(restored.spendCap, cap)
    }

    @MainActor func testCreditsInTheMenuBarAndDock() throws {
        struct Claude: Provider { let id = "claude"; let displayName = "Claude"; let glyph = "provider-claude-code"; func isAvailable() async -> Bool { true }; func read() async -> ProviderSnapshot { .init(asOf: .now, state: .ready) } }
        let cap = SpendCap(spent: 179.52, cap: 2000, currency: "USD")
        let window = ClaudeUsageCache.creditsWindow(cap, resetsAt: nil, now: .now)
        let snapshots = ["claude": ProviderSnapshot(limits: [window], details: [], asOf: .now, state: .ready)]
        var options = DisplayOptions()
        for choice in [WindowChoice.session, .weekly] {
            options.menuWindow = choice
            let value = Indicator.select(providers: [Claude()], snapshots: snapshots, window: choice, at: .now)
            XCTAssertEqual(value.percent ?? 0, 8.976, accuracy: 0.001, "credits stand for \(choice)")
        }
        let appearance = NSAppearance(named: .darkAqua)!
        let value = Indicator.value(cap.percent, "provider-claude-code")
        XCTAssertEqual(MenuItemVisual(value: value, provider: nil, options: options, appearance: appearance, spend: cap).title, "$180")
        XCTAssertEqual(MenuItemVisual(value: value, provider: nil, options: options, appearance: appearance, spend: cap).usageDescription, "$179.52 of $2,000.00 spent")
        options.dockRingsCountDown = true
        XCTAssertEqual(MenuItemVisual(value: value, provider: nil, options: options, appearance: appearance, spend: cap).title, "$1.8k")
        options.creditsInDollars = false
        options.dockRingsCountDown = false
        XCTAssertEqual(MenuItemVisual(value: value, provider: nil, options: options, appearance: appearance, spend: cap).title, "9%")
        options.creditsInDollars = true
        options.twoDockNumbers = true
        let dock = DockSnapshot.resolve(providers: [Claude()], snapshots: snapshots, options: options, now: .now)
        XCTAssertEqual(dock.spend, cap)
        XCTAssertNil(dock.weekly)
        XCTAssertFalse(dock.twoNumbers)
        XCTAssertEqual(dock.session ?? 0, 8.976, accuracy: 0.001)
        // Two menu numbers fall back to one: a credits account has a single cap.
        options.twoMenuNumbers = true
        let pairSnapshot = DockSnapshot.resolve(providers: [Claude()], snapshots: snapshots, options: options, now: .now)
        let paired = MenuItemVisual(value: value, pair: pairSnapshot, provider: nil, options: options, appearance: appearance, spend: cap)
        XCTAssertEqual(paired.title, "$180")
        XCTAssertNotNil(DockIconRenderer.image(for: dock, size: 256))
        guard ProcessInfo.processInfo.environment["RECORD_PANEL"] == "1" else { return }
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let folder = root.appendingPathComponent("handoff/screenshots/credits")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (name, left, dollars, light) in [("used", false, true, false), ("left", true, true, false), ("percent", false, false, false), ("used-light", false, true, true)] {
            var icon = dock
            icon.countsDown = left; icon.dollars = dollars; icon.light = light
            let image = DockIconRenderer.image(for: icon, size: 256)
            let rep = try XCTUnwrap(image.representations.first as? NSBitmapImageRep)
            try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: folder.appendingPathComponent("dock-\(name).png"))
        }
    }
}
