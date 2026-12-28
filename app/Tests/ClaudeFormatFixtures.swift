import XCTest
@testable import AI_Usage_Menu

/// Real `claude -p /usage` output, one sample per Claude Code version or variant the app has met.
/// When Claude Code prints something new, add its output here with what it must parse to; every
/// sample keeps parsing, so a fix for a new version can never break an older one.
/// Paths in the breakdown are replaced with neutral ones; the repo is public.
struct ClaudeFormatFixture {
    let version: String
    let captured: String
    let text: String
    /// label and percent used, in order
    let limits: [(String, Double)]
    let hasBreakdown: Bool
}

enum ClaudeFormatFixtures {
    static let all: [ClaudeFormatFixture] = [
        .init(version: "before 2.1.340", captured: "2026-11-23T23:00:00Z", text: """
        Current session: 13% used · resets Nov 23 at 7:09pm (America/Los_Angeles)
        Current week (all models): 78% used · resets Nov 28 at 6:59am (America/Los_Angeles)
        Current week (Fable): 90% used · resets Nov 28 at 6:59am (America/Los_Angeles)
        """, limits: [("Current session", 13), ("Current week (all models)", 78), ("Current week (Fable)", 90)], hasBreakdown: false),

        // Right after a reset the session has no reset time yet.
        .init(version: "before 2.1.340, just reset", captured: "2026-11-25T20:12:00Z", text: """
        You are currently using your subscription to power your Claude Code usage

        Current session: 0% used
        Current week (all models): 43% used · resets Nov 28 at 7am (America/Los_Angeles)
        Current week (Fable): 76% used · resets Nov 28 at 7am (America/Los_Angeles)
        """, limits: [("Current session", 0), ("Current week (all models)", 43), ("Current week (Fable)", 76)], hasBreakdown: false),

        // Progress before the reset: time into the session, day of the week.
        .init(version: "2.1.340", captured: "2026-12-11T17:25:00Z", text: """
        You are currently using your subscription to power your Claude Code usage

        Current session: 6% used · 2h 15m of 5h · resets Dec 11 at 11:40am (America/Los_Angeles)
        Current week (all models): 87% used · day 7 of 7 · resets Dec 12 at 7am (America/Los_Angeles)
        Current week (Fable): 11% used · resets Dec 12 at 7am (America/Los_Angeles)

        What's contributing to your usage?
        Approximate · sessions on this machine only · shares overlap

        Last 24h · 1363 requests · 7 sessions
          97%  Start fresh when you switch tasks · run /clear
          56%  Review sessions active over many hours · whole sessions with requests in 8 or more separate hours
          34%  Trim ~/code/app/CLAUDE.md · 18k tokens per request
          12%  Check which models your subagents use · share covers whole sessions, not only subagents
          Top subagents: general-purpose 2%
          Top MCP servers: claude-in-chrome 5%, github 2%, linear 1%
        """, limits: [("Current session", 6), ("Current week (all models)", 87), ("Current week (Fable)", 11)], hasBreakdown: true),

        // At 0% the weekly rows leave the progress out.
        .init(version: "2.1.340, new week", captured: "2026-12-12T15:15:00Z", text: """
        You are currently using your subscription to power your Claude Code usage

        Current session: 5% used · 4h 25m of 5h · resets Dec 12 at 8:40am (America/Los_Angeles)
        Current week (all models): 0% used · resets Dec 19 at 7am (America/Los_Angeles)
        Current week (Fable): 0% used · resets Dec 19 at 7am (America/Los_Angeles)

        What's contributing to your usage?
        Approximate · sessions on this machine only · shares overlap

        Last 24h · 339 requests · 9 sessions
          89%  Start fresh when you switch tasks · run /clear
          38%  Check which models your subagents use · share covers whole sessions, not only subagents
          32%  Compact before you step away · run /compact
          Top subagents: general-purpose 4%
          Top MCP servers: github 3%, claude-in-chrome 1%

        Last 7d · 13690 requests · 9 sessions
          99%  Review sessions active over many hours · whole sessions with requests in 8 or more separate hours
          96%  Start fresh when you switch tasks · run /clear
          Top subagents: general-purpose 1%
          Top MCP servers: claude-in-chrome 7%, github 1%
        """, limits: [("Current session", 5), ("Current week (all models)", 0), ("Current week (Fable)", 0)], hasBreakdown: true),
        // Year boundary: resets in the next calendar year include ", YYYY".
        .init(version: "2.1.358, year boundary", captured: "2026-12-28T20:20:00Z", text: """
        You are currently using your subscription to power your Claude Code usage

        Current session: 61% used · 4h 41m of 5h · resets Dec 28 at 12:40pm (America/Los_Angeles)
        Current week (all models): 33% used · day 3 of 7 · resets Jan 2, 2027 at 7am (America/Los_Angeles)
        Current week (Fable): 44% used · resets Jan 2, 2027 at 7am (America/Los_Angeles)

        What's contributing to your usage?
        Approximate · sessions on this machine only · shares overlap

        Last 24h · 1332 requests · 8 sessions
          94%  Start fresh when you switch tasks · run /clear
          59%  Check which models your subagents use · share covers whole sessions, not only subagents
          31%  Trim ~/code/app/docs/INDEX.md · 28k tokens per request
          Top subagents: general-purpose 9%
          Top MCP servers: claude-in-chrome 2%
        """, limits: [("Current session", 61), ("Current week (all models)", 33), ("Current week (Fable)", 44)], hasBreakdown: true),
    ]
}

final class ClaudeFormatFixtureTests: XCTestCase {
    private func date(_ iso: String) -> Date { ISO8601DateFormatter().date(from: iso)! }

    /// Every sample parses to its limits, each with a future reset or none, and nothing is flagged.
    func testEveryClaudeCodeVersionParses() {
        for fixture in ClaudeFormatFixtures.all {
            let now = date(fixture.captured)
            let snapshot = ClaudeParser.parse(fixture.text, now: now)
            XCTAssertEqual(snapshot.state, .ready, fixture.version)
            XCTAssertEqual(snapshot.limits.map(\.label), fixture.limits.map(\.0), fixture.version)
            XCTAssertEqual(snapshot.limits.map(\.usedPercent), fixture.limits.map(\.1), fixture.version)
            XCTAssertTrue(snapshot.limits.allSatisfy { ($0.resetsAt ?? .distantFuture) > now }, fixture.version)
            if fixture.version == "2.1.358, year boundary" {
                XCTAssertEqual(snapshot.limits.compactMap(\.resetsAt).count, 3, "year-boundary resets must parse")
            }
            XCTAssertNil(snapshot.formatNotice, fixture.version)
            XCTAssertNil(ClaudeUsageCache.flagPartial(snapshot).formatNotice, fixture.version)
            XCTAssertEqual(snapshot.breakdown?.isEmpty == false, fixture.hasBreakdown, fixture.version)
        }
    }

    /// A limit line in a shape the app doesn't know is flagged, and the lines it parsed still show.
    func testUnknownLimitLineIsFlagged() {
        let now = date("2026-12-12T15:15:00Z")
        let text = """
        Current session: 5% used · resets Dec 12 at 8:40am (America/Los_Angeles)
        Current week (all models): used 40 percent, back on Dec 19
        Current week (Fable): 12% used · resets Dec 19 at 7am (America/Los_Angeles)
        """
        let snapshot = ClaudeParser.parse(text, now: now)
        XCTAssertEqual(snapshot.limits.map(\.label), ["Current session", "Current week (Fable)"])
        XCTAssertEqual(snapshot.formatNotice, "Current week (all models): used 40 percent, back on Dec 19")
    }

    /// Only a per-model row, and nothing from the cache: the read is flagged as partial.
    func testPerModelRowAloneIsFlaggedAsPartial() {
        var snapshot = ProviderSnapshot(asOf: Date(), state: .ready)
        snapshot.limits = [.init(label: "Current week (Fable)", usedPercent: 11, resetsAt: nil, windowMinutes: nil, source: "Claude Code")]
        XCTAssertNotNil(ClaudeUsageCache.flagPartial(snapshot).formatNotice)
        // A credits-only plan has no session or weekly row and is not partial.
        snapshot.limits = [ClaudeUsageCache.creditsWindow(SpendCap(spent: 10, cap: 100, currency: "USD"), resetsAt: nil, now: Date())]
        XCTAssertNil(ClaudeUsageCache.flagPartial(snapshot).formatNotice)
    }

    /// Text the app can't read at all, from a run that refreshed the cache: the limits come from the
    /// cache, the state is ready and the format notice is set. A signed-out read is left alone.
    func testUnreadableTextRecoversFromCache() {
        let parsed = ClaudeParser.parse("Usage this week looks like this now\nSession 6/100", now: Date())
        XCTAssertEqual(parsed.state, .unknownFormat)
        let cache = ClaudeUsageCache(fetchedAt: Date(), session: .init(percent: 6, resetsAt: nil), weekly: .init(percent: 87, resetsAt: nil))
        let recovered = ClaudeUsageCache.recover(parsed, from: cache)
        XCTAssertEqual(recovered.state, .ready)
        XCTAssertEqual(recovered.limits.map(\.label), ["Current session", "Current week (all models)"])
        XCTAssertEqual(recovered.limits.map(\.usedPercent), [6, 87])
        XCTAssertNotNil(recovered.formatNotice)
        XCTAssertNil(recovered.rawText)
        let signedOut = ProviderSnapshot(asOf: Date(), state: .signedOut)
        XCTAssertEqual(ClaudeUsageCache.recover(signedOut, from: cache).state, .signedOut)
        // A plan with no limits stays that way: the cache only fills rows next to printed ones.
        XCTAssertTrue(ClaudeUsageCache.apply(cache, to: []).isEmpty)
    }
}
