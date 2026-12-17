import Foundation

final class ClaudeRefreshGate: @unchecked Sendable {
    private let lock = NSLock()
    private var lastAttempt: Date?

    func claim(now: Date, cooldown: TimeInterval) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if let lastAttempt, now.timeIntervalSince(lastAttempt) < cooldown { return false }
        lastAttempt = now
        return true
    }
}

enum ClaudeTokenRefresher {
    static let cooldown: TimeInterval = 15 * 60
    static let leeway: TimeInterval = 5 * 60
    static let commandTimeout: TimeInterval = 45
    static let refreshArguments = ["plugin", "list"]
    private static let gate = ClaudeRefreshGate()

    static func needsRefresh(_ credentials: ClaudePlanCredentials, now: Date) -> Bool {
        guard let expiresAt = credentials.expiresAt else { return false }
        return expiresAt <= now.addingTimeInterval(leeway)
    }

    static func refresh(now: Date = Date()) -> Bool {
        guard gate.claim(now: now, cooldown: cooldown),
              let binary = ClaudeBinaryLocator.locate() else { return false }
        return ProcessRunner.run(
            binary.path,
            refreshArguments,
            timeout: commandTimeout,
            captureOutput: false
        ) != nil
    }
}
