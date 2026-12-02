import Foundation

enum RefreshPlan {
    static let interval: TimeInterval = 300
    static let shortest: TimeInterval = 30
    /// Read again a little after the reset, so the provider has rolled the window over.
    static let afterReset: TimeInterval = 10

    /// Seconds until the next read: the regular interval, or just after the soonest reset if that comes first.
    static func delay(_ snapshots: [ProviderSnapshot], now: Date = .now) -> TimeInterval {
        let soonest = snapshots
            .flatMap(\.windows)
            .compactMap(\.resetsAt)
            .filter { $0 > now }
            .min()
        guard let soonest else { return interval }
        return min(interval, max(shortest, soonest.timeIntervalSince(now) + afterReset))
    }
}

/// Holds back a refresh that the server rate-limited. Each further limit doubles the wait, up to an hour.
struct RefreshBackoff: Equatable, Sendable {
    static let first: TimeInterval = 300
    static let longest: TimeInterval = 3_600

    private(set) var until: Date = .distantPast
    private(set) var step: TimeInterval = 0

    func blocks(now: Date = .now) -> Bool {
        now < until
    }

    mutating func limited(now: Date = .now) {
        step = step == 0 ? Self.first : min(Self.longest, step * 2)
        until = now.addingTimeInterval(step)
    }

    mutating func succeeded() {
        step = 0
        until = .distantPast
    }
}

/// The last finished reading, shown at launch until the first refresh answers.
struct BoardCache: Codable {
    static let version = 1
    static let longest: TimeInterval = 7 * 24 * 3_600

    var version: Int = BoardCache.version
    var savedAt: Date
    var snapshots: [ProviderSnapshot]
    var upstreams: [String: [AccountReading]]

    /// Cards to show before anything is read. Each one with windows is marked stale.
    var launchSnapshots: [ProviderSnapshot] {
        snapshots.map { $0.markedStale("等待刷新") }
    }
}

enum BoardCacheStore {
    static func fileURL() -> URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? CredentialPaths.home.appendingPathComponent("Library/Caches")
        return caches.appendingPathComponent("QuotaBoard/last-reading.json")
    }

    static func load(from url: URL = fileURL(), now: Date = .now) -> BoardCache? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return decode(data, now: now)
    }

    static func decode(_ data: Data, now: Date = .now) -> BoardCache? {
        guard
            let cache = try? JSONDecoder().decode(BoardCache.self, from: data),
            cache.version == BoardCache.version,
            now.timeIntervalSince(cache.savedAt) < BoardCache.longest
        else { return nil }
        return cache
    }

    static func encode(_ cache: BoardCache) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(cache)
    }

    static func save(_ cache: BoardCache, to url: URL = fileURL()) throws {
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try encode(cache).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
