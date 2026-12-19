import AppKit
import Foundation
import Testing
@testable import QuotaBoard


@Test func weeklyReminderFiresOnceInsideTwoDays() {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let soon = now.addingTimeInterval(WeeklyReminder.lead)
    let later = now.addingTimeInterval(WeeklyReminder.lead + 3_600)
    let hour = now.addingTimeInterval(3_600)
    let past = now.addingTimeInterval(-60)
    let claude = notice("claude", "Claude", "每周", used: 65, resetsAt: soon)
    let waiting = notice("codex", "Codex", "每周", used: 10, resetsAt: later)
    let fiveHour = notice("cursor", "Cursor", "5 小时", used: 90, resetsAt: hour)
    let done = notice("grok", "Grok", "每周", used: 40, resetsAt: past)
    let opus = notice("claude-opus", "Claude", "Opus 每周", used: 80, resetsAt: hour)

    let due = WeeklyReminder.due([claude, waiting, fiveHour, done, opus], now: now)
    #expect(due.map(\.key) == [opusKey(hour), claudeKey(soon)], "only weekly windows inside two days \(due)")

    let first = WeeklyReminder.plan(due: due, seen: [])
    #expect(first.send.map(\.label) == ["Opus 每周", "每周"], "both due windows are sent once")

    let again = WeeklyReminder.plan(due: due, seen: first.seen)
    #expect(again.send.isEmpty, "the same reset is not repeated")

    let fresh = WeeklyReminder.due([notice("codex", "Codex", "每周", used: 20, resetsAt: hour)], now: now)
    let next = WeeklyReminder.plan(due: due + fresh, seen: again.seen)
    #expect(next.send.map(\.account) == ["Codex"], "a newly due window is sent")

    let one = WeeklyReminder.message(due.filter { $0.account == "Claude" && $0.label == "每周" }, now: now)
    #expect(one.title == "Claude · 每周", "title \(one.title)")
    #expect(one.body == "剩余 35%，2 天后重置", "body \(one.body)")
}

private func notice(_ id: String, _ name: String, _ label: String, used: Double, resetsAt: Date) -> ProviderSnapshot {
    ProviderSnapshot(
        id: id,
        name: name,
        shortName: name,
        plan: nil,
        windows: [QuotaWindow(id: "\(id)-w", label: label, usedPercent: used, resetsAt: resetsAt)],
        note: nil,
        error: nil,
        isStale: false
    )
}

private func opusKey(_ date: Date) -> String {
    "claude-opus|claude-opus-w|\(Int(date.timeIntervalSince1970))"
}

private func claudeKey(_ date: Date) -> String {
    "claude|claude-w|\(Int(date.timeIntervalSince1970))"
}

@Test func clientSitsUnderTheIconOrInTheMiddle() {
    let visible = NSRect(x: 0, y: 0, width: 1440, height: 800)
    let size = NSSize(width: 360, height: 480)
    let centered = ClientPlacement.frame(size: size, anchor: nil, visible: visible)
    #expect(centered.midX == 720 && centered.midY == 400, "centered \(centered)")

    let icon = NSRect(x: 1000, y: 800, width: 64, height: 24)
    let under = ClientPlacement.frame(size: size, anchor: icon, visible: visible)
    #expect(under.maxY == icon.minY - ClientPlacement.gap, "under the icon \(under)")
    #expect(abs(under.midX - icon.midX) < 0.5, "aligned \(under)")

    let edge = NSRect(x: 1400, y: 800, width: 40, height: 24)
    let shifted = ClientPlacement.frame(size: size, anchor: edge, visible: visible)
    #expect(shifted.maxX == visible.maxX, "kept on screen \(shifted)")
    #expect(shifted.maxY == edge.minY - ClientPlacement.gap, "still under the icon \(shifted)")

    let parked = ClientPlacement.frame(size: size, around: NSPoint(x: 400, y: 500), visible: visible)
    #expect(parked.midX == 400 && parked.midY == 500, "kept a dragged center \(parked)")
    let low = ClientPlacement.frame(size: size, around: NSPoint(x: 400, y: 40), visible: visible)
    #expect(low.minY == visible.minY, "stays on screen \(low)")
}

@Test func menuTitleMarksAndMerging() throws {
    let now = Date(timeIntervalSince1970: 1_750_000_000)
    let hour = now.addingTimeInterval(3_600)
    let day = now.addingTimeInterval(86_400)
    let past = now.addingTimeInterval(-3_600)
    let soonest = [
        sample("claude", "Claude", used: 10, resetsAt: day),
        sample("codex", "Codex", used: 4, resetsAt: hour),
        sample("cursor", "Cursor", used: 86, resetsAt: day.addingTimeInterval(3_600)),
        sample("grok", "Grok", used: 71, resetsAt: day),
    ]
    let menu = MenuTitle.text(for: soonest, now: now)
    #expect(menu == "Codex 96%", "soonest menu \(menu)")
    #expect(MenuTitle.item(for: soonest, now: now)?.kind == .codex, "soonest mark")
    let bar = MenuBarTitle.attributed(soonest, now: now).string
    #expect(bar.contains("96%") && !bar.contains("90%"), "menu bar \(bar)")

    let undated = MenuTitle.text(for: [
        sample("claude", "Claude", used: 10),
        sample("codex", "Codex", used: 4),
        sample("cursor", "Cursor", used: 86),
        sample("grok", "Grok", used: 71),
    ], now: now)
    #expect(undated == "Cursor 14%", "undated menu \(undated)")

    let split = ProviderSnapshot(
        id: "codex", name: "Codex", shortName: "Codex", plan: nil,
        windows: [
            QuotaWindow(id: "5h", label: "5 小时", usedPercent: 80, resetsAt: hour),
            QuotaWindow(id: "week", label: "每周", usedPercent: 4, resetsAt: day),
        ],
        note: nil, error: nil, isStale: false
    )
    let splitMenu = MenuTitle.text(for: [split], now: now)
    #expect(splitMenu == "Codex 20%", "soonest window \(splitMenu)")

    let onlyPast = MenuTitle.text(for: [
        sample("claude", "Claude", used: 10, resetsAt: past),
        sample("cursor", "Cursor", used: 86, resetsAt: past),
    ], now: now)
    #expect(onlyPast == "Cursor 14%", "past falls back \(onlyPast)")

    let futureWins = MenuTitle.text(for: [
        sample("cursor", "Cursor", used: 86, resetsAt: past),
        sample("grok", "Grok", used: 71, resetsAt: hour),
    ], now: now)
    #expect(futureWins == "Grok 29%", "future beats past \(futureWins)")

    let tied = MenuTitle.text(for: [
        sample("claude", "Claude", used: 40, resetsAt: hour),
        sample("codex", "Codex", used: 10, resetsAt: hour),
    ], now: now)
    #expect(tied == "Claude 60%", "tied reset \(tied)")

    #expect(MenuTitle.text(for: [], now: now) == "读取中", "empty menu")
    #expect(MenuTitle.text(for: [ProviderSnapshot(
        id: "x", name: "X", shortName: "X", plan: nil, windows: [],
        note: nil, error: "失败", isStale: false
    )], now: now) == "额度不可用", "error menu")

    let renamedCodex = sample("codex-a", "claude-work", used: 4)
    #expect(Mark.kind(for: renamedCodex) == .codex, "rename keeps codex \(String(describing: Mark.kind(for: renamedCodex)))")
    #expect(Mark.kind(for: sample("claude", "Codex", used: 1)) == .claude, "id wins over name")
    #expect(Mark.icon(.board, side: 16).size == NSSize(width: 16, height: 16), "board icon")
    for name in ["claude", "codex", "cursor", "cursor-dark", "grok", "antigravity"] {
        #expect(ResourceBundle.shared?.url(forResource: name, withExtension: "png") != nil, "icon \(name)")
    }
    for kind in [Mark.Kind.claude, .codex, .cursor, .grok, .antigravity] {
        let icon = Mark.icon(kind, side: 16)
        #expect(icon.size == NSSize(width: 16, height: 16), "icon size \(kind)")
        #expect((icon.tiffRepresentation?.count ?? 0) > 1000, "icon pixels \(kind)")
    }
    let darkCursor = Mark.icon(.cursor, side: 16, appearance: NSAppearance(named: .darkAqua))
    let lightCursor = Mark.icon(.cursor, side: 16, appearance: NSAppearance(named: .aqua))
    #expect(darkCursor.tiffRepresentation != lightCursor.tiffRepresentation, "cursor appearance")

    let healthy = MenuTitle.text(for: [sample("codex", "Codex", used: 4)], now: now)
    #expect(healthy == "Codex 96%", "healthy menu \(healthy)")

    let merged = mergeSnapshots(
        previous: [sample("cursor", "Cursor", used: 80)],
        fresh: [ProviderSnapshot(
            id: "cursor", name: "Cursor", shortName: "Cursor",
            plan: nil, windows: [], note: nil,
            error: "Cursor 用量请求失败（HTTP 500）", isStale: false
        )]
    )
    #expect(merged[0].windows.count == 1 && merged[0].isStale, "stale merge")
    let keptBill = mergeSnapshots(
        previous: [sample("claude", "Claude", used: 10).replacing(
            billing: BillingAnchor(at: JSONValue.date("2026-09-16T00:00:00Z")!, renews: nil, manual: false)
        )],
        fresh: [ProviderSnapshot(
            id: "claude", name: "Claude", shortName: "Claude",
            plan: nil, windows: [], note: nil, error: "Claude 用量请求失败", isStale: false
        )]
    )
    #expect(keptBill[0].isStale && keptBill[0].billing != nil, "stale keeps billing")

    let local = reading(
        id: "local",
        used: 4,
        accountID: "acct-a",
        userID: "user-a",
        email: "same@example.com",
        freshness: 3,
        note: "点数 62,500"
    )
    let sub2 = reading(
        id: "sub2",
        used: 80,
        accountID: "acct-a",
        freshness: 2,
        label: "work"
    )
    let other = reading(
        id: "other",
        used: 50,
        accountID: "acct-b",
        freshness: 2,
        label: "personal@example.com"
    )
    let remote = reading(id: "new", used: 90, userID: "user-a", freshness: 3, label: "Codex")
    let deduped = AccountDeduper.merge([local, sub2, other, remote, unsigned()])
    #expect(deduped.count == 2, "deduped count \(deduped.count)")
    #expect(Set(deduped.map(\.name)) == ["work", "Codex"], "deduped names \(deduped.map(\.name))")
    let primary = deduped.first { $0.note?.contains("62,500") == true }
    #expect(primary?.name == "work", "named from safe label \(primary?.name ?? "nil")")
    #expect(Int(primary?.tightest?.usedPercent.rounded() ?? 0) == 4, "kept local percent")
    #expect(deduped.allSatisfy { !$0.dumpLine.contains("example.com") && !$0.dumpLine.contains("acct-") }, "redacted dump")
}

@Test func billingSortingAndStores() throws {
    let now = Date(timeIntervalSince1970: 1_750_000_000)
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    let october = JSONValue.date("2026-10-04T12:00:00Z")!
    let september = BillingCalendar.date(year: 2026, month: 9, day: 16, calendar: calendar)!
    let rolled = BillingCalendar.next(anchor: september, renews: nil, now: october, calendar: calendar)
    #expect(calendar.component(.month, from: rolled) == 10 && calendar.component(.day, from: rolled) == 16, "roll to next month")
    let future = JSONValue.date("2026-11-03T00:00:00Z")!
    let kept = BillingCalendar.next(anchor: future, renews: nil, now: october, calendar: calendar)
    #expect(kept == future, "future anchor stays")
    let january = BillingCalendar.date(year: 2026, month: 1, day: 31, calendar: calendar)!
    let march = JSONValue.date("2026-03-02T00:00:00Z")!
    let clamped = BillingCalendar.next(anchor: january, renews: nil, now: march, calendar: calendar)
    #expect(calendar.component(.month, from: clamped) == 3 && calendar.component(.day, from: clamped) == 31, "clamp short month \(clamped)")
    let lapsed = BillingAnchor(at: september, renews: false, manual: false)
    #expect(BillingCalendar.next(anchor: lapsed.at, renews: false, now: october, calendar: calendar) == september, "lapsed does not roll")
    #expect(Format.billing(lapsed, now: october, calendar: calendar) == "账单已过", "lapsed label")
    let monthly = BillingAnchor(at: september, renews: nil, manual: false)
    #expect(Format.billing(monthly, now: october, calendar: calendar) == "账单 10月16日", "monthly label")
    let soon = BillingAnchor(at: BillingCalendar.date(year: 2026, month: 10, day: 8, calendar: calendar)!, renews: true, manual: false)
    #expect(Format.billing(soon, now: october, calendar: calendar) == "4天后续费", "renew label")
    let nextYear = BillingAnchor(at: BillingCalendar.date(year: 2027, month: 1, day: 16, calendar: calendar)!, renews: nil, manual: false)
    #expect(Format.billing(nextYear, now: october, calendar: calendar) == "账单 2027年1月16日", "next year label")

    let payload = #"{"https://api.openai.com/auth":{"chatgpt_subscription_active_until":"2026-11-03T00:00:00Z"}}"#
    let body = Data(payload.utf8).base64EncodedString()
        .replacingOccurrences(of: "+", with: "-")
        .replacingOccurrences(of: "/", with: "_")
        .replacingOccurrences(of: "=", with: "")
    let token = OpenAISubscription.anchor(in: "e30.\(body).sig")
    #expect(token?.at == future, "id token billing")

    let localDated = reading(
        id: "local",
        used: 4,
        accountID: "acct-a",
        freshness: 3,
        billing: BillingAnchor(at: future, renews: nil, manual: false)
    )
    let remoteDated = reading(
        id: "sub2",
        used: 80,
        accountID: "acct-a",
        freshness: 2,
        billing: BillingAnchor(at: september, renews: nil, manual: false)
    )
    let picked = AccountDeduper.merge([localDated, remoteDated])
    #expect(picked.count == 1 && picked[0].billing?.at == future, "fresher billing wins")
    #expect(picked[0].billingIdentity == "acct:acct-a", "billing key \(picked[0].billingIdentity)")
    let onlyRemote = AccountDeduper.merge([
        reading(id: "local", used: 4, accountID: "acct-a", freshness: 3),
        remoteDated,
    ])
    #expect(onlyRemote[0].billing?.at == september, "keeps the only billing date")

    let manualDay = BillingCalendar.date(year: 2026, month: 10, day: 20, calendar: calendar)!
    let overridden = BillingOverrides.apply(
        [sample("claude", "Claude", used: 10).replacing(billing: monthly)],
        manual: ["claude": manualDay]
    )
    #expect(overridden[0].billing?.manual == true && overridden[0].billing?.at == manualDay, "manual replaces auto")
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("quota-board-billing-\(UUID().uuidString).json")
    do {
        try BillingStore.save(["claude": manualDay], to: file, calendar: calendar)
        let loaded = BillingStore.load(from: file, calendar: calendar)
        #expect(loaded["claude"] == manualDay, "billing file roundtrip")
    } catch {
        Issue.record("billing file threw \(error)")
    }
    try? FileManager.default.removeItem(at: file)

    let namedAccount = sample("codex-a", "work", used: 4).replacing(billing: nil, billingKey: "acct:acct-a")
    let droppedAccount = sample("codex-b", "Codex 2", used: 80).replacing(billing: nil, billingKey: "acct:acct-b")
    let directory = AccountDirectory(names: ["acct:acct-a": "公司号"], hidden: ["acct:acct-b"])
    let listed = directory.apply([namedAccount, droppedAccount])
    #expect(listed.visible.map(\.name) == ["公司号"] && listed.visible[0].nameIsManual, "renamed account")
    #expect(listed.visible[0].shortName == "公司号", "menu uses the saved name")
    #expect(listed.hidden.map(\.billingIdentity) == ["acct:acct-b"], "hidden account")
    #expect(MenuTitle.text(for: listed.visible, now: now) == "公司号 96%", "hidden leaves the menu \(MenuTitle.text(for: listed.visible, now: now))")
    let accountsFile = FileManager.default.temporaryDirectory.appendingPathComponent("quota-board-accounts-\(UUID().uuidString).json")
    do {
        try AccountStore.save(directory, to: accountsFile)
        let loaded = AccountStore.load(from: accountsFile)
        #expect(loaded == directory, "account file roundtrip")
    } catch {
        Issue.record("account file threw \(error)")
    }
    try? FileManager.default.removeItem(at: accountsFile)
    let parsed = AccountStore.parse(Data("""
    {"names":{"acct:a":"  公司号  ","acct:b":"","acct:c":"123456789012345678901234567890123"},"hidden":["acct:z", 4]}
    """.utf8))
    #expect(parsed.names == ["acct:a": "公司号"], "account names \(parsed.names)")
    #expect(parsed.hidden == ["acct:z"], "account hidden \(parsed.hidden)")
    #expect(parsed.sort == .expiry, "missing sort defaults to expiry")
    #expect(AccountDirectory.normalize("   ") == nil && AccountDirectory.normalize(String(repeating: "名", count: 33)) == nil, "name limits")

    let resetHour = october.addingTimeInterval(3_600)
    let resetDay = october.addingTimeInterval(86_400)
    let resetPast = october.addingTimeInterval(-3_600)
    let near = sample("near", "near", used: 10, resetsAt: resetHour)
    let far = sample("far", "far", used: 20, resetsAt: resetDay)
    let tiedAlpha = sample("alpha", "alpha", used: 1, resetsAt: resetHour)
    let tiedBeta = sample("beta", "beta", used: 2, resetsAt: resetHour)
    let staleCard = sample("stale", "zeta", used: 30, resetsAt: resetPast)
    let blank = sample("blank", "mid", used: 40)
    let exact = sample("exact", "exact", used: 5, resetsAt: october)
    let multi = ProviderSnapshot(
        id: "multi",
        name: "multi",
        shortName: "multi",
        plan: nil,
        windows: [
            QuotaWindow(id: "week", label: "每周", usedPercent: 4, resetsAt: resetDay.addingTimeInterval(86_400)),
            QuotaWindow(id: "5h", label: "5 小时", usedPercent: 80, resetsAt: resetHour.addingTimeInterval(-1_800)),
        ],
        note: nil,
        error: nil,
        isStale: false
    )
    let expiryOrder = BoardOrder.arrange(
        [far, blank, staleCard, near, tiedAlpha, tiedBeta, exact, multi],
        sort: .expiry,
        now: october
    )
    #expect(
        expiryOrder.map(\.id) == ["multi", "alpha", "beta", "near", "far", "exact", "blank", "stale"],
        "expiry order \(expiryOrder.map(\.id))"
    )
    let nameOrder = BoardOrder.arrange([far, near, blank], sort: .name, now: october)
    #expect(nameOrder.map(\.id) == ["far", "blank", "near"], "name order \(nameOrder.map(\.id))")
    let byName = AccountDirectory(sort: .name).apply([far, near], now: october)
    #expect(byName.visible.map(\.id) == ["far", "near"], "directory name sort")
    #expect(AccountDirectory().apply([far, near], now: october).visible.map(\.id) == ["near", "far"], "directory expiry sort")
    let namedSort = AccountStore.parse(Data(#"{"sort":"name"}"#.utf8))
    #expect(namedSort.sort == .name, "saved name sort")
    let unknownSort = AccountStore.parse(Data(#"{"sort":"plan"}"#.utf8))
    #expect(unknownSort.sort == .expiry, "unknown sort falls back")

    let unsetFace = Format.billingFace(nil, now: october, calendar: calendar)
    #expect(unsetFace.text == "未设置" && unsetFace.emphasized == false, "unset billing face")
    let distantFace = Format.billingFace(monthly, now: october, calendar: calendar)
    #expect(distantFace.text == "10月16日" && distantFace.emphasized == false, "distant billing face \(distantFace)")
    let closeFace = Format.billingFace(soon, now: october, calendar: calendar)
    #expect(closeFace.text == "10月8日" && closeFace.emphasized, "close billing face \(closeFace)")
    let todayFace = Format.billingFace(BillingAnchor(at: october, renews: nil, manual: false), now: october, calendar: calendar)
    #expect(todayFace.text == "10月4日" && todayFace.emphasized, "today billing face \(todayFace)")
    let lapsedFace = Format.billingFace(lapsed, now: october, calendar: calendar)
    #expect(lapsedFace.text == "9月16日" && lapsedFace.emphasized, "lapsed billing face \(lapsedFace)")
    let yearFace = Format.billingFace(nextYear, now: october, calendar: calendar)
    #expect(yearFace.text == "2027年1月16日" && yearFace.emphasized == false, "year billing face \(yearFace)")
}

@Test func metersFormattingAndTimeline() throws {
    let now = try #require(JSONValue.date("2026-10-29T00:00:00Z"))
    #expect(MeterMath.litCount(100) == 20, "full remaining lights every segment")
    #expect(MeterMath.litCount(0) == 0, "empty remaining stays dark")
    #expect(MeterMath.litCount(0.1) == 1, "a sliver still lights one segment")
    #expect(MeterMath.litCount(67) == 14, "67% remaining rounds up to 14")
    #expect(MeterMath.litCount(95) == 19, "95% remaining is 19 segments")
    #expect(MeterMath.litCount(-4) == 0 && MeterMath.litCount(140) == 20, "lit count clamps")

    #expect(BoardFormat.briefReset(now.addingTimeInterval(21 * 86_400), now: now) == "21天", "brief days")
    #expect(BoardFormat.briefReset(now.addingTimeInterval(3 * 86_400 + 5 * 3_600), now: now) == "3天5时", "brief day hour")
    #expect(BoardFormat.briefReset(now.addingTimeInterval(3 * 3_600 + 20 * 60), now: now) == "3时20分", "brief hour minute")
    #expect(BoardFormat.briefReset(now.addingTimeInterval(48 * 60), now: now) == "48分", "brief minutes")
    #expect(BoardFormat.briefReset(now.addingTimeInterval(10 * 86_400), now: now) == "10天", "brief ten days")
    #expect(BoardFormat.briefReset(now.addingTimeInterval(9 * 86_400), now: now) == "9天0时", "brief nine days")
    #expect(BoardFormat.briefReset(now.addingTimeInterval(-60), now: now) == "已重置", "brief past")
    #expect(BoardFormat.money(13.4, currency: "USD") == "$13", "usd dollars")
    #expect(BoardFormat.money(1_340, currency: "CNY") == "¥1,340", "cny grouping")

    let priced = boardCard("claude", plan: "Pro", used: 33)
    let worth = WorthMath.worth(priced, price: MonthlyPrice(amount: 20, currency: "USD"))
    #expect(worth?.left == 13.4 && worth?.total == 20 && worth?.currency == "USD", "worth \(String(describing: worth))")
    #expect(WorthMath.worth(priced, price: nil) == nil, "missing price has no worth")
    let empty = ProviderSnapshot(
        id: "codex", name: "Codex", shortName: "Codex", plan: "Pro",
        windows: [], note: nil, error: "未登录", isStale: false
    )
    #expect(WorthMath.worth(empty, price: MonthlyPrice(amount: 20, currency: "USD")) == nil, "failed card has no worth")

    let other = boardCard("cursor", plan: "Ultra", used: 50)
    let foreign = boardCard("grok", plan: "Super", used: 0)
    let bus = WorthMath.bus([priced, other, foreign, empty]) { snapshot in
        switch snapshot.id {
        case "claude": MonthlyPrice(amount: 20, currency: "USD")
        case "cursor": MonthlyPrice(amount: 200, currency: "USD")
        case "grok": MonthlyPrice(amount: 30, currency: "CNY")
        default: nil
        }
    }
    #expect(bus?.left == 113.4 && bus?.total == 220 && bus?.excluded == 2 && bus?.currency == "USD", "bus \(String(describing: bus))")
    #expect(bus?.usedPercent == 100 - (113.4 / 220) * 100, "bus tone follows used share")

    let shared = now.addingTimeInterval(3_600)
    let later = now.addingTimeInterval(7_200)
    let spans = ResetLayout.spans([
        QuotaWindow(id: "a", label: "5 小时", usedPercent: 10, resetsAt: shared),
        QuotaWindow(id: "b", label: "每周", usedPercent: 20, resetsAt: shared),
        QuotaWindow(id: "c", label: "额外", usedPercent: 30, resetsAt: later),
        QuotaWindow(id: "d", label: "无", usedPercent: 40, resetsAt: nil),
    ]) { _ in "soon" }
    #expect(spans.map(\.rows) == [2, 1, 1] && spans.map(\.text) == ["soon", "soon", ""], "reset spans \(spans)")

    #expect(TimelineMath.position(minutes: 0) == 0, "timeline starts at now")
    #expect(TimelineMath.position(minutes: TimelineMath.horizonMinutes) == 100, "timeline ends at 30 days")
    #expect(TimelineMath.position(minutes: -5) == 0 && TimelineMath.position(minutes: TimelineMath.horizonMinutes + 10) == 100, "timeline clamps")
    let hour = log1p(1) / log1p(TimelineMath.horizonMinutes / 60) * 100
    #expect(abs(TimelineMath.position(minutes: 60) - hour) < 0.000_001, "timeline log hour")
    let dots = TimelineMath.dots([
        QuotaWindow(id: "ok", label: "每周", usedPercent: 10, resetsAt: shared),
        QuotaWindow(id: "hot", label: "5 小时", usedPercent: 95, resetsAt: shared),
        QuotaWindow(id: "past", label: "旧", usedPercent: 99, resetsAt: now.addingTimeInterval(-60)),
    ], now: now)
    #expect(dots.count == 1 && dots[0].tone == .hot, "merged reset keeps the hotter tone")
    #expect(TimelineMath.hasFutureReset([priced], now: now) == false, "no reset hides the timeline")
    #expect(TimelineMath.hasFutureReset([boardCard("claude", plan: nil, used: 1, resetsAt: later)], now: now), "future reset shows the timeline")

    #expect(PlanSlug.make("Pro 200") == "pro-200", "plan slug spaces")
    #expect(PlanSlug.make("Pro+") == "pro-plus", "plan slug plus")
    #expect(PlanSlug.make("  Ultra  ") == "ultra", "plan slug trim")
    #expect(PlanSlug.make(nil) == nil && PlanSlug.make("   ") == nil, "blank plan slug")
}

@Test func remainingValue() throws {
    let fees = FeeTable.parse(Data("""
    {"plans":{"pro":20,"pro-200":{"amount":200,"currency":"USD"},"bad":-1},"accounts":{"codex-work":{"amount":15,"currency":"CNY"}}}
    """.utf8))
    let codex = ProviderSnapshot(
        id: "codex-local", name: "Codex", shortName: "Codex", plan: "Pro 200",
        windows: [QuotaWindow(id: "week", label: "每周", usedPercent: 4, resetsAt: nil)],
        note: nil, error: nil, isStale: false, billingKey: "codex-work"
    )
    #expect(fees.price(for: codex)?.amount == 15 && fees.price(for: codex)?.currency == "CNY", "account fee overrides the plan")
    #expect(fees.price(for: boardCard("claude", plan: "Pro", used: 1))?.amount == 20, "plan fee")
    #expect(fees.plans["bad"] == nil, "negative fee is dropped")
    #expect(FeeTable.parse(Data("[]".utf8)).plans.isEmpty, "bad fee file is empty")
    let catalog = FeeTable()
    #expect(catalog.price(for: boardCard("claude", plan: "Pro", used: 1))?.amount == 20, "claude pro list price")
    #expect(catalog.price(for: boardCard("claude", plan: "Max 5x", used: 1))?.amount == 100, "claude max 5x")
    #expect(catalog.price(for: boardCard("claude", plan: "Max 20x", used: 1))?.amount == 200, "claude max 20x")
    #expect(catalog.price(for: boardCard("claude", plan: "Max", used: 1)) == nil, "plain max has two prices")
    #expect(catalog.price(for: boardCard("codex", plan: "Plus", used: 1))?.amount == 20, "codex plus")
    #expect(catalog.price(for: boardCard("codex", plan: "Pro 100", used: 1))?.amount == 100, "codex pro 100")
    #expect(catalog.price(for: boardCard("codex", plan: "Pro 200", used: 1))?.amount == 200, "codex pro 200")
    #expect(catalog.price(for: boardCard("codex", plan: "Pro 500", used: 1))?.amount == 500, "codex pro 500")
    #expect(catalog.price(for: boardCard("codex", plan: "Go", used: 1))?.amount == 8, "codex go")
    #expect(catalog.price(for: boardCard("cursor", plan: "Plus", used: 1))?.amount == 8, "cursor plus")
    #expect(catalog.price(for: boardCard("cursor", plan: "Pro", used: 1))?.amount == 20, "cursor legacy pro")
    #expect(catalog.price(for: boardCard("cursor", plan: "Pro+", used: 1))?.amount == 60, "cursor legacy pro plus")
    #expect(catalog.price(for: boardCard("cursor", plan: "Ultra", used: 1))?.amount == 200, "cursor ultra")
    #expect(catalog.price(for: boardCard("grok", plan: "Premium", used: 1))?.amount == 30, "grok premium")
    #expect(catalog.price(for: boardCard("grok", plan: "SuperGrok", used: 1))?.amount == 30, "supergrok")
    #expect(catalog.price(for: boardCard("antigravity", plan: "Pro", used: 1))?.amount == 20, "antigravity pro")
    #expect(catalog.price(for: boardCard("antigravity", plan: "Plus", used: 1))?.amount == 5, "antigravity plus")
    #expect(catalog.price(for: boardCard("antigravity", plan: "Ultra 5x", used: 1))?.amount == 100, "antigravity ultra 5x")
    #expect(catalog.price(for: boardCard("antigravity", plan: "Ultra 20x", used: 1))?.amount == 200, "antigravity ultra 20x")
    #expect(catalog.price(for: boardCard("antigravity", plan: "Ultra", used: 1)) == nil, "plain ultra has two prices")
    let plusOverride = FeeTable.parse(Data(#"{"plans":{"plus":1}}"#.utf8))
    #expect(plusOverride.price(for: boardCard("cursor", plan: "Plus", used: 1))?.amount == 1, "file overrides the list price")
}

@Test func resetFeed() throws {
    let now = try #require(JSONValue.date("2026-10-29T00:00:00Z"))
    let config = ResetFeedConfig(baseURL: URL(string: "https://feed.example/root/"))
    let endpoint = config.endpoint(providers: "claude,codex")
    #expect(endpoint?.path == "/root/v1/resets", "feed path \(endpoint?.path ?? "nil")")
    #expect(endpoint?.query?.contains("providers=") == true, "feed query")
    #expect(ResetFeedConfig(baseURL: nil).endpoint(providers: "claude") == nil, "unconfigured feed")

    let parsed = try ResetFeedParser.parse(Data("""
        {
          "schema": "quota-board.reset-feed/v1",
          "items": [
            {
              "id": "five",
              "provider": "claude",
              "status": "announced",
              "scheduledAt": "2026-11-02T00:00:00Z",
              "scope": {"plans": null, "windows": ["5h"]},
              "summary": "5 小时窗口重置",
              "source": {"platform": "x", "author": {"name": "Ada", "handle": "ada"}, "url": "https://x.com/ada/status/1", "postedAt": "2026-10-28T00:00:00Z"}
            },
            {
              "id": "old",
              "provider": "codex",
              "status": "confirmed",
              "scheduledAt": "2026-11-03T00:00:00Z",
              "summary": "旧预告",
              "source": {"platform": "x", "author": {"name": "Bea"}, "url": "https://x.com/bea/status/1", "postedAt": "2026-10-20T00:00:00Z"}
            },
            {
              "id": "fresh",
              "provider": "codex",
              "status": "confirmed",
              "scheduledAt": "2026-11-04T00:00:00Z",
              "scope": {"plans": ["pro-200"]},
              "summary": "新预告",
              "supersedes": "old",
              "source": {"platform": "x", "author": {"name": "Bea"}, "url": "https://x.com/bea/status/2", "postedAt": "2026-10-27T00:00:00Z"}
            },
            {
              "id": "done",
              "provider": "cursor",
              "status": "done",
              "effectiveAt": "2026-10-20T00:00:00Z",
              "summary": "已经重置",
              "source": {"platform": "x", "author": {"name": "Cy"}, "url": "https://x.com/cy/status/1", "postedAt": "2026-10-20T00:00:00Z"}
            },
            {
              "id": "ancient",
              "provider": "grok",
              "status": "done",
              "effectiveAt": "2026-09-01T00:00:00Z",
              "summary": "太旧",
              "source": {"platform": "x", "author": {"name": "Dee"}, "url": "https://x.com/dee/status/1", "postedAt": "2026-09-01T00:00:00Z"}
            },
            {
              "id": "plain",
              "provider": "nope",
              "status": "announced",
              "summary": "未知来源",
              "source": {"platform": "x", "author": {"name": "Eve"}, "url": "http://example.com/a", "postedAt": "2026-10-28T00:00:00Z"}
            }
          ]
        }
        """.utf8))
    #expect(parsed.items.map(\.id) == ["five", "old", "fresh", "done", "ancient"], "feed kept \(parsed.items.map(\.id))")
    #expect(parsed.items[0].plans == nil && parsed.items[2].plans == ["pro-200"], "null plans match every account")
    #expect((try? ResetFeedParser.parse(Data(#"{"schema":"nope","items":[]}"#.utf8))) == nil, "unknown feed schema")

    let split = FeedLogic.split(parsed.items, now: now)
    #expect(split.upcoming.map(\.id) == ["five", "fresh"], "upcoming \(split.upcoming.map(\.id))")
    #expect(split.past.map(\.id) == ["done"], "past \(split.past.map(\.id))")
    let claude = boardCard("claude", plan: nil, used: 10)
    let pro = boardCard("codex", plan: "Pro 200", used: 10)
    let bare = boardCard("codex-other", plan: nil, used: 10)
    #expect(FeedLogic.affected(parsed.items[0], snapshots: [claude, pro]).map(\.id) == ["claude"], "open notice hits claude")
    #expect(FeedLogic.affected(parsed.items[2], snapshots: [pro, bare]).map(\.id) == ["codex"], "plan notice skips an account without a plan")
    #expect(FeedLogic.upcomingCount(parsed.items, snapshots: [claude, pro], now: now) == 2, "badge counts notices that hit a visible account")
    #expect(FeedLogic.upcomingCount(parsed.items, snapshots: [bare], now: now) == 0, "hidden or unmatched accounts do not badge")
}

@Test func upstreamEndpointKeepsPlainHTTPLocalOnly() {
    #expect(UpstreamHTTP.endpoint("https://gateway.example", "/v1/usage")?.absoluteString == "https://gateway.example/v1/usage")
    #expect(UpstreamHTTP.endpoint("http://localhost:8080/", "/v1/usage")?.absoluteString == "http://localhost:8080/v1/usage")
    #expect(UpstreamHTTP.endpoint("http://127.0.0.1:8080", "/v1/usage")?.absoluteString == "http://127.0.0.1:8080/v1/usage")
    #expect(UpstreamHTTP.endpoint("http://gateway.example", "/v1/usage") == nil)
    #expect(UpstreamHTTP.endpoint("ftp://gateway.example", "/v1/usage") == nil)
}
