import AVFoundation
import SwiftUI

struct DiscussionEpisode: Hashable {
    let seriesID: String
    let episodeID: String
    let number: Int
    var detailFavoriteCount: Int? = nil
}

enum CommentDanmakuPreference {
    static let key = "playback.commentDanmaku"
    static let defaultValue = true
    static let fontSizeKey = "playback.commentDanmaku.fontSize"
    static let scrollSpeedKey = "playback.commentDanmaku.scrollSpeed"

    enum FontSize: String, CaseIterable, Identifiable {
        case small, standard, large
        var id: Self { self }
        var title: String { switch self { case .small: "小"; case .standard: "中"; case .large: "大" } }
        var points: CGFloat { switch self { case .small: 12; case .standard: 15; case .large: 19 } }
    }

    enum ScrollSpeed: String, CaseIterable, Identifiable {
        case slow, standard, fast
        var id: Self { self }
        var title: String { switch self { case .slow: "慢"; case .standard: "标准"; case .fast: "快" } }
        var multiplier: Double { switch self { case .slow: 0.75; case .standard: 1; case .fast: 1.35 } }
    }
}

struct DiscussionControls: View {
    @AppStorage(CommentDanmakuPreference.key) private var enabled = CommentDanmakuPreference.defaultValue
    @Environment(\.episodeCommentPreview) private var preview
    @Environment(\.episodeDanmakuSource) private var danmakuSource
    let showComments: () -> Void

    var body: some View {
        let available = danmakuSource.isAvailable(preview)
        let danmakuCount = danmakuSource.count(preview)
        let commentCount = preview?.displayCount
        let commentCountValue = commentCount.map { count in
            preview?.totalCount == nil ? "公开预览 \(count) 条" : "\(count) 条"
        } ?? "暂未取得数量"
        Group {
            Button { enabled.toggle() } label: {
                InteractionButtonIcon(symbol: AppSymbol.danmaku(available && enabled), count: danmakuCount, lowerBound: danmakuSource.isLowerBound)
                    .opacity(available ? 1 : 0.45)
            }
            .disabled(!available)
            .accessibilityLabel("本集弹幕")
            .accessibilityValue(available ? (enabled ? "开启" : "关闭") : "暂无弹幕")
            .accessibilityHint(danmakuSource == .commentPreview ? "轮播本集公开评论" : "按播放进度显示本集弹幕")
            .accessibilityIdentifier("discussion.toggle")
            Button(action: showComments) {
                InteractionButtonIcon(symbol: "text.bubble", count: commentCount)
            }
            .accessibilityLabel("本集评论").accessibilityValue(commentCountValue)
            .accessibilityHint("打开本集评论")
            .accessibilityIdentifier("discussion.comments")
        }.buttonStyle(.plain)
    }
}

private enum EpisodeDanmakuSource: Equatable, EnvironmentKey {
    case inactive, loading, native(total: Int?, minimum: Int), commentPreview
    static let defaultValue: Self = .inactive

    func isAvailable(_ preview: EpisodeCommentPreview?) -> Bool {
        switch self {
        case .inactive: false
        case .loading, .native: true
        case .commentPreview: preview?.hasDisplayableComments == true
        }
    }

    func count(_ preview: EpisodeCommentPreview?) -> Int? {
        switch self {
        case .native(let total, let minimum): total ?? (minimum > 0 ? minimum : nil)
        case .commentPreview: preview?.playableDanmakuCount
        case .inactive, .loading: nil
        }
    }

    var isLowerBound: Bool {
        if case .native(nil, let minimum) = self { return minimum > 0 }
        return false
    }
}

private extension EnvironmentValues {
    var episodeDanmakuSource: EpisodeDanmakuSource {
        get { self[EpisodeDanmakuSource.self] }
        set { self[EpisodeDanmakuSource.self] = newValue }
    }
}

private struct EpisodeDanmakuWindow {
    let episode: DiscussionEpisode
    var pages: [EpisodeDanmakuPage] = []
    var total: Int?
    var minimum = 0
    var items: [EpisodeDanmaku] = []
    var unavailable = false

    func request(at time: Int) -> EpisodeDanmakuAPI.Position? {
        guard let last = pages.last else { return .time(milliseconds: time) }
        if pages.contains(where: { $0.startMs <= time && time < $0.endMs }) {
            if time >= last.endMs - 5_000, let cursor = last.nextCursor { return .cursor(cursor) }
            return nil
        }
        if time >= last.endMs {
            guard let cursor = last.nextCursor else { return nil }
            if time - last.endMs < 5_000 { return .cursor(cursor) }
        }
        return .time(milliseconds: time)
    }

    mutating func receive(_ page: EpisodeDanmakuPage, continuing: Bool) {
        if !continuing { pages.removeAll() }
        pages.append(page)
        pages = Array(pages.suffix(3))
        total = page.totalCount ?? total
        var seen = Set<String>()
        items = pages.flatMap(\.items).filter { seen.insert($0.id).inserted }.sorted { $0.offsetMs < $1.offsetMs }
        minimum = max(minimum, items.count)
        unavailable = false
    }
}

private enum EpisodeCommentPreviewKey: EnvironmentKey {
    static let defaultValue: EpisodeCommentPreview? = nil
}

private enum DiscussionSeriesFavoriteCountKey: EnvironmentKey {
    static let defaultValue: (seriesID: String, count: Int)? = nil
}

extension EnvironmentValues {
    var episodeCommentPreview: EpisodeCommentPreview? {
        get { self[EpisodeCommentPreviewKey.self] }
        set { self[EpisodeCommentPreviewKey.self] = newValue }
    }

    var discussionSeriesFavoriteCount: (seriesID: String, count: Int)? {
        get { self[DiscussionSeriesFavoriteCountKey.self] }
        set { self[DiscussionSeriesFavoriteCountKey.self] = newValue }
    }
}

private struct EpisodeDiscussionPresentation: ViewModifier {
    let episode: DiscussionEpisode?
    let player: AVPlayer?
    let foreground: Bool
    let hideDanmaku: Bool
    let danmakuInsets: EdgeInsets
    @Binding var presented: Bool
    @AppStorage(CommentDanmakuPreference.key) private var enabled = CommentDanmakuPreference.defaultValue
    @State private var result: (episode: DiscussionEpisode, outcome: Outcome)?
    @State private var seriesFavoriteCount: (seriesID: String, count: Int)?
    @State private var retry = 0
    @State private var timeline: EpisodeDanmakuWindow?

    private enum Outcome {
        case preview(EpisodeCommentPreview)
        case restricted
        case failed(String)
    }

    private struct Request: Equatable {
        let episode: DiscussionEpisode?
        let retry: Int
    }

    private var request: Request {
        Request(episode: foreground ? episode : nil, retry: retry)
    }

    private var outcome: Outcome? {
        guard let result, result.episode == episode else { return nil }
        return result.outcome
    }

    private var preview: EpisodeCommentPreview? {
        guard case .preview(let preview) = outcome else { return nil }
        return preview
    }

    private var currentFavoriteCount: (seriesID: String, count: Int)? {
        guard let episode else { return nil }
        if let count = episode.detailFavoriteCount { return (episode.seriesID, count) }
        return seriesFavoriteCount?.seriesID == episode.seriesID ? seriesFavoriteCount : nil
    }

    private var danmakuSource: EpisodeDanmakuSource {
        guard let episode else { return .inactive }
        guard let timeline, timeline.episode == episode else { return .loading }
        if timeline.unavailable { return .commentPreview }
        return timeline.pages.isEmpty ? .loading : .native(total: timeline.total, minimum: timeline.minimum)
    }

    private struct TimelineRequest: Equatable {
        let episode: DiscussionEpisode?
        let player: ObjectIdentifier?
        let enabled: Bool
    }

    func body(content: Content) -> some View {
        content.environment(\.episodeCommentPreview, preview)
        .environment(\.episodeDanmakuSource, danmakuSource)
        .environment(\.discussionSeriesFavoriteCount, currentFavoriteCount)
        .overlay(alignment: .top) {
            if enabled, foreground, !hideDanmaku, !presented, let player {
                Group {
                    if case .native = danmakuSource, let timeline {
                        TimedEpisodeDanmaku(items: timeline.items, player: player)
                    } else if danmakuSource == .commentPreview, let preview, preview.hasDisplayableComments {
                        CommentDanmaku(comments: preview.items, player: player)
                    }
                }.id(episode).padding(danmakuInsets)
                    .allowsHitTesting(false).accessibilityHidden(true).transition(.opacity)
            }
        }
        .task(id: TimelineRequest(episode: foreground && !hideDanmaku ? episode : nil, player: player.map(ObjectIdentifier.init), enabled: enabled)) {
            guard foreground, !hideDanmaku, let episode, let player else { return }
            await followTimeline(for: episode, player: player, enabled: enabled)
        }
        .task(id: request) {
            guard let target = request.episode else { return }
            switch outcome {
            case .preview, .restricted: return
            case .failed, nil: break
            }
            result = nil
            await loadPreview(target)
        }
        .task(id: foreground ? episode?.seriesID : nil) {
            guard foreground, let target = episode, target.detailFavoriteCount == nil,
                  seriesFavoriteCount?.seriesID != target.seriesID,
                  let count = try? await EpisodeDanmakuAPI.shared.favoriteCount(seriesID: target.seriesID),
                  !Task.isCancelled else { return }
            seriesFavoriteCount = (target.seriesID, count)
        }
        .onChange(of: presented) { _, open in
            if open, case .failed = outcome { retry += 1 }
        }
        .sheet(isPresented: $presented) {
            NavigationStack {
                Group {
                    if episode == nil {
                        ContentUnavailableView("当前分集信息暂不可用", systemImage: "text.bubble")
                    } else {
                        switch outcome {
                        case nil:
                            ProgressView("正在加载本集评论")
                        case .failed(let message):
                            ContentUnavailableView {
                                Label("评论暂时无法加载", systemImage: "wifi.exclamationmark")
                            } description: {
                                Text(message)
                            } actions: { Button("重试") { retry += 1 } }
                        case .restricted:
                            ScrollView {
                                ContentUnavailableView("本集评论暂不可读", systemImage: "text.bubble",
                                                       description: Text(EpisodeDiscussionAPI.ReadError.restrictedEpisode.localizedDescription))
                            }
                        case .preview(let preview):
                            commentList(preview)
                        }
                    }
                }
                .scrollBounceBehavior(.always, axes: .vertical)
                .refreshable {
                    if let target = episode { await loadPreview(target, forceRefresh: true) }
                }
                .navigationTitle(episode.map { "第 \($0.number) 集评论" } ?? "本集评论")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { presented = false } } }
                .safeAreaInset(edge: .bottom) {
                    if danmakuSource.isAvailable(preview) {
                        VStack(alignment: .leading, spacing: 4) {
                            Toggle("显示本集弹幕", isOn: $enabled)
                            if case .native = danmakuSource {
                                Text("按本集播放时间显示").font(.caption).foregroundStyle(.secondary)
                                    .accessibilityIdentifier("discussion.timelineSource")
                            } else if danmakuSource == .commentPreview {
                                Text("时间轴弹幕暂不可用，当前轮播公开评论。").font(.caption).foregroundStyle(.secondary)
                            }
                        }.font(.subheadline).padding(.horizontal).padding(.vertical, 8).background(.bar)
                    }
                }
            }.presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
        }
    }

    @MainActor
    private func followTimeline(for target: DiscussionEpisode, player: AVPlayer, enabled: Bool) async {
        var window = EpisodeDanmakuWindow(episode: target)
        if let timeline, timeline.episode == target, !timeline.unavailable { window = timeline }
        if !enabled, !window.pages.isEmpty { return }
        let (times, continuation) = AsyncStream<CMTime>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let observer = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 1), queue: .main) { time in
            continuation.yield(time)
        }
        defer { player.removeTimeObserver(observer); continuation.finish() }
        continuation.yield(player.currentTime())
        for await time in times {
            guard !Task.isCancelled else { return }
            let seconds = time.seconds
            if seconds.isFinite, seconds >= 0, seconds < Double(Int32.max),
               let position = window.request(at: Int(seconds * 1_000)) {
                do {
                    let page = try await EpisodeDanmakuAPI.shared.page(seriesID: target.seriesID, episodeID: target.episodeID, position: position)
                    try Task.checkCancellation()
                    if case .cursor = position {
                        guard page.endMs > (window.pages.last?.endMs ?? 0) else { return }
                        window.receive(page, continuing: true)
                    } else {
                        window.receive(page, continuing: false)
                    }
                    timeline = window
                    if !enabled { return }
                } catch {
                    guard !Task.isCancelled else { return }
                    window.unavailable = true
                    timeline = window
                    return
                }
            }
        }
    }

    @ViewBuilder
    private func commentList(_ preview: EpisodeCommentPreview) -> some View {
        if !preview.hasDisplayableComments {
            ScrollView {
                if preview.totalCount == 0 {
                    ContentUnavailableView("本集暂无公开评论", systemImage: "text.bubble")
                } else {
                    ContentUnavailableView("官网未返回可读评论", systemImage: "text.bubble",
                                           description: preview.totalCount.map { Text("官网显示共 \($0) 条评论。") })
                }
            }
        } else {
            List {
                Section {
                    ForEach(preview.items) { entry in
                        VStack(alignment: .leading, spacing: 5) {
                            if !entry.author.isEmpty { Text(entry.author).font(.caption).foregroundStyle(.secondary) }
                            Text(entry.text).font(.body).textSelection(.enabled)
                        }.padding(.vertical, 4)
                    }
                } header: {
                    if let total = preview.totalCount, total > preview.previewCount {
                        Text("共 \(total) 条评论 · 官网公开预览 \(preview.previewCount) 条")
                    } else {
                        Text("官方播放页公开评论 · \(preview.previewCount) 条")
                    }
                }
            }.listStyle(.plain)
        }
    }

    private func loadPreview(_ target: DiscussionEpisode, forceRefresh: Bool = false) async {
        do {
            let preview = try await EpisodeDiscussionAPI.preview(seriesID: target.seriesID, episodeID: target.episodeID, forceRefresh: forceRefresh)
            guard !Task.isCancelled, episode == target else { return }
            if let count = preview.seriesFavoriteCount { seriesFavoriteCount = (target.seriesID, count) }
            result = (target, .preview(preview))
        } catch {
            guard !Task.isCancelled, episode == target else { return }
            if error as? EpisodeDiscussionAPI.ReadError == .restrictedEpisode {
                result = (target, .restricted)
            } else {
                let message = (error as? EpisodeDiscussionAPI.ReadError)?.errorDescription ?? "请检查网络后重试。"
                result = (target, .failed(message))
            }
        }
    }
}

extension View {
    func episodeDiscussion(_ episode: DiscussionEpisode?, player: AVPlayer?, foreground: Bool,
                           hideDanmaku: Bool = false, danmakuInsets: EdgeInsets = EdgeInsets(top: 68, leading: 0, bottom: 0, trailing: 0),
                           presented: Binding<Bool>) -> some View {
        modifier(EpisodeDiscussionPresentation(episode: episode, player: player,
                                               foreground: foreground, hideDanmaku: hideDanmaku,
                                               danmakuInsets: danmakuInsets, presented: presented))
    }
}

struct CommentDanmaku: View {
    let comments: [EpisodeComment]
    let player: AVPlayer
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(CommentDanmakuPreference.fontSizeKey) private var fontSize: CommentDanmakuPreference.FontSize = .standard
    @AppStorage(CommentDanmakuPreference.scrollSpeedKey) private var scrollSpeed: CommentDanmakuPreference.ScrollSpeed = .standard
    var body: some View {
        let labels = ForEach(comments) { comment in
            Text(verbatim: String(comment.singleLineText.prefix(70)))
                .font(.system(size: fontSize.points, weight: .semibold)).foregroundStyle(.white)
                .fixedSize().shadow(color: .black, radius: 1.5, y: 1)
                .padding(2).tag(comment.id)
        }
        let lanes = min(reduceMotion ? 1 : 3, comments.count)
        let laneHeight = fontSize.points + 11
        DanmakuAnimation(player: player, minimumInterval: reduceMotion ? 0.5 : nil,
                         speed: scrollSpeed.multiplier) { frame in
            let placements = Self.placements(at: frame, commentCount: comments.count, reduceMotion: reduceMotion)
            Canvas { context, size in
                for placement in placements {
                    let id = comments[placement.commentIndex].id
                    guard let label = context.resolveSymbol(id: id) else { continue }
                    let positionX = placement.x(in: size.width, labelWidth: label.size.width)
                    context.draw(label, at: CGPoint(x: positionX, y: CGFloat(placement.lane) * laneHeight),
                                 anchor: .topLeading)
                }
            } symbols: { labels }
            .frame(height: CGFloat(lanes) * laneHeight + 2).clipped()
        }
    }

    struct Placement: Equatable {
        let commentIndex: Int
        let lane: Int
        let phase: Double?

        func x(in width: CGFloat, labelWidth: CGFloat) -> CGFloat {
            guard let phase else { return 12 }
            let entryX = width - min(labelWidth, 44)
            return entryX - phase * (entryX + labelWidth + 12)
        }
    }

    static func placements(at frame: DanmakuPlaybackClock.Frame, commentCount: Int, reduceMotion: Bool) -> [Placement] {
        let lanes = min(reduceMotion ? 1 : 3, commentCount)
        guard frame.mediaTime != nil, lanes > 0 else { return [] }
        let spacing = reduceMotion ? 6.0 : 10.0 / Double(lanes)
        let latest = Int(frame.elapsed / spacing)
        return (max(0, latest - lanes + 1)...latest).map { index in
            let phase = reduceMotion ? nil : (frame.elapsed - Double(index) * spacing) / (spacing * Double(lanes))
            return Placement(commentIndex: index % commentCount, lane: index % lanes, phase: phase)
        }
    }
}
