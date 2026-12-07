import Foundation

@main @MainActor enum PlayerSessionSelfTest {
    static func main() {
        verifyLandscapeGestureRules()
        print("PASS landscape gestures, settings persistence, system status and sleep timer rules")
    }

    private static func verifyLandscapeGestureRules() {
        let suite = "com.hongguo.test.gestures.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else { preconditionFailure("Unable to create test UserDefaults") }
        defer { defaults.removePersistentDomain(forName: suite) }

        let initial = PlayerGestureSettings.load(from: defaults)
        precondition(initial.leftVertical == .brightness)
        precondition(initial.rightVertical == .volume)
        precondition(initial.horizontal == .seek)
        precondition(initial.hasAnyEnabled)

        let swapped = PlayerGestureSettings(leftVertical: .volume, rightVertical: .brightness, horizontal: .none)
        swapped.store(in: defaults)
        precondition(PlayerGestureSettings.load(from: defaults) == swapped)

        defaults.set("invalid", forKey: PlayerGestureSettings.leftVerticalKey)
        defaults.set("invalid", forKey: PlayerGestureSettings.rightVerticalKey)
        defaults.set("invalid", forKey: PlayerGestureSettings.horizontalKey)
        precondition(PlayerGestureSettings.load(from: defaults) == PlayerGestureSettings())

        precondition(PlayerGestureRules.mayStartLandscapeDrag(downX: 500, downY: 200, width: 1000, height: 400, leftEdge: 40, rightEdge: 40, topEdge: 60, bottomEdge: 40))
        precondition(!PlayerGestureRules.mayStartLandscapeDrag(downX: 20, downY: 200, width: 1000, height: 400, leftEdge: 40, rightEdge: 40, topEdge: 60, bottomEdge: 40))
        precondition(!PlayerGestureRules.mayStartLandscapeDrag(downX: 980, downY: 200, width: 1000, height: 400, leftEdge: 40, rightEdge: 40, topEdge: 60, bottomEdge: 40))
        precondition(!PlayerGestureRules.mayStartLandscapeDrag(downX: 500, downY: 30, width: 1000, height: 400, leftEdge: 40, rightEdge: 40, topEdge: 60, bottomEdge: 40))
        precondition(!PlayerGestureRules.mayStartLandscapeDrag(downX: 500, downY: 380, width: 1000, height: 400, leftEdge: 40, rightEdge: 40, topEdge: 60, bottomEdge: 40))

        precondition(PlayerGestureRules.resolveLandscapeGestureKind(downX: 200, width: 1000, dx: 10, dy: -60, settings: initial) == .brightness)
        precondition(PlayerGestureRules.resolveLandscapeGestureKind(downX: 800, width: 1000, dx: 10, dy: -60, settings: initial) == .volume)
        precondition(PlayerGestureRules.resolveLandscapeGestureKind(downX: 200, width: 1000, dx: 80, dy: 12, settings: initial) == .horizontalSeek)

        precondition(PlayerGestureRules.resolveLandscapeGestureKind(downX: 250, width: 1000, dx: 0, dy: 50, settings: swapped) == .volume)
        precondition(PlayerGestureRules.resolveLandscapeGestureKind(downX: 750, width: 1000, dx: 0, dy: -50, settings: swapped) == .brightness)
        precondition(PlayerGestureRules.resolveLandscapeGestureKind(downX: 500, width: 1000, dx: 90, dy: 10, settings: swapped) == nil)

        let leftDisabled = PlayerGestureSettings(leftVertical: .none, rightVertical: .volume, horizontal: .seek)
        precondition(PlayerGestureRules.resolveLandscapeGestureKind(downX: 200, width: 1000, dx: 4, dy: -50, settings: leftDisabled) == nil)
        precondition(PlayerGestureRules.resolveLandscapeGestureKind(downX: 800, width: 1000, dx: 4, dy: -50, settings: leftDisabled) == .volume)

        let switchLeft = PlayerGestureSettings(leftVertical: .switchEpisode, rightVertical: .volume, horizontal: .seek)
        let switchRight = PlayerGestureSettings(leftVertical: .none, rightVertical: .switchEpisode, horizontal: .none)
        for settings in [switchLeft, switchRight] {
            settings.store(in: defaults)
            precondition(PlayerGestureSettings.load(from: defaults) == settings)
            precondition(settings.hasAnyEnabled)
        }
        precondition(PlayerGestureRules.resolveLandscapeGestureKind(downX: 200, width: 1000, dx: 5, dy: -50, settings: switchLeft) == .switchEpisode)
        precondition(PlayerGestureRules.resolveLandscapeGestureKind(downX: 800, width: 1000, dx: 5, dy: -50, settings: switchLeft) == .volume)
        precondition(PlayerGestureRules.resolveLandscapeGestureKind(downX: 200, width: 1000, dx: 80, dy: -15, settings: switchLeft) == .horizontalSeek)
        precondition(PlayerGestureRules.resolveLandscapeGestureKind(downX: 200, width: 1000, dx: 5, dy: 50, settings: switchRight) == nil)
        precondition(PlayerGestureRules.resolveLandscapeGestureKind(downX: 800, width: 1000, dx: 5, dy: 50, settings: switchRight) == .switchEpisode)
        precondition(PlayerGestureRules.resolveLandscapeGestureKind(downX: 800, width: 1000, dx: -80, dy: 15, settings: switchRight) == nil)

        // At 400 points tall, the projected drag must reach 120 points in either direction.
        precondition(PlayerGestureRules.episodeDirection(translation: -120, velocity: 0, height: 400) == 1)
        precondition(PlayerGestureRules.episodeDirection(translation: 120, velocity: 0, height: 400) == -1)
        precondition(PlayerGestureRules.episodeDirection(translation: -119, velocity: 0, height: 400) == 0)
        precondition(PlayerGestureRules.episodeDirection(translation: 119, velocity: 0, height: 400) == 0)
        precondition(PlayerGestureRules.episodeDirection(translation: -120, velocity: 0, height: 800) == 0)
        precondition(PlayerGestureRules.episodeDirection(translation: -30, velocity: -500, height: 400) == 1)
        precondition(PlayerGestureRules.episodeDirection(translation: 30, velocity: 500, height: 400) == -1)
        precondition(PlayerGestureRules.episodeDirection(translation: 150, velocity: -500, height: 400) == 0)

        precondition(abs(PlayerGestureRules.adjustedVerticalLevel(startLevel: 0.5, totalDy: -65, containerHeight: 400, maxSpan: 360) - 0.75) < 0.001)
        precondition(abs(PlayerGestureRules.adjustedVerticalLevel(startLevel: 0.5, totalDy: 65, containerHeight: 400, maxSpan: 360) - 0.25) < 0.001)
        precondition(PlayerGestureRules.adjustedVerticalLevel(startLevel: 0.8, totalDy: -500, containerHeight: 400, maxSpan: 360) == 1)
        precondition(PlayerGestureRules.adjustedVerticalLevel(startLevel: 0.2, totalDy: 500, containerHeight: 400, maxSpan: 360) == 0)
        precondition(PlayerGestureRules.adjustedVerticalLevel(startLevel: 0.5, totalDy: -180, containerHeight: 1200, maxSpan: 360) == 1)

        precondition(PlayerGestureRules.batteryPercent(from: 0.854) == 85)
        precondition(PlayerGestureRules.batteryPercent(from: 1.0) == 100)
        precondition(PlayerGestureRules.batteryPercent(from: -1.0) == nil)
        let utc = TimeZone(secondsFromGMT: 0)!
        let date = Date(timeIntervalSince1970: 9 * 3600 + 5 * 60)
        precondition(PlayerGestureRules.formatClock(date, locale: Locale(identifier: "en_US_POSIX"), timeZone: utc) == "09:05")

        // Sleep timer rules: duration clamping, clock rollover, countdown formatting, and finish-episode policy.
        let dur = SleepTimerRules.durationDeadline(from: date, hours: 1, minutes: 20)
        precondition(dur.totalMinutes == 80 && dur.label == "1小时20分")
        precondition(SleepTimerRules.clampCustomDuration(hours: 0, minutes: 0).totalMinutes == 1)
        precondition(SleepTimerRules.clampCustomDuration(hours: 9, minutes: 0).totalMinutes == 300)
        var utcCal = Calendar(identifier: .gregorian)
        utcCal.timeZone = utc
        let sameDay = SleepTimerRules.clockDeadline(from: date, hour: 10, minute: 0, calendar: utcCal)
        precondition(!sameDay.isTomorrow && sameDay.label == "10:00" && SleepTimerRules.remainingSeconds(until: sameDay.deadline, from: date) == 55 * 60)
        let nextDay = SleepTimerRules.clockDeadline(from: date, hour: 9, minute: 0, calendar: utcCal)
        precondition(nextDay.isTomorrow && nextDay.label == "次日 09:00")
        precondition(SleepTimerRules.formatCountdown(75) == "01:15")
        precondition(SleepTimerRules.formatCountdown(3665) == "1:01:05")
        precondition(SleepTimerRules.expiryAction(finishCurrentEpisode: true, isActivelyPlaying: true) == .waitForEpisodeEnd)
        precondition(SleepTimerRules.expiryAction(finishCurrentEpisode: true, isActivelyPlaying: false) == .pauseImmediately)
        precondition(SleepTimerRules.expiryAction(finishCurrentEpisode: false, isActivelyPlaying: true) == .pauseImmediately)

        let timer = SleepTimerController()
        timer.setEndOfEpisode()
        precondition(timer.blocksAutoAdvance && timer.badgeText == "播完本集")
        precondition(timer.consumeEpisodeEnded() == true && !timer.isActive && !timer.blocksAutoAdvance)
        let inherited = ContinuousClock().now.advanced(by: .seconds(90))
        timer.inherit(inherited)
        precondition(timer.handoffDeadline == inherited && timer.remainingSeconds > 0)
        timer.inherit(ContinuousClock().now.advanced(by: .seconds(-1)))
        var paused = false
        timer.onPauseRequested = { paused = true }
        timer.refresh()
        precondition(paused && !timer.isActive)
        timer.stop()
    }
}
