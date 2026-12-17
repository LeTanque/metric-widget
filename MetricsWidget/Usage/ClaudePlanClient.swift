import Foundation

struct ClaudePlanCredentials: Sendable, Equatable {
    var accessToken: String
    var expiresAt: Date?
    var subscriptionType: String?
}

enum ClaudePlanLookup: Sendable, Equatable {
    case credentials(ClaudePlanCredentials)
    case missing
}

enum ClaudePlanClient {
    static let keychainService = "Claude Code-credentials"
    static let usageURL = URL(string: "https://api.anthropic.com/api/oauth/usage")!
    static let signInMessage = "Run claude to sign in again"

    static func fetch(now: Date = Date()) -> ProviderUsage? {
        switch read() {
        case .missing:
            return nil
        case .credentials(var credentials):
            if ClaudeTokenRefresher.needsRefresh(credentials, now: now),
               ClaudeTokenRefresher.refresh(now: now),
               case .credentials(let renewed) = read() {
                credentials = renewed
            }
            return fetch(credentials: credentials, now: now, canRetry: true)
        }
    }

    static func read() -> ClaudePlanLookup {
        guard let data = storedCredentials(),
              let credentials = parseCredentials(data) else { return .missing }
        return .credentials(credentials)
    }

    private static func storedCredentials() -> Data? {
        guard let result = ProcessRunner.run(
            "/usr/bin/security",
            ["find-generic-password", "-a", NSUserName(), "-s", keychainService, "-w"],
            timeout: 10,
            captureOutput: true
        ), result.status == 0 else { return nil }
        let text = String(decoding: result.output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("{") { return Data(text.utf8) }
        return hexDecoded(text)
    }

    private static func hexDecoded(_ text: String) -> Data? {
        guard !text.isEmpty, text.count.isMultiple(of: 2) else { return nil }
        var bytes: [UInt8] = []
        var index = text.startIndex
        while index < text.endIndex {
            let next = text.index(index, offsetBy: 2)
            guard let byte = UInt8(text[index..<next], radix: 16) else { return nil }
            bytes.append(byte)
            index = next
        }
        return Data(bytes)
    }

    static func parseCredentials(_ data: Data) -> ClaudePlanCredentials? {
        struct Stored: Decodable {
            struct OAuth: Decodable {
                let accessToken: String?
                let expiresAt: Double?
                let subscriptionType: String?
            }
            let claudeAiOauth: OAuth?
        }
        guard let oauth = (try? JSONDecoder().decode(Stored.self, from: data))?.claudeAiOauth,
              let token = oauth.accessToken, !token.isEmpty else { return nil }
        return ClaudePlanCredentials(
            accessToken: token,
            expiresAt: oauth.expiresAt.map { Date(timeIntervalSince1970: $0 / 1000) },
            subscriptionType: oauth.subscriptionType
        )
    }

    private static func fetch(credentials: ClaudePlanCredentials, now: Date, canRetry: Bool) -> ProviderUsage {
        let subtitle = planName(credentials.subscriptionType)
        if let expiresAt = credentials.expiresAt, expiresAt <= now {
            return errorUsage(signInMessage, subtitle: subtitle)
        }

        var request = URLRequest(url: usageURL)
        request.timeoutInterval = 15
        request.setValue("Bearer \(credentials.accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        request.setValue("MetricsWidget", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try URLSession.shared.synchronousData(for: request)
        } catch {
            return errorUsage("Couldn’t reach Claude", subtitle: subtitle)
        }
        guard let http = response as? HTTPURLResponse else {
            return errorUsage("Couldn’t reach Claude", subtitle: subtitle)
        }
        if http.statusCode == 401 || http.statusCode == 403 {
            if canRetry,
               ClaudeTokenRefresher.refresh(now: now),
               case .credentials(let renewed) = read(),
               renewed.accessToken != credentials.accessToken {
                return fetch(credentials: renewed, now: now, canRetry: false)
            }
            return errorUsage(signInMessage, subtitle: subtitle)
        }
        guard (200..<300).contains(http.statusCode), let bars = bars(from: data, now: now), !bars.isEmpty else {
            return errorUsage("Claude usage request failed (\(http.statusCode))", subtitle: subtitle)
        }
        return ProviderUsage(
            id: "claude",
            title: "Claude",
            subtitle: subtitle,
            detail: "",
            percent: nil,
            resetLabel: "",
            error: nil,
            limitBars: bars
        )
    }

    static func bars(from data: Data, now: Date = Date()) -> [UsageLimitBar]? {
        struct Window: Decodable {
            let utilization: Double?
            let resets_at: String?
        }
        struct Response: Decodable {
            let five_hour: Window?
            let seven_day: Window?
            let seven_day_sonnet: Window?
            let seven_day_opus: Window?
        }
        guard let decoded = try? JSONDecoder().decode(Response.self, from: data) else { return nil }
        let windows: [(String, Window?)] = [
            ("5-hour limit", decoded.five_hour),
            ("Weekly limit", decoded.seven_day),
            ("Weekly Sonnet limit", decoded.seven_day_sonnet),
            ("Weekly Opus limit", decoded.seven_day_opus)
        ]
        return windows.compactMap { title, window in
            guard let window, let used = window.utilization else { return nil }
            let reset = window.resets_at.flatMap(parseDate)
            let elapsed = reset.map { $0 <= now } ?? false
            return UsageLimitBar(
                title: title,
                percentRemaining: min(max(100 - (elapsed ? 0 : used), 0), 100),
                resetNote: reset.map { UsageFormat.countdown(to: $0) } ?? ""
            )
        }
    }

    static func parseDate(_ text: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: text) { return date }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: text)
    }

    static func planName(_ subscriptionType: String?) -> String {
        guard let subscriptionType, !subscriptionType.isEmpty else { return "Plan limits" }
        return "\(subscriptionType.capitalized) plan"
    }

    private static func errorUsage(_ message: String, subtitle: String) -> ProviderUsage {
        ProviderUsage(
            id: "claude",
            title: "Claude",
            subtitle: subtitle,
            detail: "—",
            percent: nil,
            resetLabel: "",
            error: message
        )
    }
}
