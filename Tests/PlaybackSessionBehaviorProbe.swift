import AVFoundation
import Foundation
import os
@testable import Hongguo

/// Session behaviours the continuity probe leaves open: a late end notification, suspending while the queue advances,
/// speed and hold rates, the 清晰度 switch (fallback notice, kept pause), completion history and bounded whole-file preload.
/// Runs the production PlayerSession and AVQueuePlayer on local fixtures, argv[1] a small movie and argv[2] a movie larger than the head window.
@main @MainActor
struct PlaybackSessionBehaviorProbe {
    struct Failure: Error, CustomStringConvertible { let description: String }

    static func require(_ condition: Bool, _ message: String) throws {
        if !condition { throw Failure(description: message) }
    }

    static func eventually(_ message: String, _ condition: () -> Bool) async throws {
        for _ in 0..<200 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(30))
        }
        throw Failure(description: message)
    }

    static func seekNearEnd(_ player: AVPlayer) async throws {
        guard let duration = player.currentItem?.duration.seconds, duration.isFinite, duration > 1 else {
            throw Failure(description: "no playable item duration")
        }
        await player.seek(to: CMTime(seconds: duration - 0.65, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    /// Local episodes served from memory. `fetched` counts the bytes each episode asked for.
    @MainActor
    final class Fixture {
        let drama: Drama
        let detail: DramaDetail
        let cache: ProgressiveCache
        let fetched = OSAllocatedUnfairLock(initialState: [Int: Int]())
        let root: URL
        let lookahead: PlaybackLookahead

        init(media: Data, episodeCount: Int) {
            root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            cache = ProgressiveCache(root: root)
            drama = Drama(id: UUID().uuidString, title: "行为探针", coverURL: "", summary: "", episodeCount: episodeCount)
            let episodes = (1...episodeCount).map { Episode(id: "behavior-\($0)", index: $0, title: "第 \($0) 集") }
            detail = DramaDetail(drama: drama, episodes: episodes)
            let drama = self.drama, detail = self.detail, cache = self.cache, fetched = self.fetched
            lookahead = PlaybackLookahead { target in
                // The server has no 1080p for this series and offers 720p instead.
                let definition = target.quality == .p1080 ? "720p" : (target.quality == .automatic ? "720p" : target.quality.rawValue)
                let track = VideoTrack(url: URL(string: "https://test.qznovelvod.com/fixture.mp4")!, spadeA: "", encrypted: false, definition: definition)
                let index = target.index
                let source = try await ProgressiveSource.open(track: track, episodeID: "\(drama.id)-\(index)-\(definition)", cache: cache, fetch: { range in
                    let end = min(range.upperBound, media.count)
                    guard range.lowerBound < end else { throw Failure(description: "out-of-bounds request") }
                    fetched.withLock { $0[index, default: 0] += end - range.lowerBound }
                    return MediaRangeReply(data: media.subdata(in: range.lowerBound..<end), total: media.count)
                })
                return await OpenEpisode(detail: detail, stream: ProgressivePlayback.make(source: source), definition: definition)
            }
        }

        func session(index: Int, app: AppModel) -> PlayerSession {
            let request = PlaybackRequest(detail: detail, index: index, position: 0, recordsLocalHistory: true,
                                          handoff: FeedHandoff(lookahead: lookahead, live: nil, speedLocked: false))
            return PlayerSession(request: request, app: app)
        }

        func tearDown(app: AppModel) {
            app.library.removeHistory(id: drama.id)
            try? FileManager.default.removeItem(at: root)
        }
    }

    static func main() async throws {
        let small = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
        let large = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[2]))
        try await lateEndAndSuspend(media: small)
        try await queueFallbackAndSleepTimer(media: small)
        try await speedAndCompletion(media: small)
        try await qualitySwitch(media: small)
        try await boundedPreload(media: large)
    }

    static func lateEndAndSuspend(media: Data) async throws {
        let app = AppModel()
        app.quality = .p720; app.speed = 1.5; app.autoNext = true; app.preloadNext = true
        let fixture = Fixture(media: media, episodeCount: 3)
        defer { fixture.tearDown(app: app) }
        let session = fixture.session(index: 0, app: app)
        session.start()
        try await eventually("first episode did not play") { session.rendered && session.isPlaying }
        guard let queue = session.player as? AVQueuePlayer, let first = queue.currentItem else { throw Failure(description: "no queue") }
        try await eventually("second episode was not staged") { queue.items().count >= 2 && queue.actionAtItemEnd == .advance }
        let second = queue.items()[1]
        try await seekNearEnd(queue)
        try await eventually("queue did not advance to episode 2") { session.index == 1 && queue.currentItem === second }
        let ticket = session.playID
        // AVFoundation can post the previous item's end notification after the queue already moved on.
        NotificationCenter.default.post(name: .AVPlayerItemDidPlayToEndTime, object: first)
        try await Task.sleep(for: .milliseconds(250))
        try require(session.index == 1 && session.playID == ticket && queue.currentItem === second && queue.rate == 1.5,
                    "a late end notification for the previous item disturbed the new episode")
        print("PASS: late end notification after a native advance changed nothing")

        try await eventually("third episode was not staged") { queue.items().count == 2 && queue.actionAtItemEnd == .advance }
        let pending = queue.items()[1]
        queue.advanceToNextItem()
        session.suspend()
        try require(session.index == 2 && queue.currentItem === pending && queue.rate == 0 && !session.isPlaying,
                    "suspending while the queue advanced did not adopt and pause the new item")
        try require(queue.items().count == 1 && queue.actionAtItemEnd == .pause, "suspend left staged items or an armed advance")
        session.stop()
        try require(queue.items().isEmpty, "stopping left items attached")
        print("PASS: suspend during queue advancement adopted episode 3 paused with an empty queue")
    }

    static func speedAndCompletion(media: Data) async throws {
        let app = AppModel()
        app.quality = .p720; app.speed = 1.5; app.autoNext = true; app.preloadNext = true
        let fixture = Fixture(media: media, episodeCount: 3)
        defer { fixture.tearDown(app: app) }
        let session = fixture.session(index: 2, app: app)
        session.start()
        try await eventually("last episode did not play") { session.rendered && session.isPlaying }
        guard let player = session.player else { throw Failure(description: "no player") }
        let recorded = app.library.progress(for: fixture.drama.id)
        try require(recorded?.episodeID == "behavior-3" && recorded?.completed == false, "first frame did not record the episode in local history")

        try require(session.holdSpeed == 2, "hold from 1.5× must be 2×")
        session.beginHold()
        try require(session.holding && player.rate == 2, "hold did not apply 2×")
        session.endHold()
        try require(!session.holding && player.rate == 1.5, "ending the hold did not restore the default")
        session.setSpeed(3)
        try require(app.speed == 3 && player.rate == 3 && session.holdSpeed == 3, "3× default must also be its hold rate")
        session.setSpeed(0.75)
        session.lockSpeed()
        try require(session.speedLocked && player.rate == 2, "lock did not apply the hold rate")
        session.setSpeed(1.3)
        try require(!session.speedLocked && app.speed == 1 && player.rate == 1, "an unsupported speed must normalize to 1× and release the lock")
        session.setSpeed(1.5)
        print("PASS: default, hold, lock and normalized speeds")

        try await seekNearEnd(player)
        try await eventually("last episode did not finish") { session.endMessage == "已播完最后一集" }
        let finished = app.library.progress(for: fixture.drama.id)
        try require(finished?.episodeID == "behavior-3" && finished?.position == 0 && finished?.completed == true,
                    "finishing an episode must record it completed at position 0")
        session.stop()
        print("PASS: completion recorded as completed at position 0")
    }

    static func queueFallbackAndSleepTimer(media: Data) async throws {
        let app = AppModel()
        app.quality = .p720; app.speed = 1; app.autoNext = true; app.preloadNext = false
        let fixture = Fixture(media: media, episodeCount: 3)
        defer { fixture.tearDown(app: app) }
        let session = fixture.session(index: 0, app: app)
        defer { session.stop() }
        session.start()
        session.setPictureInPicture(true)
        try await eventually("headless playback did not start") { session.rendered && session.isPlaying }
        guard let queue = session.player as? AVQueuePlayer, let first = queue.currentItem else {
            throw Failure(description: "no headless playback queue")
        }
        try await eventually("headless playback did not stage the next episode") {
            queue.items().count > 1 && queue.actionAtItemEnd == .advance
        }
        let second = queue.items()[1]
        NotificationCenter.default.post(name: .AVPlayerItemDidPlayToEndTime, object: first)
        try await eventually("end notification without a native advance did not reuse the staged item") {
            session.index == 1 && queue.currentItem === second && session.rendered && session.isPlaying
        }
        try await eventually("successor was not staged") { queue.items().count > 1 && queue.actionAtItemEnd == .advance }
        session.stopAtEpisodeEnd()
        try require(queue.actionAtItemEnd == .pause, "sleep timer left native advancement armed")
        try await seekNearEnd(queue)
        try await eventually("end-of-episode timer did not pause") { session.pausedBySleepTimer }
        try require(session.index == 1 && queue.rate == 0 && !session.sleepTimer.isActive,
                    "end-of-episode timer advanced or remained active after firing")
        print("PASS: headless playback reused the staged item after a missing native advance and obeyed the sleep timer")
    }

    static func qualitySwitch(media: Data) async throws {
        let app = AppModel()
        app.quality = .p720; app.speed = 1; app.autoNext = true; app.preloadNext = true
        let fixture = Fixture(media: media, episodeCount: 3)
        defer { fixture.tearDown(app: app) }
        let session = fixture.session(index: 0, app: app)
        session.start()
        try await eventually("episode did not play") { session.rendered && session.isPlaying }
        let original = session.playID
        session.setQuality(.p720)
        try require(session.playID == original, "choosing the active quality reloaded the episode")

        session.setQuality(.p1080)
        try require(app.quality == .p1080, "the app model must hold the chosen quality")
        try await eventually("missing rendition raised no notice") { session.qualityNotice == "本集无 1080p，已自动切换为 720p" }
        try await eventually("playback did not resume after the switch") { session.rendered && session.isPlaying && session.quality == .p1080 }
        try await eventually("notice did not clear itself") { session.qualityNotice == nil }

        session.setQuality(.p480)
        try await eventually("480p did not resume") { session.rendered && session.isPlaying && session.quality == .p480 }
        session.setQuality(.automatic)
        try await eventually("automatic did not resume") { session.rendered && session.isPlaying && session.quality == .automatic }
        try require(session.qualityNotice == nil, "an exact or automatic rendition showed a fallback notice")
        print("PASS: fallback notice appears once and clears, exact and automatic qualities stay silent")

        session.pause()
        let pausedAt = session.position
        session.setQuality(.p720)
        try await eventually("paused switch did not load") { !session.preparing && session.player?.currentItem != nil && session.quality == .p720 }
        session.firstFrame(ticket: session.playID)
        try await Task.sleep(for: .milliseconds(400))
        try require(!session.isPlaying && session.player?.rate == 0, "a quality switch resumed a paused episode")
        try require(abs(session.position - pausedAt) < 1.5, "a quality switch lost the paused position")
        session.toggle()
        try await eventually("resume after a paused switch") { session.isPlaying }
        session.stop()
        print("PASS: a paused episode stays paused at its position through a quality switch")
    }

    static func boundedPreload(media: Data) async throws {
        let app = AppModel()
        app.quality = .p720; app.speed = 1; app.autoNext = true; app.preloadNext = false
        let fixture = Fixture(media: media, episodeCount: 3)
        defer { fixture.tearDown(app: app) }
        let targets = fixture.detail.episodes.indices.map { PlaybackTarget(fixture.detail, index: $0, quality: .p720) }
        let next = Array(targets[1...2])
        fixture.lookahead.update(next, depth: 3, wholeFirst: false)
        try await eventually("next episode head was not prepared") { fixture.lookahead.preparedEpisode(for: targets[1]) != nil }
        try await Task.sleep(for: .milliseconds(400))
        let headOnly = fixture.fetched.withLock { $0[1] ?? 0 }
        try require(headOnly < media.count * 6 / 10, "preload off fetched \(headOnly) of \(media.count) bytes for the next episode")
        try await eventually("whole-file preload never completed with the setting on") {
            fixture.lookahead.update(next, depth: 3, wholeFirst: true)
            return fixture.fetched.withLock { $0[1] ?? 0 } >= media.count
        }
        fixture.lookahead.clear()
        print("PASS: preload off held the next episode to \(headOnly) of \(media.count) bytes, on completed the file")
    }
}
