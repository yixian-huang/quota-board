import Foundation
import Testing
@testable import QuotaBoard

private func gateway(_ kind: String = "new-api") -> UpstreamSpec {
    UpstreamSpec(kind: kind, name: "Gateway", baseURL: "https://gateway.test/root/", userID: "42",
                 keychainService: "", keychainAccount: "")
}

private actor Calls {
    private(set) var urls: [String] = []

    func record(_ url: URL) -> Int {
        urls.append(url.absoluteString)
        return urls.count
    }
}

private func page(_ ids: ClosedRange<Int>, total: Int? = nil, fields: String = "") -> Data {
    let rows = ids.map { "{\"id\":\($0)\(fields)}" }.joined(separator: ",")
    let count = total.map { ",\"total\":\($0)" } ?? ""
    return Data("{\"code\":0,\"success\":true,\"data\":{\"items\":[\(rows)]\(count)}}".utf8)
}

private let noPost: Sub2APICodex.Post = { _, _, _ in
    Issue.record("Unexpected batch usage request")
    throw URLError(.badURL)
}

@Test func sub2apiSkipsShadowRowsWithoutStoppingPagination() async {
    let calls = Calls()
    let fresh = await Sub2APICodex.fetch(spec: gateway("sub2api"), secret: "stub", force: true) { url, headers in
        #expect(headers["x-api-key"] == "stub")
        #expect(headers["New-Api-User"] == nil)
        let index = await calls.record(url)
        if index == 1 { return (200, page(1...100, total: 101, fields: ",\"parent_account_id\":50")) }
        return (200, page(101...101, total: 101))
    } post: { url, headers, body in
        _ = await calls.record(url)
        #expect(headers["x-api-key"] == "stub")
        let request = try JSONValue.object(from: body)
        #expect(request["account_ids"] as? [Int] == [101])
        #expect(request["force"] as? Bool == true)
        return (200, Data(#"{"code":0,"data":{"usage":{"101":{"five_hour":{"utilization":12}}}}}"#.utf8))
    }
    #expect(await calls.urls == [
        "https://gateway.test/root/api/v1/admin/accounts?platform=openai&type=oauth&page=1&page_size=100",
        "https://gateway.test/root/api/v1/admin/accounts?platform=openai&type=oauth&page=2&page_size=100",
        "https://gateway.test/root/api/v1/admin/accounts/usage/batch"
    ])
    #expect(fresh.map(\.snapshot.id) == ["sub2api-101"])
}

@Test func newAPIUsesChannelQueriesAndDeduplicatesOverlappingPages() async {
    let calls = Calls()
    let fresh = await NewAPICodex.fetch(spec: gateway(), secret: "stub") { url, headers in
        #expect(headers["Authorization"] == "stub")
        #expect(headers["New-Api-User"] == "42")
        let index = await calls.record(url)
        if index == 1 {
            return (200, page(1...100, total: 101, fields: ",\"type\":57,\"status\":2"))
        }
        if index == 2 {
            // 100 is active on the next page. Channel 101 appears twice.
            return (200, Data(#"{"data":{"total":101,"items":[{"id":100},{"id":101},{"id":101}]}}"#.utf8))
        }
        return (200, Data(#"{"success":true,"data":{"rate_limit":{"primary_window":{"used_percent":12,"limit_window_seconds":18000}}}}"#.utf8))
    }
    let urls = await calls.urls
    #expect(urls.prefix(2) == [
        "https://gateway.test/root/api/channel/?p=1&page_size=100&type=57",
        "https://gateway.test/root/api/channel/?p=2&page_size=100&type=57"
    ])
    #expect(urls.dropFirst(2).sorted() == [
        "https://gateway.test/root/api/channel/100/codex/usage",
        "https://gateway.test/root/api/channel/101/codex/usage"
    ])
    #expect(fresh.map(\.snapshot.id).sorted() == ["new-api-100", "new-api-101"])
}

@Test func gatewayListValidatesRequestBeforeSendingCredentials() async {
    let get: UpstreamPagination.Get = { _, _ in
        Issue.record("Unexpected request")
        throw URLError(.badURL)
    }
    for suffix in ["?old=1", "#fragment"] {
        var spec = gateway()
        spec.baseURL += suffix
        let result = await NewAPICodex.fetch(spec: spec, secret: "", get: get)
        #expect(result.first?.snapshot.error == "Gateway 地址无法解析")
    }
    var spec = gateway()
    spec.userID = nil
    let result = await NewAPICodex.fetch(spec: spec, secret: "", get: get)
    #expect(result.first?.snapshot.error == "Gateway 缺少 userID")
}

@Test func gatewayListDistinguishesEmptyPagesFromErrors() async {
    for body in [#"{"success":true,"data":{"total":0,"items":[]}}"#, #"{"data":{"total":0,"items":null}}"#] {
        let result = await NewAPICodex.fetch(spec: gateway(), secret: "") { _, _ in (200, Data(body.utf8)) }
        #expect(result.isEmpty)
    }
    for body in [
        #"{"success":false,"data":{"items":[]}}"#, #"{"data":{}}"#, #"{"data":{"items":"broken"}}"#,
        #"{"success":"false","data":{"items":[]}}"#, #"{"data":{"items":[{"id":"1e90"}]}}"#,
        #"{"data":{"items":[],"total":"1e90"}}"#, #"{"data":{"items":[],"total":-1}}"#
    ] {
        let result = await NewAPICodex.fetch(spec: gateway(), secret: "") { _, _ in (200, Data(body.utf8)) }
        #expect(result.first?.snapshot.error == "Gateway 渠道列表无法解析")
    }
    for body in [#"{"code":1,"data":{"items":[]}}"#, #"{"code":"error","data":{"items":[]}}"#] {
        let failed = await Sub2APICodex.fetch(spec: gateway("sub2api"), secret: "", get: { _, _ in
            (200, Data(body.utf8))
        }, post: noPost)
        #expect(failed.first?.snapshot.error == "Gateway 账号列表无法解析")
    }
    let empty = await NewAPICodex.fetch(spec: gateway(), secret: "") { _, _ in
        (200, Data(#"{"data":{"total":1,"items":[]}}"#.utf8))
    }
    #expect(empty.first?.isSourceFailure == true)
}

@Test func gatewayPageFailureRetainsEarlierReadingsAndUnseenCachedAccounts() async {
    let calls = Calls()
    let fresh = await Sub2APICodex.fetch(spec: gateway("sub2api"), secret: "") { url, _ in
        if await calls.record(url) == 1 { return (200, page(1...100, total: 101)) }
        return (403, Data("private upstream response".utf8))
    } post: { _, _, _ in
        (200, Data(#"{"code":0,"data":{"usage":{"1":{"five_hour":{"utilization":25}}}}}"#.utf8))
    }
    #expect(fresh.count == 101)
    #expect(fresh.first?.snapshot.windows.first?.usedPercent == 25)
    #expect(fresh.last?.snapshot.error == "Gateway 管理凭证已失效")
    let previous = reading(id: "sub2api-101", used: 8, freshness: 2)
    let settled = UpstreamMemory.carry(previous: [previous], fresh: fresh)
    #expect(settled.shown.last?.snapshot.id == previous.snapshot.id)
    #expect(settled.shown.last?.snapshot.isStale == true)
}

@Test func gatewayUsesExactIntegerIDsAndKeepsValidRowsFromAnIncompletePage() async {
    let result = await Sub2APICodex.fetch(spec: gateway("sub2api"), secret: "") { _, _ in
        (200, Data("""
            {"code":"0","data":{"total":"5","items":[
              {"id":9007199254740993},{"id":"9007199254740992"},{"id":true},{"id":1.5},{}
            ]}}
            """.utf8))
    } post: { _, _, body in
        let request = try JSONValue.object(from: body)
        #expect(request["account_ids"] as? [Int] == [9_007_199_254_740_993, 9_007_199_254_740_992])
        return (200, Data(#"{"code":0,"data":{}}"#.utf8))
    }
    #expect(result.count == 3)
    #expect(result.last?.snapshot.error == "Gateway 还有账号未读取")
}

@Test func gatewayMissingTotalEndsCleanlyAfterEmptyPage() async {
    let calls = Calls()
    let fresh = await NewAPICodex.fetch(spec: gateway(), secret: "") { url, _ in
        if await calls.record(url) == 1 { return (200, page(1...100, fields: ",\"status\":2")) }
        return (200, Data(#"{"success":true,"data":{"items":[]}}"#.utf8))
    }
    #expect(await calls.urls.count == 2)
    #expect(fresh.isEmpty)
    let oversized = await NewAPICodex.fetch(spec: gateway(), secret: "") { _, _ in
        (200, page(1...101, total: 101, fields: ",\"status\":2"))
    }
    #expect(oversized.first?.snapshot.error == "Gateway 渠道列表无法解析")
}

@Test func gatewayMissingTotalAndRepeatedPagesStopWithoutDuplicateWork() async {
    let calls = Calls()
    let fresh = await Sub2APICodex.fetch(spec: gateway("sub2api"), secret: "") { url, _ in
        _ = await calls.record(url)
        return (200, page(1...100))
    } post: { _, _, body in
        let request = try JSONValue.object(from: body)
        #expect(request["account_ids"] as? [Int] == Array(1...100))
        return (200, Data(#"{"code":0,"data":{}}"#.utf8))
    }
    #expect(await calls.urls.count == 2)
    #expect(fresh.count == 101)
    #expect(fresh.last?.snapshot.error == "Gateway 还有账号未读取")
}

@Test func gatewayPageCapPreservesTruncationWhenAllRowsAreFiltered() async {
    for total in [100, 2000, 2001] {
        let calls = Calls()
        let fresh = await NewAPICodex.fetch(spec: gateway(), secret: "") { url, _ in
            let last = await calls.record(url) * 100
            return (200, page((last - 99)...last, total: total, fields: ",\"type\":1"))
        }
        #expect(await calls.urls.count == min(total / 100, 20))
        #expect(fresh.isEmpty == (total <= 2000))
        if total > 2000 { #expect(fresh.first?.isSourceFailure == true) }
    }
}

@Test func cancelledListDoesNotStartAnyUsageRequests() async {
    let task = Task {
        await Sub2APICodex.fetch(spec: gateway("sub2api"), secret: "", get: { _, _ in
            withUnsafeCurrentTask { $0?.cancel() }
            return (200, page(1...100, total: 105))
        }, post: noPost)
    }
    let result = await task.value
    #expect(result.first?.snapshot.error == "Gateway 读取已取消")
}

@Test func gatewayListTransportCancellationSkipsPreviouslyListedAccounts() async {
    let calls = Calls()
    let result = await Sub2APICodex.fetch(spec: gateway("sub2api"), secret: "", get: { url, _ in
        if await calls.record(url) == 1 { return (200, page(1...100, total: 101)) }
        throw URLError(.cancelled)
    }, post: noPost)
    #expect(await calls.urls.count == 2)
    #expect(result.first?.snapshot.error == "Gateway 读取已取消")
    let timeout = await NewAPICodex.fetch(spec: gateway(), secret: "") { _, _ in throw URLError(.timedOut) }
    #expect(timeout.first?.snapshot.error == "Gateway 用量读取失败")
}
