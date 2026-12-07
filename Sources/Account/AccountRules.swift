// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Counters of the signed-in account; nil when the platform does not report one.
struct AccountStats: Sendable {
    var follows: Int?
    var fans: Int?
    var likes: Int?
}

enum AccountRules {
    private static let whitespaceAndControls = CharacterSet.whitespacesAndNewlines.union(.controlCharacters)

    static func detailMetadata(_ raw: [String: Any], requested: Set<String>) -> [String: Drama] {
        var result: [String: Drama] = [:]
        for value in ProtocolJSON.array(raw["data"]) {
            let row = ProtocolJSON.dictionary(value)
            let nested = ProtocolJSON.dictionary(row["video_data"])
            let nestedID = ProtocolJSON.identifier(nested["book_id"]) ?? ProtocolJSON.identifier(nested["series_id"])
            guard let id = ProtocolJSON.identifier(row["book_id"]) ?? ProtocolJSON.identifier(row["series_id"]) ?? nestedID,
                  requested.contains(id) else { continue }
            let video = nestedID == nil || nestedID == id ? nested : [:]
            let title = metadataTitle(id, row["book_name"], row["series_title"], video["series_title"], video["book_name"])
            let cover = posterURL(row["thumb_url"], row["series_cover"], row["series_cover_url"], row["cover"], row["cover_url"],
                                  video["series_cover"], video["series_cover_url"], video["cover"], video["cover_url"], video["thumb_url"])
            let summary = [row["abstract"], row["series_intro"], video["series_intro"], video["video_desc"]]
                .compactMap { ($0 as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty } ?? ""
            let count = max(0, ProtocolJSON.integer(row["episode_cnt"]), ProtocolJSON.integer(row["episode_count"]),
                            ProtocolJSON.integer(video["episode_cnt"]), ProtocolJSON.integer(video["episode_count"]))
            let metadata = Drama(id: id, title: title, coverURL: cover, summary: summary, episodeCount: count)
            result[id] = result[id]?.replacingMetadata(with: metadata) ?? metadata
        }
        return result
    }

    static func completeListMetadata(_ items: [Drama], previous: [Drama],
                                     load: ([String]) async throws -> [String: Any]) async throws -> [Drama] {
        try await enrichDramas(items, previous: previous, load: load)
    }

    static func enrichDramas(_ items: [Drama], previous: [Drama], batchSize: Int = 20,
                             load: ([String]) async throws -> [String: Any]) async throws -> [Drama] {
        try Task.checkCancellation()
        var seen = Set<String>()
        let ids = items.map(\.id).filter { ProtocolJSON.identifier($0) != nil && seen.insert($0).inserted }
        var details: [String: Drama] = [:]
        let step = min(20, max(1, batchSize))

        func applyBatch(_ batch: ArraySlice<String>, depth: Int) async throws {
            try Task.checkCancellation()
            let raw = try await load(Array(batch))
            try Task.checkCancellation()
            let matched = detailMetadata(raw, requested: Set(batch))
            details.merge(matched) { current, update in current.replacingMetadata(with: update) }
            if matched.isEmpty, batch.count > 1, depth < 2 {
                let middle = batch.startIndex + batch.count / 2
                try await applyBatch(batch[..<middle], depth: depth + 1)
                try await applyBatch(batch[middle...], depth: depth + 1)
            }
        }

        for start in stride(from: 0, to: ids.count, by: step) {
            try await applyBatch(ids[start..<min(start + step, ids.count)], depth: 0)
        }
        return cachedListMetadata(items, previous: previous).map { $0.replacingMetadata(with: details[$0.id]) }
    }

    static func cachedListMetadata(_ items: [Drama], previous: [Drama]) -> [Drama] {
        let ids = Set(items.map(\.id))
        var known: [String: Drama] = [:]
        for drama in previous where ids.contains(drama.id) {
            let metadata = normalizedMetadata(drama)
            known[drama.id] = metadata.replacingMetadata(with: known[drama.id])
        }
        return items.map { item in
            let current = normalizedMetadata(item)
            let title = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let fallback = Drama(id: item.id, title: title, coverURL: "", summary: "", episodeCount: 0)
            return fallback.replacingMetadata(with: known[item.id]).replacingMetadata(with: current)
        }
    }

    static func needsMetadata(_ drama: Drama) -> Bool {
        metadataTitle(drama.id, drama.title).isEmpty || posterURL(drama.coverURL).isEmpty
    }

    private static func metadataTitle(_ id: String, _ values: Any?...) -> String {
        values.compactMap { ($0 as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty && $0 != "剧集" && $0 != "剧集 \(id)" } ?? ""
    }

    private static func normalizedMetadata(_ drama: Drama) -> Drama {
        Drama(id: drama.id, title: metadataTitle(drama.id, drama.title), coverURL: posterURL(drama.coverURL),
              summary: drama.summary.trimmingCharacters(in: .whitespacesAndNewlines), episodeCount: drama.episodeCount)
    }

    static func posterURL(_ values: Any?...) -> String {
        for raw in values {
            let candidates = (raw as? String).map { [$0 as Any] } ?? ProtocolJSON.array(ProtocolJSON.dictionary(raw)["url_list"])
            for candidate in candidates {
                guard let text = candidate as? String else { continue }
                let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    .replacingOccurrences(of: "\\/", with: "/").replacingOccurrences(of: "&amp;", with: "&")
                if let url = safeImageURL(cleaned) { return url }
            }
        }
        return ""
    }

    /// Progress timestamps choose the resume point; older read records can still supply missing metadata.
    static func mergeHistory(progress: [LibraryEntry], records: [LibraryEntry], limit: Int = 200) -> [LibraryEntry] {
        var newest: [String: LibraryEntry] = [:]
        for entry in progress + records {
            guard let current = newest[entry.id] else {
                newest[entry.id] = entry
                continue
            }
            let useEntry = entry.updatedAt > current.updatedAt
            var latest = useEntry ? entry : current
            let older = useEntry ? current : entry
            latest.drama = latest.drama.replacingMetadata(with: normalizedMetadata(older.drama))
                .replacingMetadata(with: normalizedMetadata(latest.drama))
            let sameObservation = !latest.episodeID.isEmpty && latest.episodeID == older.episodeID &&
                latest.updatedAt == older.updatedAt && latest.position == older.position
            latest.completed = latest.completed || (sameObservation && older.completed)
            newest[entry.id] = latest
        }
        return Array(newest.values.sorted { $0.updatedAt == $1.updatedAt ? $0.id < $1.id : $0.updatedAt > $1.updatedAt }.prefix(limit))
    }

    /// Light `bookshelf/video/list` shelf: ids and times only, newest first. Accounts on this logic get
    /// `data: null` from the older `video/info` read (Android issue #6, 2026-11-11).
    static func favoriteList(_ raw: [String: Any]) throws -> [String] {
        guard let data = raw["data"] as? [String: Any] else { throw HGError.message("账户收藏数据格式发生变化") }
        guard let value = data["video_shelf_info"] else { throw HGError.message("账户收藏列表格式发生变化") }
        if value is NSNull { return [] }
        guard let rows = value as? [Any] else { throw HGError.message("账户收藏列表格式发生变化") }
        var seen = Set<String>(), result = [(id: String, at: Int64)]()
        for value in rows {
            let row = ProtocolJSON.dictionary(value)
            let id = ProtocolJSON.text(row["series_id"]).isEmpty ? ProtocolJSON.text(row["book_id"]) : ProtocolJSON.text(row["series_id"])
            guard ProtocolJSON.identifier(id) != nil, seen.insert(id).inserted else { continue }
            let collected = Int64(ProtocolJSON.text(row["collect_time"])) ?? 0
            result.append((id, collected > 0 ? collected : Int64(ProtocolJSON.text(row["last_operate_time"])) ?? 0))
        }
        guard rows.isEmpty || !result.isEmpty else { throw HGError.message("账户收藏条目格式发生变化") }
        return result.enumerated().sorted { $0.element.at != $1.element.at ? $0.element.at > $1.element.at : $0.offset < $1.offset }.map(\.element.id)
    }

    /// A non-zero business code is a definite refusal of the write, not an unknown outcome (Android issue #7).
    static func reserveRefusal(code: Int) -> String {
        code == 101144 ? "红果风控拒绝了本次预约（错误码 101144），未写入账号；可稍后重试或在官方 App 预约"
            : "红果拒绝了本次预约（错误码 \(code)），未写入账号"
    }

    static func favoriteRefusal(code: Int) -> String {
        code == 101144 ? "红果风控拒绝了本次收藏操作（错误码 101144），未写入账号；可稍后重试或在官方 App 操作"
            : "红果拒绝了本次收藏操作（错误码 \(code)），未写入账号"
    }

    /// Protocol reference: charlie901208/HGTV AccountParser.likes.
    static func likes(_ raw: [String: Any]) -> [Drama] {
        var seen = Set<String>(), rows = [(drama: Drama, at: Int64)]()
        for value in ProtocolJSON.array(ProtocolJSON.dictionary(raw["data"])["mixed_data_list"]) {
            let row = ProtocolJSON.dictionary(value)
            let video = ProtocolJSON.dictionary(row["video_data"] ?? row["book_data"])
            func first(_ values: Any?...) -> String { values.map { ProtocolJSON.text($0) }.first { !$0.isEmpty } ?? "" }
            let id = first(video["series_id"], row["series_id"], row["book_id"]), title = first(row["series_title"], video["series_title"], row["book_name"], video["book_name"])
            guard !video.isEmpty, ProtocolJSON.identifier(id) != nil, seen.insert(id).inserted else { continue }
            let count = [video["episode_cnt"], video["episode_count"], row["episode_cnt"]].map { ProtocolJSON.integer($0) }.first { $0 > 0 } ?? 0
            let liked = Int64(ProtocolJSON.integer(video["user_digg_timestamp_ms"]))
            let drama = Drama(id: id, title: title.isEmpty ? "剧集 \(id)" : title, coverURL: posterURL(row["series_cover_url"], video["series_cover"], video["cover"], video["cover_url"], video["thumb_url"]),
                              summary: first(row["series_intro"], video["video_desc"]), episodeCount: count)
            rows.append((drama, liked > 0 ? liked : Int64(ProtocolJSON.integer(video["create_time"])) * 1000))
        }
        return rows.sorted { $0.at > $1.at }.map(\.drama)
    }

    /// Watch records, newest per work. Upstream reference: jackotom/hongguo-drama 5.6 account-session.js parseHistory.
    static func readHistory(_ raw: [String: Any]) throws -> [LibraryEntry] {
        guard let rows = (ProtocolJSON.dictionary(raw["data"])["data_list"] ?? raw["data_list"]) as? [Any] else { throw HGError.message("账户观看记录格式发生变化") }
        var newest = [String: LibraryEntry]()
        for value in rows {
            let row = ProtocolJSON.dictionary(value)
            func first(_ values: Any?...) -> String { values.map { ProtocolJSON.text($0) }.first { !$0.isEmpty } ?? "" }
            let id = first(row["book_id_str"], row["book_id"], row["series_id"]), episode = first(row["vid"], row["item_id"])
            guard !ProtocolJSON.bool(row["is_delete"]), ProtocolJSON.identifier(id) != nil, ProtocolJSON.identifier(episode) != nil else { continue }
            var stamp = Double(first(row["read_timestamp_ms"], row["last_watch_time"])) ?? 0
            if stamp > 1e10 { stamp /= 1000 }
            let title = first(row["series_title"], row["book_name"]), position = max(0, Double(first(row["current_play_position"], row["current_play_time"])) ?? 0) / 1000
            let drama = Drama(id: id, title: title.isEmpty ? "剧集" : title, coverURL: posterURL(row["series_cover_url"], row["series_cover"], row["thumb_url"], row["cover"]),
                              summary: "", episodeCount: max(0, [row["episode_cnt"], row["episode_count"]].map { ProtocolJSON.integer($0) }.first { $0 > 0 } ?? 0))
            let entry = LibraryEntry(drama: drama, episodeID: episode, episodeIndex: max(1, ProtocolJSON.integer(row["vid_index"])), position: position, updatedAt: Date(timeIntervalSince1970: stamp))
            if let current = newest[id], current.updatedAt >= entry.updatedAt { continue }
            newest[id] = entry
        }
        return Array(newest.values.sorted { $0.updatedAt > $1.updatedAt }.prefix(50))
    }

    /// Protocol reference: charlie901208/HGTV AccountParser.profile.
    static func stats(_ raw: [String: Any]) -> AccountStats {
        let data = ProtocolJSON.dictionary(raw["data"])
        func count(_ key: String) -> Int? { data[key] == nil || data[key] is NSNull ? nil : max(0, ProtocolJSON.integer(data[key])) }
        return AccountStats(follows: count("follow_user_num"), fans: count("fans_num"), likes: count("recv_digg_num"))
    }

    static func businessID(_ raw: Any?) -> String? {
        // A boolean/number must never become an authenticated identity through string conversion.
        guard let value = raw as? String, !value.isEmpty, value.count <= 1024,
              !["0","null","undefined","none"].contains(value.lowercased()),
              !value.unicodeScalars.contains(where: whitespaceAndControls.contains) else { return nil }
        return value
    }
    static func websiteAuthenticated(_ reply: [String:Any]) -> Bool {
        guard ProtocolJSON.text(reply["message"]) == "success" else { return false }
        let data = ProtocolJSON.dictionary(reply["data"])
        let nodes = [reply, data, ProtocolJSON.dictionary(data["user_info"]), ProtocolJSON.dictionary(data["user"])]
        for node in nodes {
            if let flag = node["has_login"], !ProtocolJSON.bool(flag) { return false }
        }
        return nodes.contains { row in
            ProtocolJSON.bool(row["has_login"]) || ["user_id","user_id_str","uid","uid_str","id","biz_user_id"].contains {
                businessID(row[$0]) != nil
            }
        }
    }
    /// First usable avatar in a profile reply: a plain URL string or a `{url_list: [...]}` image object.
    /// Only https (upgraded from http or scheme-relative) so ATS never blocks it and nothing else is fetched.
    static func avatarURL(_ data: [String:Any]) -> String? {
        let nodes = [data, ProtocolJSON.dictionary(data["user"]), ProtocolJSON.dictionary(data["user_info"])]
        let keys = ["avatar_url", "avatar_large_url", "avatar_large", "avatar_medium", "avatar_thumb", "avatar"]
        for node in nodes {
            for key in keys {
                let value = node[key]
                let candidates: [Any] = (value as? String).map { [$0] } ?? ProtocolJSON.array(ProtocolJSON.dictionary(value)["url_list"])
                for candidate in candidates { if let url = safeImageURL(candidate) { return url } }
            }
        }
        return nil
    }
    /// Display name from a website profile reply (`screen_name` and friends), trimmed and bounded.
    static func displayName(_ data: [String:Any]) -> String? {
        let nodes = [data, ProtocolJSON.dictionary(data["user"]), ProtocolJSON.dictionary(data["user_info"])]
        for node in nodes {
            for key in ["screen_name", "nickname", "user_name", "name"] {
                guard let raw = node[key] as? String else { continue }
                let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if !value.isEmpty, value.count <= 64, !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) { return value }
            }
        }
        return nil
    }
    static func safeImageURL(_ raw: Any?) -> String? {
        ProtocolJSON.safeImageURL(raw)
    }
    static func domainMatches(cookieDomain: String, targetHost: String) -> Bool {
        let domain = cookieDomain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
        let target = targetHost.lowercased()
        return !domain.isEmpty && (target == domain || target.hasSuffix("." + domain))
    }
}
