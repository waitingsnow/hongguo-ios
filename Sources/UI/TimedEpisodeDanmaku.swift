import AVFoundation
import SwiftUI
import UIKit

struct TimedEpisodeDanmaku: View {
    let items: [EpisodeDanmaku]
    let player: AVPlayer
    let style: DanmakuStyle
    let laneCount: Int
    let blockedWords: [String]

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale
    @State private var timeline = TimedDanmakuTimeline()
    @State private var textCache = DanmakuLabelCache()

    var body: some View {
        let font = UIFont.systemFont(ofSize: style.fontSize, weight: .semibold)
        let lanes = reduceMotion ? 1 : max(1, laneCount)
        GeometryReader { geometry in
            DanmakuAnimation(player: player, minimumInterval: reduceMotion ? 0.1 : nil,
                             speed: style.speed) { frame in
                let labels = timeline.frame(
                    items: items, playback: frame, width: geometry.size.width,
                    fontSize: style.fontSize, laneCount: max(1, laneCount), gap: style.gap, reduceMotion: reduceMotion,
                    blockedWords: blockedWords
                ) { text in
                    textCache.image(text, style: style, scale: displayScale)?.size.width
                        ?? ceil((text as NSString).size(withAttributes: [.font: font]).width)
                }
                let images = labels.map { textCache.image($0.text, style: style, scale: displayScale) }
                Canvas { context, _ in
                    for (label, image) in zip(labels, images) {
                        let origin = CGPoint(x: label.x, y: CGFloat(label.lane) * style.laneHeight)
                        if let image {
                            context.draw(Image(uiImage: image), at: origin, anchor: .topLeading)
                        } else {
                            let text = Text(verbatim: DanmakuEmoji.display(label.text)).font(.system(size: font.pointSize, weight: .semibold)).foregroundStyle(.white)
                            context.draw(text, at: origin, anchor: .topLeading)
                        }
                    }
                }
                .opacity(style.opacity)
            }
        }
        .frame(height: style.laneHeight * CGFloat(lanes) + 2)
        .clipped()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

@MainActor
private final class DanmakuLabelCache {
    private let images = NSCache<NSString, UIImage>()
    private var configuration = (CGFloat.zero, 0, CGFloat.zero, false)

    init() {
        images.countLimit = 128
        images.totalCostLimit = 16 * 1024 * 1024
    }

    func image(_ text: String, style: DanmakuStyle, scale: CGFloat) -> UIImage? {
        let ready = DanmakuEmojiPack.shared.isReady
        let current = (style.fontSize, style.effect, scale, ready)
        if current != configuration {
            images.removeAllObjects()
            configuration = current
        }
        if let cached = images.object(forKey: text as NSString) { return cached }
        let label = EpisodeCommentText.rendered(text, emojiPackReady: ready, iconSize: style.fontSize)
            .font(.system(size: style.fontSize, weight: .semibold)).foregroundStyle(.white)
            .fixedSize().danmakuEffect(style.effect).padding(2)
        let renderer = ImageRenderer(content: label)
        renderer.scale = scale
        guard let image = renderer.uiImage, let pixels = image.cgImage else { return nil }
        images.setObject(image, forKey: text as NSString, cost: pixels.bytesPerRow * pixels.height)
        return image
    }
}

struct DanmakuAnimation<Content: View>: View {
    let player: AVPlayer
    let minimumInterval: TimeInterval?
    let speed: Double
    @ViewBuilder let content: (DanmakuPlaybackClock.Frame) -> Content

    @State private var clock = DanmakuPlaybackClock()
    @State private var playing = false
    @State private var alignment = 0

    var body: some View {
        ZStack {
            TimelineView(.animation(minimumInterval: minimumInterval, paused: !playing)) { _ in
                content(clock.frame(mediaTime: player.currentTime().seconds, hostTime: CACurrentMediaTime(),
                                    rate: Double(player.rate), speed: speed,
                                    playing: playing && player.currentItem != nil && player.timeControlStatus == .playing))
            }
            .id(alignment)
        }
        .onAppear { updateSource() }
        .onChange(of: player) { _, _ in updateSource() }
        .onReceive(player.publisher(for: \.currentItem, options: [.initial, .new])
            .removeDuplicates { $0 === $1 }.receive(on: DispatchQueue.main)) { item in
            guard item === player.currentItem else { return }
            updateSource()
        }
        .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemTimeJumped).receive(on: DispatchQueue.main)) { event in
            guard let item = event.object as? AVPlayerItem, item === player.currentItem else { return }
            updateSource()
            if clock.timeJumped(to: item.currentTime().seconds, hostTime: CACurrentMediaTime(), rate: runningRate, speed: speed) {
                alignment &+= 1
            }
        }
        .onReceive(player.publisher(for: \.timeControlStatus).removeDuplicates()
            .map { status in
                let item = player.currentItem
                return (status, item, item?.currentTime().seconds ?? .nan, CACurrentMediaTime())
            }
            .receive(on: DispatchQueue.main)) { status, item, time, hostTime in
            guard item === player.currentItem else { return }
            if status != .playing { clock.freeze(at: time, hostTime: hostTime) }
            playing = status == .playing
        }
    }

    private func updateSource() {
        let item = player.currentItem
        guard clock.updateSource(player: ObjectIdentifier(player), item: item.map(ObjectIdentifier.init),
                                 at: item?.currentTime().seconds ?? .nan, hostTime: CACurrentMediaTime(),
                                 rate: runningRate, speed: speed) else { return }
        playing = player.timeControlStatus == .playing
        alignment &+= 1
    }

    private var runningRate: Double {
        player.timeControlStatus == .playing ? Double(player.rate) : 0
    }
}

final class DanmakuPlaybackClock {
    struct Frame {
        let mediaTime: Double?
        let elapsed: Double
        let alignment: Int
        let isAdvancing: Bool
    }

    private struct Sample {
        let mediaTime: Double
        let hostTime: Double
        let rate: Double
    }

    private struct Source: Equatable {
        let player: ObjectIdentifier
        let item: ObjectIdentifier?
    }

    private var source: Source?
    private var mediaTime: Double?
    private var elapsed: Double = 0
    private var alignment = 0
    private var position: Sample?
    private var needsBaseline = true

    func updateSource(player: ObjectIdentifier, item: ObjectIdentifier?, at time: Double,
                      hostTime: Double, rate: Double = 0, speed: Double) -> Bool {
        let source = Source(player: player, item: item)
        guard source != self.source else { return false }
        self.source = source
        realign(at: time, hostTime: hostTime, rate: rate, speed: speed)
        return true
    }

    func timeJumped(to time: Double, hostTime: Double, rate: Double = 0, speed: Double) -> Bool {
        guard Self.validTimes.contains(time), !isContinuous(at: time, hostTime: hostTime) else { return false }
        realign(at: time, hostTime: hostTime, rate: rate, speed: speed)
        return true
    }

    private func realign(at time: Double, hostTime: Double, rate: Double, speed: Double) {
        mediaTime = Self.validTimes.contains(time) ? time : nil
        position = mediaTime.map { Sample(mediaTime: $0, hostTime: hostTime, rate: max(0, rate)) }
        elapsed = (mediaTime ?? 0) * speed
        alignment &+= 1
        freeze()
    }

    func freeze() {
        needsBaseline = true
    }

    func freeze(at time: Double, hostTime: Double) {
        if let position, position.rate > 0, hostTime >= position.hostTime {
            let normalStop = isContinuous(at: time, hostTime: hostTime)
            self.position = Sample(mediaTime: normalStop ? time : position.mediaTime, hostTime: hostTime, rate: 0)
        }
        freeze()
    }

    func frame(mediaTime time: Double, hostTime: Double, rate: Double, speed: Double, playing: Bool) -> Frame {
        guard Self.validTimes.contains(time) else {
            freeze()
            return snapshot()
        }
        if mediaTime == nil { realign(at: time, hostTime: hostTime, rate: playing ? rate : 0, speed: speed) }
        guard playing, rate.isFinite, rate > 0 else {
            freeze()
            return snapshot()
        }

        let previous = needsBaseline ? nil : position
        let current = Sample(mediaTime: time, hostTime: hostTime, rate: rate)
        position = current
        needsBaseline = false
        guard let previous else { return snapshot() }
        let mediaDelta = time - previous.mediaTime
        let hostDelta = max(0, hostTime - previous.hostTime)
        if mediaDelta < 0 || mediaDelta > hostDelta * max(rate, previous.rate) + 0.25 {
            realign(at: time, hostTime: hostTime, rate: rate, speed: speed)
            needsBaseline = false
            return snapshot()
        }
        guard mediaDelta > 0 else { return snapshot() }
        elapsed += mediaDelta / rate * speed
        mediaTime = time
        return snapshot(isAdvancing: true)
    }

    private func snapshot(isAdvancing: Bool = false) -> Frame {
        Frame(mediaTime: mediaTime, elapsed: elapsed, alignment: alignment, isAdvancing: isAdvancing)
    }

    private func isContinuous(at time: Double, hostTime: Double) -> Bool {
        guard Self.validTimes.contains(time), let position else { return false }
        let delta = time - position.mediaTime
        let possibleAdvance = max(0, hostTime - position.hostTime) * position.rate
        return delta >= -Self.positionTolerance && delta <= possibleAdvance + Self.positionTolerance
    }

    private static let positionTolerance = 1.0 / 600
    private static let validTimes = 0..<Double(Int32.max)
}

final class TimedDanmakuTimeline {
    struct Label: Equatable {
        let text: String
        let x: CGFloat
        let lane: Int
    }

    private struct Entry {
        let sourceText: String
        let text: String
        let lane: Int
        let width: CGFloat
        let startDistance: CGFloat
    }

    static let defaultLaneCount = 3
    static let defaultGap: CGFloat = 12
    private static let pointsPerSecond: CGFloat = 60
    private static let reducedMotionInset: CGFloat = 12
    private static let staticDistance = 6 * pointsPerSecond

    private var entries: [Entry] = []
    private var laneAvailableAt = Array(repeating: CGFloat.zero, count: defaultLaneCount)
    private var distance: CGFloat = 0
    private var nextMediaTime: Double?
    private var lastAlignment: Int?
    private var lastFontSize: CGFloat?
    private var lastLaneCount: Int?
    private var lastReduceMotion: Bool?
    private var lastBlockedWords: [String] = []

    private func reset(at mediaTime: Double, distance: CGFloat, laneCount: Int) {
        entries.removeAll(keepingCapacity: true)
        laneAvailableAt = Array(repeating: distance, count: laneCount)
        nextMediaTime = mediaTime
    }

    func frame(items: [EpisodeDanmaku], playback: DanmakuPlaybackClock.Frame,
               width: CGFloat, fontSize: CGFloat, laneCount: Int = TimedDanmakuTimeline.defaultLaneCount,
               gap: CGFloat = TimedDanmakuTimeline.defaultGap, reduceMotion: Bool, blockedWords: [String] = [],
               measure: (String) -> CGFloat) -> [Label] {
        guard let mediaTime = playback.mediaTime else { return [] }
        distance = CGFloat(playback.elapsed) * Self.pointsPerSecond
        if lastAlignment != playback.alignment {
            reset(at: mediaTime, distance: distance, laneCount: laneCount)
            lastAlignment = playback.alignment
        }
        if lastFontSize != fontSize || lastReduceMotion != reduceMotion || lastLaneCount != laneCount {
            reset(at: nextMediaTime ?? mediaTime, distance: distance, laneCount: laneCount)
            lastFontSize = fontSize
            lastReduceMotion = reduceMotion
            lastLaneCount = laneCount
        }

        if blockedWords != lastBlockedWords {
            entries.removeAll { DanmakuPrefs.isBlocked($0.sourceText, words: blockedWords) }
            lastBlockedWords = blockedWords
        }
        entries.removeAll { entry in
            let lifetime = reduceMotion ? Self.staticDistance : width + entry.width
            return distance - entry.startDistance >= lifetime
        }
        if playback.isAdvancing, width > 0, mediaTime >= (nextMediaTime ?? mediaTime) {
            admit(items, from: nextMediaTime ?? mediaTime, through: mediaTime, gap: gap, reduceMotion: reduceMotion, measure: measure)
            nextMediaTime = mediaTime.nextUp
        }

        return entries.map { entry in
            let x = reduceMotion ? Self.reducedMotionInset : width - (distance - entry.startDistance)
            return Label(text: entry.text, x: x, lane: entry.lane)
        }
    }

    private func admit(_ items: [EpisodeDanmaku], from start: Double, through end: Double,
                       gap: CGFloat, reduceMotion: Bool, measure: (String) -> CGFloat) {
        let lanes = reduceMotion ? 1 : laneAvailableAt.count
        guard laneAvailableAt.prefix(lanes).contains(where: { $0 <= distance }) else { return }

        var lower = items.startIndex
        var upper = items.endIndex
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if Double(items[middle].offsetMs) / 1_000 < start {
                lower = middle + 1
            } else {
                upper = middle
            }
        }
        for item in items[lower...].prefix(24) {
            guard Double(item.offsetMs) / 1_000 <= end,
                  let lane = laneAvailableAt.prefix(lanes).firstIndex(where: { $0 <= distance }) else { break }
            let text = String(item.text.prefix(70).split(whereSeparator: \.isWhitespace).joined(separator: " "))
            guard !text.isEmpty, !DanmakuPrefs.isBlocked(item.text, words: lastBlockedWords) else { continue }
            let width = reduceMotion ? 0 : measure(text)
            entries.append(Entry(sourceText: item.text, text: text, lane: lane, width: width, startDistance: distance))
            laneAvailableAt[lane] = distance + (reduceMotion ? Self.staticDistance : width + gap)
        }
    }
}
