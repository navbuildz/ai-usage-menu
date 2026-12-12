import Foundation

protocol Provider: Sendable {
    var id: String { get }
    var displayName: String { get }
    var glyph: String { get }
    var watchedDirectory: URL? { get }
    func isAvailable() async -> Bool
    func read() async -> ProviderSnapshot
}

extension Provider {
    var watchedDirectory: URL? { nil }
}

enum ProviderState: Equatable {
    case ready, notInstalled, signedOut, nonSubscription, timedOut, unknownFormat
    case noSessions, noLimits, unreadable, failed(String), limitReached(String)
}

struct LimitWindow: Codable {
    let label: String
    let usedPercent: Double?
    let resetsAt: Date?
    let windowMinutes: Int?
    let source: String
    /// Set for a dollar spend cap (Claude usage credits on work and enterprise accounts), where the
    /// percent is spent over cap. Nil for session and weekly windows.
    var spend: SpendCap? = nil
    /// True when the tool says this window doesn't apply right now: Antigravity pauses a group's
    /// 5-hour limit while its weekly limit is used up (2026-12-12).
    var paused: Bool? = nil

    /// Usage at `time`. Once the window's reset time has passed nothing has been used in the
    /// new window yet, so a known reading becomes 0 (Codex shows "100% left" then too).
    func percent(at time: Date) -> Double? {
        guard let usedPercent else { return nil }
        if hasReset(at: time) { return 0 }
        return usedPercent
    }

    func hasReset(at time: Date) -> Bool { resetsAt.map { $0 <= time } ?? false }
}

/// A spend cap in money: what is spent so far and the cap, in the account's currency.
struct SpendCap: Codable, Equatable {
    let spent: Double
    let cap: Double
    let currency: String

    var left: Double { max(0, cap - spent) }
    var percent: Double { cap > 0 ? min(100, max(0, spent / cap * 100)) : 0 }

    var symbol: String {
        if currency.uppercased() == "USD" { return "$" }
        let formatter = NumberFormatter()
        formatter.numberStyle = .currency
        formatter.currencyCode = currency
        return formatter.currencySymbol ?? currency + " "
    }

    /// "$180", "$1.8k", "$12k": short enough for the menu bar and the Dock.
    func short(_ amount: Double, symbol showsSymbol: Bool = true) -> String {
        let value = max(0, amount)
        let symbol = showsSymbol ? self.symbol : ""
        if value < 999.5 { return symbol + String(Int(value.rounded())) }
        let thousands = value / 1000
        let text = thousands < 9.95 ? String(format: "%.1f", (thousands * 10).rounded() / 10) : String(Int(thousands.rounded()))
        return symbol + (text.hasSuffix(".0") ? String(text.dropLast(2)) : text) + "k"
    }

    /// "$179.52", "$2,000.00": exact, for the window.
    func full(_ amount: Double) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .currency
        formatter.currencyCode = currency
        formatter.locale = Locale(identifier: "en_US")
        return formatter.string(from: NSNumber(value: amount)) ?? short(amount)
    }

    /// The short amount the menu bar and Dock show: spent, or left when the app shows what is left.
    func shown(left showsLeft: Bool, symbol showsSymbol: Bool = true) -> String { short(showsLeft ? left : spent, symbol: showsSymbol) }
}

struct DetailRow: Codable { let label: String; let value: String }
struct Contribution { let name: String; let percent: Int; let detail: String? }
struct BreakdownPeriod {
    let span: String
    let requests: Int
    let sessions: Int
    var tips: [Contribution] = []
    var groups: [String: [Contribution]] = [:]
}

struct ProviderSnapshot {
    var limits: [LimitWindow] = []
    var details: [DetailRow] = []
    var breakdown: [BreakdownPeriod]?
    var asOf: Date
    var state: ProviderState
    var rawText: String?
    /// Reads in a row that failed since this reading was taken. The reading stays on screen while
    /// they fail, so one bad read never blanks the menu bar and Dock; the panel shows the count.
    var failedReads = 0
    /// What the most recent failed read said, for the panel's details.
    var refreshError: String?
    /// True for a reading restored from the last time the app ran, shown until the first read lands.
    var restored = false
    /// Set when the read worked only in part because the CLI printed its limits in a way the app
    /// doesn't know: the lines it couldn't read, for "Copy details". The panel says so instead of
    /// looking like a normal reading (Claude Code 2.1.340, 2026-12-11).
    var formatNotice: String?
}

/// The last good reading per provider, saved so the menu bar and Dock show numbers the moment
/// the app opens instead of the plain icon while Claude Code starts (Nav, 2026-11-25).
struct SavedReading: Codable {
    let limits: [LimitWindow]
    let details: [DetailRow]
    let asOf: Date
    let limitReached: String?

    init?(_ snapshot: ProviderSnapshot) {
        guard !snapshot.limits.isEmpty else { return nil }
        switch snapshot.state {
        case .ready: limitReached = nil
        case .limitReached(let text): limitReached = text
        default: return nil
        }
        limits = snapshot.limits; details = snapshot.details; asOf = snapshot.asOf
    }

    var snapshot: ProviderSnapshot {
        var restored = ProviderSnapshot(limits: limits, details: details, asOf: asOf, state: limitReached.map { .limitReached($0) } ?? .ready)
        restored.restored = true
        return restored
    }

    static let key = "lastReadings"
    static func load(from defaults: UserDefaults) -> [String: ProviderSnapshot] {
        guard let data = defaults.data(forKey: key), let saved = try? JSONDecoder().decode([String: SavedReading].self, from: data) else { return [:] }
        // A reading older than a week has nothing left to say: every window in it has reset.
        return saved.filter { Date().timeIntervalSince($0.value.asOf) < 7 * 86_400 }.mapValues(\.snapshot)
    }
    static func save(_ snapshots: [String: ProviderSnapshot], to defaults: UserDefaults) {
        let saved = snapshots.compactMapValues { SavedReading($0) }
        if let data = try? JSONEncoder().encode(saved) { defaults.set(data, forKey: key) }
    }
}

extension ProviderSnapshot {
    /// A failed read keeps the last good reading on screen when the failure is temporary
    /// (an error, a timeout, output it couldn't parse). Being signed out, an API key or Claude
    /// Code missing are real answers and replace the reading.
    func keepingReading(after failure: ProviderSnapshot) -> ProviderSnapshot? {
        guard state == .ready || { if case .limitReached = state { return true }; return false }(),
              !limits.isEmpty else { return nil }
        let detail: String
        switch failure.state {
        case .failed(let text): detail = text
        case .timedOut: detail = "The read timed out."
        case .unknownFormat: detail = failure.rawText ?? "The output was not in a format the app knows."
        case .unreadable: detail = "The usage file could not be read."
        case .nonSubscription where failedReads < 2:
            // Claude Code prints its pay-per-use cost summary when, for a moment, it doesn't see the
            // subscription (seen after a limit and a model switch). One or two in a row after a plan
            // reading are treated as a failed read; the third in a row is believed.
            detail = "Claude Code printed its cost summary instead of your plan limits."
        case .noLimits where failedReads < 2 && spendCap == nil:
            // A plan reading that suddenly has no limits is more likely a read that lost them than a
            // plan change; the third in a row is believed, as with the cost summary above.
            detail = "Claude Code printed no limits for this plan."
        default: return nil
        }
        var kept = self
        kept.failedReads += 1
        kept.refreshError = detail.trimmingCharacters(in: .whitespacesAndNewlines)
        return kept
    }
}

extension ProviderSnapshot {
    /// The spend cap when this reading is a credits account (its only limit is the cap).
    var spendCap: SpendCap? {
        guard !limits.isEmpty, limits.allSatisfy({ $0.spend != nil }) else { return nil }
        return limits.first?.spend
    }

    /// Usage credits on any account: the cap of a credits account, or the credits row under a plan's limits.
    var usageCredits: SpendCap? { limits.lazy.compactMap(\.spend).first }

    var onboardingStatus: String {
        if spendCap != nil { return "Plan: usage credits" }
        if state == .nonSubscription { return "API key (no plan limits)" }
        if state == .ready || details.contains(where: { $0.label == "Plan" }) { return "Plan: subscription" }
        if case .limitReached = state { return "Plan: subscription" }
        return state.detectionLabel
    }
}
