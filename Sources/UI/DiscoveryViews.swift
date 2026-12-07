import SwiftUI
import UIKit

private struct CatalogColumns<Controls: View, Results: View>: View {
    let spacing: CGFloat
    @ViewBuilder var controls: Controls
    @ViewBuilder var results: Results

    var body: some View {
        GeometryReader { geometry in
            let wide = geometry.size.width >= 640 || (geometry.size.width >= 600 && geometry.size.width > geometry.size.height)
            HStack(alignment: .top, spacing: 0) {
                if wide {
                    ScrollView {
                        VStack(alignment: .leading, spacing: spacing) { controls }
                            .padding(.horizontal, 16).padding(.vertical, 12)
                    }.frame(width: min(340, geometry.size.width * 0.44))
                    Divider()
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: spacing) {
                        if !wide { controls }
                        results
                    }
                    .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 24)
                }
            }
        }
    }
}

struct HomeView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var library: LibraryStore
    @ObservedObject private var account = AccountService.shared
    @StateObject private var loader = CatalogLoader(
        initialCacheKey: AccountService.shared.guessFeedAccess.historyKey.map { "home.guess." + $0 }
    )
    @State private var feed = "guess"
    @State private var guessPager: GuessPager?
    @State private var playbackRequest: PlaybackRequest?
    @Environment(\.scenePhase) private var scenePhase
    /// 刷剧: the full-screen feed of the same list in the card layouts, kept across launches.
    @AppStorage("home.feedMode") private var feedMode = false
    private let feeds = [("guess", "推荐"), ("recommend", "热度精选"), ("latest", "最新短剧"), ("comic", "漫剧榜单")]
    private var recentHistory: [LibraryEntry] { library.visibleHistory(owner: account.historyOwner, cloud: account.history) }
    private var gridDramas: [Drama] {
        let featuredCount = model.theme == .warm ? 1 : model.theme == .cards ? 3 : 0
        return Array(loader.dramas.dropFirst(featuredCount))
    }

    var body: some View {
        Group {
            if model.appearance == .immersive || feedMode {
                ImmersiveFeed(loader: loader, feed: $feed, feeds: [("guess", "推荐"), ("recommend", "热度"), ("latest", "最新"), ("comic", "漫剧")],
                              loadMore: { load() }, refresh: refresh, canRefresh: canRequestFeed,
                              exit: model.appearance == .immersive ? nil : { feedMode = false }).toolbar(.hidden, for: .navigationBar)
            } else {
                classicHome.appBackground(model.appearance).tabRoot(model.appearance)
                    .onAppear { loader.anchorID = nil; loader.setCoverPrefetchEnabled(true) }
                    .playbackDestination($playbackRequest)
            }
        }
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .task { revalidate() }
        .onChange(of: scenePhase) { _, phase in if phase == .active { revalidate() } }
        .onChange(of: feed) { _, _ in start() }
        // Login, logout or switching account changes whose feed 猜你喜欢 shows.
        .onChange(of: account.guessFeedAccess) { _, _ in if feed == "guess" { revalidate() } }
    }

    private var feedModeButton: some View {
        Button { feedMode = true } label: { HeaderIcon(symbol: "play.rectangle.on.rectangle") }.buttonStyle(.plain)
            .accessibilityLabel("全屏刷剧").accessibilityIdentifier("home.feedMode")
    }

    private var classicHome: some View {
        CatalogColumns(spacing: 22) {
            HStack(spacing: 10) {
                Image("BrandLogo").resizable().scaledToFit().frame(width: 40, height: 40).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) { Text("红果剧场").font(.title2.bold()).foregroundStyle(model.appearance.ink); Text("好故事，随时接着看").font(.caption).foregroundStyle(model.appearance.muted) }
                Spacer()
                feedModeButton
            }
            SearchEntry()
            if let first = loader.dramas.first, model.appearance == .warm {
                featured(first).onAppear { loader.itemAppeared(first) { load() } }
            }
            if !recentHistory.isEmpty { continueWatching }
        } results: {
            feedSelector
            if model.appearance == .cards && !loader.dramas.isEmpty {
                ranking.onAppear { if let last = loader.dramas.prefix(3).last { loader.itemAppeared(last) { load() } } }
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: model.appearance == .warm ? 104 : 145), spacing: 12)], alignment: .leading, spacing: 20) {
                ForEach(gridDramas) { drama in NavigationLink { DetailView(drama: drama) } label: { DramaPoster(drama: drama) }.buttonStyle(.plain).accessibilityIdentifier("home.grid.\(drama.id)").onAppear { loader.itemAppeared(drama) { load() } } }
            }
            if loader.dramas.isEmpty && !loader.isLoading && loader.error == nil {
                EmptyStateView(symbol: "sparkles.tv", title: canRequestFeed ? "这一页暂时没有剧集" : "账号待验证",
                               message: canRequestFeed ? "可以刷新，或切换上方的内容类型。" : "账号验证后可加载推荐，也可先浏览其他分类。")
            }
            if canRequestFeed { LoadMoreView(loader: loader) { load(reset: loader.dramas.isEmpty) } }
        }
        .scrollBounceBehavior(.always, axes: .vertical)
        .refreshable { await refresh() }
        .overlay(alignment: .top) { CatalogRefreshError(message: loader.refreshError) }
    }

    private var feedSelector: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 9) {
                ForEach(feeds, id: \.0) { value, name in
                    ChoiceChip(title: name, selected: feed == value) { feed = value }.id(value)
                }
            }
        }
    }

    /// The card opens the detail page and 立即播放 plays; the two are siblings so neither swallows the other's taps,
    /// and the cover cannot reach past the card (it used to cover the search bar above).
    private func featured(_ drama: Drama) -> some View {
        let shape = RoundedRectangle(cornerRadius: 20)
        return ZStack(alignment: .bottomTrailing) {
            NavigationLink { DetailView(drama: drama) } label: {
                ZStack(alignment: .bottomLeading) {
                    RemoteImage(address: drama.coverURL, priority: .high) { model.appearance.soft }
                    LinearGradient(colors: [.clear, .black.opacity(0.86)], startPoint: .top, endPoint: .bottom)
                    VStack(alignment: .leading, spacing: 7) {
                        Text("今日推荐").font(.caption.weight(.semibold)).foregroundStyle(.white.opacity(0.85))
                        Text(drama.title).font(.title3.bold()).foregroundStyle(.white).lineLimit(2)
                        Text(drama.episodeCount > 0 ? "全 \(drama.episodeCount) 集" : "精彩短剧").font(.caption).foregroundStyle(.white.opacity(0.8))
                    }.padding(18).padding(.trailing, 110)
                }.frame(height: 210).frame(maxWidth: .infinity).clipShape(shape).contentShape(shape)
            }.buttonStyle(.plain).accessibilityIdentifier("home.featured.\(drama.id)")
            Button { model.play(drama) { playbackRequest = $0 } } label: {
                Label("立即播放", systemImage: "play.fill").font(.caption.bold()).padding(.horizontal, 13).padding(.vertical, 10)
                    .background(.white, in: Capsule()).foregroundStyle(Color(hex: 0xA9341F))
            }.buttonStyle(.plain).padding(18).accessibilityIdentifier("home.featured.play")
        }.frame(height: 210).clipShape(shape)
    }

    private var continueWatching: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack { SectionHeading(title: "继续观看", subtitle: account.historyOwner == nil ? "本机" : ""); NavigationLink("全部") { PlayHistoryView() }.font(.caption).foregroundStyle(model.appearance.muted) }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(Array(recentHistory.prefix(8))) { entry in
                        LibraryDramaCard(drama: entry.drama, onResolved: library.updateDramaMetadata) { drama in
                            Button { model.play(drama, resume: entry) { playbackRequest = $0 } } label: {
                                HStack(spacing: 11) {
                                    PosterView(drama: drama, ratio: 0.8).frame(width: 57)
                                    VStack(alignment: .leading, spacing: 7) { Text(drama.title).font(.subheadline.weight(.semibold)).foregroundStyle(model.appearance.ink).lineLimit(2); Text(entry.progressLabel ?? "").font(.caption).foregroundStyle(model.appearance.muted); Label(entry.seriesCompleted ? "重看末集" : "接着看", systemImage: "play.fill").font(.caption.weight(.semibold)).foregroundStyle(model.appearance.accent) }.frame(maxWidth: .infinity, alignment: .leading)
                                }.padding(12).frame(width: 264).background(model.appearance.surface, in: RoundedRectangle(cornerRadius: 16))
                            }.buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }

    private var ranking: some View {
        VStack(alignment: .leading, spacing: 13) {
            SectionHeading(title: feed == "guess" ? "为你推荐" : "热度榜", subtitle: feed == "guess" ? "猜你喜欢" : "大家都在追")
            ForEach(Array(loader.dramas.prefix(3).enumerated()), id: \.element.id) { index, drama in
                NavigationLink { DetailView(drama: drama) } label: { HStack(spacing: 12) { Text("\(index + 1)").font(.title2.bold().italic()).foregroundStyle(model.appearance.accent).frame(width: 24); Text(drama.title).font(.subheadline.weight(.medium)).foregroundStyle(model.appearance.ink).lineLimit(1); Spacer(); Image(systemName: "chevron.right").font(.caption).foregroundStyle(model.appearance.muted) }.frame(minHeight: 38).contentShape(Rectangle()) }.buttonStyle(.plain).accessibilityIdentifier("home.ranking.\(drama.id)")
            }
        }.padding(16).background(model.appearance.surface, in: RoundedRectangle(cornerRadius: 18))
    }

    private var cacheKey: String? {
        if feed != "guess" { return "home." + feed }
        return account.guessFeedAccess.historyKey.map { "home.guess." + $0 }
    }

    private var canRequestFeed: Bool { feed != "guess" || account.guessFeedAccess.canRequest }

    private func revalidate() {
        if loader.cacheKey != cacheKey { start() }
        else if !canRequestFeed { if loader.isLoading { loader.cancel() } }
        else if loader.needsRevalidation { load(inPlace: true) }
    }

    private func start() {
        switch loader.restore(key: cacheKey) {
        case .fresh: break
        case .stale: load(inPlace: true)
        case .none: load(reset: true)
        }
    }

    private func refresh() async {
        guard canRequestFeed else { return }
        if loader.cacheKey != cacheKey { loader.restore(key: cacheKey) }
        await load(inPlace: true, refreshing: true)?.value
    }

    @discardableResult
    private func load(reset: Bool = false, inPlace: Bool = false, refreshing: Bool = false) -> Task<Void, Never>? {
        guard canRequestFeed, loader.cacheKey == cacheKey else { return nil }
        if let pending = loader.pendingRefresh, refreshing { return pending }
        let selected = feed
        guard selected == "guess" else {
            let cachedPrefix = loader.restoredSnapshot?.dramas
            return loader.load(reset: reset, inPlace: inPlace, refreshing: refreshing) {
                try await DramaAPI.shared.home(feed: selected, offset: $0, cachedPrefix: cachedPrefix)
            }
        }
        let access = account.guessFeedAccess
        guard let historyKey = access.historyKey else { return nil }
        let owner = access.owner
        let pager: GuessPager
        if !reset, !inPlace, let guessPager, guessPager.owner == owner {
            pager = guessPager
        } else {
            pager = GuessPager(owner: owner, previous: guessPager, history: .shared, historyKey: historyKey,
                               fetch: { try await AccountService.shared.guessBatch(owner: owner, cursor: $0) },
                               direct: { try await AccountService.shared.guessBatch(owner: owner, cursor: $0, direct: true) })
        }
        return loader.load(reset: reset, inPlace: inPlace, refreshing: refreshing) { offset in
            let page = try await pager.next()
            try Task.checkCancellation()
            guard account.guessFeedAccess == access else { throw CancellationError() }
            guessPager = pager
            return DramaPage(dramas: page.dramas, hasMore: page.hasMore, nextOffset: offset + 1)
        }
    }
}

/// 沉浸暗场首页：一屏一部，上下滑动切换（对齐 Android ImmersiveHome）。
private struct ImmersiveFeed: View {
    private struct PreviewDiscussion {
        var id = UUID()
        let drama: Drama
        var episode: Episode?
        var error: String?
    }

    @ObservedObject var loader: CatalogLoader
    @Binding var feed: String
    let feeds: [(String, String)]
    let loadMore: () -> Void
    let refresh: () async -> Void
    let canRefresh: Bool
    /// Back to the card layout, for themes whose home is not this feed.
    var exit: (() -> Void)? = nil
    @EnvironmentObject private var model: AppModel
    @State private var current: String?
    @State private var direction = 1
    @State private var detailDrama: Drama?
    @State private var playbackRequest: PlaybackRequest?
    @State private var discussion: PreviewDiscussion?
    @AppStorage(PortraitVideoPosition.key) private var portraitVideoPosition: PortraitVideoPosition = .center
    @StateObject private var preview = FeedPreview()
    @State private var visible = false
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        GeometryReader { outer in
            let insets = outer.safeAreaInsets
            let canvas = CGSize(width: outer.size.width + insets.leading + insets.trailing,
                                height: outer.size.height + insets.top + insets.bottom)
            let layout = PlaybackPictureLayout(canvas: canvas, insets: insets, position: portraitVideoPosition, context: .feed)
            let drawerHeight = discussion == nil ? 0 : EpisodeCommentsPanel.height(in: outer.size.height)
            let videoHeight = discussion == nil ? canvas.height : max(0, canvas.height - drawerHeight - insets.bottom)
            ZStack(alignment: .top) {
                Color.black
                VStack(spacing: 0) {
                    pages(layout: layout, videoHeight: videoHeight)
                        .frame(width: canvas.width, height: canvas.height)
                        .frame(height: videoHeight, alignment: .top)
                        .clipped()
                        .allowsHitTesting(discussion == nil)
                        .accessibilityHidden(discussion != nil)
                        .overlay {
                            if discussion != nil {
                                Color.clear.accessibilityElement(children: .ignore)
                                    .accessibilityLabel("试播画面")
                                    .accessibilityAddTraits(.isImage)
                                    .accessibilityIdentifier("immersive.commentVideo")
                            }
                        }
                    if let discussion {
                        VStack(spacing: 0) {
                            commentsDrawer(discussion)
                                .frame(height: drawerHeight)
                                .padding(.leading, insets.leading)
                                .padding(.trailing, insets.trailing)
                            EpisodeCommentsPanel.footerBackground.frame(height: insets.bottom)
                        }
                        .background(EpisodeCommentsPanel.footerBackground)
                        .transition(.move(edge: .bottom))
                        .task(id: feedActive ? discussion.id : nil) {
                            if feedActive { await loadCommentsEpisode(discussion) }
                        }
                    }
                }
                if discussion == nil {
                    if isLast, let banner, loader.refreshError == nil {
                        endBanner(banner).padding(.top, insets.top + 64)
                    }
                    VStack(spacing: 4) {
                        topBar
                        CatalogRefreshError(message: loader.refreshError, overVideo: true)
                    }
                    .padding(.top, insets.top).padding(.leading, insets.leading).padding(.trailing, insets.trailing)
                    .opacity(preview.holding ? 0.14 : 1)
                    .animation(.easeOut(duration: 0.2), value: preview.holding)
                }
            }.ignoresSafeArea(.container)
        }
        .toolbar(discussion == nil ? .automatic : .hidden, for: .tabBar)
        .navigationDestination(item: $detailDrama) { DetailView(drama: $0) }
        .playbackDestination($playbackRequest)
        .onChange(of: discussion == nil) { _, closed in if closed && preview.ended { continueAfterPreview() } }
        .onChange(of: current) { old, id in
            guard let id else { return }
            if let discussion, discussion.drama.id != id { closeComments() }
            if let old, let before = loader.dramas.firstIndex(where: { $0.id == old }),
               let after = loader.dramas.firstIndex(where: { $0.id == id }) { direction = after < before ? -1 : 1 }
            loader.anchorID = id
            syncPreview()
        }
        // Not swiping on: when episode 1 ends, the drama continues with episode 2 in the full player.
        .onChange(of: preview.ended) { _, ended in if ended { continueAfterPreview() } }
        .onChange(of: loader.dramas.first?.id) { _, id in
            closeComments()
            direction = 1; current = id; syncPreview()
        }
        .onChange(of: feed) { _, _ in closeComments() }
        .onChange(of: loader.dramas.count) { _, _ in syncPreview() }
        .onChange(of: model.speed) { _, _ in syncPreview() }
        .onChange(of: model.quality) { _, _ in syncPreview() }
        // Only the visible, foreground feed plays: pushing a page, switching tab, opening the full player or
        // backgrounding releases the preview, and coming back starts the current page again.
        .onAppear { loader.setCoverPrefetchEnabled(false); visible = true; model.feedOnScreen = true; syncPreview() }
        .onDisappear {
            visible = false; discussion = nil; model.feedOnScreen = false
            model.refreshSystemAppearance(); preview.stop()
        }
        .onChange(of: model.playback == nil) { _, _ in syncPreview() }
        .onChange(of: detailDrama?.id) { _, _ in syncPreview() }
        .onChange(of: playbackRequest == nil) { _, _ in syncPreview() }
        .onChange(of: scenePhase) { _, _ in syncPreview() }
    }

    private func pages(layout: PlaybackPictureLayout, videoHeight: CGFloat) -> some View {
        ScrollView(.vertical) {
            LazyVStack(spacing: 0) {
                if loader.dramas.isEmpty {
                    placeholder.frame(width: layout.canvas.width, height: layout.canvas.height)
                } else {
                    ForEach(Array(loader.dramas.enumerated()), id: \.element.id) { index, drama in
                        page(drama, index: index, layout: layout, videoHeight: videoHeight)
                            .id(drama.id)
                    }
                }
            }
            .scrollTargetLayout()
            .background {
                FeedNavigationSwipe(canNavigate: canNavigate) { direction in
                    guard canNavigate(direction) else { return }
                    if direction == .left { detailDrama = loader.dramas[index] }
                    else { exit?() }
                }
            }
        }
        .scrollTargetBehavior(.paging)
        .scrollBounceBehavior(.always, axes: .vertical)
        .scrollIndicators(.hidden)
        .scrollPosition(id: $current, anchor: .top)
        .scrollDisabled(discussion != nil)
        .feedScrollActivity { moving in
            preview.setScrolling(moving)
            if !moving { syncPreview(); if preview.ended { continueAfterPreview() } }
        }
        .refreshable { await refresh() }
        .accessibilityIdentifier("immersive_feed")
        .episodeDiscussion(discussionEpisode, player: preview.player, foreground: feedActive,
                           hideDanmaku: discussion != nil || preview.isScrolling || (current != nil && preview.dramaID != current),
                           danmakuZone: layout.danmakuZone(around: layout.portraitWideFrame(for: preview.videoSize)),
                           presented: .constant(false))
    }

    private func page(_ drama: Drama, index: Int, layout: PlaybackPictureLayout, videoHeight: CGFloat) -> some View {
        let commentsOpen = discussion?.drama.id == drama.id
        let topInset = commentsOpen ? layout.insets.top : 0
        let pictureHeight = commentsOpen ? max(0, videoHeight - topInset) : layout.canvas.height
        let pictureLayout = commentsOpen
            ? PlaybackPictureLayout(canvas: CGSize(width: layout.canvas.width, height: pictureHeight),
                                    insets: EdgeInsets(), position: .center, context: .feed)
            : layout
        return ImmersivePage(drama: drama, index: index, layout: pictureLayout, preview: preview,
                             selected: self.index == index, commentsOpen: commentsOpen,
                             openDetails: { detailDrama = drama }, openComments: { showComments(drama) },
                             presentPlayback: presentPlayback, openPlayback: { openFullPlayback(drama) },
                             retryPreview: { if preview.dramaID == drama.id { syncPreview() } })
            .frame(width: layout.canvas.width, height: pictureHeight)
            .clipped()
            .padding(.top, topInset)
            .frame(width: layout.canvas.width, height: layout.canvas.height, alignment: .top)
    }

    private var discussionEpisode: DiscussionEpisode? {
        guard let detail = preview.detail, isCurrent(detail.drama), let episode = detail.episodes.first else { return nil }
        return DiscussionEpisode(seriesID: detail.drama.id, episodeID: episode.id, number: episode.index,
                                 detailFavoriteCount: detail.favoriteCount)
    }

    private func showComments(_ drama: Drama) {
        guard discussion == nil, !preview.isScrolling, isCurrent(drama) else { return }
        preview.endHold()
        let episode = preview.dramaID == drama.id ? preview.detail?.episodes.first : nil
        withAnimation(.easeInOut(duration: 0.25)) {
            discussion = PreviewDiscussion(drama: drama, episode: episode)
        }
    }

    private func closeComments() {
        guard discussion != nil else { return }
        withAnimation(.easeInOut(duration: 0.25)) { discussion = nil }
    }

    private func isCurrent(_ drama: Drama) -> Bool {
        feedActive && loader.dramas.indices.contains(index) && loader.dramas[index].id == drama.id
    }

    private func loadCommentsEpisode(_ request: PreviewDiscussion) async {
        guard request.episode == nil, isCurrent(request.drama) else { return }
        do {
            let detail = try await DramaDetails.load(request.drama)
            try Task.checkCancellation()
            guard discussion?.id == request.id, isCurrent(request.drama) else { return }
            guard detail.drama.id == request.drama.id, let first = detail.episodes.first else {
                throw HGError.message("暂时没有可查看评论的试播分集。")
            }
            discussion?.episode = first
        } catch {
            guard !Task.isCancelled, discussion?.id == request.id, isCurrent(request.drama) else { return }
            discussion?.error = friendlyError(error)
        }
    }

    @ViewBuilder private func commentsDrawer(_ request: PreviewDiscussion) -> some View {
        if let episode = request.episode {
            EpisodeCommentsPanel(seriesID: request.drama.id, episodeID: episode.id, episodeNumber: episode.index,
                                 onClose: closeComments)
        } else {
            EpisodeCommentsDrawer(canRefresh: request.error != nil, onRefresh: retryCommentsEpisode, onClose: closeComments) {
                Group {
                    if let error = request.error {
                        EpisodeCommentsLoadFailure(message: error, onRetry: retryCommentsEpisode)
                    } else {
                        ProgressView("正在获取试播分集…")
                    }
                }
                .padding(.horizontal, 16)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func retryCommentsEpisode() {
        discussion?.error = nil
        discussion?.id = UUID()
    }

    private var feedActive: Bool {
        visible && scenePhase == .active && model.playback == nil && playbackRequest == nil && detailDrama == nil
    }

    private func syncPreview() {
        guard feedActive, loader.dramas.indices.contains(index) else { preview.stop(); return }
        let index = self.index
        let neighbors = [direction, direction * 2, -direction].compactMap { step in
            loader.dramas.indices.contains(index + step) ? loader.dramas[index + step] : nil
        }
        let debounce: Bool
        if #available(iOS 18, *) { debounce = false } else { debounce = true }
        preview.select(loader.dramas[index], quality: model.quality, speed: model.speed, following: neighbors, debounce: debounce)
        if !preview.isScrolling { prefetch() }
    }

    private func continueAfterPreview() {
        guard feedActive, discussion == nil, model.autoNext,
              !preview.isScrolling, loader.dramas.indices.contains(index),
              let detail = preview.detail, loader.dramas[index].id == detail.drama.id else { return }
        if detail.episodes.count > 1 {
            if let request = preview.handoff(index: 1) { presentPlayback(request) }
        } else if loader.dramas.indices.contains(index + 1) {
            withAnimation(.easeInOut(duration: 0.3)) { current = loader.dramas[index + 1].id }
        }
    }

    private func presentPlayback(_ request: PlaybackRequest) {
        guard feedActive, discussion == nil else { return }
        playbackRequest = request
    }

    private func openFullPlayback(_ drama: Drama) {
        guard isCurrent(drama), discussion == nil else { return }
        model.openPlayback(drama, canPresent: { isCurrent(drama) && discussion == nil }, present: presentPlayback)
    }

    private var index: Int { current.flatMap { id in loader.dramas.firstIndex { $0.id == id } } ?? 0 }
    private var isLast: Bool { index >= loader.dramas.count - 1 }

    private func canNavigate(_ direction: HorizontalSwipeDirection) -> Bool {
        feedActive && discussion == nil
            && !preview.holding && (direction == .left ? loader.dramas.indices.contains(index) : exit != nil)
    }

    private func prefetch() {
        if index >= loader.dramas.count - 3 && loader.hasMore && loader.error == nil && !loader.isLoading { loadMore() }
    }

    private var topBar: some View {
        HStack(spacing: 0) {
            ZStack {
                if let exit {
                    Button(action: exit) { AppControlIcon(name: "square.grid.2x2") }
                        .accessibilityLabel("返回卡片首页").accessibilityIdentifier("immersive_exit")
                }
            }.frame(width: 44, height: 44)
            GeometryReader { region in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(feeds, id: \.0) { value, name in
                            let selected = feed == value
                            Button { feed = value } label: {
                                Text(name).font(.system(size: selected ? 17 : 16, weight: selected ? .bold : .medium))
                                    .foregroundStyle(.white.opacity(selected ? 1 : 0.7)).fixedSize()
                                    .frame(minWidth: 44, minHeight: 44)
                                    .overlay(alignment: .bottom) {
                                        if selected { Capsule().fill(.white).frame(width: 18, height: 3).padding(.bottom, 2) }
                                    }
                                    .contentShape(Rectangle())
                            }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
                        }
                    }.frame(minWidth: region.size.width)
                }
            }.frame(height: 44)
            NavigationLink { SearchView() } label: { AppControlIcon(name: "magnifyingglass") }
                .frame(width: 44, height: 44)
                .accessibilityLabel("搜索")
        }.foregroundStyle(.white).padding(.horizontal, 8).padding(.top, 2)
            .shadow(color: .black.opacity(0.85), radius: 3, y: 1)
    }

    @ViewBuilder private var placeholder: some View {
        if loader.isLoading {
            HStack(spacing: 12) { ProgressView().tint(.white); Text("正在准备推荐…").font(.subheadline).foregroundStyle(.white.opacity(0.8)) }
        } else {
            VStack(spacing: 12) {
                Text(canRefresh ? loader.error ?? "这一组暂时没有剧集" : "账号验证后可加载推荐")
                    .font(.subheadline).foregroundStyle(.white).multilineTextAlignment(.center)
                if canRefresh {
                    Button("重新加载") { Task { await refresh() } }.buttonStyle(.bordered).tint(.white)
                }
            }.padding(24)
        }
    }

    private var banner: (String, String?, () -> Void)? {
        if loader.dramas.isEmpty || loader.isRefreshing { return nil }
        if let error = loader.error { return (error, "重试", loadMore) }
        if loader.isLoading { return ("正在加载更多…", nil, {}) }
        if !loader.hasMore && canRefresh { return ("已经看到最后一部了", nil, {}) }
        return nil
    }

    private func endBanner(_ banner: (String, String?, () -> Void)) -> some View {
        HStack(spacing: 4) {
            Text(banner.0).font(.footnote).foregroundStyle(.white).lineLimit(2).padding(.vertical, 8)
            if let action = banner.1 { Button(action, action: banner.2).font(.footnote.weight(.semibold)).foregroundStyle(Color(hex: 0xFFC56B)) }
        }.padding(.leading, 16).padding(.trailing, banner.1 == nil ? 16 : 8).frame(minHeight: 40)
            .background(.black.opacity(0.62), in: RoundedRectangle(cornerRadius: 20)).padding(.horizontal, 24)
    }
}

private struct CatalogRefreshButton<Icon: View>: View {
    let title: String
    let busy: Bool
    var enabled = true
    let action: () async -> Void
    @ViewBuilder let icon: () -> Icon

    var body: some View {
        Button { Task { await action() } } label: {
            icon().opacity(busy ? 0 : 1)
                .overlay { if busy { ProgressView().tint(.primary) } }
        }
        .buttonStyle(.plain)
        .disabled(busy || !enabled)
        .accessibilityLabel(title)
        .accessibilityValue(busy ? "正在刷新" : "")
    }
}

private struct CatalogRefreshError: View {
    @EnvironmentObject private var model: AppModel
    let message: String?
    var overVideo = false

    var body: some View {
        if let message {
            Text(message)
                .font(.footnote)
                .multilineTextAlignment(.center)
                .foregroundStyle(overVideo ? .white : model.appearance.ink)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(overVideo ? .black.opacity(0.8) : model.appearance.surface, in: RoundedRectangle(cornerRadius: 12))
                .padding(.horizontal, 20)
                .allowsHitTesting(false)
                .accessibilityAddTraits(.updatesFrequently)
        }
    }
}

private extension View {
    @ViewBuilder func feedScrollActivity(_ changed: @escaping (Bool) -> Void) -> some View {
        if #available(iOS 18, *) {
            onScrollPhaseChange { _, phase in
                if phase != .tracking { changed(phase != .idle) }
            }
        } else { self }
    }
}

private struct ImmersivePage: View {
    let drama: Drama
    let index: Int
    let layout: PlaybackPictureLayout
    @ObservedObject var preview: FeedPreview
    let selected: Bool
    let commentsOpen: Bool
    let openDetails: () -> Void
    let openComments: () -> Void
    let presentPlayback: (PlaybackRequest) -> Void
    let openPlayback: () -> Void
    let retryPreview: () -> Void
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var library: LibraryStore
    @ObservedObject private var account = AccountService.shared
    @State private var summaryExpanded = false
    private var insets: EdgeInsets { layout.insets }
    private var roomy: Bool { layout.canvas.height >= 640 }

    var body: some View {
        let frame = active && preview.rendered ? nil : preview.firstFrame(for: drama, quality: model.quality)
        let videoSize = active && preview.videoSize != .zero ? preview.videoSize : frame?.size ?? .zero
        let picture = layout.portraitWideFrame(for: videoSize)
        let dockInteractions = layout.overlapsInteractionColumn(picture)
        let pictureCenter = CGPoint(x: picture?.midX ?? layout.canvas.width / 2,
                                    y: picture?.midY ?? layout.canvas.height / 2)
        ZStack(alignment: .bottomLeading) {
            Color.black.task(id: PlaybackTarget(drama, quality: model.quality).key) {
                await preview.restoreFirstFrame(for: drama, quality: model.quality)
            }
            if frame == nil && !(active && preview.rendered) {
                RemoteImage(address: drama.coverURL) {
                    LinearGradient(colors: [Color(hex: 0x3A2A26), Color(hex: 0x141416)], startPoint: .top, endPoint: .bottom)
                }.allowsHitTesting(false).accessibilityHidden(true)
            }
            if let frame {
                VideoFrameView(image: frame).playbackPictureFrame(layout.frame(for: frame.size))
            }
            if active, let player = preview.player {
                PlayerLayerView(player: player) { host in preview.markRendered(player, host: host) }
                    .playbackPictureFrame(layout.frame(for: videoSize))
                    .opacity(preview.rendered ? 1 : 0)
            }
            if !commentsOpen {
                if active && preview.failed {
                    FeedGestureView(tap: retryPreview).overlay {
                        Label("重试播放", systemImage: "arrow.clockwise").foregroundStyle(.white)
                            .position(pictureCenter)
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                } else if active, let player = preview.player {
                    FeedGestureView(preview: preview, player: player, picture: picture, statusTopInset: insets.top + 64,
                                    statusTrailingInset: insets.trailing + 20, restoredSpeed: PlaybackSpeed.label(model.speed))
                        .id(ObjectIdentifier(player))
                }
                if active && preview.paused && !preview.ended {
                    Image(systemName: "play.fill").font(.system(size: 32, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.94)).offset(x: 2)
                        .frame(width: 68, height: 68).background(.black.opacity(0.42), in: Circle())
                        .overlay(Circle().stroke(.white.opacity(0.24), lineWidth: 0.75))
                        .position(pictureCenter).allowsHitTesting(false).accessibilityHidden(true)
                }
                if picture == nil { chromeGradient }
                chrome(dockInteractions: dockInteractions)
                    .opacity(active && preview.holding ? 0.14 : 1)
                    .animation(.easeOut(duration: 0.2), value: preview.holding)
            }
        }
    }

    private var chromeGradient: some View {
        VStack(spacing: 0) {
            LinearGradient(colors: [.black.opacity(0.52), .clear], startPoint: .top, endPoint: .bottom).frame(height: 108)
            Spacer(minLength: 0)
            LinearGradient(stops: [
                .init(color: .clear, location: 0),
                .init(color: .black.opacity(0.18), location: 0.44),
                .init(color: .black.opacity(0.88), location: 1)
            ], startPoint: .top, endPoint: .bottom).frame(height: roomy ? 236 : 196)
        }.allowsHitTesting(false).accessibilityHidden(true)
    }

    private func chrome(dockInteractions: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .bottom, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    statusPill
                    titleButton
                    if roomy && !drama.summary.isEmpty {
                        Button { withAnimation(.easeOut(duration: 0.18)) { summaryExpanded.toggle() } } label: {
                            Text(drama.summary).font(.footnote).foregroundStyle(.white.opacity(0.82))
                                .lineLimit(summaryExpanded ? 3 : 1)
                                .multilineTextAlignment(.leading)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint(summaryExpanded ? "收起简介" : "展开简介")
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
                let spacing: CGFloat = dockInteractions ? 8 : layout.context.interactionSpacing
                let actions = dockInteractions ? AnyLayout(HStackLayout(spacing: spacing)) : AnyLayout(VStackLayout(spacing: spacing))
                actions {
                    favoriteButton
                    DiscussionControls(showComments: openComments)
                        .opacity(selected ? 1 : 0)
                        .allowsHitTesting(selected)
                        .accessibilityHidden(!selected)
                }.shadow(color: .black.opacity(0.8), radius: 2, y: 1)
            }
            episodeStrip
        }
        .shadow(color: .black.opacity(0.75), radius: 3, y: 1)
        .padding(.leading, 16 + insets.leading).padding(.trailing, 16 + insets.trailing).padding(.bottom, 12 + insets.bottom)
    }

    private var active: Bool { preview.dramaID == drama.id }
    private var activeDetail: DramaDetail? { active ? preview.detail : nil }
    private var continueEpisode: Episode? { preview.ended ? activeDetail?.episodes.dropFirst().first : nil }
    private var totalEpisodes: Int { activeDetail?.episodes.count ?? drama.episodeCount }

    private var statusPill: some View {
        let heat = activeDetail.map { SeriesMetricFormat.heatDisplay(hotScore: $0.hotScore, heatText: $0.heatText) } ?? ""
        let watched = active ? model.latestProgress(for: drama.id) : nil
        let status: String
        if continueEpisode != nil { status = "EP.01 已看完" }
        else if let watched, watched.episodeIndex > 1 { status = "看至第 \(watched.episodeIndex) 集" }
        else if active && preview.player != nil { status = "试播 · EP.01" }
        else { status = totalEpisodes > 0 ? "全 \(totalEpisodes) 集" : "精选短剧" }

        return HStack(spacing: 6) {
            Circle().fill(continueEpisode == nil ? Color(hex: 0xFF805F) : Color(hex: 0xFFC56B))
                .frame(width: 6, height: 6).accessibilityHidden(true)
            Text(status).foregroundStyle(.white.opacity(0.92)).lineLimit(1)
            if !heat.isEmpty {
                Text("· \(heat)热播").foregroundStyle(Color(hex: 0xFFD0B8)).lineLimit(1)
            }
        }
        .font(.system(size: 11, weight: .semibold))
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(.black.opacity(0.46), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(.white.opacity(0.14), lineWidth: 0.75))
    }

    private var titleButton: some View {
        let currentEpisode = "第 \(activeDetail?.episodes.first?.index ?? 1) 集"
        return Button(action: openDetails) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(drama.title).font(.playbackHeading).lineLimit(2)
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.white.opacity(0.7))
                }
            }
            .multilineTextAlignment(.leading)
            .foregroundStyle(.white)
            .frame(minWidth: 44, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(drama.title)
        .accessibilityValue(currentEpisode)
        .accessibilityHint("打开剧集详情和选集")
        .accessibilityIdentifier("immersive_title_\(index)")
    }

    private var episodeStrip: some View {
        let total = totalEpisodes > 0 ? "全 \(totalEpisodes) 集" : ""
        let title = continueEpisode.map { "继续播放 · 第 \($0.index) 集" } ?? "看全集"
        let progress = active && preview.player != nil ? preview.progress : nil
        let strip = PlaybackEpisodeStrip(title: title, detail: total,
                                         symbol: continueEpisode == nil ? "play.fill" : "forward.end.fill",
                                         chevron: "chevron.right", progress: progress)
        return Button(action: playFull) {
            if model.openingDramaID == drama.id || (active && preview.awaitingHandoff) {
                DelayedPlaybackLoading {
                    PlaybackEpisodeStrip(title: "正在打开…", detail: total, symbol: "hourglass", chevron: "chevron.right")
                } fallback: {
                    strip
                }
            } else {
                strip
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue(total)
        .accessibilityHint("进入播放器，可在播放器选集")
        .accessibilityAction(named: Text("选集")) { openDetails() }
        .accessibilityIdentifier("immersive_play_\(index)")
    }

    private var favoriteButton: some View {
        let selected = library.isFavorite(drama) || model.isFavorite(drama)
        let pending = model.isFavoritePending(drama)
        let busy = model.isFavoriteBusy(drama)
        return FollowDramaButton(seriesID: drama.id, selected: selected, pending: pending,
                                 deviceOnly: !account.authenticated) {
            model.toggleFavorite(activeDetail?.drama ?? drama)
        }
        .opacity(busy ? 0.65 : 1)
        .disabled(busy)
        .accessibilityIdentifier("immersive_favorite_\(index)")
    }

    private func playFull() {
        let continuing = continueEpisode != nil
        if active, !preview.failed, continuing || !preview.ended,
           preview.requestHandoff(index: continuing ? 1 : 0, present: presentPlayback, onFailure: openPlayback) { return }
        if continuing, let detail = activeDetail {
            model.play(detail, index: 1, present: presentPlayback)
        } else {
            openPlayback()
        }
    }
}

private struct FeedNavigationSwipe: UIViewRepresentable {
    let canNavigate: (HorizontalSwipeDirection) -> Bool
    let navigate: (HorizontalSwipeDirection) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> AttachmentView {
        AttachmentView(pan: context.coordinator.pan)
    }

    func updateUIView(_ uiView: AttachmentView, context: Context) {
        context.coordinator.canNavigate = canNavigate
        context.coordinator.navigate = navigate
    }

    static func dismantleUIView(_ uiView: AttachmentView, coordinator: Coordinator) {
        uiView.pan.view?.removeGestureRecognizer(uiView.pan)
    }

    final class AttachmentView: UIView {
        let pan: UIPanGestureRecognizer

        init(pan: UIPanGestureRecognizer) {
            self.pan = pan
            super.init(frame: .zero)
            isUserInteractionEnabled = false
        }

        required init?(coder: NSCoder) { nil }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            var ancestor = window == nil ? nil : superview
            while let view = ancestor, !(view is UIScrollView) { ancestor = view.superview }
            if pan.view !== ancestor {
                pan.view?.removeGestureRecognizer(pan)
                ancestor?.addGestureRecognizer(pan)
            }
        }
    }

    @MainActor final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var canNavigate: ((HorizontalSwipeDirection) -> Bool)?
        var navigate: ((HorizontalSwipeDirection) -> Void)?
        private var direction: HorizontalSwipeDirection?
        lazy var pan: UIPanGestureRecognizer = {
            let pan = UIPanGestureRecognizer(target: self, action: #selector(didPan(_:)))
            pan.maximumNumberOfTouches = 1
            pan.delegate = self
            return pan
        }()

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let scrollView = gestureRecognizer.view as? UIScrollView, !scrollView.isDecelerating,
                  let direction = HorizontalSwipeDirection(movement: pan.velocity(in: scrollView)),
                  canNavigate?(direction) == true else { return false }
            self.direction = direction
            return true
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            (gestureRecognizer.view as? UIScrollView)?.panGestureRecognizer === other
        }

        @objc private func didPan(_ pan: UIPanGestureRecognizer) {
            guard pan.state == .ended, let direction, direction.completes(pan.translation(in: pan.view)) else { return }
            navigate?(direction)
        }
    }
}

struct DiscoverView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var loader = CatalogLoader()
    @State private var genre = "short_play"
    @State private var groups: [FilterGroup] = []
    @State private var selection: [String: String] = [:]
    @State private var draft: [String: String] = [:]
    @State private var filtersVisible = false
    @State private var filtersError: String?
    @State private var filtersLoading = false
    @State private var filtersRequestID = UUID()
    /// The genre whose list and filters are loaded; coming back from a detail page keeps them as they were.
    @State private var loadedGenre: String?
    private let genres = [("short_play", "短剧"), ("comic_series", "漫剧"), ("ai_series", "AI 剧")]

    var body: some View {
        CatalogColumns(spacing: 20) {
            TabHeader(title: model.appearance == .immersive ? "剧场" : "发现") {
                CatalogRefreshButton(title: "刷新发现", busy: loader.isRefreshing, action: refresh) {
                    HeaderIcon(symbol: "arrow.clockwise")
                }
            }
            HStack(spacing: 10) {
                SearchEntry(title: "搜索剧名或关键词")
                NavigationLink { NewDramaCalendarView() } label: {
                    Label("上新", systemImage: "calendar").font(.subheadline.weight(.semibold)).foregroundStyle(model.appearance.accent)
                        .padding(.horizontal, 11).frame(minHeight: 44).background(model.appearance.surface, in: Capsule())
                }.buttonStyle(.plain).accessibilityLabel("新剧上新日历")
                NavigationLink { RankView() } label: {
                    Label("榜单", systemImage: "chart.bar.fill").font(.subheadline.weight(.semibold)).foregroundStyle(model.appearance.accent)
                        .padding(.horizontal, 11).frame(minHeight: 44).background(model.appearance.surface, in: Capsule())
                }.buttonStyle(.plain).accessibilityLabel("榜单")
            }
            HStack(spacing: 10) { ForEach(genres, id: \.0) { value, name in ChoiceChip(title: name, selected: genre == value) { genre = value } }; Spacer(minLength: 0) }
            Button { draft = selection; filtersVisible = true } label: {
                HStack(spacing: 12) { Image(systemName: "slider.horizontal.3").font(.title3); VStack(alignment: .leading, spacing: 4) { Text("筛选条件").font(.subheadline.weight(.semibold)); Text(selection.isEmpty ? "按题材、排序等条件查找" : "已应用 \(selection.count) 项条件").font(.caption).foregroundStyle(model.appearance.muted) }; Spacer(); Text("筛选").font(.subheadline.weight(.medium)); Image(systemName: "chevron.down").font(.caption) }.foregroundStyle(model.appearance.ink).padding(17).background(model.appearance.surface, in: RoundedRectangle(cornerRadius: 17))
            }.buttonStyle(.plain)
        } results: {
            if model.appearance == .cards {
                LazyVStack(spacing: 12) { ForEach(loader.dramas) { drama in DramaListRow(drama: drama).onAppear { loader.itemAppeared(drama) { load() } } } }
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: model.appearance == .immersive ? 100 : 140), spacing: 12)], spacing: 20) { ForEach(loader.dramas) { drama in NavigationLink { DetailView(drama: drama) } label: { DramaPoster(drama: drama) }.buttonStyle(.plain).onAppear { loader.itemAppeared(drama) { load() } } } }
            }
            if loader.dramas.isEmpty && !loader.isLoading && loader.error == nil { EmptyStateView(symbol: "line.3.horizontal.decrease.circle", title: "没有符合条件的剧集", message: "试试减少筛选条件，或切换内容类型。") }
            LoadMoreView(loader: loader) { load(reset: loader.dramas.isEmpty) }
        }
            .scrollBounceBehavior(.always, axes: .vertical)
            .refreshable { await refresh() }
            .overlay(alignment: .top) { CatalogRefreshError(message: loader.refreshError) }
            .navigationTitle(model.appearance == .immersive ? "剧场" : "发现")
            .appBackground(model.appearance).tabRoot(model.appearance)
            .task(id: genre) {
                if loadedGenre != genre {
                    loadedGenre = genre; selection = [:]; draft = [:]; groups = []; start(); await loadFilters()
                } else {
                    revalidate()
                }
            }
            .onChange(of: scenePhase) { _, phase in if phase == .active { revalidate() } }
            .sheet(isPresented: $filtersVisible) { filterSheet }
    }

    private var filterSheet: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 23) {
                    if filtersLoading { ProgressView("正在读取筛选条件…") }
                    if let filtersError { FailureView(message: filtersError) { Task { await loadFilters() } } }
                    ForEach(groups, id: \.id) { group in
                        VStack(alignment: .leading, spacing: 10) {
                            Text(group.name).font(.headline).foregroundStyle(model.appearance.ink)
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 8) {
                                    ChoiceChip(title: "全部", selected: draft[group.id] == nil) { draft.removeValue(forKey: group.id) }
                                    ForEach(group.options.filter { !$0.id.isEmpty }, id: \.id) { option in ChoiceChip(title: option.name, selected: draft[group.id] == option.id) { if draft[group.id] == option.id { draft.removeValue(forKey: group.id) } else { draft[group.id] = option.id } } }
                                }
                            }
                        }
                    }
                    if groups.isEmpty && !filtersLoading && filtersError == nil { Text("当前类型暂无更多筛选条件。").foregroundStyle(model.appearance.muted) }
                }.padding(20)
            }.scrollBounceBehavior(.always, axes: .vertical)
                .refreshable { await loadFilters(forceRefresh: true) }
                .appBackground(model.appearance).navigationTitle("筛选").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("取消") { filtersVisible = false } }
                    ToolbarItem(placement: .primaryAction) {
                        CatalogRefreshButton(title: "刷新筛选条件", busy: filtersLoading,
                                             action: { await loadFilters(forceRefresh: true) }) {
                            HeaderIcon(symbol: "arrow.clockwise")
                        }
                    }
                }
                .safeAreaInset(edge: .bottom) { HStack(spacing: 12) { Button("重置") { draft = [:] }.buttonStyle(.bordered).frame(maxWidth: .infinity); Button("查看结果") { selection = draft; filtersVisible = false; start() }.buttonStyle(.borderedProminent).frame(maxWidth: .infinity) }.tint(model.appearance.accent).controlSize(.large).padding().background(model.appearance.surface) }
        }.presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
    }

    /// Only the unfiltered list of a genre keeps a disk copy.
    private func start() {
        switch loader.restore(key: selection.isEmpty ? "discover." + genre : nil) {
        case .fresh: break
        case .stale: load(inPlace: true)
        case .none: load(reset: true)
        }
    }
    private func revalidate() {
        if loadedGenre == genre && selection.isEmpty && loader.needsRevalidation { load(inPlace: true) }
    }
    private func refresh() async { await load(inPlace: true, refreshing: true)?.value }

    @discardableResult
    private func load(reset: Bool = false, inPlace: Bool = false, refreshing: Bool = false) -> Task<Void, Never>? {
        let kind = genre, filters = selection
        let cachedPrefix = loader.restoredSnapshot?.dramas
        return loader.load(reset: reset, inPlace: inPlace, refreshing: refreshing) {
            try await DramaAPI.shared.browse(genre: kind, filters: filters, offset: $0, cachedPrefix: cachedPrefix)
        }
    }

    private func loadFilters(forceRefresh: Bool = false) async {
        let ticket = UUID(); filtersRequestID = ticket
        filtersLoading = true; filtersError = nil
        let selected = genre
        defer { if ticket == filtersRequestID { filtersLoading = false } }
        do {
            let result = try await DramaAPI.shared.filters(genre: selected, forceRefresh: forceRefresh)
            guard !Task.isCancelled, ticket == filtersRequestID, selected == genre else { return }
            groups = result
        } catch {
            guard !Task.isCancelled, ticket == filtersRequestID, selected == genre else { return }
            filtersError = friendlyError(error)
        }
    }
}

struct SearchView: View {
    @EnvironmentObject private var model: AppModel
    @StateObject private var loader = CatalogLoader()
    @State private var query = ""
    @State private var submitted = ""
    @State private var initialSearchPending: Bool
    @State private var suggestions: [String] = []
    @State private var didFocusOnEntry = false
    @FocusState private var focused: Bool
    init(initialQuery: String = "") {
        let term = initialQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        _query = State(initialValue: term)
        _submitted = State(initialValue: term)
        _initialSearchPending = State(initialValue: !term.isEmpty)
        _didFocusOnEntry = State(initialValue: !term.isEmpty)
    }
    var body: some View {
        CatalogColumns(spacing: 18) {
            HStack(spacing: 10) {
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(model.appearance.muted)
                    TextField("搜索剧名或关键词", text: $query)
                        .submitLabel(.search).focused($focused).onSubmit(submit)
                        .task {
                            guard !didFocusOnEntry else { return }
                            await Task.yield()
                            guard !Task.isCancelled else { return }
                            didFocusOnEntry = true
                            focused = true
                        }
                    if !query.isEmpty {
                        Button(action: clearQuery) {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(model.appearance.muted)
                        }.accessibilityLabel("清空搜索词")
                    }
                }.padding(13).background(model.appearance.surface, in: RoundedRectangle(cornerRadius: 14))
                Button("搜索", action: submit).font(.subheadline.bold()).disabled(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty).buttonStyle(.borderedProminent).tint(model.appearance.accent)
            }
            if !suggestions.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(suggestions, id: \.self) { suggestion in
                        Button { query = suggestion; submit() } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "magnifyingglass").font(.footnote).foregroundStyle(model.appearance.muted)
                                Text(suggestion).font(.subheadline).foregroundStyle(model.appearance.ink).lineLimit(1)
                                Spacer(minLength: 0)
                            }.frame(minHeight: 44).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                }.padding(.horizontal, 12).background(model.appearance.surface, in: RoundedRectangle(cornerRadius: 14))
            }
            if submitted.isEmpty && suggestions.isEmpty && !model.searchHistory.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("最近搜索").font(.subheadline.bold()).foregroundStyle(model.appearance.ink)
                        Spacer()
                        Button("清空") { model.clearSearchHistory() }
                            .font(.caption)
                            .foregroundStyle(model.appearance.muted)
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("search.historyClear")
                    }
                    WrapFlowLayout(spacing: 8) {
                        ForEach(model.searchHistory, id: \.self) { term in
                            HStack(spacing: 4) {
                                Button { query = term; submit() } label: {
                                    Text(term).font(.caption).foregroundStyle(model.appearance.ink).lineLimit(1)
                                }.buttonStyle(.plain)
                                Button { model.removeSearchHistory(term) } label: {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 9, weight: .bold))
                                        .foregroundStyle(model.appearance.muted)
                                        .frame(width: 18, height: 18)
                                }.buttonStyle(.plain).accessibilityLabel("删除搜索记录 \(term)")
                            }
                            .padding(.leading, 11)
                            .padding(.trailing, 5)
                            .padding(.vertical, 5)
                            .background(model.appearance.surface, in: Capsule())
                        }
                    }
                }
                .accessibilityIdentifier("search.history")
            }
        } results: {
            if submitted.isEmpty {
                if model.searchHistory.isEmpty {
                    EmptyStateView(symbol: "magnifyingglass", title: "寻找你的下一部好剧", message: "输入剧名或关键词，发现喜欢的故事。")
                }
            }
            else {
                SectionHeading(title: "“\(submitted)”的结果", subtitle: "\(loader.dramas.count) 部")
                LazyVStack(spacing: 12) { ForEach(loader.dramas) { drama in DramaListRow(drama: drama).onAppear { loader.itemAppeared(drama) { load() } } } }
                if loader.dramas.isEmpty && !loader.isLoading && loader.error == nil { EmptyStateView(symbol: "doc.text.magnifyingglass", title: "没有找到相关短剧", message: "换一个关键词再试试。") }
                LoadMoreView(loader: loader) { load(reset: loader.dramas.isEmpty) }
            }
        }.scrollBounceBehavior(.always, axes: .vertical)
            .refreshable { await refresh() }
            .overlay(alignment: .top) { CatalogRefreshError(message: loader.refreshError) }
            .navigationTitle("搜索").navigationBarTitleDisplayMode(.inline).appBackground(model.appearance).onDisappear { focused = false }
            .secondaryPage()
            .toolbar {
                if !submitted.isEmpty {
                    ToolbarItem(placement: .primaryAction) {
                        CatalogRefreshButton(title: "刷新搜索结果", busy: loader.isRefreshing, action: refresh) {
                            HeaderIcon(symbol: "arrow.clockwise")
                        }
                    }
                }
            }
            .onAppear {
                if initialSearchPending {
                    initialSearchPending = false
                    model.recordSearchHistory(submitted)
                    load(reset: true)
                }
            }
            // Optional help while typing: a failure simply shows no suggestions.
            .task(id: query) {
                let value = query.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !value.isEmpty, value != submitted else { suggestions = []; return }
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard !Task.isCancelled else { return }
                let rows = (try? await DramaAPI.shared.suggestions(query: value)) ?? []
                if !Task.isCancelled, value != submitted { suggestions = rows }
            }
    }
    private func clearQuery() {
        query = ""
        submitted = ""
        suggestions = []
        loader.restore(key: nil)
    }

    private func submit() {
        let value = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        suggestions = []
        focused = false
        submitted = value
        model.recordSearchHistory(value)
        load(reset: true)
    }
    private func refresh() async {
        guard !submitted.isEmpty else { return }
        await load(refreshing: true)?.value
    }

    @discardableResult
    private func load(reset: Bool = false, refreshing: Bool = false) -> Task<Void, Never>? {
        let value = submitted
        return loader.load(reset: reset, inPlace: refreshing, refreshing: refreshing) {
            try await DramaAPI.shared.search(query: value, offset: $0, forceRefresh: refreshing)
        }
    }
}

struct DramaListRow: View {
    let drama: Drama
    @EnvironmentObject private var model: AppModel
    var body: some View {
        NavigationLink { DetailView(drama: drama) } label: {
            HStack(alignment: .top, spacing: 14) {
                PosterView(drama: drama).frame(width: 88)
                VStack(alignment: .leading, spacing: 9) {
                    Text(drama.title).font(.headline).foregroundStyle(model.appearance.ink).lineLimit(2)
                    if drama.episodeCount > 0 { Text("全 \(drama.episodeCount) 集").font(.caption).foregroundStyle(model.appearance.accent) }
                    Text(drama.summary.isEmpty ? "点开查看剧集，开启一段新故事。" : drama.summary).font(.caption).foregroundStyle(model.appearance.muted).lineLimit(3)
                    Label("查看选集", systemImage: "play.circle").font(.caption.weight(.semibold)).foregroundStyle(model.appearance.accent)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.padding(12).background(model.appearance.surface, in: RoundedRectangle(cornerRadius: 17))
        }.buttonStyle(.plain)
    }
}
