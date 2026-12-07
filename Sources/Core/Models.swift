// SPDX-License-Identifier: GPL-3.0-only
import Foundation

struct Drama: Identifiable, Codable, Hashable, Sendable {
    let id: String
    let title: String
    let coverURL: String
    let summary: String
    let episodeCount: Int

    func replacingMetadata(with metadata: Drama?) -> Drama {
        guard let metadata, metadata.id == id else { return self }
        return Drama(id: id,
                     title: metadata.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? title : metadata.title,
                     coverURL: metadata.coverURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? coverURL : metadata.coverURL,
                     summary: metadata.summary.isEmpty ? summary : metadata.summary,
                     episodeCount: metadata.episodeCount > 0 ? metadata.episodeCount : episodeCount)
    }
}

struct Episode: Identifiable, Codable, Hashable, Sendable {
    let id: String
    let index: Int
    let title: String
}

struct CastMember: Identifiable, Codable, Hashable, Sendable {
    var id: String { celebrityID.isEmpty ? nickname : celebrityID }
    let celebrityID: String
    let nickname: String
    let roleName: String
    let avatarURL: String
    let intro: String
}

struct DramaDetail: Codable, Sendable {
    let drama: Drama
    let episodes: [Episode]
    let cast: [CastMember]
    let favoriteCount: Int?
    let hotScore: Int64
    let heatText: String
    var favorites: Int64 { Int64(favoriteCount ?? 0) }

    private enum CodingKeys: String, CodingKey {
        case drama, episodes, cast, favoriteCount, hotScore, heatText
    }

    init(drama: Drama, episodes: [Episode], cast: [CastMember] = [], favoriteCount: Int? = nil,
         hotScore: Int64 = 0, heatText: String = "", favorites: Int64? = nil) {
        self.drama = drama
        self.episodes = episodes
        self.cast = cast
        self.favoriteCount = favoriteCount ?? favorites.flatMap(Int.init(exactly:))
        self.hotScore = hotScore
        self.heatText = heatText
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        drama = try values.decode(Drama.self, forKey: .drama)
        episodes = try values.decode([Episode].self, forKey: .episodes)
        cast = try values.decodeIfPresent([CastMember].self, forKey: .cast) ?? []
        favoriteCount = try values.decodeIfPresent(Int.self, forKey: .favoriteCount)
        hotScore = try values.decodeIfPresent(Int64.self, forKey: .hotScore) ?? 0
        heatText = try values.decodeIfPresent(String.self, forKey: .heatText) ?? ""
    }
}

enum SeriesMetricFormat {
    /// Detail-page counters: `8480 万`, `59 万`, `1 亿`; returns empty string for non-positive values.
    static func compactWan(_ value: Int64) -> String {
        guard value > 0 else { return "" }
        if value >= 100_000_000 {
            return "\((value + 50_000_000) / 100_000_000) 亿"
        }
        if value >= 10_000 {
            return "\((value + 5_000) / 10_000) 万"
        }
        return "\(value)"
    }

    static func heatDisplay(hotScore: Int64, heatText: String) -> String {
        if hotScore > 0 { return compactWan(hotScore) }
        var text = heatText.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("红果热度值") { text = String(text.dropFirst("红果热度值".count)) }
        if text.hasSuffix("热度") { text = String(text.dropLast("热度".count)) }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

struct DramaPage: Sendable {
    let dramas: [Drama]
    let hasMore: Bool
    let nextOffset: Int
}

enum WebEpisodeDuration: Equatable, Sendable {
    case declared(Double)
    case unlisted
}

struct VideoTrack: Sendable {
    let url: URL
    let spadeA: String
    let encrypted: Bool
    let definition: String
    /// The picture's shorter side in pixels (720 for 720P), 0 when the server did not say.
    var shortSide: Int = 0
    var expectedDuration: WebEpisodeDuration? = nil
    /// Extra addresses for the same clear rendition. Encrypted rows keep a single URL.
    var backupURLs: [URL] = []
}

extension VideoTrack {
    static func allowsMediaURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", url.user == nil, url.password == nil,
              let host = url.host?.lowercased(), url.port == nil || url.port == 443 else { return false }
        return ["qznovelvod.com", "fqnovelvod.com", "douyinvod.com"].contains { host == $0 || host.hasSuffix("." + $0) }
    }
}

enum VideoQuality: String, CaseIterable, Identifiable, Codable, Sendable {
    case automatic = "", p480 = "480p", p720 = "720p", p1080 = "1080p"

    var id: String { rawValue }
    var shortSide: Int { PlaybackQuality.pixels(of: rawValue) }
    var label: String { self == .automatic ? "自动" : rawValue.uppercased() }
}

enum PlaybackSpeed {
    static let options: [Float] = [0.5, 0.75, 1, 1.25, 1.5, 2, 2.5, 3]

    static func normalize(_ raw: Float) -> Float {
        options.contains(raw) ? raw : 1
    }

    static func holdRate(for currentSpeed: Float) -> Float {
        max(2, currentSpeed)
    }

    static func label(_ speed: Float) -> String {
        String(format: "%g×", speed)
    }
}

enum PlaybackQuality {
    static let options = VideoQuality.allCases.map(\.rawValue)

    static func normalize(_ raw: String?) -> String {
        let trimmed = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return options.contains(trimmed) ? trimmed : ""
    }

    static func label(_ quality: String) -> String {
        let normalized = normalize(quality)
        return normalized.isEmpty ? "自动" : normalized
    }

    /// 取字符串里第一组连续数字（如 `1080p` / `超清 720P` -> 1080 / 720）；无则 0。
    static func pixels(of text: String) -> Int {
        guard let range = text.range(of: "[0-9]+", options: .regularExpression) else { return 0 }
        return Int(text[range]) ?? 0
    }

    /// 手动切换清晰度后若本集缺档发生了就近回退，返回一次轻量提示文案；无需提示时返回 nil。
    static func fallbackNotice(requested: String, actualDefinition: String) -> String? {
        let normalized = normalize(requested)
        let actual = actualDefinition.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty, !actual.isEmpty else { return nil }
        let wantedPx = pixels(of: normalized)
        let actualPx = pixels(of: actual)
        guard wantedPx > 0, actualPx > 0, abs(actualPx - wantedPx) > 48 else { return nil }
        let isPureDigits = !actual.isEmpty && actual.utf8.allSatisfy { (48...57).contains($0) }
        let display = isPureDigits ? "\(actual)p" : actual
        return "本集无 \(normalized)，已自动切换为 \(display)"
    }
}

struct FilterOption: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
}

struct FilterGroup: Identifiable, Sendable {
    let id: String
    let name: String
    let options: [FilterOption]
}

enum HGError: LocalizedError {
    case message(String)
    var errorDescription: String? {
        switch self { case .message(let message): return message }
    }
}

struct LibraryEntry: Identifiable, Codable, Hashable, Sendable {
    var id: String { drama.id }
    var drama: Drama
    var episodeID: String
    var episodeIndex: Int
    var position: Double
    var updatedAt: Date
    var completed = false

    var seriesCompleted: Bool { completed && drama.episodeCount > 0 && episodeIndex >= drama.episodeCount }

    func resumeIndex(in episodes: [Episode]) -> Int? {
        guard let index = episodes.firstIndex(where: { $0.id == episodeID })
                ?? episodes.firstIndex(where: { $0.index == episodeIndex }) else { return nil }
        return completed && index + 1 < episodes.count ? index + 1 : index
    }
}

extension LibraryEntry {
    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        drama = try fields.decode(Drama.self, forKey: .drama)
        episodeID = try fields.decode(String.self, forKey: .episodeID)
        episodeIndex = try fields.decode(Int.self, forKey: .episodeIndex)
        position = try fields.decode(Double.self, forKey: .position)
        updatedAt = try fields.decode(Date.self, forKey: .updatedAt)
        completed = try fields.decodeIfPresent(Bool.self, forKey: .completed) ?? false
    }
}
