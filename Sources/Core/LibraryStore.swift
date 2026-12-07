// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Combine
import CryptoKit

@MainActor
final class LibraryStore: ObservableObject {
    static let shared = LibraryStore()
    private static let previousEpisodeLimit = 32
    @Published private(set) var favorites: [LibraryEntry] = []
    @Published private(set) var history: [LibraryEntry] = []
    @Published private(set) var storageError: String?
    @Published private(set) var storageLocked = false
    private let fileURL: URL
    private var lastWrite = Date.distantPast
    private var needsSave = false
    private var previousEpisodes: [String: [EpisodePosition]] = [:]
    private var accountStore: (id: String, store: LibraryStore)?
    private var accountChanges: AnyCancellable?
    private var hiddenThrough: [String: Date] = [:]
    private var clearedThrough: Date?

    private struct EpisodePosition: Codable {
        let id: String
        let position: Double
    }

    private struct HistoryInputs: Equatable {
        let guest: [LibraryEntry]
        let account: [LibraryEntry]
        let cloud: [LibraryEntry]
        let hiddenThrough: [String: Date]
        let clearedThrough: Date?
    }
    private var visibleHistoryCache: (inputs: HistoryInputs, entries: [LibraryEntry])?

    private struct Snapshot: Codable {
        var version: Int = 1
        var favorites: [LibraryEntry]
        var history: [LibraryEntry]
        var previousEpisodes: [String: [EpisodePosition]]? = nil
        var hiddenThrough: [String: Date]?
        var clearedThrough: Date?
    }

    init(directory: URL? = nil) {
        let root = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Hongguo", isDirectory: true)
        fileURL = root.appendingPathComponent("library-v1.json")
        reload()
    }

    /// Retry after a temporary storage failure. Failed loads never authorize replacing the original file.
    func reload() {
        if needsSave {
            save()
            guard !needsSave else { return }
        }
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: fileURL.path) {
                let data = try Data(contentsOf: fileURL)
                guard data.count <= 4 * 1024 * 1024 else { throw HGError.message("本机片单文件过大") }
                let snapshot = try JSONDecoder().decode(Snapshot.self, from: data)
                favorites = normalized(snapshot.favorites)
                history = normalized(snapshot.history)
                previousEpisodes = [:]
                for entry in history {
                    let positions = snapshot.previousEpisodes?[entry.id] ?? []
                    let valid = positions.lazy.filter {
                        !$0.id.isEmpty && $0.id.count <= 128 && $0.position.isFinite && $0.position >= 0
                    }.prefix(Self.previousEpisodeLimit)
                    if !valid.isEmpty { previousEpisodes[entry.id] = Array(valid) }
                }
                hiddenThrough = snapshot.hiddenThrough ?? [:]
                clearedThrough = snapshot.clearedThrough
            }
            storageLocked = false; storageError = nil
        } catch {
            storageLocked = true
            storageError = "本机片单读取失败，原文件已保留，已暂停写入。请稍后重新读取。"
        }
    }

    func isFavorite(_ drama: Drama) -> Bool { favorites.contains { $0.id == drama.id } }

    /// Login-specific playback stays on this device even when cloud progress reporting is disabled.
    func historyStore(for owner: String?) -> LibraryStore {
        guard let owner, !owner.isEmpty else { return self }
        if let accountStore, accountStore.id == owner { return accountStore.store }
        let key = SHA256.hash(data: Data(owner.utf8)).map { String(format: "%02x", $0) }.joined()
        let store = LibraryStore(directory: fileURL.deletingLastPathComponent().appendingPathComponent("history-" + key))
        accountStore = (owner, store)
        accountChanges = store.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }
        return store
    }

    func visibleHistory(owner: String?, cloud: [LibraryEntry]) -> [LibraryEntry] {
        guard let owner else { return history }
        let scoped = historyStore(for: owner)
        let inputs = HistoryInputs(guest: history, account: scoped.history, cloud: cloud,
                                   hiddenThrough: scoped.hiddenThrough, clearedThrough: scoped.clearedThrough)
        if let cached = scoped.visibleHistoryCache, cached.inputs == inputs { return cached.entries }
        let other = (history + cloud).filter { scoped.isVisible($0) }
        let entries = AccountRules.mergeHistory(progress: scoped.history, records: other, limit: scoped.history.count + other.count)
        scoped.visibleHistoryCache = (inputs, entries)
        return entries
    }

    /// Whether an account (cloud) entry has been observed after the owner removed or cleared it on this device.
    func isCloudEntryVisible(_ entry: LibraryEntry, owner: String?) -> Bool {
        guard let owner else { return true }
        return historyStore(for: owner).isVisible(entry)
    }

    private func isVisible(_ entry: LibraryEntry) -> Bool {
        entry.updatedAt > max(clearedThrough ?? .distantPast, hiddenThrough[entry.id] ?? .distantPast)
    }

    func removeFromVisibleHistory(_ entry: LibraryEntry, owner: String?) {
        guard let owner else { removeHistory(id: entry.id); return }
        let scoped = historyStore(for: owner)
        guard !scoped.storageLocked else { return }
        scoped.hiddenThrough[entry.id] = max(scoped.hiddenThrough[entry.id] ?? .distantPast, max(entry.updatedAt, Date()))
        scoped.removeHistory(id: entry.id)
    }

    func visibleFavorites(cloud: [Drama], progress: [LibraryEntry]) -> [LibraryEntry] {
        let watched = Dictionary(uniqueKeysWithValues: progress.map { ($0.id, $0) })
        var seen = Set<String>()
        var result = favorites.map { favorite in
            seen.insert(favorite.id)
            return watched[favorite.id] ?? favorite
        }
        for drama in cloud where seen.insert(drama.id).inserted {
            result.append(watched[drama.id] ?? LibraryEntry(drama: drama, episodeID: "", episodeIndex: 0, position: 0, updatedAt: .distantPast))
        }
        return result
    }

    func clearVisibleHistory(_ visible: [LibraryEntry], owner: String?) {
        guard let owner else { clearHistory(); return }
        let scoped = historyStore(for: owner)
        guard !scoped.storageLocked else { return }
        let cutoff = max(Date(), scoped.clearedThrough ?? .distantPast)
        scoped.clearedThrough = cutoff
        scoped.hiddenThrough = scoped.hiddenThrough.filter { $0.value > cutoff }
        for entry in visible where entry.updatedAt > cutoff {
            scoped.hiddenThrough[entry.id] = max(entry.updatedAt, scoped.hiddenThrough[entry.id] ?? .distantPast)
        }
        scoped.clearHistory()
    }

    func toggleFavorite(_ drama: Drama) {
        guard !storageLocked else { return }
        if isFavorite(drama) { favorites.removeAll { $0.id == drama.id } }
        else {
            let old = progress(for: drama.id)
            favorites.insert(LibraryEntry(drama: drama, episodeID: old?.episodeID ?? "", episodeIndex: old?.episodeIndex ?? 1,
                                          position: old?.position ?? 0, updatedAt: Date(), completed: old?.completed ?? false), at: 0)
            favorites = normalized(favorites)
        }
        save()
    }

    /// Called only after the playback view confirms a rendered frame.
    func record(drama: Drama, episode: Episode, position: Double) {
        guard !storageLocked else { return }
        guard !drama.id.isEmpty, !episode.id.isEmpty, position.isFinite else { return }
        let entry = LibraryEntry(drama: drama, episodeID: episode.id, episodeIndex: episode.index,
                                 position: max(0, position), updatedAt: Date())
        if let previous = history.first(where: { $0.id == drama.id }), !previous.episodeID.isEmpty, previous.episodeID != episode.id {
            var positions = previousEpisodes[drama.id] ?? []
            positions.removeAll { $0.id == previous.episodeID || $0.id == episode.id }
            positions.insert(EpisodePosition(id: previous.episodeID, position: previous.position), at: 0)
            previousEpisodes[drama.id] = Array(positions.prefix(Self.previousEpisodeLimit))
        }
        history.removeAll { $0.id == drama.id }
        history.insert(entry, at: 0)
        history = normalized(history)
        if history.count == 200 && !previousEpisodes.isEmpty {
            let retained = Set(history.map(\.id))
            previousEpisodes = previousEpisodes.filter { retained.contains($0.key) }
        }
        if let index = favorites.firstIndex(where: { $0.id == drama.id }) { favorites[index] = entry }
        needsSave = true
        if Date().timeIntervalSince(lastWrite) >= 2 { save() }
    }

    func progress(for dramaID: String) -> LibraryEntry? {
        history.first { $0.id == dramaID } ?? favorites.first { $0.id == dramaID }
    }

    func position(for dramaID: String, episodeID: String) -> Double? {
        if let entry = history.first(where: { $0.id == dramaID && $0.episodeID == episodeID }) { return entry.position }
        if let position = previousEpisodes[dramaID]?.first(where: { $0.id == episodeID })?.position { return position }
        return favorites.first { $0.id == dramaID && $0.episodeID == episodeID }?.position
    }

    func updateDramaMetadata(_ metadata: Drama) {
        guard !storageLocked else { return }
        var changed = false
        if let index = favorites.firstIndex(where: { $0.id == metadata.id }) {
            let drama = favorites[index].drama.replacingMetadata(with: metadata)
            if drama != favorites[index].drama { favorites[index].drama = drama; changed = true }
        }
        if let index = history.firstIndex(where: { $0.id == metadata.id }) {
            let drama = history[index].drama.replacingMetadata(with: metadata)
            if drama != history[index].drama { history[index].drama = drama; changed = true }
        }
        if changed { save() }
        accountStore?.store.updateDramaMetadata(metadata)
    }
    func updatePosition(dramaID: String, episodeID: String, position: Double, completed: Bool = false) {
        guard !storageLocked else { return }
        guard position.isFinite, position >= 0 else { return }
        let observedAt = Date()
        var changed = false
        func update(_ entries: inout [LibraryEntry]) {
            guard let index = entries.firstIndex(where: { $0.id == dramaID && $0.episodeID == episodeID }),
                  !entries[index].completed, completed || entries[index].position != position else { return }
            entries[index].position = position
            entries[index].completed = completed
            entries[index].updatedAt = observedAt
            changed = true
        }
        update(&history)
        update(&favorites)
        if changed { needsSave = true }
        if Date().timeIntervalSince(lastWrite) >= 2 { save() }
    }
    func removeHistory(id: String) { guard !storageLocked else { return }; history.removeAll { $0.id == id }; previousEpisodes.removeValue(forKey: id); save() }
    func removeFavorite(id: String) { guard !storageLocked else { return }; favorites.removeAll { $0.id == id }; save() }
    func clearHistory() { guard !storageLocked else { return }; history.removeAll(); previousEpisodes.removeAll(); save() }
    func clearFavorites() { guard !storageLocked else { return }; favorites.removeAll(); save() }
    func flush() {
        save()
        accountStore?.store.flush()
    }

    private func normalized(_ values: [LibraryEntry]) -> [LibraryEntry] {
        var seen = Set<String>()
        return Array(values.sorted { $0.updatedAt > $1.updatedAt }.filter {
            !$0.id.isEmpty && $0.id.count <= 128 && $0.position.isFinite && $0.position >= 0 && seen.insert($0.id).inserted
        }.prefix(200))
    }

    private func save() {
        guard !storageLocked else { return }
        do {
            let data = try JSONEncoder().encode(Snapshot(favorites: favorites, history: history, previousEpisodes: previousEpisodes,
                hiddenThrough: hiddenThrough.isEmpty ? nil : hiddenThrough, clearedThrough: clearedThrough))
            try data.write(to: fileURL, options: .atomic)
            lastWrite = Date()
            needsSave = false
            storageError = nil
        } catch {
            needsSave = true
            storageError = "本机记录暂未保存，请检查剩余存储空间。"
        }
    }
}
