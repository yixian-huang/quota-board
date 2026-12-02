import AppKit
import Foundation
import Testing
@testable import QuotaBoard


@Test func gatewayMemoryAndMerging() throws {
    let alice = reading(id: "sub2api-1", used: 40, accountID: "a", freshness: 2, label: "Alice")
    let bob = reading(id: "sub2api-2", used: 10, accountID: "b", freshness: 2, label: "Bob")
    let down = gatewayDown("gw")

    let outage = UpstreamMemory.carry(previous: [alice, bob], fresh: [down])
    #expect(outage.shown.count == 3, "outage keeps accounts \(outage.shown.count)")
    let carried = outage.shown.filter { !$0.isSourceFailure }
    #expect(carried.allSatisfy { $0.snapshot.isStale && $0.freshness == 0 }, "carried accounts are stale")
    #expect(carried.allSatisfy { $0.snapshot.error == "gw 用量读取失败" }, "carried accounts say why")
    #expect(outage.kept.count == 2, "outage remembers carried accounts")

    let clean = UpstreamMemory.carry(previous: [alice, bob], fresh: [alice])
    #expect(clean.shown.count == 1 && clean.kept.map(\.snapshot.id) == ["sub2api-1"], "clean read drops removed account")

    let aliceFailed = AccountReading(
        snapshot: failed("sub2api-1", "Codex", "Codex", plan: "Pro 200", .http(500, "x")),
        accountID: "a",
        userID: nil,
        email: nil,
        freshness: 2,
        label: "Alice",
        source: "gw"
    )
    let oneFailed = UpstreamMemory.carry(previous: [alice, bob], fresh: [aliceFailed, bob])
    #expect(oneFailed.shown.count == 2, "per-account failure is not carried twice")
    #expect(oneFailed.kept.first?.snapshot.windows.isEmpty == false, "per-account failure remembers last windows")

    let partial = UpstreamMemory.carry(previous: [alice, bob], fresh: [alice, down])
    #expect(partial.shown.map(\.snapshot.id) == ["sub2api-1", "upstream-gw", "sub2api-2"], "partial read carries the rest")

    let merged = AccountDeduper.merge(outage.shown)
    #expect(merged.map(\.name) == ["Alice", "Bob", "gw"], "carried names stay \(merged.map(\.name))")
    #expect(merged.first?.isStale == true && merged.first?.error == "gw 用量读取失败", "carried card keeps its reason")
    let live = reading(id: "local", used: 5, accountID: "a", freshness: 3)
    let overlap = AccountDeduper.merge([outage.shown[1], live, bob])
    #expect(overlap.first { $0.billingKey == "acct:a" }?.isStale == false, "live reading beats a carried one")

    let wide = ProviderSnapshot(
        id: "codex-1f",
        name: "Alice",
        shortName: "Alice",
        plan: nil,
        windows: [QuotaWindow(id: "w", label: "每周", usedPercent: 30, resetsAt: nil)],
        note: nil,
        error: nil,
        isStale: false,
        billingKey: "acct:a"
    )
    let narrowed = ProviderSnapshot(
        id: "codex",
        name: "Codex",
        shortName: "Codex",
        plan: nil,
        windows: [],
        note: nil,
        error: "Codex 用量请求失败",
        isStale: false,
        billingKey: "acct:a"
    )
    let kept = mergeSnapshots(previous: [wide], fresh: [narrowed])
    #expect(kept.first?.isStale == true && kept.first?.windows.count == 1, "stale merge follows billing identity")

    #expect(QuotaStore.isCodexBatch(narrowed) && QuotaStore.isCodexBatch(down.snapshot), "codex batch ids")
    #expect(!QuotaStore.isCodexBatch(boardCard("claude", plan: nil, used: 1)), "claude is not codex batch")
}

@Test func scheduleBackoffAndCache() throws {
    let now = try #require(JSONValue.date("2026-10-29T00:00:00Z"))
    let alice = reading(id: "sub2api-1", used: 40, accountID: "a", freshness: 2, label: "Alice")
    #expect(RefreshPlan.delay([], now: now) == 300, "idle delay")
    let soon = boardCard("codex", plan: nil, used: 50, resetsAt: now.addingTimeInterval(60))
    #expect(RefreshPlan.delay([soon], now: now) == 70, "delay after reset \(RefreshPlan.delay([soon], now: now))")
    let imminent = boardCard("codex", plan: nil, used: 50, resetsAt: now.addingTimeInterval(3))
    #expect(RefreshPlan.delay([imminent], now: now) == 30, "shortest delay")
    let gone = boardCard("codex", plan: nil, used: 50, resetsAt: now.addingTimeInterval(-60))
    #expect(RefreshPlan.delay([gone], now: now) == 300, "past reset ignored")
    let far = boardCard("codex", plan: nil, used: 50, resetsAt: now.addingTimeInterval(7_200))
    #expect(RefreshPlan.delay([far, soon], now: now) == 70, "soonest reset wins")

    var backoff = RefreshBackoff()
    #expect(!backoff.blocks(now: now), "backoff starts open")
    backoff.limited(now: now)
    #expect(backoff.blocks(now: now.addingTimeInterval(299)) && !backoff.blocks(now: now.addingTimeInterval(300)), "first backoff")
    backoff.limited(now: now)
    #expect(backoff.step == 600, "backoff doubles")
    for _ in 0..<6 { backoff.limited(now: now) }
    #expect(backoff.step == 3_600, "backoff caps at an hour")
    backoff.succeeded()
    #expect(!backoff.blocks(now: now) && backoff.step == 0, "success clears backoff")

    let failure = failed("grok", "Grok", "Grok", plan: nil, .notSignedIn("Grok"))
    let cache = BoardCache(savedAt: now, snapshots: [far, failure], upstreams: ["k": [alice]])
    if let data = try? BoardCacheStore.encode(cache),
       let back = BoardCacheStore.decode(data, now: now.addingTimeInterval(60)) {
        #expect(back.snapshots == cache.snapshots, "cache round trip")
        #expect(back.upstreams["k"]?.first?.accountID == "a", "cache keeps gateway memory")
        #expect(back.launchSnapshots[0].isStale && back.launchSnapshots[0].error == "等待刷新", "cache shows stale at launch")
        #expect(back.launchSnapshots[1] == failure, "cached failure stays a failure")
        #expect(BoardCacheStore.decode(data, now: now.addingTimeInterval(8 * 86_400)) == nil, "old cache ignored")
    } else {
        Issue.record("cache encodes")
    }
    var future = cache
    future.version = BoardCache.version + 1
    if let data = try? BoardCacheStore.encode(future) {
        #expect(BoardCacheStore.decode(data, now: now) == nil, "other cache version ignored")
    }
}
