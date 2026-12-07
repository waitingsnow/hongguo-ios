import SwiftUI

struct LibraryView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var library: LibraryStore
    @State private var section = 0
    @State private var editing = false
    @ObservedObject private var account = AccountService.shared
    private var owner: String? { account.historyOwner }
    private var historyCount: Int { library.visibleHistory(owner: owner, cloud: account.history).count }
    private var favoritesCount: Int { model.visibleFavorites.count }
    private var title: String { model.appearance == .immersive ? "追剧" : "片单" }

    var body: some View {
        GeometryReader { geometry in
            let wide = geometry.size.width >= 640 || (geometry.size.width >= 600 && geometry.size.width > geometry.size.height)
            ScrollView {
                VStack(alignment: .leading, spacing: wide ? 14 : 20) {
                    if wide {
                        HStack(spacing: 16) {
                            Text(title)
                                .font(.title.bold()).foregroundStyle(model.appearance.ink)
                                .accessibilityAddTraits(.isHeader)
                            sectionPicker.frame(maxWidth: 420)
                            Spacer(minLength: 0)
                            headerActions
                        }
                    } else {
                        TabHeader(title: title) {
                            headerActions
                        }
                        sectionPicker
                    }
                    if section < 2 {
                        LibraryGrid(favorites: section == 0, owner: owner, editing: $editing)
                    } else if owner != nil {
                        AccountPosterLists(fixedSection: section == 2 ? 3 : 2)
                    }
                }.padding(.horizontal, 20).padding(.top, wide ? 6 : 8).padding(.bottom, 20)
            }
        }.navigationTitle(title).appBackground(model.appearance).tabRoot(model.appearance)
            .scrollBounceBehavior(.always, axes: .vertical)
            .refreshable {
                library.reload()
                if let owner {
                    library.historyStore(for: owner).reload()
                    await account.refresh()
                }
            }
            .onChange(of: owner) { _, _ in editing = false; section = 0 }
            .onChange(of: section) { _, _ in editing = false }
    }

    private var headerActions: some View {
        HStack(spacing: 12) {
            if owner == nil {
                NavigationLink { AccountView() } label: {
                    Label("红果账号", systemImage: "cloud")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(model.appearance.muted)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("红果账号")
            }
            if section < 2 { LibraryActions(favorites: section == 0, owner: owner, editing: $editing) }
        }
    }

    private var sectionPicker: some View {
        Picker("片单分类", selection: $section) {
            Text(owner == nil ? "收藏 · \(favoritesCount)" : "收藏").tag(0)
            Text(owner == nil ? "观看历史 · \(historyCount)" : "观看历史").tag(1)
            if owner != nil { Text("点赞").tag(2); Text("预约").tag(3) }
        }.pickerStyle(.segmented)
    }
}

private struct LibraryGrid: View {
    let favorites: Bool
    let owner: String?
    @Binding var editing: Bool
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var library: LibraryStore
    @State private var playbackRequest: PlaybackRequest?
    @ObservedObject private var account = AccountService.shared
    private var entries: [LibraryEntry] {
        if !favorites { return library.visibleHistory(owner: owner, cloud: account.history) }
        guard let owner, owner == account.historyOwner else { return library.favorites }
        return model.visibleFavorites
    }

    var body: some View {
        let entries = self.entries
        VStack(alignment: .leading, spacing: 20) {
            if let error = library.storageError { FailureView(message: error) { library.reload() } }
            if let owner {
                let scoped = library.historyStore(for: owner)
                if let error = scoped.storageError { FailureView(message: error) { scoped.reload() } }
                ForEach(account.listErrors.filter { $0.contains(favorites ? "收藏" : "历史") }, id: \.self) { message in
                    FailureView(message: message) { Task { await account.refresh() } }
                }
            }
            if entries.isEmpty && !library.storageLocked {
                EmptyStateView(symbol: favorites ? AppSymbol.favorite() : AppSymbol.history,
                               title: favorites ? "把喜欢的故事留在这里" : "从一部好剧开始",
                               message: favorites ? "在首页、详情或播放器中点星标收藏。" : "开始播放后，这里会记住看到哪一集。")
            } else {
                LazyVGrid(columns: threePosterColumns, spacing: 18) { ForEach(entries) { entry in libraryCell(entry) } }
            }
            if owner == nil && !entries.isEmpty {
                Text("未登录时收藏与历史各最多保留 200 部，登录红果账号后可跨设备同步。")
                    .font(.caption).lineSpacing(4).foregroundStyle(model.appearance.muted).padding(.top, 12)
            }
        }
        .task(id: "\(favorites)-\(owner ?? "")") {
            if favorites, owner != nil { await account.backfillPlaceholderFavoritesIfNeeded() }
        }
        .playbackDestination($playbackRequest)
        .onChange(of: entries.isEmpty) { _, empty in if empty { editing = false } }
    }

    private func libraryCell(_ entry: LibraryEntry) -> some View {
        let onDevice = library.isFavorite(entry.drama)
        let inAccount = owner != nil && account.isFavorite(entry.drama)
        let source = onDevice && inAccount ? "本机与账号" : (inAccount ? "账号收藏" : "本机收藏")
        let busy = favorites && model.isFavoriteBusy(entry.drama)
        let pending = favorites && model.isFavoritePending(entry.drama)
        return LibraryDramaCard(drama: entry.drama, onResolved: library.updateDramaMetadata) { drama in
            Button { model.play(drama, resume: entry.episodeID.isEmpty ? nil : entry) { playbackRequest = $0 } } label: {
                LibraryPosterCell(drama: drama, subtitle: favorites && owner != nil ? [source, entry.progressLabel].compactMap { $0 }.joined(separator: " · ") : entry.progressLabel).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .overlay(alignment: .topTrailing) {
                if editing {
                    Button(role: pending ? nil : .destructive) {
                        if pending { model.toggleFavorite(drama) }
                        else if favorites { model.removeFavorite(drama) }
                        else { library.removeFromVisibleHistory(entry, owner: owner) }
                    } label: {
                        Image(systemName: pending ? "arrow.clockwise.circle.fill" : "minus.circle.fill")
                            .font(.title3).symbolRenderingMode(.palette)
                            .foregroundStyle(.white, pending ? Color.gray : Color.red).frame(width: 44, height: 44)
                            .opacity(busy ? 0.45 : 1)
                    }
                    .disabled(busy)
                    .accessibilityLabel(pending ? "核对\(drama.title)的收藏状态" :
                        (favorites ? "取消收藏\(drama.title)" : "仅从本机移除\(drama.title)的记录"))
                }
            }
        }
    }
}

@MainActor
private enum LibraryCardMetadata {
    final class Entry {
        let drama: Drama
        let expires: Date

        init(_ drama: Drama, age: TimeInterval) {
            self.drama = drama
            expires = Date().addingTimeInterval(DramaDetails.freshFor - age)
        }
    }

    static let cache: NSCache<NSString, Entry> = {
        let cache = NSCache<NSString, Entry>()
        cache.countLimit = 256
        return cache
    }()
}

struct LibraryDramaCard<Content: View>: View {
    let drama: Drama
    var onResolved: ((Drama) -> Void)? = nil
    @ViewBuilder var content: (Drama) -> Content
    @State private var metadata: Drama?

    var body: some View {
        let key = drama.id as NSString
        let saved = LibraryCardMetadata.cache.object(forKey: key)
        content(drama.replacingMetadata(with: metadata ?? saved?.drama))
            .environment(\.libraryCoverOwner, drama.id)
            .task(id: drama.id) {
                if let saved = LibraryCardMetadata.cache.object(forKey: key), saved.expires > Date() {
                    if metadata != saved.drama { metadata = saved.drama }
                    onResolved?(saved.drama)
                    return
                }
                if let cached = DramaDetails.cached(drama.id) {
                    LibraryCardMetadata.cache.setObject(.init(cached.detail.drama, age: cached.age), forKey: key)
                    if metadata != cached.detail.drama { metadata = cached.detail.drama }
                    if cached.age < DramaDetails.freshFor {
                        onResolved?(cached.detail.drama)
                        return
                    }
                }
                guard let detail = try? await DramaDetails.load(drama), !Task.isCancelled, detail.drama.id == drama.id else { return }
                let age = DramaDetails.cached(drama.id)?.age ?? DramaDetails.freshFor
                LibraryCardMetadata.cache.setObject(.init(detail.drama, age: age), forKey: key)
                if metadata != detail.drama { metadata = detail.drama }
                onResolved?(detail.drama)
            }
    }
}

private struct LibraryActions: View {
    let favorites: Bool
    let owner: String?
    @Binding var editing: Bool
    @State private var confirmClear = false
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var library: LibraryStore
    @ObservedObject private var account = AccountService.shared
    private var entries: [LibraryEntry] {
        if favorites { return owner == nil ? library.favorites : model.visibleFavorites }
        return library.visibleHistory(owner: owner, cloud: account.history)
    }
    private var canClearAll: Bool { !favorites || owner == nil }

    var body: some View {
        HStack(spacing: 12) {
            if editing && canClearAll && !entries.isEmpty { Button("清空", role: .destructive) { confirmClear = true }.font(.subheadline.weight(.semibold)) }
            if !entries.isEmpty { Button(editing ? "完成" : "管理") { editing.toggle() }.font(.subheadline.weight(.semibold)).tint(model.appearance.accent) }
        }
        .alert(favorites ? "清空全部收藏？" : "从本机清空观看历史？", isPresented: $confirmClear) { Button("确认清空", role: .destructive) { if favorites { library.clearFavorites() } else { library.clearVisibleHistory(entries, owner: owner) }; editing = false }; Button("取消", role: .cancel) {} } message: { Text(favorites ? "将移除当前全部收藏，观看历史会保留。" : "仅影响这台设备，账号云端历史将保留。") }
    }
}

/// 播放历史 opened from 我的 or 继续观看: a page of that tab, so going back returns there and the tab bar stays put.
/// A signed-in account's history comes first unless the entry was about this device's records.
struct PlayHistoryView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var library: LibraryStore
    @ObservedObject private var account = AccountService.shared
    @State private var showLocal: Bool
    @State private var editing = false
    private var showsAccount: Bool { account.historyOwner != nil && !showLocal }

    init(startLocal: Bool = false) { _showLocal = State(initialValue: startLocal) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if account.authenticated {
                    Picker("历史来源", selection: $showLocal) { Text("全部").tag(false); Text("本机").tag(true) }.pickerStyle(.segmented)
                }
                LibraryGrid(favorites: false, owner: showsAccount ? account.historyOwner : nil, editing: $editing)
            }.padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 20)
        }
        .appBackground(model.appearance, pageOwnsBarBackground: true).navigationTitle("播放历史").navigationBarTitleDisplayMode(.inline).secondaryPage()
        .scrollBounceBehavior(.always, axes: .vertical)
        .refreshable { if showsAccount { await account.refresh() } else { library.reload() } }
        .toolbar { ToolbarItem(placement: .topBarTrailing) { LibraryActions(favorites: false, owner: showsAccount ? account.historyOwner : nil, editing: $editing) } }
        .onChange(of: showsAccount) { _ in editing = false }
    }
}

struct FavoritesView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var library: LibraryStore
    @ObservedObject private var account = AccountService.shared
    @State private var editing = false

    var body: some View {
        ScrollView {
            LibraryGrid(favorites: true, owner: account.historyOwner, editing: $editing).padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 20)
        }
        .scrollBounceBehavior(.always, axes: .vertical)
        .refreshable {
            library.reload()
            if account.authenticated { await account.refresh() }
        }
        .appBackground(model.appearance, pageOwnsBarBackground: true)
        .navigationTitle("我的收藏").navigationBarTitleDisplayMode(.inline).secondaryPage()
        .onChange(of: account.historyOwner) { _, _ in editing = false }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                HStack(spacing: 12) {
                    if account.authenticated {
                        Button { Task { await account.refresh() } } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .disabled(account.busy)
                        .accessibilityLabel("刷新云端收藏")
                    }
                    LibraryActions(favorites: true, owner: account.historyOwner, editing: $editing)
                }
            }
        }
    }
}
