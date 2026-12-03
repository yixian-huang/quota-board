import AppKit

/// A smoke test for a built binary or app: icons load from the resource bundle,
/// a reading still parses, and the cache encodes. The full suite runs with `swift test`.
enum SelfTest {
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

        if failures.isEmpty {
            print("self-test ok")
            return 0
        }
        for failure in failures {
            print("FAIL \(failure)")
        }
        return 1
    }
}
