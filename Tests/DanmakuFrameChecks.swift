import Foundation
import Openhongguo
@testable import Hongguo

@main
struct DanmakuFrameChecks {
    @MainActor
    static func main() {
        checkScrolling()
        checkReducedMotion()
        checkDuplicatePlaybackEvents()
    }

    @MainActor
    private final class Renderer {
        struct Frame: Equatable {
            let timed: [TimedDanmakuTimeline.Label]
            let comments: [CommentDanmaku.Placement]

            var commentX: CGFloat? { comments.first?.x(in: 300, labelWidth: 44) }
        }

        let clock = DanmakuPlaybackClock()
        let playerID = NSObject()
        let itemID = NSObject()
        private let timed = TimedDanmakuTimeline()
        private let items = EpisodeDanmakuPage(DanmakuPage(items: [
            Danmaku(id: "early", text: "early", offsetMs: 0),
            Danmaku(id: "next", text: "next", offsetMs: 1_125),
            Danmaku(id: "seek", text: "seek", offsetMs: 20_000),
        ]), previousCursor: nil).items

        func draw(media: Double, host: Double, rate: Double = 1, speed: Double = 1, playing: Bool = true,
                  reduceMotion: Bool = false) -> Frame {
            let playback = clock.frame(mediaTime: media, hostTime: host, rate: rate, speed: speed, playing: playing)
            return Frame(timed: timed.frame(items: items, playback: playback, width: 300, fontSize: 15,
                                            reduceMotion: reduceMotion) { _ in 44 },
                         comments: CommentDanmaku.placements(at: playback, commentCount: 5, reduceMotion: reduceMotion))
        }
    }

    @MainActor
    private static func checkScrolling() {
        let renderer = Renderer()
        _ = renderer.draw(media: 0, host: 0)
        _ = renderer.draw(media: 0.5, host: 0.5)
        let before = renderer.draw(media: 1, host: 1)
        precondition(before.timed.map(\.text) == ["early"] && before.timed.first?.x == 270)
        precondition(before.commentX.map { abs($0 - 224.8) < 0.001 } == true)

        let fast = CommentDanmakuPreference.ScrollSpeed.fast.multiplier
        let paused = renderer.draw(media: 1.125, host: 1.125, rate: 0, playing: false)
        let waiting = renderer.draw(media: 1.125, host: 121.125, rate: 2, speed: fast, playing: false)
        let invalid = renderer.draw(media: .nan, host: 122, rate: 2, speed: fast)
        let firstResume = renderer.draw(media: 1.125, host: 123, rate: 2, speed: fast)
        precondition(paused == before && waiting == before && invalid == before && firstResume == before,
                     "Pause, waiting and the first resumed frame must preserve labels and positions")

        let resumed = renderer.draw(media: 1.625, host: 123.25, rate: 2, speed: fast)
        precondition(resumed.timed.map(\.text) == ["early", "next"])
        precondition(abs(resumed.timed[0].x - 249.75) < 0.001 && resumed.timed[1].x == 300)
        precondition(resumed.commentX.map { abs($0 - 214.27) < 0.001 } == true)
        let stalled = renderer.draw(media: 1.625, host: 127, rate: 2, speed: fast)
        precondition(stalled == resumed, "A playing status without media progress must not move the frame")
        print("PASS scrolling: 120s freeze, first resume 270pt, next frame 249.75pt at 2× playback, comment and native positions held while stalled")

        renderer.clock.freeze()
        precondition(renderer.draw(media: 1.75, host: 128) == resumed,
                     "Pause/resume observed between render ticks must still re-anchor")

        precondition(renderer.clock.timeJumped(to: 20, hostTime: 129, speed: 1))
        let seek = renderer.draw(media: 20, host: 129, playing: false)
        precondition(seek.timed.isEmpty && seek.comments.last?.commentIndex == 1 && seek.comments.last?.phase == 0)
        precondition(renderer.draw(media: 20, host: 130) == seek)
        let afterSeek = renderer.draw(media: 20.125, host: 130.125)
        precondition(afterSeek.timed.map(\.text) == ["seek"])
        let backward = renderer.draw(media: 0, host: 130.25)
        precondition(backward.timed.isEmpty && backward.comments.map(\.commentIndex) == [0])
        let forward = renderer.draw(media: 20, host: 130.375)
        precondition(forward == seek)
        precondition(renderer.clock.updateSource(player: ObjectIdentifier(renderer.playerID), item: nil,
                                                 at: .nan, hostTime: 131, speed: 1))
        let noItem = renderer.draw(media: .nan, host: 131, playing: false)
        precondition(noItem.timed.isEmpty && noItem.comments.isEmpty)
        print("PASS realignment: paused seek, forward/backward discontinuity, item removal and between-frame pause/resume")
    }

    @MainActor
    private static func checkReducedMotion() {
        let renderer = Renderer()
        _ = renderer.draw(media: 0, host: 0, reduceMotion: true)
        _ = renderer.draw(media: 0.125, host: 0.125, reduceMotion: true)
        let before = renderer.draw(media: 5.875, host: 5.875, reduceMotion: true)
        precondition(before.timed.map(\.x) == [12] && before.comments.map(\.commentIndex) == [0])
        let paused = renderer.draw(media: 5.875, host: 100, playing: false, reduceMotion: true)
        let resumed = renderer.draw(media: 5.875, host: 101, reduceMotion: true)
        precondition(paused == before && resumed == before)
        let rotated = renderer.draw(media: 6, host: 101.125, reduceMotion: true)
        precondition(rotated.timed == before.timed && rotated.comments.map(\.commentIndex) == [1])
        let expired = renderer.draw(media: 6.125, host: 101.25, reduceMotion: true)
        precondition(expired.timed.isEmpty && expired.comments == rotated.comments)
        print("PASS reduce motion: paused labels retain their remaining lifetime and rotate/expire only after more playback")
    }

    @MainActor
    private static func checkDuplicatePlaybackEvents() {
        let renderer = Renderer()
        let clock = renderer.clock
        let player = ObjectIdentifier(renderer.playerID)
        let item = ObjectIdentifier(renderer.itemID)
        let replacementItem = NSObject()
        let replacement = ObjectIdentifier(replacementItem)
        precondition(clock.updateSource(player: player, item: item, at: 0, hostTime: 0, speed: 1))
        _ = renderer.draw(media: 0, host: 0)
        _ = renderer.draw(media: 0.5, host: 0.5)
        let before = renderer.draw(media: 1, host: 1)

        let stoppedAt = 1.0625
        let pauseHostTime = 1.0625
        clock.freeze(at: stoppedAt, hostTime: pauseHostTime)
        for hostTime in [pauseHostTime, 2, 121] {
            precondition(!clock.updateSource(player: player, item: item, at: stoppedAt, hostTime: hostTime, speed: 1.35))
            precondition(!clock.timeJumped(to: stoppedAt, hostTime: hostTime, speed: 1.35))
            precondition(!clock.timeJumped(to: stoppedAt + 0.001, hostTime: hostTime, speed: 1.35))
            precondition(renderer.draw(media: stoppedAt, host: hostTime, speed: 1.35, playing: false) == before)
        }

        let seek = 20.0
        clock.freeze(at: seek, hostTime: 122)
        precondition(clock.timeJumped(to: seek, hostTime: 122, speed: 1))
        let sought = renderer.draw(media: seek, host: 122, playing: false)
        precondition(sought.timed.isEmpty && sought.comments.last?.commentIndex == 1)
        precondition(!clock.timeJumped(to: seek, hostTime: 123, speed: 1.35))
        precondition(renderer.draw(media: seek, host: 124) == sought)
        let resumed = renderer.draw(media: 20.125, host: 124.125)
        precondition(resumed.timed.map(\.text) == ["seek"])
        precondition(!clock.timeJumped(to: 20.25, hostTime: 124.25, speed: 1))
        precondition(renderer.draw(media: 20.25, host: 124.25).timed.first?.x == 292.5)

        precondition(clock.updateSource(player: player, item: replacement, at: 20.25, hostTime: 124.25, speed: 1))
        precondition(!clock.timeJumped(to: 20.25, hostTime: 125, speed: 1))
        precondition(renderer.draw(media: 20.25, host: 125, playing: false).timed.isEmpty)
        precondition(clock.timeJumped(to: 0, hostTime: 125.5, rate: 1, speed: 1))
        precondition(!clock.timeJumped(to: 0.0625, hostTime: 125.5625, rate: 1, speed: 1))
        _ = renderer.draw(media: 0.0625, host: 125.5625)
        precondition(renderer.draw(media: 0.125, host: 125.625).timed.map(\.text) == ["early"])
        print("PASS notifications: duplicate item and same-position events preserve paused frames; a real seek and equal-position item replacement still reset")
    }
}
