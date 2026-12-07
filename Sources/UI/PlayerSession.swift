import Foundation
import AVFoundation
import Combine
import MediaPlayer
import OSLog
import UIKit

/// One drama's playback. A single `AVPlayer` lives for the whole session and episodes swap its item, so the picture
/// layer and 小窗播放 (picture in picture) stay attached while autoplay moves on, in the background as well.
/// The next episode is opened and its first seconds downloaded while the current one plays, so switching starts at once.
@MainActor
final class PlayerSession: ObservableObject {
    private static let tracingPlayback = ProcessInfo.processInfo.arguments.contains("--trace-playback")
    private static let logger = Logger(subsystem: "Hongguo", category: "playback")

    private func trace(_ event: @autoclosure () -> String) {
        guard Self.tracingPlayback else { return }
        let entries = (player as? AVQueuePlayer)?.items().count ?? 0
        let message = "\(Date().timeIntervalSince1970) playback \(event()) episode=\(episode.index) queue=\(entries) rate=\(player?.rate ?? 0) size=\(videoSize)\n"
        Self.logger.info("\(message, privacy: .public)")
    }

    let detail: DramaDetail
    let app: AppModel
    let recordsLocalHistory: Bool
    let sleepTimer = SleepTimerController()
    @Published private(set) var index: Int
    @Published private(set) var playID = UUID()
    @Published private(set) var player: AVPlayer?
    @Published private(set) var preparing = false
    @Published private(set) var stage = ""
    @Published private(set) var progress: Double = 0
    @Published private(set) var error: String?
    @Published private(set) var isPlaying = false
    @Published private(set) var buffering = false
    @Published private(set) var position: Double = 0
    @Published private(set) var duration: Double = 0
    @Published private(set) var rendered = false
    @Published private(set) var holding = false
    @Published private(set) var speedLocked = false
    @Published private(set) var endMessage: String?
    /// Transient notice shown once when a manually selected 清晰度 fell back to the closest available rendition.
    @Published private(set) var qualityNotice: String?
    @Published private(set) var notice: String?
    @Published private(set) var pausedBySleepTimer = false
    let didPausePlayback = PassthroughSubject<Void, Never>()
    /// The picture's display size; zero until the first video format is known.
    @Published private(set) var videoSize: CGSize = .zero
    /// The 清晰度 this episode is playing in.
    @Published private(set) var quality: VideoQuality
    private var finished = false
    @Published var scrubbing = false
    @Published var previewPosition: Double = 0
    private var requestTask: Task<Void, Never>?
    private var qualityNoticeTask: Task<Void, Never>?
    private var noticeTask: Task<Void, Never>?
    private var queueRecovery: Task<Void, Never>?
    private var queueEndFallback: Task<Void, Never>?
    /// The 清晰度 the user just picked by hand; the next opened episode reports whether it had to fall back.
    private var qualityToCheck: VideoQuality?
    private var frameTask: Task<Void, Never>?
    private var seasonTask: Task<Void, Never>?
    private var seasonOpening: Task<Void, Never>?
    @Published private(set) var transitionFrame: UIImage?
    private var currentEpisode: OpenEpisode?
    private var currentStream: ProgressivePlayback? { currentEpisode?.stream }
    var currentPlaybackItem: AVPlayerItem? { currentEpisode?.item }
    private var stagedEpisodes: [OpenEpisode] = [] {
        didSet {
            if oldValue.first !== stagedEpisodes.first { observeStagedHead() }
        }
    }
    private var stagedItemObservation: NSKeyValueObservation?
    private var pendingItemEnd: UUID?
    /// The previous episode's stream stays open until the next item replaces it, so the layer never shows an empty player.
    private var retiringEpisode: OpenEpisode?
    private let lookahead: PlaybackLookahead
    private var handoff: FeedHandoff?
    private var periodic: Any?
    private var autoNextObservation: AnyCancellable?
    private var remoteCommandTokens: [(MPRemoteCommand, Any)] = []
    private static weak var nowPlayingOwner: PlayerSession?
    private var pictureInPicture = false
    private var playerObservations: [NSKeyValueObservation] = []
    private var itemObservations: [NSKeyValueObservation] = []
    private var itemNotifications: [NSObjectProtocol] = []
    private var sessionNotifications: [NSObjectProtocol] = []
    private var stopped = false
    private var lastSave = Date.distantPast
    private var sessionPositions: [String: Double] = [:]
    private var pausedByRequest = false
    private var resumeAfterInterruption = false
    /// Silent reloads from the current position after a playback failure, per episode.
    private var recoveries = 0
    private static let maximumRecoveries = 2
    /// Where the current item started, so the first advance of time counts as a shown frame.
    private var startPosition: Double = 0
    private var positioning = false
    /// Set by the player screen: episode changes slide like a page instead of cutting. Cleared on stop to break the cycle.
    var onSlide: (@MainActor (Int) -> Void)?
    var onSeasonPlayback: (@MainActor (PlaybackRequest) -> Void)?
    private let requestID: UUID
    private let initialPosition: Double
    private let accountToken: UUID
    private let historyOwner: String?
    /// Where this session's progress goes. It is nil when the account changed since the player opened.
    private var historyStore: LibraryStore? {
        guard historyOwner == AccountService.shared.historyOwner,
              historyOwner == nil || accountToken == AccountService.shared.playbackToken,
              recordsLocalHistory || historyOwner != nil else { return nil }
        return app.library.historyStore(for: historyOwner)
    }
    var episode: Episode { detail.episodes[index] }

    init(request: PlaybackRequest, app: AppModel) {
        requestID = request.id
        detail = request.detail; index = request.index; initialPosition = request.position
        position = request.position; previewPosition = request.position
        recordsLocalHistory = request.recordsLocalHistory; self.app = app
        handoff = request.handoff
        lookahead = request.handoff?.lookahead ?? PlaybackLookahead()
        quality = app.quality
        accountToken = AccountService.shared.playbackToken
        historyOwner = AccountService.shared.historyOwner
        speedLocked = request.handoff?.speedLocked ?? false
        transitionFrame = request.handoff?.displayedFrame ?? PlaybackLookahead.frame(PlaybackTarget(detail, index: index, quality: quality))
        request.handoff?.displayedFrame = nil
        sleepTimer.isActivelyPlaying = { [weak self] in
            guard let self else { return false }
            return !self.pausedByRequest && (self.isPlaying || self.buffering || (self.player?.rate ?? 0) > 0)
        }
        sleepTimer.onPauseRequested = { [weak self] in self?.pauseForSleep() }
        sleepTimer.onAutoAdvancePolicyChanged = { [weak self] in
            guard let self else { return }
            self.updateEndAction(autoNext: self.app.autoNext)
        }
        sleepTimer.onNotice = { [weak self] text in self?.showNotice(text) }
        if let deadline = request.sleepDeadline { sleepTimer.inherit(deadline) }
    }

    func start() {
        guard !stopped, autoNextObservation == nil else { return }
        setupRemoteCommands()
        autoNextObservation = app.$autoNext.dropFirst().sink { [weak self] enabled in
            self?.updateEndAction(autoNext: enabled)
            Task { @MainActor in self?.finishPendingItemEnd() }
        }
        sessionNotifications.append(NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in _ = self?.pauseIfSleepTimerExpired() }
        })
        sessionNotifications.append(NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let type = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init)
            let options = AVAudioSession.InterruptionOptions(rawValue: note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0)
            Task { @MainActor in self?.interrupted(began: type == .began, shouldResume: options.contains(.shouldResume)) }
        })
        _ = pauseIfSleepTimerExpired()
        guard !pausedBySleepTimer else { return }
        if let live = handoff?.live {
            handoff?.live = nil
            handoff = nil
            _ = makePlayer(live.player)
            install(episode: live.episode, startAt: initialPosition, ticket: playID)
        } else {
            let outgoingFrame = handoff == nil ? nil : transitionFrame
            handoff = nil
            load(index: index, startAt: initialPosition)
            if transitionFrame == nil { transitionFrame = outgoingFrame }
        }
    }

    func setSleepTimer(minutes: Int?) {
        guard !stopped else { return }
        guard let minutes else { sleepTimer.setOff(); return }
        if minutes <= 0 { pauseForSleep() }
        else { sleepTimer.setPresetMinutes(minutes) }
    }

    func stopAtEpisodeEnd() {
        guard !stopped else { return }
        adoptQueuedEpisodeIfNeeded()
        if finished { pauseForSleep(); return }
        sleepTimer.setEndOfEpisode()
        finishPendingItemEnd()
    }

    private func pauseIfSleepTimerExpired() -> Bool {
        let wasPaused = pausedBySleepTimer
        sleepTimer.refresh()
        return !wasPaused && pausedBySleepTimer
    }

    private func pauseForSleep() {
        adoptQueuedEpisodeIfNeeded()
        pausedBySleepTimer = true
        sleepTimer.setOff(silent: true)
        resumeAfterInterruption = false; scrubbing = false
        cancelSeasonAdvance()
        cancelPreparation()
        frameTask?.cancel(); frameTask = nil
        handoff?.live?.player.pause()
        pause()
        buffering = false
        clearStagedEpisodes()
        lookahead.clear()
        finishPendingItemEnd()
        endMessage = "定时结束，已暂停播放"
        didPausePlayback.send()
    }

    func load(index target: Int, startAt: Double? = nil, recovering: Bool = false, autoPlay: Bool = true) {
        guard detail.episodes.indices.contains(target), !stopped, !pauseIfSleepTimerExpired(), !pausedBySleepTimer else { return }
        adoptQueuedEpisodeIfNeeded()
        cancelSeasonAdvance()
        if !recovering { saveProgress(flush: true) }
        requestTask?.cancel()
        let nextEpisode = detail.episodes[target]
        let chosen = app.quality
        let destination = PlaybackTarget(detail, index: target, quality: chosen)
        let queuedNext = target == index + 1 && chosen == quality ? stagedEpisodes.first?.item : nil
        let opening = lookahead.claim(destination)
        if target != index, rendered, error == nil, let currentEpisode {
            lookahead.rememberForRevisit(currentEpisode, target: PlaybackTarget(detail, index: index, quality: quality))
        }
        transitionFrame = PlaybackLookahead.frame(destination)
        detachItem(keeping: queuedNext)
        if target != index, sleepTimer.blocksAutoAdvance { sleepTimer.setOff(silent: true) }
        pausedByRequest = !autoPlay
        let checkedQuality = qualityToCheck
        qualityToCheck = nil
        if !recovering { recoveries = 0 }
        index = target; playID = UUID(); quality = chosen
        let ticket = playID
        frameTask?.cancel()
        if transitionFrame == nil {
            frameTask = Task { [weak self] in
                guard await PlaybackLookahead.restoreFrame(destination), let self, self.playID == ticket, !self.rendered else { return }
                self.transitionFrame = PlaybackLookahead.frame(destination)
            }
        }
        let saved = startAt ?? sessionPositions[nextEpisode.id]
            ?? historyStore?.position(for: detail.drama.id, episodeID: nextEpisode.id) ?? 0
        positioning = false
        position = saved; duration = 0; previewPosition = saved
        preparing = true; stage = "正在准备播放"; progress = 0; error = nil
        rendered = false; endMessage = nil; holding = false; videoSize = .zero; scrubbing = false; finished = false
        updateNowPlayingInfo()
        requestTask = Task { [weak self] in
            var attempt = 0
            while true {
                do {
                    guard let self, !Task.isCancelled, !self.pauseIfSleepTimerExpired() else { opening.cancel(); return }
                    let task = attempt == 0 ? opening : self.lookahead.claim(destination)
                    let episode = try await withTaskCancellationHandler(operation: { try await task.value }, onCancel: { task.cancel() })
                    guard self.playID == ticket, !self.stopped, !Task.isCancelled else { return }
                    if let checkedQuality,
                       let notice = PlaybackQuality.fallbackNotice(requested: checkedQuality.rawValue, actualDefinition: episode.definition) {
                        self.showQualityNotice(notice)
                    }
                    self.install(episode: episode, startAt: saved, ticket: ticket)
                    return
                } catch {
                    guard let self, self.playID == ticket, !self.stopped, !Task.isCancelled else { return }
                    // One quiet second attempt: a dropped connection or an expired address usually works right away.
                    let shouldRetry: Bool
                    switch error {
                    case PublicEpisodeSource.Failure.unavailable, PublicEpisodeSource.Failure.rateLimited, is DramaAPI.PlaybackRefusal:
                        shouldRetry = false
                    default:
                        shouldRetry = true
                    }
                    if attempt == 0, shouldRetry {
                        attempt += 1; self.stage = "正在重新连接"
                        try? await Task.sleep(nanoseconds: 700_000_000)
                        guard self.playID == ticket, !self.stopped, !Task.isCancelled else { return }
                        continue
                    }
                    self.preparing = false; self.error = friendlyError(error); self.stage = "准备失败"
                    return
                }
            }
        }
    }

    private func makePlayer(_ player: AVPlayer = AVQueuePlayer()) -> AVPlayer {
        #if targetEnvironment(simulator)
        if ProcessInfo.processInfo.environment["HONGGUO_QA_SILENT"] == "1" { player.volume = 0 }
        #endif
        setEndAction(.pause, on: player)
        // AVPlayer waits for enough data and then resumes by itself. Without this a slow range stalled playback and
        // left it paused until the user tapped.
        player.automaticallyWaitsToMinimizeStalling = true
        player.audiovisualBackgroundPlaybackPolicy = app.backgroundPlayback ? .continuesIfPossible : .automatic
        playerObservations.append(player.observe(\.timeControlStatus, options: [.initial, .new]) { [weak self] player, change in
            let status = change.newValue ?? player.timeControlStatus
            Task { @MainActor in
                guard let self, self.player === player else { return }
                self.trace("transport=\(status.rawValue)")
                self.adoptQueuedEpisodeIfNeeded()
                guard !self.pauseIfSleepTimerExpired() else { return }
                if self.pausedBySleepTimer {
                    if player.timeControlStatus != .paused || player.rate != 0 { player.pause() }
                    return
                }
                guard !self.finished, !self.preparing, player.currentItem === self.currentPlaybackItem else { return }
                self.isPlaying = player.timeControlStatus == .playing
                self.buffering = player.timeControlStatus == .waitingToPlayAtSpecifiedRate
                if !self.isPlaying { self.endHold() }
                if !self.preparing, self.rendered { self.prepareUpcomingIfReady() }
                self.updateNowPlayingInfo()
            }
        })
        playerObservations.append(player.observe(\.currentItem, options: [.new]) { [weak self] player, _ in
            Task { @MainActor in
                guard let self, self.player === player else { return }
                self.adoptQueuedEpisodeIfNeeded()
                _ = self.pauseIfSleepTimerExpired()
                self.finishPendingItemEnd()
            }
        })
        playerObservations.append(player.observe(\.status, options: [.new]) { [weak self] player, _ in
            Task { @MainActor in
                guard let self, self.player === player, player.status == .failed, self.currentEpisode != nil,
                      !self.pausedByRequest, !self.finished, self.error == nil else { return }
                self.failed("播放器中断，请重试。")
            }
        })
        periodic = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main) { [weak self, weak player] _ in
            Task { @MainActor in
                guard let self, let player, self.player === player else { return }
                self.tick()
            }
        }
        self.player = player
        return player
    }

    private func install(episode: OpenEpisode, startAt: Double, ticket: UUID) {
        guard !pauseIfSleepTimerExpired(), !pausedBySleepTimer else { return }
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
        if player?.status == .failed {
            clearStagedEpisodes()
            lookahead.clear()
            releasePlayer()
            episode.renewItemForRevisit()
        }
        let player = self.player ?? makePlayer()
        let item = episode.item
        currentEpisode = episode; episode.stream.resume()
        preparing = false; buffering = true; startPosition = max(0, startAt)
        observeItem(item, ticket: ticket)
        let continuing = player.currentItem === item
        if !continuing {
            if let queue = player as? AVQueuePlayer, queue.items().dropFirst().first === item {
                queue.advanceToNextItem()
            } else {
                clearStagedEpisodes()
                player.replaceCurrentItem(with: item)
            }
        }
        retiringEpisode = nil
        player.defaultRate = playbackSpeed
        if startAt > 0.5 && !continuing {
            positioning = true
            player.seek(to: CMTime(seconds: startAt, preferredTimescale: 600), toleranceBefore: CMTime(seconds: 0.5, preferredTimescale: 600), toleranceAfter: .zero) { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.playID == ticket, !self.stopped else { return }
                    self.positioning = false
                    if self.rendered { self.recordFirstFrame() }
                    guard !self.pausedByRequest, !self.pauseIfSleepTimerExpired(), !self.pausedBySleepTimer else { return }
                    self.currentStream?.resume()
                    self.player?.playImmediately(atRate: self.playbackSpeed)
                }
            }
        } else if !pausedByRequest { player.playImmediately(atRate: playbackSpeed) }
    }

    private func observeItem(_ item: AVPlayerItem, ticket: UUID) {
        itemObservations.append(item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
            Task { @MainActor in
                guard let self, self.playID == ticket else { return }
                if item.status == .failed { self.failed("视频播放失败，请重试。") }
                let length = item.duration.seconds
                if length.isFinite && length > 0 { self.duration = length }
            }
        })
        itemObservations.append(item.observe(\.presentationSize, options: [.initial, .new]) { [weak self] item, _ in
            let size = item.presentationSize
            Task { @MainActor in guard let self, self.playID == ticket, size.width > 0, size.height > 0 else { return }; self.videoSize = size }
        })
        itemNotifications.append(NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in Task { @MainActor in self?.itemDidEnd(ticket: ticket) } })
        itemNotifications.append(NotificationCenter.default.addObserver(forName: .AVPlayerItemFailedToPlayToEndTime, object: item, queue: .main) { [weak self] _ in Task { @MainActor in guard let self, self.playID == ticket else { return }; self.failed("视频播放中断，请重试。") } })
    }

    private func tick() {
        let didAdvance = adoptQueuedEpisodeIfNeeded()
        finishPendingItemEnd()
        guard let player, let item = currentPlaybackItem, player.currentItem === item,
              !stopped, !preparing, !finished, !positioning else { return }
        let now = player.currentTime().seconds
        if now.isFinite { position = max(0, now) }
        let total = item.duration.seconds
        if total.isFinite && total > 0 { duration = total }
        guard !pauseIfSleepTimerExpired(), !pausedBySleepTimer else { return }
        // The layer reports its first frame; time moving forward is the backup for a swapped item that kept it set.
        if !rendered, player.timeControlStatus == .playing, now.isFinite, now > startPosition + 0.2 { firstFrame(ticket: playID) }
        if Date().timeIntervalSince(lastSave) > 5 { saveProgress() }
        if !didAdvance { prepareUpcomingIfReady() }
        updateNowPlayingInfo()
    }

    /// A failed item reloads from where it was, quietly, a couple of times before the error is shown.
    private func failed(_ message: String) {
        guard !stopped, !pauseIfSleepTimerExpired(), !pausedBySleepTimer else { return }
        if recoveries < Self.maximumRecoveries {
            recoveries += 1
            let resumeAt = position
            load(index: index, startAt: resumeAt, recovering: true, autoPlay: !pausedByRequest)
            return
        }
        error = message; buffering = false; isPlaying = false; player?.pause()
        updateEndAction(autoNext: app.autoNext)
    }

    private func interrupted(began: Bool, shouldResume: Bool) {
        guard !stopped, !pauseIfSleepTimerExpired(), !pausedBySleepTimer else { return }
        if began {
            resumeAfterInterruption = isPlaying
            pause()
            if resumeAfterInterruption { didPausePlayback.send() }
        } else if shouldResume, resumeAfterInterruption, !finished, error == nil {
            resumeAfterInterruption = false
            pausedByRequest = false
            updateEndAction(autoNext: app.autoNext)
            currentStream?.resume(); player?.playImmediately(atRate: playbackSpeed)
        }
    }

    func firstFrame(ticket: UUID) {
        guard ticket == playID, !rendered, let player, let item = currentPlaybackItem, player.currentItem === item,
              !preparing, !stopped else { return }
        rendered = true; buffering = player.timeControlStatus == .waitingToPlayAtSpecifiedRate
        if let episode = currentEpisode {
            let target = PlaybackTarget(detail, index: index, quality: quality)
            frameTask?.cancel()
            frameTask = Task(priority: .utility) { await PlaybackLookahead.capture(episode, target: target) }
        }
        if !positioning { recordFirstFrame() }
    }

    private func recordFirstFrame() {
        guard let historyStore, let player else { return }
        let value = player.currentTime().seconds
        historyStore.record(drama: detail.drama, episode: episode, position: value.isFinite ? max(0, value) : position)
        historyStore.flush()
    }

    func firstFrame(for item: AVPlayerItem) -> UUID? {
        adoptQueuedEpisodeIfNeeded()
        guard currentPlaybackItem === item, player?.currentItem === item else { return nil }
        firstFrame(ticket: playID)
        return playID
    }

    func toggle() {
        guard !stopped, !pauseIfSleepTimerExpired() else { return }
        adoptQueuedEpisodeIfNeeded()
        if player?.status == .failed {
            retry()
        } else if pausedBySleepTimer {
            pausedBySleepTimer = false; endMessage = nil
            if finished || currentEpisode == nil || error != nil || quality != app.quality {
                retry()
            } else {
                pausedByRequest = false
                updateEndAction(autoNext: app.autoNext)
                currentStream?.resume(); player?.playImmediately(atRate: playbackSpeed)
            }
        } else if finished {
            load(index: index, startAt: 0)
        } else if isPlaying || (player?.rate ?? 0) > 0 {
            pause()
            didPausePlayback.send()
        } else {
            pausedByRequest = false
            updateEndAction(autoNext: app.autoNext)
            endHold(); endMessage = nil; currentStream?.resume(); player?.playImmediately(atRate: playbackSpeed)
        }
    }
    func pause() {
        adoptQueuedEpisodeIfNeeded()
        pausedByRequest = true
        updateEndAction(autoNext: app.autoNext)
        endHold(); player?.pause(); currentStream?.pause(); lookahead.pause(); isPlaying = false; saveProgress(flush: true)
        updateNowPlayingInfo()
    }
    /// A drag across the full width moves through the whole episode, or through this much of a longer one.
    nonisolated static let dragSeekSpan: Double = 180
    /// Where a sideways drag of `fraction` of the width (negative to the left) lands from `start`, held a second short of the end.
    nonisolated static func dragSeekTarget(start: Double, duration: Double, fraction: Double) -> Double {
        guard duration > 0 else { return start }
        return min(max(0, start + min(duration, dragSeekSpan) * fraction), max(0, duration - 1))
    }
    /// A sideways drag across the picture previews like the slider; releasing seeks only when the position really moved.
    func beginDragSeek() -> Bool {
        // A seek starts from a hold, so a 2× hold in progress is ended (by setSeeking) rather than refused.
        guard player != nil, rendered, !scrubbing, duration > 0, error == nil else { return false }
        setSeeking(true); return scrubbing
    }
    func endDragSeek(from start: Double, commit: Bool) {
        guard scrubbing else { return }
        if commit, abs(previewPosition - start) > 0.2 { setSeeking(false) } else { scrubbing = false }
    }
    var holdSpeed: Float { PlaybackSpeed.holdRate(for: app.speed) }
    var playbackSpeed: Float { holding || speedLocked ? holdSpeed : app.speed }
    var canLockSpeed: Bool { isPlaying && rendered && !scrubbing && !speedLocked }

    func setSpeed(_ speed: Float) {
        app.speed = PlaybackSpeed.normalize(speed)
        holding = false
        speedLocked = false
        applyPlaybackSpeed()
    }

    func lockSpeed() {
        guard canLockSpeed else { return }
        speedLocked = true
        holding = false
        applyPlaybackSpeed()
    }

    func unlockSpeed() {
        guard speedLocked else { return }
        speedLocked = false
        applyPlaybackSpeed()
    }
    /// Switches 清晰度 for this and later episodes, continuing from the same position.
    func setQuality(_ value: VideoQuality) {
        app.quality = value
        guard value != quality, !stopped else { return }
        let keepsPlaying = finished || isPlaying || buffering || (player?.rate ?? 0) > 0 || preparing
        qualityToCheck = value
        load(index: index, startAt: finished ? 0 : position, autoPlay: keepsPlaying)
    }

    func showNotice(_ text: String) {
        noticeTask?.cancel()
        notice = text
        noticeTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(2.6)) } catch { return }
            self?.notice = nil
        }
    }

    private func showQualityNotice(_ text: String) {
        qualityNoticeTask?.cancel()
        qualityNotice = text
        qualityNoticeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.6))
            guard !Task.isCancelled else { return }
            self?.qualityNotice = nil
        }
    }
    func beginHold() { guard canLockSpeed, !holding else { return }; holding = true; applyPlaybackSpeed(); Haptics.holdSpeedBegan() }
    func endHold() { guard holding else { return }; holding = false; applyPlaybackSpeed() }

    private func applyPlaybackSpeed() {
        guard let player else { return }
        let rate = playbackSpeed
        player.defaultRate = rate
        if player.timeControlStatus != .paused, player.rate != rate { player.rate = rate }
        updateNowPlayingInfo()
    }
    func setSeeking(_ editing: Bool) {
        guard !stopped, !pauseIfSleepTimerExpired(), !pausedBySleepTimer else { return }
        endHold()
        if editing { previewPosition = position; scrubbing = true }
        else {
            cancelSeasonAdvance()
            scrubbing = false; finished = false; endMessage = nil
            // A paused stream would hold the seek's reads until play; the new picture should show right away.
            currentStream?.resume()
            player?.seek(to: CMTime(seconds: max(0, previewPosition), preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
            position = previewPosition; saveProgress()
        }
    }
    func next() {
        adoptQueuedEpisodeIfNeeded()
        guard index + 1 < detail.episodes.count else { endMessage = "已到最后一集"; return }
        go(to: index + 1)
    }

    func previous() {
        adoptQueuedEpisodeIfNeeded()
        guard index > 0 else { endMessage = "已经是第一集"; return }
        go(to: index - 1)
    }
    func turnPage(to target: Int, from origin: UUID) {
        guard !stopped, !pauseIfSleepTimerExpired() else { return }
        adoptQueuedEpisodeIfNeeded()
        guard playID == origin, target != index, detail.episodes.indices.contains(target) else { return }
        pausedBySleepTimer = false
        load(index: target)
    }

    /// Buttons, autoplay and the episode sheet all switch through here, so they slide like a user swipe when a screen is attached.
    func go(to target: Int) {
        guard detail.episodes.indices.contains(target), !stopped, !pauseIfSleepTimerExpired() else { return }
        adoptQueuedEpisodeIfNeeded()
        if pausedBySleepTimer {
            if target == index { toggle() }
            else {
                pausedBySleepTimer = false
                load(index: target)
            }
            return
        }
        guard target != index else { return }
        if !pictureInPicture, UIApplication.shared.applicationState == .active, let onSlide { onSlide(target) }
        else { load(index: target) }
    }
    func retry() {
        guard !stopped, !pauseIfSleepTimerExpired() else { return }
        pausedBySleepTimer = false
        recoveries = 0; load(index: index, startAt: finished ? 0 : position)
    }
    func suspend() {
        guard !stopped, !pauseIfSleepTimerExpired(), !pausedBySleepTimer else { return }
        pause()
        clearStagedEpisodes()
        updateEndAction(autoNext: app.autoNext)
        lookahead.clear()
        finishPendingItemEnd()
        if preparing {
            cancelPreparation()
            error = "播放准备已暂停，回到前台后可重试。"
        }
    }

    private func cancelPreparation() {
        guard preparing else { return }
        requestTask?.cancel(); requestTask = nil; playID = UUID(); preparing = false
    }
    func setPictureInPicture(_ active: Bool) {
        pictureInPicture = active
        if active { prepareUpcomingIfReady() }
    }

    func preferencesChanged() {
        player?.audiovisualBackgroundPlaybackPolicy = app.backgroundPlayback ? .continuesIfPossible : .automatic
        updateEndAction(autoNext: app.autoNext)
        finishPendingItemEnd()
        prepareUpcomingIfReady()
    }

    private func recordCompletion() {
        sessionPositions[episode.id] = 0
        let itemDuration = currentPlaybackItem?.duration.seconds ?? 0
        let total = itemDuration.isFinite && itemDuration > 0 ? itemDuration : duration
        if rendered { AccountService.shared.observePlayback(drama: detail.drama, episode: episode, position: total, duration: total, token: accountToken, force: true) }
        if let historyStore {
            historyStore.updatePosition(dramaID: detail.drama.id, episodeID: episode.id, position: 0, completed: true)
            historyStore.flush()
        }
    }

    @discardableResult
    private func adoptQueuedEpisodeIfNeeded() -> Bool {
        guard let player = player as? AVQueuePlayer, let item = player.currentItem, !stopped, !preparing, !finished,
              let offset = stagedEpisodes.firstIndex(where: { $0.item === item }) else { return false }
        let next = stagedEpisodes[offset]
        let nextIndex = index + offset + 1
        pendingItemEnd = nil
        queueEndFallback?.cancel(); queueEndFallback = nil
        for (distance, episode) in stagedEpisodes.prefix(offset + 1).enumerated() {
            lookahead.consumePrepared(episode, for: PlaybackTarget(detail, index: index + distance + 1, quality: quality))
        }
        stagedEpisodes.removeFirst(offset + 1)
        updateEndAction(autoNext: app.autoNext)
        let successor = stagedEpisodes.first?.item
        trace("native-advance target=\(nextIndex + 1) nextSize=\(item.presentationSize) nextDuration=\(item.duration.seconds) successorStaged=\(successor != nil) successorStatus=\(successor.map { String($0.status.rawValue) } ?? "none")")
        recordCompletion()
        removeItemObservers()
        if let currentEpisode { lookahead.rememberForRevisit(currentEpisode, target: PlaybackTarget(detail, index: index, quality: quality)) }
        frameTask?.cancel(); frameTask = nil
        endHold()
        currentEpisode = next
        transitionFrame = nil; rendered = false; scrubbing = false
        let now = player.currentTime().seconds
        position = now.isFinite ? max(0, now) : 0
        startPosition = 0; previewPosition = position; duration = 0; videoSize = .zero
        error = nil; endMessage = nil; recoveries = 0
        isPlaying = player.timeControlStatus == .playing
        buffering = player.timeControlStatus == .waitingToPlayAtSpecifiedRate
        index = nextIndex; playID = UUID()
        observeItem(item, ticket: playID)
        watchQueuedStart(next, ticket: playID)
        updateNowPlayingInfo()
        return true
    }

    private func itemDidEnd(ticket: UUID) {
        guard playID == ticket, !stopped, !finished, !adoptQueuedEpisodeIfNeeded() else { return }
        pendingItemEnd = ticket
        finishPendingItemEnd()
        guard pendingItemEnd == ticket else { return }
        queueEndFallback?.cancel()
        queueEndFallback = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            guard let self, self.pendingItemEnd == ticket, !self.adoptQueuedEpisodeIfNeeded() else { return }
            if let player = self.player { self.setEndAction(.pause, on: player) }
            self.finishPendingItemEnd()
        }
    }

    private func watchQueuedStart(_ episode: OpenEpisode, ticket: UUID, retried: Bool = false) {
        queueRecovery?.cancel()
        queueRecovery = Task { [weak self, weak episode] in
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            guard let self, let episode, self.playID == ticket, self.currentEpisode === episode,
                  !self.stopped, !self.finished, !self.pausedByRequest, !self.pausedBySleepTimer,
                  !self.scrubbing, !self.positioning, self.error == nil,
                  let player = self.player, player.currentItem === episode.item,
                  player.currentTime().seconds < 0.2 else { return }
            if retried {
                self.pause()
                self.buffering = false
                self.error = "下一集未能开始播放，请重试。"
                return
            }
            self.detachItem()
            self.playID = UUID()
            self.rendered = false
            episode.renewItemForRevisit()
            self.install(episode: episode, startAt: 0, ticket: self.playID)
            self.watchQueuedStart(episode, ticket: self.playID, retried: true)
        }
    }

    private func finishPendingItemEnd() {
        guard let ticket = pendingItemEnd, playID == ticket, !stopped, !finished,
              !adoptQueuedEpisodeIfNeeded() else { return }
        if let queue = player as? AVQueuePlayer, queue.actionAtItemEnd == .advance,
           let next = stagedEpisodes.first?.item, next.status != .failed,
           queue.items().contains(where: { $0 === next }) { return }
        guard !adoptQueuedEpisodeIfNeeded() else { return }
        trace("finish-without-advance autoNext=\(app.autoNext) stoppedByUser=\(pausedByRequest)")
        pendingItemEnd = nil
        queueEndFallback?.cancel(); queueEndFallback = nil
        recordCompletion()
        endHold(); isPlaying = false; position = 0; finished = true
        updateEndAction(autoNext: app.autoNext)
        if sleepTimer.consumeEpisodeEnded() { pauseForSleep(); return }
        guard !pauseIfSleepTimerExpired(), !pausedBySleepTimer else { return }
        if index + 1 < detail.episodes.count { if app.autoNext && !pausedByRequest { load(index: index + 1, startAt: 0) } else { endMessage = "本集已播完，上滑观看下一集" } }
        else {
            endMessage = "已播完最后一集"
            seasonTask = Task { [weak self] in await self?.advanceSeason() }
        }
        updateNowPlayingInfo()
    }

    /// After the last episode, continues with the next season when it is on line and autoplay is on.
    private func advanceSeason() async {
        guard canAdvanceSeason(),
              let works = try? await DramaAPI.shared.related(id: detail.drama.id),
              canAdvanceSeason(),
              let next = RelatedWorks.nextSeason(works) else { return }
        if next.upcoming {
            let release = (try? await DramaAPI.shared.upcomingRelease(id: next.id, title: next.drama.title)) ?? ""
            guard canAdvanceSeason() else { return }
            endMessage = "已播完最后一集，\(next.season)\(release.isEmpty ? "待上线" : release)，可在详情页预约"
        } else if app.autoNext, app.openingDramaID == nil, let onSeasonPlayback {
            seasonOpening = app.openPlayback(next.drama, canPresent: { [weak self] in
                guard let self else { return false }
                return self.canAdvanceSeason() && self.app.autoNext
            }, sleepDeadline: { [weak self] in self?.sleepTimer.handoffDeadline }, present: onSeasonPlayback)
        } else {
            endMessage = "已播完最后一集，\(next.season)可在详情页观看"
        }
    }

    private func canAdvanceSeason() -> Bool {
        !Task.isCancelled && !stopped && finished && !pauseIfSleepTimerExpired()
            && !pausedBySleepTimer && app.playback?.id == requestID
    }

    private func cancelSeasonAdvance() {
        seasonTask?.cancel(); seasonTask = nil
        seasonOpening?.cancel(); seasonOpening = nil
    }

    /// A few seconds into an episode, the next one is opened and its start downloaded (the whole episode when
    /// 下一集整集预加载 is on), so autoplay, a swipe or the next button start it without waiting.
    private func prepareUpcomingIfReady() {
        guard !adoptQueuedEpisodeIfNeeded() else { return }
        guard rendered, !stopped, !pausedBySleepTimer, !scrubbing, let player else { lookahead.pause(); return }
        let targets = detail.episodes.indices.dropFirst(index + 1).prefix(2).map { PlaybackTarget(detail, index: $0, quality: quality) }
        let measuredDepth = PlaybackLookahead.depth(player: player, speed: player.rate)
        let headless = pictureInPicture || app.backgroundPlayback
        let remaining = duration - position
        let needsNext = headless && app.autoNext && duration > 0 && remaining <= 15 * Double(playbackSpeed)
        let depth = needsNext ? max(1, measuredDepth) : measuredDepth
        lookahead.update(targets, depth: depth, wholeFirst: app.preloadNext)
        guard let queue = player as? AVQueuePlayer, let current = currentPlaybackItem,
              !finished, error == nil, !pausedByRequest, player.timeControlStatus == .playing else { return }
        var predecessor = stagedEpisodes.last?.item ?? current
        for target in targets.dropFirst(stagedEpisodes.count) {
            if !stagedEpisodes.isEmpty {
                let remaining = current.duration.seconds - player.currentTime().seconds
                guard depth > 0, remaining > 0.5 * Double(max(1, player.rate)) else { break }
            }
            guard predecessor.status != .failed, let prepared = lookahead.preparedEpisode(for: target),
                  queue.canInsert(prepared.item, after: predecessor), queue.currentItem === current else { break }
            queue.insert(prepared.item, after: predecessor)
            stagedEpisodes.append(prepared)
            predecessor = prepared.item
            trace("staged target=\(target.index + 1) itemDuration=\(predecessor.duration.seconds)")
        }
        guard !adoptQueuedEpisodeIfNeeded() else { return }
        updateEndAction(autoNext: app.autoNext)
    }

    private func clearStagedEpisodes(keeping next: AVPlayerItem? = nil) {
        if let queue = player as? AVQueuePlayer {
            for item in queue.items().dropFirst() where item !== next { queue.remove(item) }
        }
        stagedEpisodes.removeAll()
    }

    private func observeStagedHead() {
        stagedItemObservation = stagedEpisodes.first?.item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
            Task { @MainActor in
                guard let self, self.stagedEpisodes.first?.item === item, item.status == .failed else { return }
                guard !self.adoptQueuedEpisodeIfNeeded() else { return }
                self.updateEndAction(autoNext: self.app.autoNext)
                self.finishPendingItemEnd()
            }
        }
    }

    private func updateEndAction(autoNext: Bool) {
        guard let player else { return }
        let next = stagedEpisodes.first?.item
        let shouldAdvance = autoNext && next != nil && next?.status != .failed
            && !sleepTimer.blocksAutoAdvance && !pausedBySleepTimer && !pausedByRequest
            && !stopped && !finished && error == nil
        setEndAction(shouldAdvance ? .advance : .pause, on: player)
    }

    private func setEndAction(_ action: AVPlayer.ActionAtItemEnd, on player: AVPlayer) {
        let previous = player.actionAtItemEnd
        guard previous != action else { return }
        player.actionAtItemEnd = action
        trace("end-action=\(action == .advance ? "advance" : "pause") previous=\(previous.rawValue)")
    }

    private func saveProgress(flush: Bool = false) {
        guard rendered, !finished, !positioning, let item = currentPlaybackItem, player?.currentItem === item else { return }
        let value = player?.currentTime().seconds ?? position
        let current = value.isFinite ? max(0, value) : position
        sessionPositions[episode.id] = current
        if let historyStore {
            historyStore.updatePosition(dramaID: detail.drama.id, episodeID: episode.id, position: current)
            if flush { historyStore.flush() }
        }
        AccountService.shared.observePlayback(drama: detail.drama, episode: episode, position: current, duration: duration, token: accountToken, force: flush)
        lastSave = Date()
    }

    /// Lets go of the current item's observers and keeps the player and its last picture until the next item arrives.
    private func detachItem(keeping next: AVPlayerItem? = nil) {
        pendingItemEnd = nil
        queueEndFallback?.cancel(); queueEndFallback = nil
        queueRecovery?.cancel(); queueRecovery = nil
        if let player { setEndAction(.pause, on: player) }
        endHold(); player?.pause()
        clearStagedEpisodes(keeping: next)
        removeItemObservers()
        isPlaying = false; buffering = false
        if let currentEpisode {
            retiringEpisode = currentEpisode
            self.currentEpisode = nil
        }
    }

    private func removeItemObservers() {
        itemObservations.removeAll()
        itemNotifications.forEach { NotificationCenter.default.removeObserver($0) }
        itemNotifications.removeAll()
    }

    private func releasePlayer() {
        playerObservations.removeAll()
        if let periodic, let player { player.removeTimeObserver(periodic) }
        periodic = nil
        if let queue = player as? AVQueuePlayer { queue.removeAllItems() } else { player?.replaceCurrentItem(with: nil) }
        player = nil
    }

    func stop() {
        guard !stopped else { return }
        adoptQueuedEpisodeIfNeeded()
        saveProgress(flush: true); stopped = true; onSlide = nil; onSeasonPlayback = nil
        autoNextObservation = nil
        qualityNoticeTask?.cancel(); qualityNoticeTask = nil; qualityNotice = nil
        noticeTask?.cancel(); noticeTask = nil; notice = nil
        sleepTimer.stop()
        let releasesAudioSession = Self.nowPlayingOwner === self
        teardownRemoteCommands()
        cancelSeasonAdvance()
        resumeAfterInterruption = false; preparing = false; scrubbing = false; pausedBySleepTimer = false
        handoff?.live?.player.pause(); handoff = nil
        requestTask?.cancel(); requestTask = nil; lookahead.clear(); playID = UUID()
        frameTask?.cancel(); frameTask = nil
        detachItem()
        releasePlayer()
        sessionNotifications.forEach { NotificationCenter.default.removeObserver($0) }; sessionNotifications.removeAll()
        retiringEpisode = nil
        if releasesAudioSession {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    private func setupRemoteCommands() {
        #if os(iOS)
        guard remoteCommandTokens.isEmpty else { return }
        Self.nowPlayingOwner?.teardownRemoteCommands()
        Self.nowPlayingOwner = self
        let center = MPRemoteCommandCenter.shared()
        let playToken = center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                guard let self, Self.nowPlayingOwner === self, !self.isPlaying, !self.buffering,
                      (self.player?.rate ?? 0) == 0 else { return }
                self.toggle()
            }
            return .success
        }
        let pauseToken = center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                guard let self, Self.nowPlayingOwner === self else { return }
                self.pause()
                self.didPausePlayback.send()
            }
            return .success
        }
        let toggleToken = center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                guard let self, Self.nowPlayingOwner === self else { return }
                self.toggle()
            }
            return .success
        }
        let nextToken = center.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                guard let self, Self.nowPlayingOwner === self else { return }
                self.next()
            }
            return .success
        }
        let prevToken = center.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                guard let self, Self.nowPlayingOwner === self else { return }
                self.previous()
            }
            return .success
        }
        let seekToken = center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let posEvent = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let target = posEvent.positionTime
            Task { @MainActor in
                guard let self, Self.nowPlayingOwner === self, target.isFinite else { return }
                self.adoptQueuedEpisodeIfNeeded()
                guard self.duration > 0 else { return }
                self.previewPosition = min(max(0, target), self.duration)
                self.setSeeking(false)
                self.updateNowPlayingInfo()
            }
            return .success
        }
        center.playCommand.isEnabled = true
        center.pauseCommand.isEnabled = true
        center.togglePlayPauseCommand.isEnabled = true
        center.nextTrackCommand.isEnabled = detail.episodes.count > 1
        center.previousTrackCommand.isEnabled = detail.episodes.count > 1
        center.changePlaybackPositionCommand.isEnabled = true
        remoteCommandTokens = [
            (center.playCommand, playToken),
            (center.pauseCommand, pauseToken),
            (center.togglePlayPauseCommand, toggleToken),
            (center.nextTrackCommand, nextToken),
            (center.previousTrackCommand, prevToken),
            (center.changePlaybackPositionCommand, seekToken),
        ]
        updateNowPlayingInfo()
        #endif
    }

    private func teardownRemoteCommands() {
        #if os(iOS)
        for (command, token) in remoteCommandTokens {
            command.removeTarget(token)
        }
        remoteCommandTokens.removeAll()
        if Self.nowPlayingOwner === self {
            Self.nowPlayingOwner = nil
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        }
        #endif
    }

    private func updateNowPlayingInfo() {
        #if os(iOS)
        guard !stopped, Self.nowPlayingOwner === self else { return }
        let center = MPRemoteCommandCenter.shared()
        center.nextTrackCommand.isEnabled = index + 1 < detail.episodes.count
        center.previousTrackCommand.isEnabled = index > 0
        center.changePlaybackPositionCommand.isEnabled = duration > 0 && !pausedBySleepTimer
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: detail.drama.title,
            MPMediaItemPropertyArtist: "第 \(episode.index) 集 / 共 \(detail.episodes.count) 集",
            MPNowPlayingInfoPropertyElapsedPlaybackTime: max(0, position),
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? Double(playbackSpeed) : 0.0,
        ]
        if duration > 0 {
            info[MPMediaItemPropertyPlaybackDuration] = duration
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        #endif
    }
}
