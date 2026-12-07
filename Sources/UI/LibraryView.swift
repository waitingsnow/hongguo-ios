import SwiftUI

struct LibraryView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var library: LibraryStore
    @State private var section = 0
    @State private var editing = false
    @ObservedObject private var account = AccountService.shared
    private var owner: String? { account.historyOwner }

    var body: some View {
        GeometryReader { geometry in
            let wide = geometry.size.width >= 640 || (geometry.size.width >= 600 && geometry.size.width > geometry.size.height)
            ScrollView {
                VStack(alignment: .leading, spacing: wide ? 14 : 20) {
                    if wide {
                        HStack(spacing: 16) {
                            Text(model.appearance == .immersive ? "追剧" : "片单")
                                .font(.title.bold()).foregroundStyle(model.appearance.ink)
                                .accessibilityAddTraits(.isHeader)
                            sectionPicker.frame(maxWidth: 420)
                            Spacer(minLength: 0)
                            if owner == nil {
                                NavigationLink { AccountView() } label: {
                                    Label("红果账号", systemImage: "cloud").font(.caption.weight(.medium)).foregroundStyle(model.appearance.muted)
                                }
                            }
                            if section < 2 { LibraryActions(favorites: section == 1, owner: owner, editing: $editing) }
                        }
                    } else {
                        TabHeader(title: model.appearance == .immersive ? "追剧" : "片单") {
                            if section < 2 { LibraryActions(favorites: section == 1, owner: owner, editing: $editing) }
                        }
                        if owner == nil {
                            HStack { Text("本机记录").font(.caption.weight(.semibold)).foregroundStyle(model.appearance.accent).padding(.horizontal, 12).padding(.vertical, 8).background(model.appearance.accent.opacity(0.1), in: Capsule()); Spacer(); NavigationLink { AccountView() } label: { Label("红果账号", systemImage: "cloud").font(.caption.weight(.medium)).foregroundStyle(model.appearance.muted) } }
                        }
                        sectionPicker
                    }
                    if section < 2 {
                        LibraryGrid(favorites: section == 1, owner: owner, editing: $editing)
                    } else if owner != nil {
                        AccountPosterLists(fixedSection: section == 2 ? 3 : 2)
                    }
                }.padding(.horizontal, 20).padding(.top, wide ? 6 : 8).padding(.bottom, 20)
            }
        }.navigationTitle(model.appearance == .immersive ? "追剧" : "片单").appBackground(model.appearance).tabRoot(model.appearance)
            .scrollBounceBehavior(.always, axes: .vertical)
            .refreshable {
                if let owner {
                    library.historyStore(for: owner).reload()
                    await account.refresh()
                } else {
                    library.reload()
                }
            }
            .onChange(of: owner) { _, _ in editing = false; section = 0 }
            .onChange(of: section) { _, _ in editing = false }
    }

    private var sectionPicker: some View {
        Picker("片单类型", selection: $section) {
            Text(owner == nil ? "观看历史 · \(library.history.count)" : "观看历史").tag(0)
            Text(owner == nil ? "本机收藏 · \(library.favorites.count)" : "在追收藏").tag(1)
            if owner != nil { Text("点赞").tag(2); Text("预约").tag(3) }
        }.pickerStyle(.segmented)
    }
}

/// The device's own records, shared by 追剧/片单 and the pages opened from 我的.
struct LocalLibraryGrid: View {
    let favorites: Bool
    @Binding var editing: Bool
    var body: some View { LibraryGrid(favorites: favorites, owner: nil, editing: $editing) }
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
        let history = library.visibleHistory(owner: owner, cloud: account.history)
        return library.visibleFavorites(cloud: account.favorites, progress: history)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
                if let error = library.storageError { FailureView(message: error) { library.reload() } }
                if let owner {
                    let scoped = library.historyStore(for: owner)
                    if let error = scoped.storageError { FailureView(message: error) { scoped.reload() } }
                    ForEach(account.listErrors.filter { $0.contains(favorites ? "收藏" : "历史") }, id: \.self) { message in
                        FailureView(message: message) { Task { await account.refresh() } }
                    }
                }
                if entries.isEmpty && !library.storageLocked { EmptyStateView(symbol: favorites ? AppSymbol.favorite() : AppSymbol.history, title: favorites ? "把喜欢的故事留在这里" : "从一部好剧开始", message: favorites ? "在详情或播放器中添加本机收藏。" : "开始播放后，这里会记住看到哪一集。") }
                else {
                    LazyVGrid(columns: threePosterColumns, spacing: 18) { ForEach(entries) { entry in libraryCell(entry) } }
                }
                if owner == nil && !entries.isEmpty { Text("收藏与历史各最多保留 200 部，仅保存在这台设备。\n卸载应用会移除本机记录。").font(.caption).lineSpacing(4).foregroundStyle(model.appearance.muted).padding(.top, 12) }
        }
        .playbackDestination($playbackRequest)
        .onChange(of: entries.isEmpty) { _, empty in if empty { editing = false } }
    }

    private func libraryCell(_ entry: LibraryEntry) -> some View {
        let onDevice = library.isFavorite(entry.drama)
        let inAccount = owner != nil && account.isFavorite(entry.drama)
        let source = onDevice && inAccount ? "本机与账号" : (inAccount ? "账号收藏" : "本机收藏")
        return LibraryDramaCard(drama: entry.drama, onResolved: library.updateDramaMetadata) { drama in
            Button { model.play(drama, resume: entry.episodeID.isEmpty ? nil : entry) { playbackRequest = $0 } } label: {
                LibraryPosterCell(drama: drama, subtitle: favorites && owner != nil ? [source, entry.progressLabel].compactMap { $0 }.joined(separator: " · ") : entry.progressLabel).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .overlay(alignment: .topTrailing) {
                if editing && (!favorites || onDevice) {
                    Button(role: .destructive) { if favorites { library.removeFavorite(id: entry.id) } else { library.removeFromVisibleHistory(entry, owner: owner) } } label: {
                        Image(systemName: "minus.circle.fill").font(.title3).symbolRenderingMode(.palette).foregroundStyle(.white, .red).frame(width: 44, height: 44)
                    }.accessibilityLabel(favorites ? "取消本机收藏\(drama.title)" : "仅从本机移除\(drama.title)的记录")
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

/// 管理 and 清空 for a local list.
struct LocalLibraryActions: View {
    let favorites: Bool
    @Binding var editing: Bool
    var body: some View { LibraryActions(favorites: favorites, owner: nil, editing: $editing) }
}

private struct LibraryActions: View {
    let favorites: Bool
    let owner: String?
    @Binding var editing: Bool
    @State private var confirmClear = false
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var library: LibraryStore
    @ObservedObject private var account = AccountService.shared
    private var entries: [LibraryEntry] { favorites ? library.favorites : library.visibleHistory(owner: owner, cloud: account.history) }

    var body: some View {
        HStack(spacing: 12) {
            if editing && !entries.isEmpty { Button("清空", role: .destructive) { confirmClear = true }.font(.subheadline.weight(.semibold)) }
            if !entries.isEmpty { Button(editing ? "完成" : "管理") { editing.toggle() }.font(.subheadline.weight(.semibold)).tint(model.appearance.accent) }
        }
        .alert(favorites ? "清空本机收藏？" : "从本机清空观看历史？", isPresented: $confirmClear) { Button("确认清空", role: .destructive) { if favorites { library.clearFavorites() } else { library.clearVisibleHistory(entries, owner: owner) }; editing = false }; Button("取消", role: .cancel) {} } message: { Text(favorites ? "账号收藏和观看历史将保留。" : "仅影响这台设备，账号云端历史将保留。") }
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
        .onChange(of: showsAccount) { _, _ in editing = false }
    }
}

struct LocalFavoritesView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var library: LibraryStore
    @State private var editing = false

    var body: some View {
        ScrollView {
            LocalLibraryGrid(favorites: true, editing: $editing).padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 20)
        }
        .appBackground(model.appearance, pageOwnsBarBackground: true).navigationTitle("本机收藏").navigationBarTitleDisplayMode(.inline).secondaryPage()
        .scrollBounceBehavior(.always, axes: .vertical)
        .refreshable { library.reload() }
        .toolbar { ToolbarItem(placement: .topBarTrailing) { LocalLibraryActions(favorites: true, editing: $editing) } }
    }
}
