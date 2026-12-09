#if os(macOS)
import Foundation
import Observation
import os
import Shared

/// Live subscription quota & local 5h / Today / 7-day usage metrics for Claude, Codex, and Gemini (Antigravity).
/// Reads strictly read-only local files on this Mac (zero Keychain prompts, zero network token refresh).
struct V2QuotaWindow: Identifiable, Equatable, Sendable {
    let id: String
    let label: String
    let usedPercent: Double
    let windowMinutes: Int?
    let resetsAt: Date?

    var remainingPercent: Double {
        max(0, min(100, 100 - usedPercent))
    }

    var clampedUsedFraction: Double {
        max(0, min(1, usedPercent / 100.0))
    }
}

struct V2ProviderUsageSnapshot: Identifiable, Equatable, Sendable {
    enum Provider: String, CaseIterable, Identifiable, Sendable {
        case claude
        case codex
        case gemini

        var id: String { rawValue }

        var title: String {
            switch self {
            case .claude: return "Claude"
            case .codex: return "Codex"
            case .gemini: return "Gemini (Antigravity)"
            }
        }

        var sourceIcon: SourceIcon {
            switch self {
            case .claude: return .claude
            case .codex: return .codex
            case .gemini: return .gemini
            }
        }

        var dashboardURL: URL? {
            switch self {
            case .claude: return URL(string: "https://claude.ai/settings/usage")
            case .codex: return URL(string: "https://chatgpt.com/codex/settings/usage")
            case .gemini: return URL(string: "https://one.google.com/ai")
            }
        }

        var dashboardLabel: String {
            switch self {
            case .claude: return "Open Claude usage"
            case .codex: return "Open Codex usage"
            case .gemini: return "Open Google AI"
            }
        }
    }

    let provider: Provider
    let installed: Bool
    let accountLabel: String?
    let planBadge: String?
    let quotaWindows: [V2QuotaWindow]
    let creditsBalance: Double?
    let creditsUnlimited: Bool
    let extraUsageEnabled: Bool
    let tokens5h: Int
    let tokensToday: Int
    let tokens7d: Int
    let inputTokens7d: Int
    let cachedTokens7d: Int
    let outputTokens7d: Int
    let turns5h: Int
    let turnsToday: Int
    let turns7d: Int
    let sessionsToday: Int
    let sessions7d: Int
    let topModels: [String]
    let lastActivityAt: Date?
    let footnote: String?

    var id: String { provider.id }

    var cacheHitPercent7d: Int? {
        let totalPrompt = inputTokens7d + cachedTokens7d
        guard totalPrompt > 0, cachedTokens7d > 0 else { return nil }
        return Int((Double(cachedTokens7d) / Double(totalPrompt) * 100.0).rounded())
    }
}

struct V2AllUsageSnapshot: Equatable, Sendable {
    let claude: V2ProviderUsageSnapshot
    let codex: V2ProviderUsageSnapshot
    let gemini: V2ProviderUsageSnapshot
    let scannedAt: Date

    var providers: [V2ProviderUsageSnapshot] {
        [claude, codex, gemini]
    }

    var totalTokensToday: Int {
        claude.tokensToday + codex.tokensToday + gemini.tokensToday
    }

    var totalTokens7d: Int {
        claude.tokens7d + codex.tokens7d + gemini.tokens7d
    }

    var totalSessions7d: Int {
        claude.sessions7d + codex.sessions7d + gemini.sessions7d
    }

    var totalTurnsToday: Int {
        claude.turnsToday + codex.turnsToday + gemini.turnsToday
    }
}

@MainActor
@Observable
final class V2SubscriptionUsageStore {
    static let shared = V2SubscriptionUsageStore()

    private(set) var snapshot: V2AllUsageSnapshot?
    private(set) var loading: Bool = false

    private var lastLoadedAt: Date?
    private let staleSeconds: TimeInterval = 45

    private init() {}

    func refreshIfNeeded(force: Bool = false) async {
        if loading { return }
        if !force, let lastLoadedAt, Date().timeIntervalSince(lastLoadedAt) < staleSeconds, snapshot != nil {
            return
        }
        loading = true
        defer { loading = false }

        let result = await V2SubscriptionUsageScanner.scanAllAsync()

        snapshot = result
        lastLoadedAt = result.scannedAt
    }
}

enum V2SubscriptionUsageScanner {
    private struct FileCacheKey: Hashable, Sendable {
        let path: String
        let size: UInt64
        let mtimeSeconds: Int64
    }

    private struct ClaudeTurnSample: Sendable {
        let ts: Date
        let inputTokens: Int
        let cachedTokens: Int
        let outputTokens: Int
        let model: String?
    }

    private struct ClaudeFileAggregate: Sendable {
        let turns: [ClaudeTurnSample]
    }

    private struct CodexRateLimitEvent: Sendable {
        let ts: Date?
        let plan: String?
        let windows: [V2QuotaWindow]
        let credits: Double?
        let unlimited: Bool
        let hasCreditsObj: Bool
    }

    private struct CodexTurnSample: Sendable {
        let ts: Date
        let uncachedInput: Int
        let cached: Int
        let output: Int
        let total: Int
    }

    private struct CodexFileAggregate: Sendable {
        let turns: [CodexTurnSample]
        let sessionModel: String?
        let latestRateLimit: CodexRateLimitEvent?
    }

    private struct GeminiTurnSample: Sendable {
        let ts: Date
        let input: Int
        let cached: Int
        let output: Int
        let model: String?
    }

    private struct GeminiFileAggregate: Sendable {
        let turns: [GeminiTurnSample]
    }

    private static let claudeFileCache = OSAllocatedUnfairLock(initialState: [FileCacheKey: ClaudeFileAggregate]())
    private static let codexFileCache = OSAllocatedUnfairLock(initialState: [FileCacheKey: CodexFileAggregate]())
    private static let geminiFileCache = OSAllocatedUnfairLock(initialState: [FileCacheKey: GeminiFileAggregate]())

    nonisolated static func scanAllAsync(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        now: Date = Date()
    ) async -> V2AllUsageSnapshot {
        async let claude = Task.detached(priority: .utility) {
            scanClaude(homeDirectory: homeDirectory, now: now)
        }.value
        async let codex = Task.detached(priority: .utility) {
            scanCodex(homeDirectory: homeDirectory, now: now)
        }.value
        async let gemini = Task.detached(priority: .utility) {
            scanGemini(homeDirectory: homeDirectory, now: now)
        }.value
        return await V2AllUsageSnapshot(
            claude: claude,
            codex: codex,
            gemini: gemini,
            scannedAt: now
        )
    }

    nonisolated static func scanAll(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        now: Date = Date()
    ) -> V2AllUsageSnapshot {
        let claude = scanClaude(homeDirectory: homeDirectory, now: now)
        let codex = scanCodex(homeDirectory: homeDirectory, now: now)
        let gemini = scanGemini(homeDirectory: homeDirectory, now: now)
        return V2AllUsageSnapshot(
            claude: claude,
            codex: codex,
            gemini: gemini,
            scannedAt: now
        )
    }

    // MARK: - Formatting Helpers

    nonisolated static func formatTokens(_ count: Int) -> String {
        if count >= 1_000_000_000 {
            return String(format: "%.2fB", Double(count) / 1_000_000_000.0)
        }
        if count >= 1_000_000 {
            let val = Double(count) / 1_000_000.0
            return val >= 100 ? String(format: "%.0fM", val) : String(format: "%.1fM", val)
        }
        if count >= 1_000 {
            let val = Double(count) / 1_000.0
            return val >= 100 ? String(format: "%.0fK", val) : String(format: "%.1fK", val)
        }
        return "\(count)"
    }

    nonisolated static func formatCredits(_ balance: Double) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.maximumFractionDigits = balance >= 100 ? 0 : 1
        return formatter.string(from: NSNumber(value: balance)) ?? "\(Int(balance.rounded()))"
    }

    nonisolated static func formatResetCountdown(_ date: Date, now: Date = Date()) -> String {
        let delta = Int(date.timeIntervalSince(now))
        if delta < -60 { return "Reset" }
        if delta <= 0 { return "Resets soon" }
        let days = delta / 86_400
        let hours = (delta % 86_400) / 3_600
        let minutes = (delta % 3_600) / 60
        let rel: String
        if days > 0 {
            rel = hours > 0 ? "\(days)d \(hours)h" : "\(days)d"
        } else if hours > 0 {
            rel = minutes > 0 ? "\(hours)h \(minutes)m" : "\(hours)h"
        } else {
            rel = "\(max(1, minutes))m"
        }
        let dict = Thread.current.threadDictionary
        let fmtKey = days > 0 ? "v2UsageResetFmtDay" : "v2UsageResetFmtTime"
        let formatter: DateFormatter
        if let cached = dict[fmtKey] as? DateFormatter {
            formatter = cached
        } else {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.timeZone = TimeZone(identifier: "UTC") ?? .current
            f.dateFormat = days > 0 ? "EEE d MMM, HH:mm" : "HH:mm"
            dict[fmtKey] = f
            formatter = f
        }
        return "Resets in \(rel) (\(formatter.string(from: date)))"
    }

    nonisolated static func humanizeModel(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let lower = trimmed.lowercased()
        if lower.hasPrefix("claude-") {
            let parts = lower.dropFirst("claude-".count).split(separator: "-")
            let cleaned = parts.filter { !($0.count == 8 && $0.allSatisfy(\.isNumber)) }
            if let first = cleaned.first {
                let family = first.prefix(1).uppercased() + first.dropFirst()
                let nums = cleaned.dropFirst().filter { $0.allSatisfy(\.isNumber) }
                if !nums.isEmpty {
                    return "\(family) \(nums.joined(separator: "."))"
                }
                return family
            }
        }
        if lower.hasPrefix("gemini-") {
            let parts = lower.split(separator: "-")
            var words: [String] = []
            for p in parts {
                if p == "xhigh" || p == "high" || p == "medium" || p == "low" || p == "max" { continue }
                words.append(p.prefix(1).uppercased() + p.dropFirst())
            }
            if !words.isEmpty { return words.joined(separator: " ") }
        }
        if lower.hasPrefix("gpt-") {
            let rest = trimmed.dropFirst(4)
            let parts = rest.split(separator: "-")
            if let ver = parts.first {
                let tail = parts.dropFirst().map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
                return tail.isEmpty ? "GPT-\(ver)" : "GPT-\(ver) \(tail)"
            }
        }
        return trimmed
    }

    // MARK: - Claude Scanner

    nonisolated static func scanClaude(homeDirectory: URL, now: Date) -> V2ProviderUsageSnapshot {
        let fm = FileManager.default
        let claudeDir = homeDirectory.appendingPathComponent(".claude")
        let claudeConfigURL = homeDirectory.appendingPathComponent(".claude.json")
        let projectsDir = claudeDir.appendingPathComponent("projects")

        let installed = fm.fileExists(atPath: claudeDir.path) || fm.fileExists(atPath: claudeConfigURL.path)

        var accountLabel: String? = nil
        var planBadge: String? = nil
        var extraUsageEnabled = false

        if let data = try? Data(contentsOf: claudeConfigURL),
           let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let oauth = root["oauthAccount"] as? [String: Any] {
            if let email = oauth["emailAddress"] as? String, !email.isEmpty {
                accountLabel = email
            }
            if let billing = oauth["billingType"] as? String {
                if billing.lowercased().contains("subscription") {
                    planBadge = "Subscription"
                } else if !billing.isEmpty {
                    planBadge = billing.replacingOccurrences(of: "_", with: " ").capitalized
                }
            }
            if let tier = oauth["rateLimitTier"] as? String, !tier.isEmpty {
                if tier.lowercased().contains("max_20x") {
                    planBadge = "Max 20x"
                } else if tier.lowercased().contains("max_5x") {
                    planBadge = "Max 5x"
                } else if tier.lowercased().contains("max") {
                    planBadge = "Max"
                } else if tier.lowercased().contains("pro") {
                    planBadge = "Pro"
                }
            }
            if let extra = oauth["hasExtraUsageEnabled"] as? Bool {
                extraUsageEnabled = extra
            }
        }

        let cutoff7d = now.addingTimeInterval(-7 * 86_400)
        let cutoff5h = now.addingTimeInterval(-5 * 3_600)
        let startOfToday = Calendar.current.startOfDay(for: now)

        var tokens5h = 0
        var tokensToday = 0
        var tokens7d = 0
        var inputTokens7d = 0
        var cachedTokens7d = 0
        var outputTokens7d = 0
        var turns5h = 0
        var turnsToday = 0
        var turns7d = 0
        var sessionsToday = 0
        var sessions7d = 0
        var modelCounts: [String: Int] = [:]
        var lastActivityAt: Date? = nil

        // Include depth up to 4 so Claude Code subagent transcripts (projects/<proj>/<sid>/subagents/agent-*.jsonl) are counted
        let files = recentJSONLFiles(in: projectsDir, maxDepth: 4, modifiedSince: cutoff7d)
        for fileEntry in files {
            let agg: ClaudeFileAggregate
            if let cached = claudeFileCache.withLock({ $0[fileEntry.cacheKey] }) {
                agg = cached
            } else {
                agg = parseClaudeJSONLFile(fileEntry.url)
                claudeFileCache.withLock { cache in
                    if cache.count >= 1200 { cache.removeAll(keepingCapacity: true) }
                    cache[fileEntry.cacheKey] = agg
                }
            }

            var had7d = false
            var hadToday = false
            for sample in agg.turns where sample.ts >= cutoff7d {
                let total = sample.inputTokens + sample.cachedTokens + sample.outputTokens
                guard total > 0 else { continue }
                tokens7d += total
                inputTokens7d += sample.inputTokens
                cachedTokens7d += sample.cachedTokens
                outputTokens7d += sample.outputTokens
                turns7d += 1
                had7d = true

                if sample.ts >= startOfToday {
                    tokensToday += total
                    turnsToday += 1
                    hadToday = true
                }
                if sample.ts >= cutoff5h {
                    tokens5h += total
                    turns5h += 1
                }
                if let m = sample.model, !m.isEmpty {
                    modelCounts[m, default: 0] += 1
                }
                if lastActivityAt == nil || sample.ts > lastActivityAt! {
                    lastActivityAt = sample.ts
                }
            }
            if had7d { sessions7d += 1 }
            if hadToday { sessionsToday += 1 }
        }

        let topModels = modelCounts.sorted { $0.value > $1.value }.prefix(3).map(\.key)
        let footnote = installed
            ? "Local Claude Code transcripts on this Mac (last 7 days). Open claude.ai for live plan % limits."
            : "Claude Code not detected on this Mac."

        return V2ProviderUsageSnapshot(
            provider: .claude,
            installed: installed,
            accountLabel: accountLabel,
            planBadge: planBadge,
            quotaWindows: [],
            creditsBalance: nil,
            creditsUnlimited: false,
            extraUsageEnabled: extraUsageEnabled,
            tokens5h: tokens5h,
            tokensToday: tokensToday,
            tokens7d: tokens7d,
            inputTokens7d: inputTokens7d,
            cachedTokens7d: cachedTokens7d,
            outputTokens7d: outputTokens7d,
            turns5h: turns5h,
            turnsToday: turnsToday,
            turns7d: turns7d,
            sessionsToday: sessionsToday,
            sessions7d: sessions7d,
            topModels: topModels,
            lastActivityAt: lastActivityAt,
            footnote: footnote
        )
    }

    // MARK: - Codex Scanner

    nonisolated static func scanCodex(homeDirectory: URL, now: Date) -> V2ProviderUsageSnapshot {
        let fm = FileManager.default
        let codexDir = homeDirectory.appendingPathComponent(".codex")
        let sessionsDir = codexDir.appendingPathComponent("sessions")
        let installed = fm.fileExists(atPath: codexDir.path)

        let cutoff7d = now.addingTimeInterval(-7 * 86_400)
        let cutoff5h = now.addingTimeInterval(-5 * 3_600)
        let startOfToday = Calendar.current.startOfDay(for: now)

        var planBadge: String? = nil
        var latestRateLimitTime: Date? = nil
        var quotaWindows: [V2QuotaWindow] = []
        var creditsBalance: Double? = nil
        var creditsUnlimited = false

        var tokens5h = 0
        var tokensToday = 0
        var tokens7d = 0
        var inputTokens7d = 0
        var cachedTokens7d = 0
        var outputTokens7d = 0
        var turns5h = 0
        var turnsToday = 0
        var turns7d = 0
        var sessionsToday = 0
        var sessions7d = 0
        var modelCounts: [String: Int] = [:]
        var lastActivityAt: Date? = nil

        let files = recentJSONLFiles(in: sessionsDir, maxDepth: 4, modifiedSince: cutoff7d)
        for fileEntry in files {
            let agg: CodexFileAggregate
            if let cached = codexFileCache.withLock({ $0[fileEntry.cacheKey] }) {
                agg = cached
            } else {
                agg = parseCodexJSONLFile(fileEntry.url)
                codexFileCache.withLock { cache in
                    if cache.count >= 1200 { cache.removeAll(keepingCapacity: true) }
                    cache[fileEntry.cacheKey] = agg
                }
            }

            if let rl = agg.latestRateLimit {
                let eventDate = rl.ts ?? Date.distantPast
                if latestRateLimitTime == nil || eventDate > latestRateLimitTime! {
                    latestRateLimitTime = eventDate
                    if !rl.windows.isEmpty { quotaWindows = rl.windows }
                    if let p = rl.plan { planBadge = p }
                    if let c = rl.credits { creditsBalance = c }
                    if rl.hasCreditsObj { creditsUnlimited = rl.unlimited }
                }
            }

            var had7d = false
            var hadToday = false
            for sample in agg.turns where sample.ts >= cutoff7d {
                tokens7d += sample.total
                inputTokens7d += sample.uncachedInput
                cachedTokens7d += sample.cached
                outputTokens7d += sample.output
                turns7d += 1
                had7d = true

                if sample.ts >= startOfToday {
                    tokensToday += sample.total
                    turnsToday += 1
                    hadToday = true
                }
                if sample.ts >= cutoff5h {
                    tokens5h += sample.total
                    turns5h += 1
                }
                if lastActivityAt == nil || sample.ts > lastActivityAt! {
                    lastActivityAt = sample.ts
                }
            }

            if had7d {
                sessions7d += 1
                if let sessionModel = agg.sessionModel {
                    modelCounts[sessionModel, default: 0] += 1
                }
            }
            if hadToday { sessionsToday += 1 }
        }

        // Normalize expired Codex quota windows (when resetsAt is already >60s in the past, treat as reset to 0%)
        let adjustedWindows: [V2QuotaWindow] = quotaWindows.map { win in
            if let resetsAt = win.resetsAt, resetsAt.timeIntervalSince(now) < -60 {
                return V2QuotaWindow(
                    id: win.id,
                    label: win.label,
                    usedPercent: 0,
                    windowMinutes: win.windowMinutes,
                    resetsAt: resetsAt
                )
            }
            return win
        }

        let validRateLimitTime: Date? = {
            guard let t = latestRateLimitTime, t > Date(timeIntervalSince1970: 86_400) else { return nil }
            return t
        }()

        let topModels = modelCounts.sorted { $0.value > $1.value }.prefix(3).map(\.key)
        let footnote: String? = {
            if !installed { return "Codex CLI not detected on this Mac." }
            if !adjustedWindows.isEmpty {
                return "Live quota and credits read directly from your latest Codex rollout on this Mac."
            }
            return "Local Codex rollout usage on this Mac (last 7 days)."
        }()

        return V2ProviderUsageSnapshot(
            provider: .codex,
            installed: installed,
            accountLabel: nil,
            planBadge: planBadge,
            quotaWindows: adjustedWindows,
            creditsBalance: creditsBalance,
            creditsUnlimited: creditsUnlimited,
            extraUsageEnabled: false,
            tokens5h: tokens5h,
            tokensToday: tokensToday,
            tokens7d: tokens7d,
            inputTokens7d: inputTokens7d,
            cachedTokens7d: cachedTokens7d,
            outputTokens7d: outputTokens7d,
            turns5h: turns5h,
            turnsToday: turnsToday,
            turns7d: turns7d,
            sessionsToday: sessionsToday,
            sessions7d: sessions7d,
            topModels: topModels,
            lastActivityAt: lastActivityAt ?? validRateLimitTime,
            footnote: footnote
        )
    }

    nonisolated static func parseCodexRateLimits(
        _ rl: [String: Any]
    ) -> (plan: String?, windows: [V2QuotaWindow], credits: Double?, unlimited: Bool, hasCreditsObj: Bool) {
        var plan: String? = nil
        if let rawPlan = rl["plan_type"] as? String, !rawPlan.isEmpty {
            plan = rawPlan.capitalized
        }

        var windows: [V2QuotaWindow] = []
        for key in ["primary", "secondary"] {
            if let win = rl[key] as? [String: Any],
               let used = doubleValue(win["used_percent"]) {
                let mins = optionalIntValue(win["window_minutes"])
                let resetsAt = doubleValue(win["resets_at"]).map { raw -> Date in
                    let secs = raw > 10_000_000_000 ? raw / 1000.0 : raw
                    return Date(timeIntervalSince1970: secs)
                }
                let label: String
                if let mins {
                    if mins >= 10_000 {
                        label = "Weekly limit (7d)"
                    } else if mins >= 1_400 {
                        label = "\(mins / 1_440)-day limit"
                    } else if mins >= 60 {
                        label = "\(mins / 60)-hour window"
                    } else {
                        label = "\(mins)-min window"
                    }
                } else {
                    label = key == "primary" ? "Primary limit" : "Secondary limit"
                }
                windows.append(V2QuotaWindow(
                    id: key,
                    label: label,
                    usedPercent: used,
                    windowMinutes: mins,
                    resetsAt: resetsAt
                ))
            }
        }

        var credits: Double? = nil
        var unlimited = false
        var hasCreditsObj = false
        if let cred = rl["credits"] as? [String: Any] {
            hasCreditsObj = true
            unlimited = (cred["unlimited"] as? Bool) ?? false
            if let str = cred["balance"] as? String, let parsed = Double(str) {
                credits = parsed
            } else if let num = doubleValue(cred["balance"]) {
                credits = num
            }
        }

        return (plan, windows, credits, unlimited, hasCreditsObj)
    }

    // MARK: - Gemini / Antigravity Scanner

    nonisolated static func scanGemini(homeDirectory: URL, now: Date) -> V2ProviderUsageSnapshot {
        let fm = FileManager.default
        let agyDir = homeDirectory.appendingPathComponent(".gemini/antigravity-cli")
        let brainDir = agyDir.appendingPathComponent("brain")
        let installed = fm.fileExists(atPath: agyDir.path)

        let cutoff7d = now.addingTimeInterval(-7 * 86_400)
        let cutoff5h = now.addingTimeInterval(-5 * 3_600)
        let startOfToday = Calendar.current.startOfDay(for: now)

        var tokens5h = 0
        var tokensToday = 0
        var tokens7d = 0
        var inputTokens7d = 0
        var cachedTokens7d = 0
        var outputTokens7d = 0
        var turns5h = 0
        var turnsToday = 0
        var turns7d = 0
        var sessionsToday = 0
        var sessions7d = 0
        var modelCounts: [String: Int] = [:]
        var lastActivityAt: Date? = nil

        if let convDirs = try? fm.contentsOfDirectory(
            at: brainDir,
            includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) {
            for convDir in convDirs {
                let transcriptURL = convDir
                    .appendingPathComponent(".system_generated/logs/transcript.jsonl")
                guard let vals = try? transcriptURL.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
                      let mtime = vals.contentModificationDate,
                      mtime >= cutoff7d else {
                    continue
                }
                let cacheKey = FileCacheKey(
                    path: transcriptURL.path,
                    size: UInt64(max(0, vals.fileSize ?? 0)),
                    mtimeSeconds: Int64(mtime.timeIntervalSince1970)
                )
                let agg: GeminiFileAggregate
                if let cached = geminiFileCache.withLock({ $0[cacheKey] }) {
                    agg = cached
                } else {
                    agg = parseGeminiJSONLFile(transcriptURL)
                    geminiFileCache.withLock { cache in
                        if cache.count >= 1200 { cache.removeAll(keepingCapacity: true) }
                        cache[cacheKey] = agg
                    }
                }

                var had7d = false
                var hadToday = false
                for sample in agg.turns where sample.ts >= cutoff7d {
                    let total = sample.input + sample.cached + sample.output
                    guard total > 0 else { continue }
                    tokens7d += total
                    inputTokens7d += sample.input
                    cachedTokens7d += sample.cached
                    outputTokens7d += sample.output
                    turns7d += 1
                    had7d = true

                    if sample.ts >= startOfToday {
                        tokensToday += total
                        turnsToday += 1
                        hadToday = true
                    }
                    if sample.ts >= cutoff5h {
                        tokens5h += total
                        turns5h += 1
                    }
                    if let m = sample.model, !m.isEmpty {
                        modelCounts[m, default: 0] += 1
                    }
                    if lastActivityAt == nil || sample.ts > lastActivityAt! {
                        lastActivityAt = sample.ts
                    }
                }
                if had7d { sessions7d += 1 }
                if hadToday { sessionsToday += 1 }
            }
        }

        let topModels = modelCounts.sorted { $0.value > $1.value }.prefix(3).map(\.key)
        let footnote = installed
            ? "Local Antigravity CLI transcripts on this Mac (last 7 days)."
            : "Antigravity CLI not detected on this Mac."

        return V2ProviderUsageSnapshot(
            provider: .gemini,
            installed: installed,
            accountLabel: nil,
            planBadge: installed ? "Antigravity" : nil,
            quotaWindows: [],
            creditsBalance: nil,
            creditsUnlimited: false,
            extraUsageEnabled: false,
            tokens5h: tokens5h,
            tokensToday: tokensToday,
            tokens7d: tokens7d,
            inputTokens7d: inputTokens7d,
            cachedTokens7d: cachedTokens7d,
            outputTokens7d: outputTokens7d,
            turns5h: turns5h,
            turnsToday: turnsToday,
            turns7d: turns7d,
            sessionsToday: sessionsToday,
            sessions7d: sessions7d,
            topModels: topModels,
            lastActivityAt: lastActivityAt,
            footnote: footnote
        )
    }

    // MARK: - Streaming JSONL File Parsers (Low-Memory Chunked I/O)

    private struct RecentFileEntry: Sendable {
        let url: URL
        let cacheKey: FileCacheKey
    }

    private nonisolated static let usageNeedle = Data("\"usage\"".utf8)
    private nonisolated static let turnContextNeedle = Data("\"turn_context\"".utf8)
    private nonisolated static let tokenCountNeedle = Data("\"token_count\"".utf8)
    private nonisolated static let plannerNeedle = Data("\"PLANNER_RESPONSE\"".utf8)

    /// Streams lines from a JSONL file in 64 KB chunks inside `autoreleasepool` so 180+ MB rollouts never spike RAM.
    nonisolated private static func streamJSONLLines(
        at url: URL,
        handler: (Data) -> Void
    ) {
        guard let fh = try? FileHandle(forReadingFrom: url) else { return }
        defer { try? fh.close() }
        var carry = Data()
        let chunkSize = 65_536
        let newline: UInt8 = 0x0A
        while true {
            var eof = false
            autoreleasepool {
                guard let chunk = try? fh.read(upToCount: chunkSize), !chunk.isEmpty else {
                    eof = true
                    return
                }
                var searchStart = chunk.startIndex
                while let nlIdx = chunk[searchStart...].firstIndex(of: newline) {
                    if carry.isEmpty {
                        let slice = chunk[searchStart..<nlIdx]
                        if !slice.isEmpty { handler(Data(slice)) }
                    } else {
                        carry.append(chunk[searchStart..<nlIdx])
                        if !carry.isEmpty { handler(carry) }
                        carry.removeAll(keepingCapacity: true)
                    }
                    searchStart = chunk.index(after: nlIdx)
                }
                if searchStart < chunk.endIndex {
                    carry.append(chunk[searchStart..<chunk.endIndex])
                    // Safety cap on pathological single-line blobs (>8 MB)
                    if carry.count > 8_388_608 {
                        carry.removeAll(keepingCapacity: false)
                    }
                }
            }
            if eof { break }
        }
        if !carry.isEmpty {
            autoreleasepool {
                handler(carry)
            }
        }
    }

    nonisolated private static func parseClaudeJSONLFile(_ url: URL) -> ClaudeFileAggregate {
        // Aggregate per message.id keeping the FINAL / MAX output_tokens row across streaming chunks
        var byMessageID: [String: ClaudeTurnSample] = [:]
        var anonymousTurns: [ClaudeTurnSample] = []

        streamJSONLLines(at: url) { lineData in
            guard lineData.range(of: usageNeedle) != nil,
                  let obj = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any],
                  let msg = obj["message"] as? [String: Any],
                  let usage = msg["usage"] as? [String: Any],
                  let tsStr = obj["timestamp"] as? String,
                  let ts = parseISO8601(tsStr) else {
                return
            }

            let inp = intValue(usage["input_tokens"])
            let out = intValue(usage["output_tokens"])
            let cacheCreate = intValue(usage["cache_creation_input_tokens"])
            let cacheRead = intValue(usage["cache_read_input_tokens"])
            let total = inp + out + cacheCreate + cacheRead
            guard total > 0 else { return }

            let model = (msg["model"] as? String).flatMap { $0.isEmpty ? nil : humanizeModel($0) }
            let sample = ClaudeTurnSample(
                ts: ts,
                inputTokens: inp + cacheCreate,
                cachedTokens: cacheRead,
                outputTokens: out,
                model: model
            )

            if let mid = (msg["id"] as? String) ?? (obj["uuid"] as? String), !mid.isEmpty {
                if let existing = byMessageID[mid] {
                    // Keep whichever chunk has higher output_tokens (or higher total / later timestamp)
                    let existingTotal = existing.inputTokens + existing.cachedTokens + existing.outputTokens
                    if sample.outputTokens > existing.outputTokens
                        || (sample.outputTokens == existing.outputTokens && total >= existingTotal) {
                        byMessageID[mid] = sample
                    }
                } else {
                    byMessageID[mid] = sample
                }
            } else {
                anonymousTurns.append(sample)
            }
        }

        return ClaudeFileAggregate(turns: Array(byMessageID.values) + anonymousTurns)
    }

    nonisolated private static func parseCodexJSONLFile(_ url: URL) -> CodexFileAggregate {
        var turns: [CodexTurnSample] = []
        var prevTotalTokens = -1
        var sessionModel: String? = nil
        var latestRL: CodexRateLimitEvent? = nil

        streamJSONLLines(at: url) { lineData in
            if lineData.range(of: turnContextNeedle) != nil {
                if let obj = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any],
                   (obj["type"] as? String) == "turn_context",
                   let payload = obj["payload"] as? [String: Any],
                   let model = payload["model"] as? String, !model.isEmpty {
                    sessionModel = humanizeModel(model)
                    return
                }
            }

            guard lineData.range(of: tokenCountNeedle) != nil,
                  let obj = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any],
                  let payload = obj["payload"] as? [String: Any],
                  (payload["type"] as? String) == "token_count" else {
                return
            }

            let ts = (obj["timestamp"] as? String).flatMap(parseISO8601)

            if let rl = payload["rate_limits"] as? [String: Any] {
                let parsed = parseCodexRateLimits(rl)
                if !parsed.windows.isEmpty || parsed.plan != nil || parsed.credits != nil || parsed.hasCreditsObj {
                    let ev = CodexRateLimitEvent(
                        ts: ts,
                        plan: parsed.plan ?? latestRL?.plan,
                        windows: !parsed.windows.isEmpty ? parsed.windows : (latestRL?.windows ?? []),
                        credits: parsed.credits ?? latestRL?.credits,
                        unlimited: parsed.hasCreditsObj ? parsed.unlimited : (latestRL?.unlimited ?? false),
                        hasCreditsObj: parsed.hasCreditsObj || (latestRL?.hasCreditsObj ?? false)
                    )
                    let prevDate = latestRL?.ts ?? Date.distantPast
                    let nextDate = ts ?? Date.distantPast
                    if latestRL == nil || nextDate >= prevDate {
                        latestRL = ev
                    }
                }
            }

            guard let ts else { return }
            if let info = payload["info"] as? [String: Any] {
                let totalUsage = info["total_token_usage"] as? [String: Any]
                let cumulativeTotal = intValue(totalUsage?["total_tokens"])
                if cumulativeTotal > 0 && cumulativeTotal == prevTotalTokens {
                    return
                }
                if cumulativeTotal > 0 { prevTotalTokens = cumulativeTotal }

                if let last = info["last_token_usage"] as? [String: Any] {
                    let inp = intValue(last["input_tokens"])
                    let cached = intValue(last["cached_input_tokens"])
                    let out = intValue(last["output_tokens"])
                    let tot = max(intValue(last["total_tokens"]), inp + out)
                    if tot > 0 {
                        turns.append(CodexTurnSample(
                            ts: ts,
                            uncachedInput: max(0, inp - cached),
                            cached: cached,
                            output: out,
                            total: tot
                        ))
                    }
                }
            }
        }

        return CodexFileAggregate(turns: turns, sessionModel: sessionModel, latestRateLimit: latestRL)
    }

    nonisolated private static func parseGeminiJSONLFile(_ url: URL) -> GeminiFileAggregate {
        var turns: [GeminiTurnSample] = []

        streamJSONLLines(at: url) { lineData in
            guard lineData.range(of: plannerNeedle) != nil,
                  let obj = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any],
                  (obj["type"] as? String) == "PLANNER_RESPONSE",
                  let tsStr = obj["created_at"] as? String,
                  let ts = parseISO8601(tsStr) else {
                return
            }

            let inp = intValue(obj["input_tokens"])
            let cached = intValue(obj["cache_read_tokens"])
            let out = intValue(obj["output_tokens"])
            let total = inp + cached + out
            guard total > 0 else { return }

            let model = (obj["model"] as? String).flatMap { $0.isEmpty ? nil : humanizeModel($0) }
            turns.append(GeminiTurnSample(ts: ts, input: inp, cached: cached, output: out, model: model))
        }

        return GeminiFileAggregate(turns: turns)
    }

    // MARK: - Private Utilities

    nonisolated private static func recentJSONLFiles(
        in directory: URL,
        maxDepth: Int,
        modifiedSince cutoff: Date
    ) -> [RecentFileEntry] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: directory.path) else { return [] }
        var results: [RecentFileEntry] = []

        func walk(_ dir: URL, depth: Int) {
            guard depth <= maxDepth,
                  let entries = try? fm.contentsOfDirectory(
                    at: dir,
                    includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey, .fileSizeKey],
                    options: [.skipsHiddenFiles]
                  ) else { return }

            for url in entries {
                guard let vals = try? url.resourceValues(forKeys: [.isDirectoryKey, .contentModificationDateKey, .fileSizeKey]) else {
                    continue
                }
                if vals.isDirectory == true {
                    if depth < maxDepth {
                        walk(url, depth: depth + 1)
                    }
                } else if url.pathExtension == "jsonl",
                          let mtime = vals.contentModificationDate,
                          mtime >= cutoff {
                    let key = FileCacheKey(
                        path: url.path,
                        size: UInt64(max(0, vals.fileSize ?? 0)),
                        mtimeSeconds: Int64(mtime.timeIntervalSince1970)
                    )
                    results.append(RecentFileEntry(url: url, cacheKey: key))
                }
            }
        }

        walk(directory, depth: 0)
        return results
    }

    nonisolated private static func parseISO8601(_ raw: String) -> Date? {
        let dict = Thread.current.threadDictionary
        let fractional: ISO8601DateFormatter
        if let cached = dict["v2UsageISOFractional"] as? ISO8601DateFormatter {
            fractional = cached
        } else {
            let f = ISO8601DateFormatter()
            f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            dict["v2UsageISOFractional"] = f
            fractional = f
        }
        if let d = fractional.date(from: raw) { return d }

        let plain: ISO8601DateFormatter
        if let cached = dict["v2UsageISOPlain"] as? ISO8601DateFormatter {
            plain = cached
        } else {
            let f = ISO8601DateFormatter()
            f.formatOptions = [.withInternetDateTime]
            dict["v2UsageISOPlain"] = f
            plain = f
        }
        return plain.date(from: raw)
    }

    nonisolated private static func intValue(_ value: Any?) -> Int {
        if let i = value as? Int { return i }
        if let d = value as? Double { return Int(d) }
        if let n = value as? NSNumber { return n.intValue }
        return 0
    }

    nonisolated private static func optionalIntValue(_ value: Any?) -> Int? {
        if let i = value as? Int { return i }
        if let d = value as? Double { return Int(d) }
        if let n = value as? NSNumber { return n.intValue }
        return nil
    }

    nonisolated private static func doubleValue(_ value: Any?) -> Double? {
        if let d = value as? Double { return d }
        if let i = value as? Int { return Double(i) }
        if let n = value as? NSNumber { return n.doubleValue }
        return nil
    }

    // MARK: - Self-Test

    nonisolated static func selfTestParsing() -> [String] {
        var failures: [String] = []

        let rlSample: [String: Any] = [
            "plan_type": "pro",
            "primary": [
                "used_percent": 13.0,
                "window_minutes": 10080,
                "resets_at": 1796040028
            ],
            "credits": [
                "has_credits": true,
                "unlimited": false,
                "balance": "36892.903647"
            ]
        ]
        let parsed = parseCodexRateLimits(rlSample)
        if parsed.plan != "Pro" {
            failures.append("Expected plan Pro, got \(String(describing: parsed.plan))")
        }
        if parsed.windows.count != 1 || parsed.windows[0].usedPercent != 13.0 || parsed.windows[0].label != "Weekly limit (7d)" {
            failures.append("Unexpected Codex quota window parsing: \(parsed.windows)")
        }
        if let c = parsed.credits, abs(c - 36892.903647) > 0.01 {
            failures.append("Unexpected Codex credits balance: \(c)")
        } else if parsed.credits == nil {
            failures.append("Expected Codex credits balance to parse")
        }

        if formatTokens(122_503_972) != "123M" {
            failures.append("formatTokens(122.5M) mismatch: \(formatTokens(122_503_972))")
        }
        if formatTokens(46_941_644) != "46.9M" {
            failures.append("formatTokens(46.9M) mismatch: \(formatTokens(46_941_644))")
        }
        if humanizeModel("claude-opus-5-5") != "Opus 5.5" {
            failures.append("humanizeModel claude mismatch: \(humanizeModel("claude-opus-5-5"))")
        }
        if humanizeModel("gemini-4-neon-xhigh") != "Gemini 4 Neon" {
            failures.append("humanizeModel gemini mismatch: \(humanizeModel("gemini-4-neon-xhigh"))")
        }
        if humanizeModel("gpt-6.2-sol") != "GPT-6.2 Sol" {
            failures.append("humanizeModel codex mismatch: \(humanizeModel("gpt-6.2-sol"))")
        }

        // Regression: Claude JSONL streaming chunks with same message.id keep MAX output_tokens (not first partial chunk)
        let tmpClaude = FileManager.default.temporaryDirectory
            .appendingPathComponent("tb-claude-usage-test-\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: tmpClaude) }
        let streamSample = """
        {"timestamp":"2026-11-26T10:00:01Z","message":{"id":"msg_1","model":"claude-opus-5-5","usage":{"input_tokens":100,"output_tokens":4,"cache_read_input_tokens":50}}}
        {"timestamp":"2026-11-26T10:00:05Z","message":{"id":"msg_1","model":"claude-opus-5-5","usage":{"input_tokens":100,"output_tokens":1420,"cache_read_input_tokens":50}}}
        """
        try? Data(streamSample.utf8).write(to: tmpClaude)
        let agg = parseClaudeJSONLFile(tmpClaude)
        if agg.turns.count != 1 || agg.turns[0].outputTokens != 1420 {
            failures.append("Claude streaming dedupe failed: expected 1 turn with 1420 output tokens, got \(agg.turns)")
        }

        return failures
    }
}
#endif
