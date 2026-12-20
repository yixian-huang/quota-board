import Foundation

/// Accounts and channels have different filters, but page boundaries refer to
/// every row returned by the gateway, including inactive and shadow accounts.
struct UpstreamPage<Item: Identifiable> where Item.ID == Int {
    let items: [Item]
    let rawIDs: [Int]
    let total: Int?
    let rawCount: Int

    init(_ data: Any?, decode: (Int, [String: Any]) -> Item?) throws {
        guard let envelope = data as? [String: Any] else { throw ParseError.malformed }
        if let value = envelope["total"], !(value is NSNull) {
            guard let count = JSONValue.exactInt(value), count >= 0 else {
                throw ParseError.malformed
            }
            total = count
        } else {
            total = nil
        }
        let rows: [[String: Any]]
        if let list = envelope["items"] as? [[String: Any]] {
            rows = list
        } else if envelope["items"] is NSNull, total == 0 {
            rows = []
        } else {
            throw ParseError.malformed
        }
        guard rows.count <= UpstreamPagination.pageSize else { throw ParseError.malformed }
        var ids: [Int] = []
        var accepted: [Item] = []
        for row in rows {
            guard let id = JSONValue.exactInt(row["id"]) else { continue }
            ids.append(id)
            if let item = decode(id, row) { accepted.append(item) }
        }
        guard rows.isEmpty || !ids.isEmpty else { throw ParseError.malformed }
        rawCount = rows.count
        rawIDs = ids
        items = accepted
    }
}

extension JSONValue {
    // Do not round account IDs through Double or mistake a JSON boolean for 0/1.
    static func exactInt(_ value: Any?) -> Int? {
        if let text = value as? String { return Int(text) }
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return number as? Int
    }
}

enum UpstreamPagination {
    typealias Get = @Sendable (URL, [String: String]) async throws -> (Int, Data)
    static let pageSize = 100
    private static let maxPages = 20

    static func fetch<Item>(
        spec: UpstreamSpec,
        headers: [String: String],
        listName: String,
        path: (Int, Int) -> String,
        get: Get,
        parse: (Data) throws -> UpstreamPage<Item>,
        usage: ([Item]) async -> [AccountReading]
    ) async -> [AccountReading] {
        let incomplete = "\(spec.name) 还有账号未读取"
        let cancelled = "\(spec.name) 读取已取消"
        var items: [Item] = []
        var listed = Set<Int>()
        var included = Set<Int>()
        var total: Int?
        var tail: String?
        for page in 1...maxPages {
            guard !Task.isCancelled else { return [upstreamFailure(spec.name, cancelled)] }
            guard let url = UpstreamHTTP.endpoint(spec.baseURL, path(page, pageSize)) else {
                tail = "\(spec.name) 地址无法解析"
                break
            }
            let status: Int
            let data: Data
            do {
                (status, data) = try await get(url, headers)
            } catch {
                if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled {
                    return [upstreamFailure(spec.name, cancelled)]
                }
                tail = "\(spec.name) 用量读取失败"
                break
            }
            guard status == 200 else {
                tail = UpstreamHTTP.message(status: status, name: spec.name)
                break
            }
            guard let parsed = try? parse(data) else {
                tail = "\(spec.name) \(listName)列表无法解析"
                break
            }

            total = parsed.total ?? total
            if parsed.rawIDs.count != parsed.rawCount { tail = incomplete }
            // A row filtered out on one page may become active on the next.
            for item in parsed.items where included.insert(item.id).inserted {
                items.append(item)
            }
            let before = listed.count
            listed.formUnion(parsed.rawIDs)
            // A gateway ignoring the page parameter must not trigger duplicate
            // usage requests, or turn a partial list into a clean refresh.
            if parsed.rawCount > 0 && listed.count == before {
                tail = incomplete
                break
            }
            if let total, listed.count >= total { break }
            if parsed.rawCount < pageSize {
                if total != nil { tail = incomplete }
                break
            }
            if page == maxPages { tail = incomplete }
        }

        guard !Task.isCancelled else { return [upstreamFailure(spec.name, cancelled)] }
        var readings = items.isEmpty ? [] : await usage(items)
        guard !Task.isCancelled else { return [upstreamFailure(spec.name, cancelled)] }
        if let tail {
            readings.append(upstreamFailure(spec.name, tail))
        }
        return readings
    }
}
