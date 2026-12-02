import Foundation
@testable import QuotaBoard

func reading(
    id: String,
    used: Double,
    accountID: String? = nil,
    userID: String? = nil,
    email: String? = nil,
    freshness: Int,
    label: String? = nil,
    note: String? = nil,
    billing: BillingAnchor? = nil
) -> AccountReading {
    AccountReading(
        snapshot: ProviderSnapshot(
            id: id,
            name: "Codex",
            shortName: "Codex",
            plan: "Pro 200",
            windows: [QuotaWindow(id: "\(id)-week", label: "每周", usedPercent: used, resetsAt: nil)],
            note: note,
            error: nil,
            isStale: false,
            billing: billing
        ),
        accountID: accountID,
        userID: userID,
        email: email,
        freshness: freshness,
        label: label,
        source: id
    )
}

func unsigned() -> AccountReading {
    AccountReading(
        snapshot: failed("codex", "Codex", "Codex", plan: nil, .notSignedIn("Codex")),
        accountID: nil,
        userID: nil,
        email: nil,
        freshness: 3,
        label: nil,
        source: "local"
    )
}

func gatewayDown(_ name: String) -> AccountReading {
    AccountReading(
        snapshot: failed("upstream-\(name)", name, name, plan: nil, .http(-1, "\(name) 用量读取失败")),
        accountID: nil,
        userID: nil,
        email: nil,
        freshness: 0,
        label: name,
        source: name,
        retain: true
    )
}

func boardCard(_ id: String, plan: String?, used: Double, resetsAt: Date? = nil) -> ProviderSnapshot {
    ProviderSnapshot(
        id: id,
        name: id,
        shortName: id,
        plan: plan,
        windows: [QuotaWindow(id: "\(id)-main", label: "每周", usedPercent: used, resetsAt: resetsAt)],
        note: nil,
        error: nil,
        isStale: false
    )
}

func sample(_ id: String, _ name: String, used: Double, resetsAt: Date? = nil) -> ProviderSnapshot {
    ProviderSnapshot(
        id: id,
        name: name,
        shortName: name,
        plan: nil,
        windows: [QuotaWindow(id: "\(id)-main", label: "每周", usedPercent: used, resetsAt: resetsAt)],
        note: nil,
        error: nil,
        isStale: false
    )
}
