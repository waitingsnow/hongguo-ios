import Foundation
import Openhongguo
@testable import Hongguo

@main
struct DanmakuFrameChecks {
    @MainActor
    static func main() {
        checkScrolling()
        checkReducedMotion()
        checkBlockedWordsDuringPause()
        checkInteractionCounts()
        checkDuplicatePlaybackEvents()
        checkSettingsDriveTheSurface()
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
                  reduceMotion: Bool = false, blockedWords: [String] = []) -> Frame {
            let playback = clock.frame(mediaTime: media, hostTime: host, rate: rate, speed: speed, playing: playing)
            return Frame(timed: timed.frame(items: items, playback: playback, width: 300, fontSize: 15,
                                            reduceMotion: reduceMotion, blockedWords: blockedWords) { _ in 44 },
                         comments: CommentDanmaku.placements(at: playback, commentCount: 5, reduceMotion: reduceMotion))
        }
    }

    @MainActor
    private static func checkInteractionCounts() {
        func badge(_ source: EpisodeDanmakuSource, preview: EpisodeCommentPreview? = nil) -> String {
            InteractionButtonIcon(symbol: "text.bubble", count: source.count(preview), lowerBound: source.isLowerBound).countText
        }
        let preview = EpisodeCommentPreview(items: [EpisodePreviewComment(id: "one", text: "弹幕", author: "")], totalCount: 30)
        precondition(badge(.native(total: nil, minimum: 0)) == "—")
        precondition(badge(.native(total: nil, minimum: 12)) == "12+")
        precondition(badge(.native(total: 1_205, minimum: 12)) == "1.2k")
        precondition(badge(.native(total: 0, minimum: 0)) == "0")
        precondition(badge(.commentPreview, preview: preview) == "1" && preview.displayCount == 30)
        print("PASS interaction counts: exact, lower bound, zero, unknown and playable preview count versus comment total")
    }

    @MainActor
    private static func checkBlockedWordsDuringPause() {
        let renderer = Renderer()
        _ = renderer.draw(media: 0, host: 0)
        _ = renderer.draw(media: 0.5, host: 0.5)
        let before = renderer.draw(media: 1, host: 1)
        precondition(before.timed.map(\.text) == ["early"])
        let paused = renderer.draw(media: 1, host: 2, playing: false, blockedWords: ["EARLY"])
        precondition(paused.timed.isEmpty)
        _ = renderer.draw(media: 1, host: 3, blockedWords: ["EARLY", "next"])
        let resumed = renderer.draw(media: 1.25, host: 3.25, blockedWords: ["EARLY", "next"])
        precondition(resumed.timed.isEmpty)
        print("PASS blocked words: updating the filter while paused removes visible text and filters new arrivals on resume")
    }

    @MainActor
    private static func checkScrolling() {
        let renderer = Renderer()
        _ = renderer.draw(media: 0, host: 0)
        _ = renderer.draw(media: 0.5, host: 0.5)
        let before = renderer.draw(media: 1, host: 1)
        precondition(before.timed.map(\.text) == ["early"] && before.timed.first?.x == 270)
        precondition(before.commentX.map { abs($0 - 224.8) < 0.001 } == true)

        let fast = 1.35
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

    @MainActor
    private static func checkSettingsDriveTheSurface() {
        let standard = DanmakuStyle(DanmakuSettings())
        precondition(abs(standard.fontSize - 15.2) < 0.001 && standard.speed == 1 && standard.opacity == 0.75
                     && standard.effect == DanmakuPrefs.effectStroke, "Default settings must keep the standard look")
        var changed = DanmakuSettings()
        changed.font = 4; changed.speed = 4; changed.opacity = 25; changed.effect = DanmakuPrefs.effectShadow
        let loud = DanmakuStyle(changed)
        precondition(loud.fontSize > standard.fontSize && loud.speed > standard.speed && loud.opacity == 0.25
                     && loud.effect == DanmakuPrefs.effectShadow, "Font, speed, opacity and effect must reach the style")
        var sparse = DanmakuSettings()
        sparse.density = 0
        precondition(DanmakuStyle(sparse).laneHeight > standard.laneHeight && DanmakuStyle(sparse).gap > standard.gap)
        var wide = DanmakuSettings()
        wide.coverage = DanmakuPrefs.coverageLabels.count - 1
        precondition(DanmakuStyle(wide).laneCount(reference: 600, room: 600) > standard.laneCount(reference: 600, room: 600),
                     "A larger share of the picture must give more lanes")
        precondition(standard.laneCount(reference: 600, room: 92) < standard.laneCount(reference: 600, room: 600),
                     "The free room above the picture must cap the band")
        precondition(standard.laneCount(reference: 0, room: 0) == 1, "The band keeps at least one lane")

        let items = EpisodeDanmakuPage(DanmakuPage(items: (0..<8).map { Danmaku(id: "lane-\($0)", text: "line \($0)", offsetMs: 0) }),
                                       previousCursor: nil).items
        func labels(laneCount: Int) -> [TimedDanmakuTimeline.Label] {
            let clock = DanmakuPlaybackClock()
            let timeline = TimedDanmakuTimeline()
            var last: [TimedDanmakuTimeline.Label] = []
            for second in [0.0, 0.5, 1.0] {
                let playback = clock.frame(mediaTime: second, hostTime: second, rate: 1, speed: 1, playing: true)
                last = timeline.frame(items: items, playback: playback, width: 300, fontSize: 15, laneCount: laneCount,
                                      gap: 24, reduceMotion: false) { _ in 44 }
            }
            return last
        }
        for count in [1, 3, 5] {
            let shown = labels(laneCount: count)
            precondition(shown.count == count && Set(shown.map(\.lane)) == Set(0..<count),
                         "\(count) lanes must carry \(count) simultaneous labels, got \(shown.map(\.lane))")
        }
        let clock = DanmakuPlaybackClock()
        let playback = clock.frame(mediaTime: 0, hostTime: 0, rate: 1, speed: 1, playing: true)
        precondition(Set(CommentDanmaku.placements(at: playback, commentCount: 8, reduceMotion: false, laneLimit: 5).map(\.lane)).count <= 5
                     && CommentDanmaku.placements(at: playback, commentCount: 8, reduceMotion: false).map(\.lane).allSatisfy { $0 < 3 },
                     "Comment fallback must honor the lane limit and keep three lanes by default")
        print("PASS settings: font, speed, opacity, effect, density and share of the picture reach the lane count, timeline and comment fallback")
    }
}
