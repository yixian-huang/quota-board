import AppKit
import Foundation
import Testing
@testable import QuotaBoard


@Test func claudeUsage() throws {
    let claude = try ClaudeProvider.parse(
        Data("""
        {
          "five_hour": {"utilization": 33, "resets_at": "2026-04-11T07:00:00Z"},
          "seven_day": {"utilization": 13, "resets_at": "2026-04-17T00:59:59Z"},
          "seven_day_opus": null
        }
        """.utf8),
        plan: "Pro"
    )
    #expect(claude.windows.map(\.label) == ["5 小时", "每周"], "claude labels")
    #expect(claude.tightest?.label == "5 小时", "claude tightest")
    #expect(Int(claude.windows[0].remainingPercent.rounded()) == 67, "claude remaining")
}

@Test func codexUsage() throws {
    let codex = try CodexProvider.parse(Data("""
    {
      "plan_type": "pro",
      "rate_limit": {
        "primary_window": {"used_percent": 4, "limit_window_seconds": 604800, "reset_at": 1791599736},
        "secondary_window": null
      },
      "credits": {"has_credits": true, "balance": "62500"},
      "rate_limit_reset_credits": {"available_count": 2}
    }
    """.utf8))
    #expect(codex.plan == "Pro 200", "codex plan")
    #expect(codex.windows.map(\.label) == ["每周"], "codex window")
    #expect(codex.note == "点数 62,500 · 重置次数 2", "codex note \(codex.note ?? "nil")")
}

@Test func cursorUsage() throws {
    let cursor = try CursorProvider.parse(Data("""
    {
      "membershipType": "ultra",
      "billingCycleEnd": "2026-10-16T14:48:02.000Z",
      "individualUsage": {"plan": {"autoPercentUsed": 19.9, "apiPercentUsed": 86.5, "totalPercentUsed": 22.1}}
    }
    """.utf8), membership: nil)
    #expect(cursor.plan == "Ultra", "cursor plan")
    #expect(cursor.tightest?.label == "API", "cursor tightest")
    #expect(Int(cursor.tightest?.remainingPercent.rounded() ?? 0) == 14, "cursor remaining")
    let cycle = JSONValue.date("2026-10-16T14:48:02.000Z")
    #expect(cursor.billing?.at == cycle && cursor.billing?.manual == false, "cursor billing")
    #expect(cursor.windows.allSatisfy { $0.resetsAt == cycle }, "cursor cycle stays on windows")
}

@Test func grokUsage() throws {
    let grok = try GrokProvider.parse(Data("""
    {
      "config": {
        "currentPeriod": {"type": "USAGE_PERIOD_TYPE_WEEKLY", "end": "2026-10-03T15:41:13.720963+00:00"},
        "creditUsagePercent": 71,
        "onDemandCap": {"val": 0},
        "productUsage": [{"product": "GrokBuild", "usagePercent": 71}, {"product": "GrokTasks"}]
      }
    }
    """.utf8), plan: nil)
    #expect(grok.windows.map(\.label) == ["每周"], "grok window")
    #expect(grok.note == nil, "grok note")
    #expect(grok.billing == nil, "grok weekly is not a bill")
    let grokBill = try GrokProvider.parse(Data("""
    {
      "config": {
        "currentPeriod": {"type": "USAGE_PERIOD_TYPE_WEEKLY", "end": "2026-10-03T15:41:13Z"},
        "creditUsagePercent": 71,
        "billingPeriodEnd": "2026-11-01T00:00:00Z"
      }
    }
    """.utf8), plan: nil)
    #expect(grokBill.windows[0].resetsAt == JSONValue.date("2026-10-03T15:41:13Z"), "grok reset stays weekly")
    #expect(grokBill.billing?.at == JSONValue.date("2026-11-01T00:00:00Z"), "grok billing period")
    let grokZero = try GrokProvider.parse(Data("""
    {"config":{"creditUsagePercent":0,"currentPeriod":{"type":"USAGE_PERIOD_TYPE_WEEKLY"}}}
    """.utf8), plan: nil)
    #expect(grokZero.windows.first?.usedPercent == 0, "grok zero stays zero")
}

@Test func grokWithoutPercentIsRejected() {
    #expect(throws: ParseError.self) {
        try GrokProvider.parse(Data("""
        {"config":{"currentPeriod":{"type":"USAGE_PERIOD_TYPE_WEEKLY"}}}
        """.utf8), plan: nil)
    }
}

@Test func antigravityUsage() throws {
    let agy = try AntigravityProvider.parse(
        Data("""
        {
          "response": {
            "groups": [
              {
                "displayName": "Gemini Models",
                "buckets": [
                  {
                    "bucketId": "gemini-weekly",
                    "window": "weekly",
                    "remainingFraction": 0.8,
                    "resetTime": "2026-12-09T16:03:50Z"
                  },
                  {
                    "bucketId": "gemini-5h",
                    "window": "5h",
                    "remainingFraction": 0.4,
                    "resetTime": "2026-12-02T21:03:50Z"
                  }
                ]
              },
              {
                "displayName": "Claude and GPT models",
                "buckets": [
                  {
                    "bucketId": "3p-weekly",
                    "window": "weekly",
                    "remainingFraction": 1
                  },
                  {
                    "bucketId": "3p-5h",
                    "window": "5h",
                    "remainingFraction": 0.9
                  }
                ]
              }
            ]
          }
        }
        """.utf8),
        plan: "Pro"
    )
    #expect(agy.plan == "Pro", "antigravity plan")
    #expect(
        agy.windows.map(\.label) == ["Gemini 5 小时", "Gemini 每周", "第三方 5 小时", "第三方 每周"],
        "antigravity labels \(agy.windows.map(\.label))"
    )
    #expect(agy.tightest?.label == "Gemini 5 小时", "antigravity tightest")
    #expect(Int(agy.tightest?.remainingPercent.rounded() ?? 0) == 40, "antigravity remaining")
    #expect(agy.windows[0].resetsAt == JSONValue.date("2026-12-02T21:03:50Z"), "antigravity 5h reset")
}

@Test func antigravityNestedRemaining() throws {
    let agy = try AntigravityProvider.parse(
        Data("""
        {
          "groups": [
            {
              "displayName": "Gemini Models",
              "buckets": [
                {"bucketId": "gemini-weekly", "window": "weekly", "remaining": {"remainingFraction": 0.5}}
              ]
            }
          ]
        }
        """.utf8),
        plan: nil
    )
    #expect(agy.windows.map(\.label) == ["Gemini 每周"], "nested remaining label")
    #expect(Int(agy.windows[0].usedPercent.rounded()) == 50, "nested remaining used")
}

@Test func antigravityPlanNames() {
    #expect(AntigravityProvider.planName("Pro") == "Pro")
    #expect(AntigravityProvider.planName("Google AI Pro") == "Pro")
    #expect(AntigravityProvider.planName("TEAMS_TIER_PRO") == "Pro")
    #expect(AntigravityProvider.planName("Ultra 5x") == "Ultra 5x")
    #expect(AntigravityProvider.planName("Ultra") == "Ultra")
    #expect(AntigravityProvider.planName("Google AI Plus") == "Plus")
    let plan = AntigravityProvider.parsePlan(
        Data(#"{"userStatus":{"planStatus":{"planInfo":{"planName":"Pro","teamsTier":"TEAMS_TIER_PRO"}}}}"#.utf8)
    )
    #expect(plan == "Pro", "userStatus plan")
}

@Test func gatewayResponses() throws {
    let local = reading(
        id: "local",
        used: 4,
        accountID: "acct-a",
        userID: "user-a",
        email: "same@example.com",
        freshness: 3,
        note: "点数 62,500"
    )
    let cpa = try CPACodex.readings(from: Data("""
    {"files":[
      {"provider":"codex","disabled":false,"label":"work.json","email":"same@example.com",
       "id_token":{"chatgpt_account_id":"acct-a","plan_type":"pro","chatgpt_subscription_active_until":"2026-12-01T00:00:00Z"},
       "quota":{"observed_at":"2026-10-03T14:00:00Z","signals":{
         "X-Codex-Primary-Used-Percent":"51",
         "X-Codex-Primary-Window-Minutes":"10080",
         "X-Codex-Primary-Reset-At":"1787588999",
         "X-Codex-Bengalfox-Secondary-Used-Percent":"35"
       }}},
      {"provider":"claude","name":"skip"}
    ]}
    """.utf8), source: "cpa")
    #expect(cpa.count == 1, "cpa count")
    #expect(cpa[0].snapshot.plan == "Pro 200", "cpa plan")
    #expect(cpa[0].snapshot.billing?.at == JSONValue.date("2026-12-01T00:00:00Z"), "cpa billing")
    #expect(cpa[0].snapshot.windows.map(\.label) == ["每周"], "cpa skips spark")
    #expect(Int(cpa[0].snapshot.windows[0].usedPercent.rounded()) == 51, "cpa used")
    let withCPA = AccountDeduper.merge([local, cpa[0]])
    #expect(withCPA.count == 1 && withCPA[0].name == "Codex", "cpa joins local \(withCPA.count)")
    #expect(withCPA[0].note == "点数 62,500", "live reading wins over cpa")

    let listed = try Sub2APICodex.parsePage(Data("""
    {"code":0,"data":{"total":2,"items":[
      {"id":7,"name":"work","platform":"openai","type":"oauth","status":"active",
       "credentials":{"chatgpt_account_id":"acct-a","access_token":"secret","subscription_expires_at":"2026-11-03T00:00:00Z"}},
      {"id":8,"name":"shadow","platform":"openai","type":"oauth","status":"active","parent_account_id":7,
       "credentials":{"chatgpt_account_id":"acct-a"}}
    ]}}
    """.utf8))
    #expect(listed.accounts.count == 1 && listed.accounts[0].accountID == "acct-a", "sub2api skips shadow")
    let usageReadings = Sub2APICodex.readings(accounts: listed.accounts, usage: Data("""
    {"code":0,"data":{"usage":{"7":{"five_hour":{"utilization":12,"resets_at":"2026-10-03T18:00:00Z"},"seven_day":{"utilization":40,"resets_at":"2026-10-09T00:00:00Z"}}},"errors":{}}}
    """.utf8), source: "sub2api")
    #expect(usageReadings[0].snapshot.windows.map(\.label) == ["5 小时", "每周"], "sub2api windows")
    #expect(usageReadings[0].snapshot.billing?.at == JSONValue.date("2026-11-03T00:00:00Z"), "sub2api billing")
    #expect(usageReadings[0].snapshot.dumpLine.contains("secret") == false, "sub2api token dropped")
    let proListed = try Sub2APICodex.parsePage(Data("""
    {"code":0,"data":{"total":3,"items":[
      {"id":9,"name":"pro","platform":"openai","type":"oauth","status":"active",
       "credentials":{"plan_type":"pro","chatgpt_account_id":"acct-p"},
       "extra":{"codex_5h_window_minutes":300}},
      {"id":10,"name":"zero","platform":"openai","type":"oauth","status":"active",
       "credentials":{"plan_type":"plus"},
       "extra":{"codex_5h_window_minutes":0}},
      {"id":11,"name":"plus","platform":"openai","type":"oauth","status":"active",
       "credentials":{"plan_type":"plus"},
       "extra":{"codex_5h_window_minutes":300}}
    ]}}
    """.utf8))
    let proUsage = Sub2APICodex.readings(accounts: proListed.accounts, usage: Data("""
    {"code":0,"data":{"usage":{
      "9":{"five_hour":{"utilization":12,"resets_at":"2026-10-03T18:00:00Z"},"seven_day":{"utilization":4,"resets_at":"2026-10-09T00:00:00Z"}},
      "10":{"five_hour":{"utilization":8,"resets_at":"2026-10-03T18:00:00Z"},"seven_day":{"utilization":20,"resets_at":"2026-10-09T00:00:00Z"}},
      "11":{"five_hour":{"utilization":15,"resets_at":"2026-10-03T18:00:00Z"},"seven_day":{"utilization":30,"resets_at":"2026-10-09T00:00:00Z"}}
    },"errors":{}}}
    """.utf8), source: "sub2api")
    #expect(proUsage.count == 3, "pro page count")
    #expect(proUsage[0].snapshot.plan == "Pro 200" && proUsage[0].snapshot.windows.map(\.label) == ["每周"], "pro 200 drops 5h")
    #expect(proUsage[1].snapshot.windows.map(\.label) == ["每周"], "zero-length 5h dropped")
    #expect(proUsage[2].snapshot.windows.map(\.label) == ["5 小时", "每周"], "real 5h kept")
    let apiKey = Sub2APICodex.authHeaders("  admin-key  ")
    #expect(apiKey["x-api-key"] == "admin-key" && apiKey["Authorization"] == nil, "sub2api api key header")
    let dotted = Sub2APICodex.authHeaders("not.a.jwt")
    #expect(dotted["x-api-key"] == "not.a.jwt" && dotted["Authorization"] == nil, "dotted secret stays an api key")
    let jwt = "eyJhbGciOiJub25lIn0.eyJ4IjoxfQ.x"
    let bearer = Sub2APICodex.authHeaders("Bearer \(jwt)")
    #expect(bearer["Authorization"] == "Bearer \(jwt)" && bearer["x-api-key"] == nil, "sub2api jwt header")

    let channels = try NewAPICodex.parsePage(Data("""
    {"success":true,"data":{"total":1,"items":[{"id":3,"name":"desk","type":57,"status":1,"key":"secret-key"}]}}
    """.utf8))
    #expect(channels.channels.count == 1 && channels.channels[0].name == "desk", "new-api channel")
    let wham = NewAPICodex.reading(channel: channels.channels[0], body: Data("""
    {"success":true,"data":{"plan_type":"pro","user_id":"user-a","email":"same@example.com","rate_limit":{"primary_window":{"used_percent":9,"limit_window_seconds":604800,"reset_at":1791599736}}}}
    """.utf8), source: "new-api")
    #expect(wham.userID == "user-a" && wham.snapshot.dumpLine.contains("same@") == false, "new-api identity hidden")
    let joined = AccountDeduper.merge([local, wham])
    #expect(joined.count == 1, "new-api joins on user id")

    let configs = try UpstreamConfig.parse(Data("""
    {"upstreams":[{"kind":"sub2api","baseURL":"https://example.test","keychainAccount":"sub2api"}]}
    """.utf8))
    #expect(configs.count == 1 && configs[0].keychainService == "quota-board", "config defaults")
}
