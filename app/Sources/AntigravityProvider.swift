// Antigravity provider: the code that touches your Antigravity data.
// Runs:   `agy -p /usage --output-format json`, Antigravity's own usage command (it uses no tokens;
//         agy itself asks Google for your quota, as Claude Code's /usage asks Anthropic).
// Reads:  only the quota groups in that answer: each group's name, window, fraction left and reset time.
// Writes: nothing.
// Sends:  nothing.

import Foundation

enum AntigravityParser {
    private struct Answer: Decodable {
        struct Command: Decodable {
            struct Body: Decodable { var groups: [Group]? }
            var name: String?
            var data: Body?
        }
        var status: String?
        var response: String?
        var command: Command?
    }
    private struct Group: Decodable {
        var name: String?
        var buckets: [Bucket]?
    }
    private struct Bucket: Decodable {
        var window: String?
        var remaining_fraction: Double?
        var reset_time: String?
        var disabled: Bool?
    }

    /// Antigravity reports what is LEFT in each window; the app stores what is used, like the others.
    /// A reset time at the Unix epoch (1970-01-01) means that window has not started yet.
    static func parse(_ output: String, now: Date = Date()) -> ProviderSnapshot {
        guard let start = output.firstIndex(of: "{"),
              let answer = try? JSONDecoder().decode(Answer.self, from: Data(output[start...].utf8)) else {
            return signInNeeded(output) ? .init(asOf: now, state: .signedOut) : .init(asOf: now, state: .unknownFormat, rawText: String(output.prefix(2000)))
        }
        guard let groups = answer.command?.data?.groups, !groups.isEmpty else {
            let text = answer.response ?? output
            return signInNeeded(text) ? .init(asOf: now, state: .signedOut) : .init(asOf: now, state: .unknownFormat, rawText: String(text.prefix(2000)))
        }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        func date(_ text: String?) -> Date? {
            guard let text else { return nil }
            return formatter.date(from: text) ?? ISO8601DateFormatter().date(from: text)
        }
        var result = ProviderSnapshot(asOf: now, state: .ready)
        for group in groups {
            let name = group.name.map(groupName) ?? "Antigravity"
            for bucket in group.buckets ?? [] {
                let minutes: Int? = switch bucket.window?.lowercased() {
                case "5h": 300
                case "weekly": 10080
                default: nil
                }
                let window = minutes == 300 ? "5-hour" : minutes == 10080 ? "Weekly" : (bucket.window ?? "Usage window")
                let reset = date(bucket.reset_time).flatMap { $0.timeIntervalSince1970 > 86400 ? $0 : nil }
                let used = bucket.remaining_fraction.flatMap { $0.isFinite ? min(100, max(0, (1 - $0) * 100)) : nil }
                // A window that has not started has nothing used, even if a fraction is missing.
                // "disabled": the 5-hour limit doesn't apply while the group's weekly limit is used up.
                result.limits.append(.init(label: name + " · " + window, usedPercent: reset == nil ? (used ?? 0) : used,
                                           resetsAt: reset, windowMinutes: minutes, source: "Antigravity /usage",
                                           paused: bucket.disabled == true ? true : nil))
            }
        }
        if result.limits.isEmpty { return .init(asOf: now, state: .unknownFormat, rawText: String(output.prefix(2000))) }
        return result
    }

    /// "Gemini Models" reads as "Gemini models", in the app's sentence case.
    static func groupName(_ raw: String) -> String {
        raw.replacingOccurrences(of: " Models", with: " models")
    }

    static func signInNeeded(_ text: String) -> Bool {
        let lower = text.lowercased()
        return ["sign in", "signin", "log in", "login", "not authenticated", "unauthenticated", "authenticate"].contains { lower.contains($0) }
    }
}

actor AntigravityProvider: Provider {
    nonisolated let id = "antigravity", displayName = "Antigravity", glyph = "provider-antigravity"
    /// The installer puts agy in ~/.local/bin; the Homebrew cask in the Homebrew bin folder. cmux ships
    /// a wrapper named agy that calls the real one, so the real paths come first.
    static let candidates = ["~/.local/bin/agy", "/opt/homebrew/bin/agy", "/usr/local/bin/agy"]
    private let workdir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/AI Usage Menu/antigravity-workdir")
    private var cached: URL?
    private var attemptedShell = false

    func resolve() async -> URL? {
        if let cached, LocalCommand.isRunnable(cached.path) { return cached }
        cached = nil
        if let found = Self.candidates.map({ ($0 as NSString).expandingTildeInPath }).first(where: LocalCommand.isRunnable) {
            cached = URL(fileURLWithPath: found)
        } else if !attemptedShell {
            attemptedShell = true
            if let shell = try? await LocalCommand.runOffPool(URL(fileURLWithPath: "/bin/zsh"), ["-lc", "command -v agy"], in: URL(fileURLWithPath: "/"), timeout: 5),
               let path = shell.stdout.split(separator: "\n").last.map(String.init), path.hasPrefix("/"), LocalCommand.isRunnable(path) {
                cached = URL(fileURLWithPath: path)
            }
        }
        return cached
    }

    func isAvailable() async -> Bool { await resolve() != nil }

    func read() async -> ProviderSnapshot {
        guard let binary = await resolve() else { return .init(asOf: Date(), state: .notInstalled) }
        try? FileManager.default.createDirectory(at: workdir, withIntermediateDirectories: true)
        do {
            let output = try await LocalCommand.runOffPool(binary, ["-p", "/usage", "--output-format", "json"], in: workdir, timeout: 20,
                                                           extraEnvironment: ["CMUX_ANTIGRAVITY_HOOKS_DISABLED": "1"])
            let text = output.stdout.isEmpty ? output.stderr : output.stdout
            return AntigravityParser.parse(text)
        } catch LocalCommand.Failure.timedOut {
            return .init(asOf: Date(), state: .timedOut)
        } catch {
            return .init(asOf: Date(), state: .failed(error.localizedDescription))
        }
    }
}
