import AppKit

/// A smoke test for a built binary or app: icons load from the resource bundle,
/// a reading still parses, and the cache encodes. The full suite runs with `swift test`.
enum SelfTest {
    @MainActor
    static func run() -> Int {
        var failures: [String] = []
        func check(_ condition: Bool, _ message: String) {
            if !condition { failures.append(message) }
        }

        for name in ["claude", "codex", "cursor", "cursor-dark", "grok", "antigravity"] {
            check(ResourceBundle.shared?.url(forResource: name, withExtension: "png") != nil, "icon \(name)")
        }
        for kind in [Mark.Kind.claude, .codex, .cursor, .grok, .antigravity] {
            check((Mark.icon(kind, side: 16).tiffRepresentation?.count ?? 0) > 1000, "icon pixels \(kind)")
        }

        let claude = try? ClaudeProvider.parse(
            Data(#"{"five_hour":{"utilization":33,"resets_at":"2026-04-11T07:00:00Z"}}"#.utf8),
            plan: "Pro"
        )
        check(claude?.windows.first?.remainingPercent == 67, "claude parse")

        let cache = BoardCache(savedAt: Date(), snapshots: claude.map { [$0] } ?? [], upstreams: [:])
        let decoded = (try? BoardCacheStore.encode(cache)).flatMap { BoardCacheStore.decode($0) }
        check(decoded?.snapshots == cache.snapshots, "cache round trip")

        do {
            try checkSnapshot(check)
        } catch {
            failures.append("local snapshot IPC: \(error)")
        }

        if failures.isEmpty {
            print("self-test ok")
            return 0
        }
        for failure in failures {
            print("FAIL \(failure)")
        }
        return 1
    }

    @MainActor
    private static func checkSnapshot(_ check: (Bool, String) -> Void) throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("qb-" + UUID().uuidString.prefix(10))
        try fm.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: dir) }
        check((try? LocalSnapshotServer.read(directory: dir)) == nil, "offline snapshot")
        let path = dir.appendingPathComponent("QuotaBoard-v1.sock")
        try Data("unrelated".utf8).write(to: path)
        check((try? LocalSnapshotServer(directory: dir)) == nil, "snapshot preserves regular files")
        let untouched = try Data(contentsOf: path)
        check(untouched == Data("unrelated".utf8), "snapshot leaves existing file intact")
        try fm.removeItem(at: path)
        let server = try LocalSnapshotServer(directory: dir)
        defer { server.stop() }
        let secret = "private@example.invalid"
        let when = Date(timeIntervalSince1970: 1_800_000_000)
        var card = ProviderSnapshot(
            id: "codex-" + secret, name: secret, shortName: secret, plan: secret,
            windows: [QuotaWindow(id: secret, label: secret, usedPercent: 41, resetsAt: when)],
            note: secret, error: secret, isStale: true, billingKey: "mail:" + secret
        )
        server.publish([card], asOf: when, refreshing: true)
        let first = try LocalSnapshotServer.read(directory: dir)
        let encoded = try first.encoded()
        check(!String(decoding: encoded, as: UTF8.self).contains(secret), "snapshot redaction")
        check(first.asOf == when && first.refreshing && first.cards.count == 1, "snapshot metadata")
        let value = first.cards.first
        check(value?.stale == true && value?.failed == true && value?.provider == "codex", "snapshot status")
        check(value?.windows.first?.remainingPercent == 59 && value?.windows.first?.resetsAt == when, "snapshot window")
        check((try? LocalSnapshotServer(directory: dir)) == nil, "snapshot single owner")
        card = card.renamed("changed", manual: true)
        server.publish([card], asOf: when, refreshing: false)
        let next = try LocalSnapshotServer.read(directory: dir)
        check(!next.refreshing && next.cards.first?.sessionID == value?.sessionID, "snapshot update")
        server.publish(Array(repeating: card, count: 400), asOf: when, refreshing: false)
        let large = try LocalSnapshotServer.read(directory: dir)
        check(large.cards.count == 400, "multi-buffer snapshot")
        server.publish([], asOf: nil, refreshing: true)
        let empty = try LocalSnapshotServer.read(directory: dir)
        check(empty.asOf == nil && empty.cards.isEmpty, "snapshot removed cards")
    }
}
