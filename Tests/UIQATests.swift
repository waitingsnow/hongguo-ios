import XCTest

@MainActor
final class HongguoQATests: XCTestCase {
    private func testApplication() -> XCUIApplication {
        let application = XCUIApplication(bundleIdentifier: "com.ooiua.hongguo.ios")
        application.launchEnvironment["HONGGUO_QA_SILENT"] = "1"
        addTeardownBlock { @MainActor in application.terminate() }
        return application
    }

    func testReportedEpisodePlaybackAdvances() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["HONGGUO_QA_MODE"] == "--live")
        continueAfterFailure = false
        let app = testApplication()
        app.launchArguments = ["-theme", "immersive", "-hasChosenTheme", "YES", "-updates.checkOnLaunch", "NO", "-autoNext", "NO"]
        app.launch()
        let search = ProcessInfo.processInfo.environment["HONGGUO_QA_EPISODE_SEARCH"] ?? "我合成了全世界"
        openFirstEpisode(in: app, search: search)
        assertPlayback("播放中", in: app, timeout: 90)
        try assertProgressAdvances(in: app, minimumSeconds: 12)
        capture("reported-episode-playing")
    }

    func testDeathWandererEpisodeSwitching() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["HONGGUO_QA_MODE"] == "--live")
        continueAfterFailure = false
        let app = testApplication()
        app.launchArguments = ["-theme", "immersive", "-hasChosenTheme", "YES", "-updates.checkOnLaunch", "NO", "-autoNext", "NO"]
        app.launch()
        openDeathWandererPlayer(in: app)
        for episode in [2, 3] {
            app.buttons["player.episodes"].tap()
            app.buttons["\(episode)"].firstMatch.tap()
            assertEpisode(episode, in: app)
            assertPlayback("播放中", in: app, timeout: 90)
            try assertProgressAdvances(in: app)
            capture("death-wanderer-playing-\(episode)")
        }
    }

    private func assertProgressAdvances(in app: XCUIApplication, minimumSeconds: Int = 2) throws {
        let elapsed = app.staticTexts["player.elapsed"]
        func elapsedSeconds() -> Int? {
            let parts = elapsed.label.split(separator: ":").compactMap { Int($0) }
            guard parts.count >= 2 else { return nil }
            return parts.reduce(0) { $0 * 60 + $1 }
        }
        XCTAssertTrue(app.sliders["播放进度"].wait(for: \.isEnabled, toEqual: true, timeout: 15))
        let initial = try XCTUnwrap(elapsedSeconds())
        let advances = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            elapsedSeconds().map { $0 >= initial + minimumSeconds } == true
        }, object: nil)
        let result = XCTWaiter.wait(for: [advances], timeout: 20)
        if result != .completed { capture("stalled-episode") }
        XCTAssertEqual(result, .completed, "Elapsed time started at \(initial)s and ended at \(elapsed.label)")
    }

    func testDeathWanderer417ContinuesInto418() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["HONGGUO_QA_MODE"] == "--live")
        continueAfterFailure = false
        let app = testApplication()
        app.launchArguments = ["-theme", "immersive", "-hasChosenTheme", "YES", "-updates.checkOnLaunch", "NO", "-autoNext", "YES", "-speed", "1"]
        app.launch()
        openDeathWandererPlayer(in: app)
        app.buttons["player.episodes"].tap()
        let grid = app.scrollViews["player.episodeGrid"]
        XCTAssertTrue(grid.waitForExistence(timeout: 5))
        let target = app.buttons["417"].firstMatch
        for _ in 0..<50 {
            if target.isHittable { break }
            if grid.buttons.allElementsBoundByIndex.first(where: \.isHittable).flatMap({ Int($0.label) }) ?? 0 > 417 {
                grid.swipeDown(velocity: .slow)
            } else {
                grid.swipeUp()
            }
        }
        XCTAssertTrue(target.isHittable)
        target.tap()
        assertEpisode(417, in: app)
        let video = app.buttons["视频画面"]
        let retry = app.buttons["重试"]
        let started = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            (video.value as? String) == "播放中" || retry.exists
        }, object: nil)
        let result = XCTWaiter.wait(for: [started], timeout: 90)
        guard result == .completed, !retry.exists else {
            capture("death-wanderer-417-start-failure")
            return XCTFail("第 417 集未起播，重试按钮可见：\(retry.exists)")
        }
        let elapsed = app.staticTexts["player.elapsed"]
        let title = app.buttons["player.dramaTitle"]
        let start = try XCTUnwrap(elapsed.label.split(separator: ":").last.flatMap { Int($0) })
        XCTAssertTrue(elapsed.label.hasPrefix("00:") || elapsed.label.hasPrefix("0:"))
        XCTAssertLessThanOrEqual(start, 3)
        capture("death-wanderer-417-start")
        for checkpoint in [15, 35, 55] {
            let reached = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                guard title.label.hasSuffix("，第 417 集"), (video.value as? String) == "播放中" else { return false }
                let parts = elapsed.label.split(separator: ":").compactMap { Int($0) }
                return parts.count == 2 && parts[0] == 0 && parts[1] >= checkpoint
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [reached], timeout: 40), .completed, "第 417 集未播放到 \(checkpoint) 秒")
        }
        capture("death-wanderer-417-near-end")
        assertEpisode(418, in: app)
        assertPlayback("播放中", in: app)
        try assertProgressAdvances(in: app, minimumSeconds: 5)
        capture("death-wanderer-418-playing")
    }

    /// Explicit anonymous real playback; run only on a task simulator.
    func testV5PlaybackAndEpisodeSwitching() throws {
        continueAfterFailure = false
        let app = testApplication()
        app.launchArguments = ["-theme", "immersive", "-hasChosenTheme", "YES", "-updates.checkOnLaunch", "NO", "-autoNext", "NO"]
        app.launch()
        openFirstEpisode(in: app, search: "无限白粥")
        assertPlayback("播放中", in: app)
        capture("v5-first-episode")
        let video = app.buttons["视频画面"]
        let point = video.coordinate(withNormalizedOffset: CGVector(dx: 0.27, dy: 0.5))
        point.doubleTap()
        assertPlayback("已暂停", in: app, timeout: 5)
        point.doubleTap()
        assertPlayback("播放中", in: app, timeout: 10)
        let holdStart = video.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.60))
        let lockTarget = video.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.24))
        holdStart.press(forDuration: 0.65, thenDragTo: lockTarget, withVelocity: .slow, thenHoldForDuration: 0.15)
        assertPlayback("已锁定 2 倍速", in: app, timeout: 5)
        app.buttons["player.speedUnlock"].tap()
        assertPlayback("播放中", in: app, timeout: 5)
        video.swipeUp()
        assertEpisode(2, in: app)
        assertPlayback("播放中", in: app)
        capture("v5-second-episode")
        video.swipeDown()
        assertEpisode(1, in: app)
        assertPlayback("播放中", in: app)
        app.buttons["关闭播放器"].tap()
    }

    /// Search entry above 今日推荐, the 刷剧 feed, 清晰度 and the saved home list. Anonymous live catalogue only.
    func testHomeSearchFeedModeAndQuality() throws {
        continueAfterFailure = false
        let app = testApplication()
        app.launchArguments = ["-theme", "warm", "-hasChosenTheme", "YES", "-updates.checkOnLaunch", "NO", "-quality", "1080p", "-autoNext", "NO"]
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "home.featured.")).firstMatch.waitForExistence(timeout: 60))
        // The search bar sits just above 今日推荐; a tap on it must open search, not the featured drama.
        app.buttons["搜索短剧"].tap()
        XCTAssertTrue(app.textFields["搜索剧名或关键词"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.navigationBars["剧集详情"].exists)
        capture("home-search-entry")
        app.navigationBars.buttons.firstMatch.tap()
        app.buttons["home.feedMode"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["immersive_feed"].waitForExistence(timeout: 15))
        let playFull = app.buttons["immersive_play_0"]
        XCTAssertTrue(playFull.wait(for: \.label, toEqual: "看全集", timeout: 30))
        capture("home-feed-mode")
        playFull.tap()
        assertPlayback("播放中", in: app)
        let done = openPlayerMore(in: app)
        assertPlayerChoice(app.buttons["player.more.quality.1080p"])
        let lowerQuality = app.buttons["player.more.quality.720p"]
        revealMoreOption(lowerQuality, in: app.scrollViews["player.more.options"])
        lowerQuality.tap()
        assertPlayerChoice(lowerQuality)
        XCTAssertTrue(done.isHittable)
        capture("player-quality-720")
        closePlayerMore(done, in: app)
        assertPlayback("播放中", in: app)
        let reopened = openPlayerMore(in: app)
        assertPlayerChoice(lowerQuality)
        closePlayerMore(reopened, in: app)
        app.buttons["关闭播放器"].tap()
        XCTAssertTrue(app.buttons["immersive_exit"].waitForExistence(timeout: 10))
        swipeRight(in: app.scrollViews["immersive_feed"], from: 0.25)
        XCTAssertTrue(app.buttons["home.feedMode"].waitForExistence(timeout: 10))
        // A relaunch paints the saved home list without waiting for the network.
        app.terminate(); app.launch()
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "home.featured.")).firstMatch.waitForExistence(timeout: 3))
    }

    func testImmersiveFeedHeaderAndActionSpacing() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["HONGGUO_QA_MODE"] == "--live")
        continueAfterFailure = false
        let app = testApplication()
        app.launchArguments = ["-theme", "warm", "-hasChosenTheme", "YES",
                               "-autoNext", "NO", "-updates.checkOnLaunch", "NO"]
        app.launch()
        let exit = app.buttons["immersive_exit"]
        let enter = app.buttons["home.feedMode"]
        if enter.exists { enter.tap() }
        let search = app.buttons["搜索"]
        let first = app.buttons["推荐"]
        let last = app.buttons["漫剧"]
        XCTAssertTrue(exit.waitForExistence(timeout: 10))
        XCTAssertEqual((first.frame.minX + last.frame.maxX) / 2, app.frame.midX, accuracy: 1)
        XCTAssertEqual(first.frame.midY, exit.frame.midY, accuracy: 1)
        XCTAssertEqual(last.frame.midY, search.frame.midY, accuracy: 1)
        XCTAssertFalse(app.buttons["刷新推荐"].exists)
        app.buttons["热度"].tap()
        let favorite = app.buttons["immersive_favorite_0"]
        let danmaku = app.buttons["discussion.toggle"].firstMatch
        let comments = app.buttons["discussion.comments"].firstMatch
        XCTAssertTrue(comments.waitForExistence(timeout: 45))
        if comments.frame.midY > favorite.frame.maxY {
            XCTAssertEqual(danmaku.frame.minY, favorite.frame.maxY, accuracy: 1)
            XCTAssertEqual(comments.frame.minY, danmaku.frame.maxY, accuracy: 1)
        } else {
            XCTAssertGreaterThanOrEqual(danmaku.frame.minX - favorite.frame.maxX, 7)
            XCTAssertGreaterThanOrEqual(comments.frame.minX - danmaku.frame.maxX, 7)
        }
        capture("immersive-feed-header-and-actions")
        exit.tap()
        XCTAssertTrue(enter.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["刷新首页"].exists)
    }

    func testSearchAcceptsTypingOnEntry() {
        let app = testApplication()
        app.launchArguments = ["-theme", "warm", "-hasChosenTheme", "YES", "-updates.checkOnLaunch", "NO"]
        app.launch()
        let entry = app.buttons["搜索短剧"]
        let field = app.textFields["搜索剧名或关键词"]
        for _ in 0..<2 {
            entry.tap()
            XCTAssertTrue(field.waitForExistence(timeout: 5))
            app.typeText(" ")
            XCTAssertEqual(field.value as? String, " ")
            app.navigationBars.buttons.firstMatch.tap()
        }
    }

    /// Anonymous live catalogue only, using a task-specific simulator with no personal account.
    func testHomeSectionsDoNotRepeat() throws {
        continueAfterFailure = false
        let app = testApplication()
        func ids(_ prefix: String) -> Set<String> {
            Set(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix))
                .allElementsBoundByIndex.map { String($0.identifier.dropFirst(prefix.count)) })
        }
        for (theme, prefix) in [("warm", "home.featured."), ("cards", "home.ranking.")] {
            app.launchArguments = ["-theme", theme, "-hasChosenTheme", "YES", "-updates.checkOnLaunch", "NO"]
            app.launch()
            XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix)).firstMatch.waitForExistence(timeout: 60))
            let featuredIDs = ids(prefix)
            XCTAssertFalse(featuredIDs.isEmpty)
            XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "home.grid.")).firstMatch.waitForExistence(timeout: 15))
            XCTAssertTrue(featuredIDs.intersection(ids("home.grid.")).isEmpty, "Featured recommendations must not repeat in the poster grid")
            capture("home-\(theme)-unique-sections")
            app.terminate()
        }
    }

    func testUpdateSourcesAndVersion() throws {
        continueAfterFailure = false
        let app = testApplication()
        app.launch()
        if app.buttons["开始发现好故事"].waitForExistence(timeout: 10) { app.buttons["开始发现好故事"].tap() }
        XCTAssertTrue(app.tabBars.buttons["我的"].waitForExistence(timeout: 10))
        app.tabBars.buttons["我的"].tap()
        app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "下载新版本与全能签在线源")).firstMatch.tap()
        XCTAssertTrue(app.buttons["updates.check"].waitForExistence(timeout: 5))
        capture("16a-update-version")
        XCTAssertNotNil(app.debugDescription.range(of: #"\d+\.\d+\.\d+\s*[（(]\d+[）)]"#, options: .regularExpression))
        XCTAssertFalse(app.buttons["updates.export"].exists)
        app.buttons["updates.route"].tap()
        app.buttons["官方 GitHub"].tap()
        for (identifier, title) in [("github", "官方 GitHub"), ("gh-proxy", "gh-proxy"), ("ghfast", "ghfast")] {
            let copy = app.buttons["updates.copy.\(identifier)"]
            if !copy.isHittable { app.swipeUp() }
            XCTAssertTrue(copy.waitForExistence(timeout: 5)); copy.tap()
            XCTAssertTrue(app.alerts["软件源"].waitForExistence(timeout: 3))
            XCTAssertTrue(app.alerts.staticTexts["已复制\(title)软件源地址，可在全能签中手动添加。"].exists)
            app.alerts.buttons["好"].tap()
        }
        capture("16-update-sources")
    }

    func testTabBarVisibilityAcrossTabRoots() {
        continueAfterFailure = false
        let device = XCUIDevice.shared
        let previousOrientation = device.orientation
        device.orientation = .portrait
        let app = testApplication()
        defer {
            app.terminate()
            device.orientation = previousOrientation
        }

        for theme in ["warm", "cards", "immersive"] {
            XCTContext.runActivity(named: "Tab roots in \(theme)") { _ in
                let immersive = theme == "immersive"
                app.launchArguments = ["-theme", theme, "-home.feedMode", "NO", "-hasChosenTheme", "YES", "-updates.checkOnLaunch", "NO"]
                app.launch()
                defer { app.terminate() }

                let home = app.tabBars.buttons["首页"]
                let discover = app.tabBars.buttons["发现"]
                let library = app.tabBars.buttons["片单"]
                let my = app.tabBars.buttons["我的"]
                let homeSearch = app.buttons[immersive ? "搜索" : "搜索短剧"]
                let discoverSearch = app.buttons["搜索短剧"]

                @MainActor func openAndReturn(_ entry: XCUIElement, title: String, tab: XCUIElement) {
                    XCTAssertTrue(tab.wait(for: \.isHittable, toEqual: true, timeout: 5))
                    XCTAssertTrue(entry.wait(for: \.isHittable, toEqual: true, timeout: 5))
                    entry.tap()
                    let back = app.navigationBars[title].buttons.firstMatch
                    XCTAssertTrue(back.wait(for: \.isHittable, toEqual: true, timeout: 5))
                    assertTabBarHidden(in: app, on: title)
                    back.tap()
                    XCTAssertTrue(tab.wait(for: \.isHittable, toEqual: true, timeout: 5))
                    XCTAssertTrue(tab.isSelected)
                }

                openAndReturn(homeSearch, title: "搜索", tab: home)
                discover.tap()
                openAndReturn(discoverSearch, title: "搜索", tab: discover)
                openAndReturn(app.buttons["榜单"], title: "榜单", tab: discover)
                openAndReturn(app.buttons["新剧上新日历"], title: "新剧上新", tab: discover)
                library.tap()
                openAndReturn(app.buttons["红果账号"], title: "我的账号", tab: library)
                my.tap()
                openAndReturn(app.buttons["my.settings"], title: "软件设置", tab: my)
            }
        }
    }

    func testTabBarHidesInDetailAcrossHomeLayouts() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["HONGGUO_QA_MODE"] == "--live")
        continueAfterFailure = false
        let device = XCUIDevice.shared
        let previousOrientation = device.orientation
        device.orientation = .portrait
        let app = testApplication()
        defer {
            app.terminate()
            device.orientation = previousOrientation
        }

        for (theme, prefix) in [("warm", "home.featured."), ("cards", "home.ranking."), ("immersive", "immersive_title_0")] {
            XCTContext.runActivity(named: "Home detail in \(theme)") { _ in
                app.launchArguments = ["-theme", theme, "-home.feedMode", "NO", "-hasChosenTheme", "YES", "-updates.checkOnLaunch", "NO", "-autoNext", "NO"]
                app.launch()
                defer { app.terminate() }

                let home = app.tabBars.buttons["首页"]
                XCTAssertTrue(home.wait(for: \.isHittable, toEqual: true, timeout: 10))
                let drama = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix)).firstMatch
                XCTAssertTrue(drama.waitForExistence(timeout: 60))
                if !drama.isHittable { app.swipeUp() }
                XCTAssertTrue(drama.wait(for: \.isHittable, toEqual: true, timeout: 5))
                drama.tap()
                let back = app.navigationBars["剧集详情"].buttons.firstMatch
                XCTAssertTrue(back.wait(for: \.isHittable, toEqual: true, timeout: 5))
                assertTabBarHidden(in: app, on: "剧集详情")
                back.tap()
                XCTAssertTrue(home.wait(for: \.isHittable, toEqual: true, timeout: 5))
                XCTAssertTrue(home.isSelected)
            }
        }
    }

    private func assertTabBarHidden(in app: XCUIApplication, on page: String, line: UInt = #line) {
        XCTAssertTrue(app.tabBars.firstMatch.wait(for: \.exists, toEqual: false, timeout: 5),
                      "The tab bar must be absent on \(page)", line: line)
    }

    func testNavigationSwipeReturnsOneLevel() {
        checkNavigationSwipes(nativePopDeclines: false)
    }

    func testNavigationSwipeFallsBackWhenNativeDeclines() {
        checkNavigationSwipes(nativePopDeclines: true)
    }

    private func checkNavigationSwipes(nativePopDeclines: Bool) {
        continueAfterFailure = false
        let device = XCUIDevice.shared
        let previousOrientation = device.orientation
        device.orientation = .portrait
        let app = testApplication()
        defer {
            app.terminate()
            device.orientation = previousOrientation
        }
        app.launchArguments = ["-theme", "warm", "-hasChosenTheme", "YES", "-updates.checkOnLaunch", "NO"]
        if nativePopDeclines { app.launchArguments.append("--qa-native-pop-declines") }
        app.launch()

        let myTab = app.tabBars.buttons["我的"]
        XCTAssertTrue(myTab.wait(for: \.isHittable, toEqual: true, timeout: 10))
        myTab.tap()
        let settings = app.buttons["my.settings"]
        settings.tap()
        assertTabBarHidden(in: app, on: "软件设置")
        let theme = app.buttons["settings.appearance"]
        XCTAssertTrue(theme.wait(for: \.isHittable, toEqual: true, timeout: 5))
        theme.tap()
        let themeBar = app.navigationBars["外观设置"]
        let themeBack = themeBar.buttons.firstMatch
        XCTAssertTrue(themeBack.wait(for: \.isHittable, toEqual: true, timeout: 5))
        assertTabBarHidden(in: app, on: "外观设置")
        let settingsBar = app.navigationBars["软件设置"]
        let settingsBack = settingsBar.buttons.firstMatch

        let introduction = app.staticTexts["三套主题都有浅色和深色。选择“跟随系统”后，会随系统自动切换。沉浸暗场的刷剧画面始终保持深色。"]
        XCTAssertTrue(introduction.waitForExistence(timeout: 5))
        let contentY = (introduction.frame.midY - app.frame.minY) / app.frame.height
        let center = app.coordinate(withNormalizedOffset: CGVector(dx: 0.50, dy: contentY))
        let shortDrag = center.withOffset(CGVector(dx: 44, dy: 0))
        center.press(forDuration: 0.05, thenDragTo: shortDrag, withVelocity: .slow, thenHoldForDuration: 0.5)
        XCTAssertTrue(themeBack.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertFalse(settingsBack.isHittable)

        swipeRight(in: app, from: 0.50, to: 0.95, at: contentY)
        XCTAssertTrue(settingsBack.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertFalse(themeBar.exists)
        XCTAssertFalse(settings.isHittable)
        assertTabBarHidden(in: app, on: "软件设置")

        swipeRight(in: app, from: 0)
        XCTAssertTrue(settings.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertFalse(settingsBar.exists)
        XCTAssertTrue(myTab.wait(for: \.isHittable, toEqual: true, timeout: 5))
    }

    func testPlayerReturnsToLightDetailWithoutWaitingForVideo() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["HONGGUO_QA_MODE"] == "--live")
        continueAfterFailure = false
        let app = testApplication()
        app.launchArguments = ["-theme", "warm", "-home.feedMode", "NO", "-hasChosenTheme", "YES", "-autoNext", "NO"]
        app.launch()
        let drama = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "home.featured.")).firstMatch
        XCTAssertTrue(drama.wait(for: \.isHittable, toEqual: true, timeout: 45))
        drama.tap()
        openFirstEpisodeFromDetail(in: app)
        let close = app.buttons["player.close"]
        let edge = app.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5))
        let partial = app.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5))
        edge.press(forDuration: 0, thenDragTo: partial, withVelocity: .slow, thenHoldForDuration: 1.5)
        XCTAssertTrue(close.wait(for: \.isHittable, toEqual: true, timeout: 5))
        swipeRight(in: app, from: 0)
        XCTAssertTrue(app.navigationBars["剧集详情"].buttons.firstMatch.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertFalse(close.isHittable)
    }

    func testPlayerNavigationPushCancelAndRestore() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["HONGGUO_QA_MODE"] == "--live")
        continueAfterFailure = false
        let device = XCUIDevice.shared
        let previousOrientation = device.orientation
        device.orientation = .portrait
        let app = testApplication()
        defer {
            app.terminate()
            device.orientation = previousOrientation
        }
        app.launchArguments = ["-theme", "immersive", "-hasChosenTheme", "YES", "-updates.checkOnLaunch", "NO", "-autoNext", "NO"]
        app.launch()
        openFirstEpisode(in: app, search: "无限白粥")
        assertPlayback("播放中", in: app)
        let video = app.buttons["视频画面"]
        let title = app.buttons["player.dramaTitle"]
        let detailBar = app.navigationBars["剧集详情"]
        assertTabBarHidden(in: app, on: "播放器")
        XCTAssertFalse(detailBar.isHittable)

        let edge = app.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5))
        let shortDrag = app.coordinate(withNormalizedOffset: CGVector(dx: 0.16, dy: 0.5))
        edge.press(forDuration: 0, thenDragTo: shortDrag, withVelocity: .slow, thenHoldForDuration: 0.5)
        XCTAssertTrue(video.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertFalse(detailBar.isHittable)
        assertEpisode(1, in: app)
        assertPlayback("播放中", in: app, timeout: 5)

        let start = video.coordinate(withNormalizedOffset: CGVector(dx: 0.70, dy: 0.55))
        let partial = video.coordinate(withNormalizedOffset: CGVector(dx: 0.46, dy: 0.55))
        start.press(forDuration: 0, thenDragTo: partial, withVelocity: .slow, thenHoldForDuration: 0.4)
        XCTAssertFalse(detailBar.isHittable, "A partial left drag must cancel without opening details")
        assertEpisode(1, in: app)
        assertPlayback("播放中", in: app, timeout: 5)

        let finish = video.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.55))
        start.press(forDuration: 0, thenDragTo: finish, withVelocity: .slow, thenHoldForDuration: 0.2)
        XCTAssertTrue(detailBar.buttons.firstMatch.wait(for: \.isHittable, toEqual: true, timeout: 5))
        swipeRight(in: app, from: 0)
        assertEpisode(1, in: app)
        assertPlayback("播放中", in: app, timeout: 5)

        title.tap()
        XCTAssertTrue(detailBar.buttons.firstMatch.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertFalse(detailBar.buttons["完成"].exists)
        assertTabBarHidden(in: app, on: "播放器推入的剧集详情")
        openEpisodeFromDetail(2, in: app)
        assertPlayback("播放中", in: app)

        swipeRight(in: app, from: 0.50, to: 0.95)
        XCTAssertTrue(detailBar.buttons.firstMatch.wait(for: \.isHittable, toEqual: true, timeout: 5))
        assertTabBarHidden(in: app, on: "返回到播放器推入的剧集详情")
        swipeRight(in: app, from: 0)
        assertEpisode(1, in: app)
        assertPlayback("播放中", in: app, timeout: 10)

        let holdStart = video.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.60))
        let lockTarget = video.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.24))
        holdStart.press(forDuration: 0.65, thenDragTo: lockTarget, withVelocity: .slow, thenHoldForDuration: 0.15)
        assertPlayback("已锁定 2 倍速", in: app, timeout: 5)
        device.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10)
                      || app.wait(for: .runningBackgroundSuspended, timeout: 2))
        attach(XCUIScreen.main.screenshot(), named: "player-navigation-background")
        app.activate()
        XCTAssertTrue(video.wait(for: \.isHittable, toEqual: true, timeout: 10))
        assertEpisode(1, in: app)
        XCTAssertTrue(app.buttons["player.speedUnlock"].waitForExistence(timeout: 5), "Foreground restoration must retain the session's speed lock")

        swipeRight(in: app, from: 0)
        XCTAssertTrue(detailBar.buttons.firstMatch.wait(for: \.isHittable, toEqual: true, timeout: 5))
        assertTabBarHidden(in: app, on: "返回到搜索结果的剧集详情")
        swipeRight(in: app, from: 0)
        XCTAssertTrue(app.textFields["搜索剧名或关键词"].wait(for: \.isHittable, toEqual: true, timeout: 5))
        assertTabBarHidden(in: app, on: "返回到搜索结果")
        swipeRight(in: app, from: 0)
        XCTAssertTrue(app.tabBars.buttons["发现"].wait(for: \.isHittable, toEqual: true, timeout: 5))
    }

    func testRealNavigationAndPlayback() throws {
        continueAfterFailure = false
        let app = testApplication()
        app.launchArguments = ["-updates.checkOnLaunch", "NO", "-speed", "1", "-autoNext", "NO"]
        app.launch()
        if app.buttons["开始发现好故事"].waitForExistence(timeout: 10) {
            capture("01-theme-welcome"); app.buttons["开始发现好故事"].tap()
        }
        XCTAssertTrue(app.tabBars.buttons["首页"].waitForExistence(timeout: 10))
        capture("02-home")
        app.tabBars.buttons["片单"].tap()
        let historySection = app.segmentedControls.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "观看历史")).firstMatch
        XCTAssertTrue(historySection.waitForExistence(timeout: 5))
        capture("03-library")
        app.tabBars.buttons["我的"].tap(); capture("04-my")
        app.buttons["my.settings"].tap()
        app.buttons["settings.appearance"].tap(); capture("05-theme-settings")
        app.buttons["theme.option.immersive"].tap()
        returnFromThemeSettings(in: app)
        app.tabBars.buttons["首页"].tap()
        let playFull = app.buttons["immersive_play_0"]
        XCTAssertTrue(playFull.wait(for: \.label, toEqual: "看全集", timeout: 35))
        capture("06-immersive-home")
        app.tabBars.buttons["发现"].tap()
        XCTAssertTrue(app.buttons["搜索短剧"].waitForExistence(timeout: 10))
        capture("07-discover")
        app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "筛选条件")).firstMatch.tap()
        capture("07b-filters"); app.buttons["查看结果"].tap()
        app.buttons["搜索短剧"].tap()
        let input = app.textFields["搜索剧名或关键词"]
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        input.tap(); input.typeText("王妈"); app.buttons["搜索"].firstMatch.tap()
        let result = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "查看选集")).firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 40))
        capture("08-search-results"); result.tap()
        XCTAssertTrue(app.navigationBars["剧集详情"].waitForExistence(timeout: 10))
        waitForDetailPlaybackOptions(in: app)
        capture("09-detail")
        let favorite = app.buttons["detail.favorite"]
        if favorite.exists && favorite.label == "收藏" { favorite.tap() }
        openFirstEpisodeFromDetail(in: app)
        XCTAssertTrue(app.buttons["关闭播放器"].waitForExistence(timeout: 10))
        assertPlayback("播放中", in: app, timeout: 90)
        capture("10-player-live")
        let done = openPlayerMore(in: app)
        let faster = app.buttons["player.more.speed.1.5×"]
        revealMoreOption(faster, in: app.scrollViews["player.more.options"])
        for label in ["0.5×", "0.75×", "1×", "1.25×", "1.5×", "2×", "2.5×", "3×"] {
            XCTAssertTrue(app.buttons["player.more.speed.\(label)"].waitForExistence(timeout: 5), label)
        }
        assertPlayerChoice(app.buttons["player.more.speed.1×"])
        capture("11-speed-picker")
        faster.tap()
        assertPlayerChoice(faster)
        XCTAssertTrue(done.exists)
        closePlayerMore(done, in: app)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.45)).press(forDuration: 0.7)
        let reopened = openPlayerMore(in: app)
        revealMoreOption(faster, in: app.scrollViews["player.more.options"])
        assertPlayerChoice(faster)
        closePlayerMore(reopened, in: app)
        app.buttons["视频画面"].swipeUp()
        assertEpisode(2, in: app)
        assertPlayback("播放中", in: app, timeout: 90)
        capture("12-player-next")
        app.buttons["视频画面"].swipeDown()
        assertEpisode(1, in: app)
        assertPlayback("播放中", in: app, timeout: 90)
        capture("12a-drag-previous")
        app.buttons["player.episodes"].tap()
        assertPlayerChoice(app.buttons["1"])
        let thirdEpisode = app.buttons["3"]
        XCTAssertTrue(thirdEpisode.wait(for: \.isHittable, toEqual: true, timeout: 5))
        capture("12b-episode-picker"); thirdEpisode.tap()
        assertEpisode(3, in: app)
        assertPlayback("播放中", in: app, timeout: 90)
        let playedDrama = String(app.buttons["player.dramaTitle"].label.dropLast("，第 3 集".count))
        let history = app.buttons.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", playedDrama, "第 3 集 ·")).firstMatch
        capture("12c-third-episode")
        app.buttons["关闭播放器"].tap()
        app.tabBars.buttons["片单"].tap()
        XCTAssertTrue(historySection.wait(for: \.isHittable, toEqual: true, timeout: 5))
        historySection.tap()
        XCTAssertTrue(history.waitForExistence(timeout: 10))
        capture("13-library-history")
        app.tabBars.buttons["我的"].tap()
        app.buttons["my.settings"].tap()
        app.buttons["settings.appearance"].tap()
        XCTAssertTrue(app.buttons["theme.option.cards"].waitForExistence(timeout: 5))
        app.buttons["theme.option.cards"].tap()
        returnFromThemeSettings(in: app)
        app.tabBars.buttons["首页"].tap()
        capture("14-cards-home")
        app.terminate(); app.launch()
        XCTAssertTrue(app.tabBars.buttons["片单"].waitForExistence(timeout: 10))
        app.tabBars.buttons["片单"].tap()
        XCTAssertTrue(history.waitForExistence(timeout: 10))
        capture("15-library-after-relaunch")
    }

    /// Anonymous live playback on a task simulator.
    func testPlayingInteractionButtonsAndSingleTapResume() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["HONGGUO_QA_MODE"] == "--live")
        continueAfterFailure = false
        let device = XCUIDevice.shared
        let previousOrientation = device.orientation
        defer { device.orientation = previousOrientation }
        device.orientation = .portrait
        let app = testApplication()
        app.launchArguments = ["-theme", "immersive", "-hasChosenTheme", "YES", "-updates.checkOnLaunch", "NO",
                               "-autoNext", "NO", "-portraitHideStatusBar", "NO", "-danmaku_enabled", "NO", "-speed", "0.5"]
        app.launch()
        openFirstEpisode(in: app, search: "灵葫仙缘")
        assertPlayback("播放中", in: app)
        let video = app.buttons["视频画面"]
        video.coordinate(withNormalizedOffset: CGVector(dx: 0.30, dy: 0.5)).doubleTap()
        assertPlayback("已暂停", in: app, timeout: 5)

        let favorite = app.buttons["player.favorite"]
        let favoriteLoaded = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value ENDSWITH %@", "人收藏"), object: favorite)
        XCTAssertEqual(XCTWaiter.wait(for: [favoriteLoaded], timeout: 20), .completed, "应显示当前剧的收藏数")
        let wasSelected = favorite.isSelected
        favorite.tap()
        XCTAssertTrue(favorite.wait(for: \.isSelected, toEqual: !wasSelected, timeout: 5))
        favorite.tap()
        let danmaku = app.buttons["discussion.toggle"].firstMatch
        let previous = try XCTUnwrap(danmaku.value as? String)
        danmaku.tap()
        XCTAssertEqual(danmaku.value as? String, previous == "开启" ? "关闭" : "开启")
        danmaku.tap()
        app.buttons["discussion.comments"].firstMatch.tap()
        let comments = app.navigationBars["第 1 集评论"]
        XCTAssertTrue(comments.waitForExistence(timeout: 5))
        comments.buttons["完成"].tap()

        assertPlayback("已暂停", in: app, timeout: 5)
        capture("portrait-count-badges")
        device.orientation = .landscapeLeft
        XCTAssertTrue(app.buttons["player.exitFullScreen"].waitForExistence(timeout: 10))
        XCTAssertEqual(danmaku.frame.height, 44, accuracy: 1)
        capture("landscape-count-badges")
        let resume = app.buttons["player.resume"]
        resume.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.15)).tap()
        assertPlayback("播放中", in: app, timeout: 5)
        device.orientation = .portrait
        try assertProgressAdvances(in: app)
        let done = openPlayerMore(in: app)
        let clean = app.buttons["player.more.cleanScreen"]
        XCTAssertTrue(clean.wait(for: \.label, toEqual: "竖屏沉浸", timeout: 5))
        revealMoreOption(clean, in: app.scrollViews["player.more.options"])
        clean.tap()
        XCTAssertTrue(done.wait(for: \.exists, toEqual: false, timeout: 5))
        XCTAssertFalse(favorite.isHittable)
        video.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5)).tap()
        XCTAssertTrue(favorite.wait(for: \.isHittable, toEqual: true, timeout: 5))
    }

    func testPlayerTapGestures() throws {
        continueAfterFailure = false
        let device = XCUIDevice.shared
        let previousOrientation = device.orientation
        device.orientation = .portrait
        let app = testApplication()
        defer {
            app.terminate()
            device.orientation = previousOrientation
        }
        app.launchArguments = ["-theme", "immersive", "-hasChosenTheme", "YES", "-updates.checkOnLaunch", "NO", "-autoNext", "NO"]
        app.launch()
        let portrait = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            app.frame.height > app.frame.width
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [portrait], timeout: 10), .completed)
        openFirstEpisode(in: app, search: "无限白粥")
        assertPlayback("播放中", in: app, timeout: 90)
        let video = app.buttons["视频画面"]
        let detailBar = app.navigationBars["剧集详情"]
        let detailBack = detailBar.buttons.firstMatch
        func point(_ x: CGFloat) -> XCUICoordinate { video.coordinate(withNormalizedOffset: CGVector(dx: x, dy: 0.5)) }
        let progress = app.sliders["播放进度"]
        func percent() -> Double { Double((progress.value as? String ?? "0").filter { $0.isNumber || $0 == "." }) ?? 0 }
        let shortWipeStart = video.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.5))
        let shortWipeEnd = shortWipeStart.withOffset(CGVector(dx: 0, dy: -32))
        func shortWipe(hold: TimeInterval) {
            shortWipeStart.press(forDuration: 0.02, thenDragTo: shortWipeEnd, withVelocity: .slow, thenHoldForDuration: hold)
        }
        func elapsedSeconds() throws -> Int {
            let timestamps = app.staticTexts.matching(NSPredicate(format: "label MATCHES %@", "[0-9]+:[0-9]{2}"))
            let label = try XCTUnwrap(timestamps.allElementsBoundByIndex.first { $0.frame.maxX <= progress.frame.minX + 2 })
            let parts = label.label.split(separator: ":").compactMap { Int($0) }
            return try XCTUnwrap(parts.count == 2 ? parts[0] * 60 + parts[1] : nil)
        }
        progress.adjust(toNormalizedSliderPosition: 0)
        let nearStart = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in percent() < 5 }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [nearStart], timeout: 5), .completed)
        let beforeWipe = try elapsedSeconds()
        shortWipe(hold: 4)
        XCTAssertGreaterThanOrEqual(try elapsedSeconds() - beforeWipe, 3)
        assertEpisode(1, in: app)
        point(0.5).doubleTap()
        assertPlayback("已暂停", in: app, timeout: 5)
        let pausedAt = try elapsedSeconds()
        shortWipe(hold: 0)
        XCTAssertEqual(try elapsedSeconds(), pausedAt)
        assertPlayback("已暂停", in: app, timeout: 5)
        // No side skips: a double tap on either side also just plays or pauses.
        let start = percent()
        point(0.75).doubleTap()
        assertPlayback("播放中", in: app, timeout: 5)
        point(0.12).doubleTap()
        assertPlayback("已暂停", in: app, timeout: 5)
        XCTAssertLessThan(abs(percent() - start), 3, "side double taps do not jump")
        // A hold followed by a horizontal drag seeks without leaving the player.
        point(0.2).press(forDuration: 0.8, thenDragTo: point(0.7)); sleep(1)
        capture("20-hold-drag-seek")
        XCTAssertGreaterThan(percent(), start + 5, "holding and dragging right moves ahead")
        XCTAssertFalse(detailBack.isHittable)
        let episodePicker = app.buttons["player.episodes"]
        point(0.75).tap()
        XCTAssertTrue(episodePicker.wait(for: \.isHittable, toEqual: false, timeout: 5))
        capture("22-tap-hides")
        point(0.15).tap()
        let restoredPicker = app.buttons["player.episodes"]
        XCTAssertTrue(restoredPicker.waitForExistence(timeout: 5))
        restoredPicker.tap()
        let episodePanel = app.navigationBars["选集"]
        XCTAssertTrue(episodePanel.waitForExistence(timeout: 5))
        episodePanel.buttons["完成"].tap()
        point(0.27).doubleTap()
        assertPlayback("播放中", in: app, timeout: 5)
        let currentDrama = String(app.buttons["player.dramaTitle"].label.dropLast("，第 1 集".count))
        point(0.75).press(forDuration: 0.05, thenDragTo: point(0.25), withVelocity: .fast, thenHoldForDuration: 0)
        XCTAssertTrue(detailBack.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertTrue(app.staticTexts[currentDrama].firstMatch.waitForExistence(timeout: 5))
        capture("21-detail-over-player")
        swipeRight(in: app, from: 0.01)
        XCTAssertTrue(detailBar.wait(for: \.exists, toEqual: false, timeout: 5))
        assertEpisode(1, in: app)
        assertPlayback("播放中", in: app, timeout: 5)

        point(0.75).tap()
        XCTAssertTrue(episodePicker.wait(for: \.isHittable, toEqual: false, timeout: 5))
        swipeRight(in: app, from: 0.01)
        XCTAssertTrue(video.wait(for: \.exists, toEqual: false, timeout: 5))
        XCTAssertTrue(detailBar.waitForExistence(timeout: 5))
    }

    func testPlayerMoreCleanScreenAndSleepTimer() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["HONGGUO_QA_MODE"] == "--live",
                          "Set TEST_RUNNER_HONGGUO_QA_MODE=--live to run anonymous catalogue and playback checks.")
        continueAfterFailure = false
        let device = XCUIDevice.shared
        let previousOrientation = device.orientation
        device.orientation = .portrait
        let app = testApplication()
        defer {
            app.terminate()
            device.orientation = previousOrientation
        }
        app.launchArguments = ["-theme", "immersive", "-hasChosenTheme", "YES", "-updates.checkOnLaunch", "NO",
                               "-speed", "1", "-autoNext", "NO", "-portraitHideStatusBar", "NO"]
        app.launch()
        openFirstEpisode(in: app, search: "无限白粥")
        let picture = app.buttons["视频画面"]
        let video = picture.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.5))
        let finished = app.staticTexts["本集已播完，上滑观看下一集"]
        let startedOrFinished = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            picture.value as? String == "播放中" || finished.exists
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [startedOrFinished], timeout: 60), .completed)
        if finished.exists {
            video.doubleTap()
            assertPlayback("播放中", in: app)
        }
        video.doubleTap()
        assertPlayback("已暂停", in: app, timeout: 5)
        XCTAssertFalse(finished.exists)

        let title = app.buttons["player.dramaTitle"]
        let episodes = app.buttons["player.episodes"]
        let more = app.buttons["player.more"]
        let progress = app.sliders["播放进度"]
        let overlays = [title, episodes, more, progress, app.buttons["player.favorite"],
                        app.buttons["discussion.toggle"].firstMatch, app.buttons["discussion.comments"].firstMatch]
        for overlay in overlays {
            XCTAssertTrue(overlay.wait(for: \.isHittable, toEqual: true, timeout: 5))
        }

        let done = openPlayerMore(in: app)
        let moreOptions = app.scrollViews["player.more.options"]
        let faster = app.buttons["player.more.speed.1.5×"]
        revealMoreOption(faster, in: moreOptions)
        assertPlayerChoice(app.buttons["player.more.speed.1×"])
        faster.tap()
        assertPlayerChoice(faster)
        XCTAssertTrue(done.exists)
        capture("player-more-speed-1.5x")

        let cleanScreen = app.buttons["player.more.cleanScreen"]
        revealMoreOption(cleanScreen, in: moreOptions, towardTop: true)
        XCTAssertEqual(cleanScreen.label, "竖屏沉浸")
        cleanScreen.tap()
        XCTAssertTrue(done.wait(for: \.exists, toEqual: false, timeout: 5))
        for overlay in overlays {
            XCTAssertTrue(overlay.wait(for: \.isHittable, toEqual: false, timeout: 5), overlay.identifier)
        }
        capture("player-more-clean-screen")
        video.tap()
        for overlay in overlays {
            XCTAssertTrue(overlay.wait(for: \.isHittable, toEqual: true, timeout: 5), overlay.identifier)
        }
        assertEpisode(1, in: app)

        let reopened = openPlayerMore(in: app)
        XCTAssertTrue(cleanScreen.wait(for: \.label, toEqual: "退出沉浸", timeout: 5))
        revealMoreOption(faster, in: moreOptions)
        assertPlayerChoice(faster)
        let timer = app.buttons["player.more.sleepTimer"]
        revealMoreOption(timer, in: moreOptions, towardTop: true)
        let timerBack = app.buttons["player.sleepTimer.back"]
        let timerOff = app.buttons["player.sleepTimer.off"]
        let endOfEpisode = app.buttons["player.sleepTimer.endOfEpisode"]
        let thirtyMinutes = app.buttons["player.sleepTimer.preset.30"]
        var previousChoice = timerOff
        let timerChoices = [(endOfEpisode, "播完本集"), (thirtyMinutes, "30:00|29:[0-5][0-9]"), (timerOff, "定时关闭")]
        for (index, (choice, statusPattern)) in timerChoices.enumerated() {
            XCTAssertTrue(timer.wait(for: \.isHittable, toEqual: true, timeout: 5))
            timer.tap()
            revealMoreOption(timerBack, in: moreOptions, towardTop: true)
            assertPlayerChoice(previousChoice)
            if index == 0 {
                for minutes in [15, 30, 60] {
                    XCTAssertTrue(app.buttons["player.sleepTimer.preset.\(minutes)"].waitForExistence(timeout: 5))
                }
                capture("player-sleep-timer-options")
            }
            revealMoreOption(choice, in: moreOptions)
            choice.tap()
            assertPlayerChoice(choice)
            XCTAssertFalse(previousChoice.isSelected)
            previousChoice = choice
            revealMoreOption(timerBack, in: moreOptions, towardTop: true)
            timerBack.tap()
            let updated = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label MATCHES %@", statusPattern), object: timer)
            XCTAssertEqual(XCTWaiter.wait(for: [updated], timeout: 5), .completed)
        }
        closePlayerMore(reopened, in: app)
        assertEpisode(1, in: app)
        XCTAssertTrue(episodes.wait(for: \.isHittable, toEqual: true, timeout: 5))
        episodes.tap()
        let picker = app.navigationBars["选集"]
        XCTAssertTrue(picker.waitForExistence(timeout: 5))
        assertPlayerChoice(app.buttons["1"])
        let secondEpisode = app.buttons["2"]
        XCTAssertTrue(secondEpisode.wait(for: \.isHittable, toEqual: true, timeout: 5))
        capture("player-episode-picker")
        secondEpisode.tap()
        XCTAssertTrue(picker.wait(for: \.exists, toEqual: false, timeout: 5))
        assertEpisode(2, in: app)
        assertPlayback("播放中", in: app)
        XCTAssertTrue(app.staticTexts["第 2 集"].waitForExistence(timeout: 5))
        let initialProgress = progress.value as? String
        let advancing = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            progress.isEnabled && (progress.value as? String).map { $0 != initialProgress } == true
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [advancing], timeout: 15), .completed)
        capture("player-episode-2-playing")
    }

    func testPlayerVerticalPagingFlickBoundaryAndPause() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["HONGGUO_QA_MODE"] == "--live")
        continueAfterFailure = false
        let device = XCUIDevice.shared
        let originalOrientation = device.orientation
        device.orientation = .portrait
        defer { device.orientation = originalOrientation }
        let app = testApplication()
        app.launchArguments = ["-theme", "immersive", "-hasChosenTheme", "YES", "-updates.checkOnLaunch", "NO",
                               "-speed", "1", "-autoNext", "NO"]
        app.launch()
        let portrait = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in app.frame.height > app.frame.width }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [portrait], timeout: 10), .completed)
        openFirstEpisode(in: app, search: "无限白粥")
        assertPlayback("播放中", in: app)

        let video = app.buttons["视频画面"]
        let picture = video.coordinate(withNormalizedOffset: CGVector(dx: 0.30, dy: 0.50))
        picture.doubleTap()
        assertPlayback("已暂停", in: app, timeout: 5)
        let upperBlank = app.coordinate(withNormalizedOffset: CGVector(dx: 0.52, dy: 0.14))
        let blankPicture = app.coordinate(withNormalizedOffset: CGVector(dx: 0.30, dy: 0.52))
        func verticalDrag(from start: XCUICoordinate, by distance: CGFloat, at speed: XCUIGestureVelocity) {
            start.press(forDuration: 0.02, thenDragTo: start.withOffset(CGVector(dx: 0, dy: distance)),
                        withVelocity: speed, thenHoldForDuration: 0)
        }
        verticalDrag(from: blankPicture, by: 72, at: .fast)
        assertEpisode(1, in: app)
        assertPlayback("已暂停", in: app, timeout: 5)

        verticalDrag(from: upperBlank, by: -62, at: .slow)
        assertEpisode(1, in: app)
        assertPlayback("已暂停", in: app, timeout: 5)
        verticalDrag(from: upperBlank, by: -62, at: .fast)
        assertEpisode(2, in: app)
        assertPlayback("播放中", in: app)
        capture("player-vertical-flick-playing")
        picture.doubleTap()
        assertPlayback("已暂停", in: app, timeout: 5)

        verticalDrag(from: blankPicture, by: 72, at: .fast)
        assertEpisode(1, in: app)
        assertPlayback("播放中", in: app)
    }

    func testPlayerLandscapeLockAndEpisodeSwitching() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["HONGGUO_QA_MODE"] == "--live")
        continueAfterFailure = false
        let device = XCUIDevice.shared
        let previousOrientation = device.orientation
        device.orientation = .portrait
        let app = testApplication()
        defer {
            app.terminate()
            device.orientation = previousOrientation
        }
        app.launchArguments = ["-theme", "immersive", "-hasChosenTheme", "YES", "-updates.checkOnLaunch", "NO", "-autoNext", "NO"]
        app.launch()
        openFirstEpisode(in: app, search: "无限白粥")
        assertPlayback("播放中", in: app)
        let video = app.buttons["视频画面"]
        video.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.5)).doubleTap()
        assertPlayback("已暂停", in: app, timeout: 5)

        device.orientation = .landscapeLeft
        let landscape = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            app.frame.width > app.frame.height
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [landscape], timeout: 10), .completed)

        let lock = app.buttons.matching(NSPredicate(format: "identifier == %@ AND label == %@", "player.lock", "锁定屏幕")).firstMatch
        let unlock = app.buttons.matching(NSPredicate(format: "identifier == %@ AND label == %@", "player.lock", "解锁屏幕")).firstMatch
        let detailBar = app.navigationBars["剧集详情"]
        XCTAssertTrue(lock.wait(for: \.isHittable, toEqual: true, timeout: 5))
        let title = app.buttons["player.dramaTitle"]
        let episodeNumber = app.staticTexts["第 1 集"]
        let episodePicker = app.buttons["player.episodes"]
        let actions = [app.buttons["player.favorite"], app.buttons["discussion.toggle"].firstMatch,
                       app.buttons["discussion.comments"].firstMatch]
        XCTAssertTrue(title.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertTrue(episodeNumber.waitForExistence(timeout: 5))
        XCTAssertTrue(episodePicker.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertLessThan(title.frame.midX, app.frame.midX)
        XCTAssertLessThan(title.frame.midY, app.frame.midY)
        XCTAssertLessThan(episodeNumber.frame.midX, app.frame.midX)
        XCTAssertEqual(episodeNumber.frame.midY, title.frame.midY, accuracy: 12)
        XCTAssertGreaterThan(episodePicker.frame.midX, app.frame.midX)
        XCTAssertGreaterThan(episodePicker.frame.midY, app.frame.midY)
        for action in actions {
            XCTAssertTrue(action.wait(for: \.isHittable, toEqual: true, timeout: 5))
            XCTAssertLessThan(action.frame.midX, app.frame.midX)
            XCTAssertEqual(action.frame.midY, episodePicker.frame.midY, accuracy: 12)
        }
        for (left, right) in zip(actions, actions.dropFirst()) {
            XCTAssertLessThanOrEqual(left.frame.maxX, right.frame.minX)
        }
        XCTAssertGreaterThan(lock.frame.midX, app.frame.minX + 0.75 * app.frame.width)
        XCTAssertEqual(lock.frame.midY, app.frame.midY, accuracy: 0.12 * app.frame.height)
        capture("player-landscape-controls")

        let upper = app.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.28))
        let lower = app.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.72))
        lower.press(forDuration: 0.05, thenDragTo: upper, withVelocity: .fast, thenHoldForDuration: 0)
        assertEpisode(2, in: app)
        assertPlayback("播放中", in: app)
        video.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.5)).doubleTap()
        assertPlayback("已暂停", in: app, timeout: 5)

        XCTAssertTrue(lock.wait(for: \.isHittable, toEqual: true, timeout: 5))
        lock.tap()
        XCTAssertTrue(unlock.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertGreaterThan(unlock.frame.midX, app.frame.minX + 0.75 * app.frame.width)
        XCTAssertEqual(unlock.frame.midY, app.frame.midY, accuracy: 0.12 * app.frame.height)
        XCTAssertTrue(episodePicker.wait(for: \.isHittable, toEqual: false, timeout: 5))
        capture("player-landscape-locked")
        upper.press(forDuration: 0.05, thenDragTo: lower, withVelocity: .fast, thenHoldForDuration: 0)
        video.swipeLeft()
        XCTAssertFalse(detailBar.isHittable, "A left swipe while locked must not push the player's detail")
        swipeRight(in: video, from: 0.25)
        XCTAssertGreaterThan(app.frame.width, app.frame.height)
        XCTAssertFalse(detailBar.isHittable)
        XCTAssertTrue(unlock.wait(for: \.isHittable, toEqual: false, timeout: 5))
        video.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.5)).tap()
        XCTAssertTrue(unlock.wait(for: \.isHittable, toEqual: true, timeout: 5),
                      "A tap after the locked swipes must reveal the player's unlock button")
        unlock.tap()
        assertEpisode(2, in: app)
        assertPlayback("已暂停", in: app, timeout: 5)

        upper.press(forDuration: 0.05, thenDragTo: lower, withVelocity: .fast, thenHoldForDuration: 0)
        assertEpisode(1, in: app)
        assertPlayback("播放中", in: app)
        XCTAssertGreaterThan(app.frame.width, app.frame.height)
        capture("player-landscape-unlocked-previous")
        video.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.5)).doubleTap()
        assertPlayback("已暂停", in: app, timeout: 5)
        title.tap()
        XCTAssertTrue(detailBar.buttons.firstMatch.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertGreaterThan(app.frame.width, app.frame.height)
        swipeRight(in: app, from: 0.25)
        assertEpisode(1, in: app)
        assertPlayback("已暂停", in: app, timeout: 5)
        XCTAssertGreaterThan(app.frame.width, app.frame.height)
        swipeRight(in: video, from: 0.25)
        XCTAssertTrue(app.buttons["player.close"].wait(for: \.isHittable, toEqual: true, timeout: 10))
        assertEpisode(1, in: app)
    }

    func testImmersiveHomeControlsPagingAndFirstEpisode() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["HONGGUO_QA_MODE"] == "--live",
                          "Set TEST_RUNNER_HONGGUO_QA_MODE=--live to run anonymous catalogue and playback checks.")
        continueAfterFailure = true
        let device = XCUIDevice.shared
        let previousOrientation = device.orientation
        device.orientation = .portrait
        defer { device.orientation = previousOrientation }
        let app = testApplication()
        app.launchArguments = ["-theme", "immersive", "-hasChosenTheme", "YES", "-updates.checkOnLaunch", "NO",
                               "-speed", "1.5", "-autoNext", "NO"]
        app.launch()

        let feed = app.scrollViews["immersive_feed"]
        let firstTitle = app.buttons["immersive_title_0"]
        let secondTitle = app.buttons["immersive_title_1"]
        let detailBar = app.navigationBars["剧集详情"]
        func visible(_ element: XCUIElement, timeout: TimeInterval = 10) -> Bool {
            element.wait(for: \.isHittable, toEqual: true, timeout: timeout)
        }
        func checkDetailAndReturn(title: String) {
            let opened = detailBar.waitForExistence(timeout: 8)
            XCTAssertTrue(opened, "Expected the detail page for \(title)")
            guard opened else { return }
            XCTAssertTrue(app.staticTexts[title].firstMatch.waitForExistence(timeout: 8),
                          "The opened detail must show \(title)")
            swipeRight(in: app, from: 0.25)
            XCTAssertTrue(detailBar.wait(for: \.exists, toEqual: false, timeout: 5),
                          "A right swipe from inside \(title)'s detail must pop it")
        }
        func lockAndUnlock(_ surface: XCUIElement, buttonID: String) {
            let start = surface.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.60))
            let target = surface.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.24))
            start.press(forDuration: 0.65, thenDragTo: target, withVelocity: .slow, thenHoldForDuration: 0.15)
            let unlock = app.buttons[buttonID]
            XCTAssertTrue(visible(unlock, timeout: 4), "The vertical hold must stay locked after release")
            if buttonID == "player.speedUnlock" {
                assertPlayback("已锁定 2 倍速", in: app, timeout: 4)
            }
            if unlock.isHittable { unlock.tap() }
            XCTAssertFalse(unlock.exists)
        }

        let loaded = visible(firstTitle, timeout: 60)
        XCTAssertTrue(loaded, "The anonymous home feed must show a first drama")
        guard loaded else { return }
        let firstName = firstTitle.label

        XCTContext.runActivity(named: "Full-width playback entry and right-side follow control") { _ in
            let play = app.buttons["immersive_play_0"]
            let favorite = app.buttons["immersive_favorite_0"]
            XCTAssertTrue(visible(play))
            XCTAssertTrue(visible(favorite))
            XCTAssertEqual(play.label, "看全集")
            let original = favorite.label
            XCTAssertTrue(["追剧", "已追"].contains(original))
            favorite.tap()
            XCTAssertEqual(favorite.label, original == "追剧" ? "已追" : "追剧")
            favorite.tap()
            XCTAssertEqual(favorite.label, original)
            XCTAssertGreaterThan(play.frame.width, app.frame.width / 2)
            XCTAssertLessThan(favorite.frame.width, app.frame.width / 4)
            XCTAssertLessThanOrEqual(favorite.frame.maxY, play.frame.minY)
            XCTAssertEqual(favorite.frame.maxX, play.frame.maxX, accuracy: 4)
            XCTAssertEqual(firstTitle.frame.minX, play.frame.minX, accuracy: 4)
            XCTAssertFalse(app.staticTexts["上滑看下一部"].exists)
            XCTAssertFalse(app.buttons["选集"].exists)
            XCTAssertFalse(app.buttons["详情"].exists)
            capture("immersive-recommendation-actions")
        }

        XCTContext.runActivity(named: "Swipe up, left into the current detail, right back, and down") { _ in
            feed.swipeUp()
            let next = visible(secondTitle)
            XCTAssertTrue(next, "An upward swipe must page to the second drama")
            guard next else { return }
            XCTAssertFalse(detailBar.exists)
            let secondName = secondTitle.label
            XCTAssertNotEqual(secondName, firstName)
            feed.swipeLeft()
            checkDetailAndReturn(title: secondName)
            let restored = visible(secondTitle)
            XCTAssertTrue(restored, "Returning from details must keep the second page")
            guard restored else { return }
            feed.swipeDown()
            XCTAssertTrue(visible(firstTitle), "A downward swipe must return to the first drama")
            XCTAssertFalse(detailBar.exists)
        }

        guard visible(firstTitle) else { XCTFail("The first page is needed for the left swipe"); return }
        XCTContext.runActivity(named: "Swipe left to the first drama's detail") { _ in
            feed.swipeLeft()
            checkDetailAndReturn(title: firstName)
            XCTAssertTrue(visible(firstTitle), "Returning from details must keep the first page")
            swipeRight(in: feed, from: 0.25)
            XCTAssertTrue(visible(firstTitle), "The immersive root stays in place on a right swipe")
        }

        XCTContext.runActivity(named: "Play episode 1 from the 1.5× preview") { _ in
            let preview = app.buttons["预览视频"]
            XCTAssertTrue(visible(preview, timeout: 45), "Home should open a preview before entering playback")
            lockAndUnlock(preview, buttonID: "feed.speedUnlock")
            XCTAssertTrue(visible(firstTitle), "A vertical drag after holding must keep the same page")
            let play = app.buttons["immersive_play_0"]
            guard visible(play) else { XCTFail("The first drama is no longer available to play"); return }
            play.tap()
            let playerTitle = app.buttons["player.dramaTitle"]
            let opened = visible(playerTitle, timeout: 45)
            XCTAssertTrue(opened, "The play control must open the full player")
            guard opened else { return }
            XCTAssertEqual(playerTitle.label, "\(firstName)，第 1 集")
            assertPlayback("播放中", in: app)
            let done = openPlayerMore(in: app)
            let selectedSpeed = app.buttons["player.more.speed.1.5×"]
            let moreOptions = app.scrollViews["player.more.options"]
            revealMoreOption(selectedSpeed, in: moreOptions)
            assertPlayerChoice(selectedSpeed)
            closePlayerMore(done, in: app)
            lockAndUnlock(app.buttons["视频画面"], buttonID: "player.speedUnlock")
            assertPlayback("播放中", in: app, timeout: 5)
            let reopened = openPlayerMore(in: app)
            revealMoreOption(selectedSpeed, in: moreOptions)
            assertPlayerChoice(selectedSpeed)
            closePlayerMore(reopened, in: app)
            let progress = app.sliders["播放进度"]
            func progressPercent() -> Double? {
                guard let value = progress.value as? String else { return nil }
                return Double(value.filter { $0.isNumber || $0 == "." })
            }
            guard let initialValue = progressPercent() else { XCTFail("Playback progress is unavailable"); return }
            let advances = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                progress.isEnabled && progressPercent().map { $0 > initialValue } == true
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [advances], timeout: 15), .completed, "Episode 1 must advance")
            XCTAssertEqual(playerTitle.label, "\(firstName)，第 1 集")
            capture("immersive-first-episode-1.5x")
        }
    }

    func testEpisodeCommentsAndDanmakuPreference() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["HONGGUO_QA_MODE"] == "--live")
        let freshDanmakuPreference = ProcessInfo.processInfo.environment["HONGGUO_QA_FRESH_COMMENT_DANMAKU"] == "1"
        continueAfterFailure = false
        let previousOrientation = XCUIDevice.shared.orientation
        defer { XCUIDevice.shared.orientation = previousOrientation }
        XCUIDevice.shared.orientation = .portrait
        let app = testApplication()
        app.launchArguments = ["-theme", "immersive", "-hasChosenTheme", "YES", "-updates.checkOnLaunch", "NO", "-speed", "1", "-autoNext", "NO"]
        app.launch()

        func expectValue(_ value: String, of control: XCUIElement, line: UInt = #line) {
            let changed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", value), object: control)
            XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 5), .completed, "Expected \(value)", line: line)
        }
        openFirstEpisode(in: app, search: "灵葫仙缘")
        let picture = app.buttons["视频画面"]
        let videoPoint = picture.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.5))
        let finished = app.staticTexts["本集已播完，上滑观看下一集"]
        let startedOrFinished = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            picture.value as? String == "播放中" || finished.exists
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [startedOrFinished], timeout: 60), .completed)
        if !finished.exists { videoPoint.doubleTap() }
        assertPlayback("已暂停", in: app, timeout: 5)

        let favorite = app.buttons["player.favorite"]
        let toggle = app.buttons["discussion.toggle"].firstMatch
        let openComments = app.buttons["discussion.comments"].firstMatch
        let commentBar = app.navigationBars["第 1 集评论"]
        func closeComments() {
            let done = app.navigationBars.buttons["完成"].firstMatch
            XCTAssertTrue(done.wait(for: \.isHittable, toEqual: true, timeout: 5))
            done.tap()
            XCTAssertTrue(done.wait(for: \.exists, toEqual: false, timeout: 5))
        }
        let title = app.buttons["player.dramaTitle"]
        let episodeNumber = app.staticTexts["第 1 集"]
        XCTAssertTrue(title.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertTrue(episodeNumber.waitForExistence(timeout: 5))
        XCTAssertLessThan(episodeNumber.frame.midX, app.frame.midX)
        XCTAssertLessThan(episodeNumber.frame.midY, app.frame.midY)
        XCTAssertLessThan(title.frame.minX, app.frame.minX + 0.25 * app.frame.width)
        XCTAssertGreaterThan(title.frame.midY, app.frame.midY)
        let controls = [favorite, toggle, openComments]
        for control in controls {
            XCTAssertTrue(control.wait(for: \.isHittable, toEqual: true, timeout: 10))
            XCTAssertGreaterThan(control.frame.midX, app.frame.minX + 0.75 * app.frame.width)
            XCTAssertEqual(control.frame.midX, favorite.frame.midX, accuracy: 3)
        }
        XCTAssertLessThanOrEqual(favorite.frame.maxY, toggle.frame.minY)
        XCTAssertLessThanOrEqual(toggle.frame.maxY, openComments.frame.minY)
        XCTAssertEqual(toggle.label, "本集弹幕")
        XCTAssertEqual(toggle.frame.width, 44, accuracy: 2)
        XCTAssertGreaterThanOrEqual(toggle.frame.height, 44)
        XCTAssertFalse(app.buttons["小窗播放"].exists)
        XCTAssertFalse(app.buttons["player.pip"].exists)
        for label in ["上一集", "暂停", "播放", "下一集"] {
            XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label == %@", label)).firstMatch.exists, label)
        }
        XCTAssertTrue(title.label.hasSuffix("，第 1 集"))

        XCTAssertTrue(toggle.wait(for: \.isEnabled, toEqual: true, timeout: 30))
        if !freshDanmakuPreference, toggle.value as? String != "开启" { toggle.tap() }
        expectValue("开启", of: toggle)
        let loadedCount = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            self.commentCount(in: openComments.value as? String).map { $0 > 0 } == true
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [loadedCount], timeout: 30), .completed,
                       "The real episode must show a positive accessibility comment count")
        let countValue = try XCTUnwrap(openComments.value as? String)
        let count = try XCTUnwrap(commentCount(in: countValue))
        capture("portrait-player-right-rail")
        let progress = app.sliders["播放进度"]
        let timestamps = app.staticTexts.matching(NSPredicate(format: "label MATCHES %@", "[0-9]+:[0-9]{2}"))
        func elapsedSeconds() -> Int? {
            guard progress.isHittable else { return nil }
            let elapsed = timestamps.allElementsBoundByIndex.first { $0.frame.maxX <= progress.frame.minX + 2 }
            let parts = elapsed?.label.split(separator: ":").compactMap { Int($0) } ?? []
            return parts.count == 2 ? parts[0] * 60 + parts[1] : nil
        }
        XCTAssertTrue(progress.wait(for: \.isEnabled, toEqual: true, timeout: 10))
        progress.adjust(toNormalizedSliderPosition: 0)
        let atStart = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            elapsedSeconds() == 0
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [atStart], timeout: 5), .completed)

        videoPoint.doubleTap()
        assertPlayback("播放中", in: app, timeout: 15)
        let playedFiveSeconds = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            (elapsedSeconds() ?? 0) >= 5
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [playedFiveSeconds], timeout: 30), .completed)
        assertPlayback("播放中", in: app, timeout: 5)
        XCTAssertEqual(toggle.value as? String, "开启")
        XCTAssertEqual(openComments.value as? String, countValue)
        let firstFrame = XCUIScreen.main.screenshot()
        Thread.sleep(forTimeInterval: 0.7)
        let secondFrame = XCUIScreen.main.screenshot()
        videoPoint.doubleTap()
        assertPlayback("已暂停", in: app, timeout: 5)
        assertEpisode(1, in: app)
        attach(firstFrame, named: "danmaku-playing-frame-1")
        attach(secondFrame, named: "danmaku-playing-frame-2")
        openComments.tap()
        XCTAssertTrue(commentBar.waitForExistence(timeout: 8))
        let header = app.staticTexts.matching(NSPredicate(format: "label MATCHES %@",
            "(共 [0-9]+ 条评论 · 官网公开预览 [0-9]+ 条|官方播放页公开评论 · [0-9]+ 条)")).firstMatch
        XCTAssertTrue(header.waitForExistence(timeout: 10))
        let counts = header.label.split(whereSeparator: { !$0.isASCII || !$0.isNumber }).compactMap { Int($0) }
        if header.label.hasPrefix("共 ") {
            XCTAssertFalse(countValue.hasPrefix("公开预览 "), "A known total must not be announced as a preview count")
            XCTAssertEqual(counts.count, 2)
            XCTAssertEqual(counts.first, count, "The sheet total must match the comment button")
            let previewCount = try XCTUnwrap(counts.last)
            XCTAssertGreaterThan(previewCount, 0)
            XCTAssertLessThan(previewCount, count)
        } else {
            XCTAssertEqual(counts.count, 1)
            let previewCount = try XCTUnwrap(counts.first)
            XCTAssertEqual(previewCount, count, "Without a larger total, the button count must match the visible preview count")
        }
        let rows = app.collectionViews.cells.allElementsBoundByIndex
        let visibleBodies = rows.compactMap { row -> XCUIElement? in
            let body = row.staticTexts.allElementsBoundByIndex.last
            guard let body, body.isHittable, body.frame.minY >= header.frame.maxY,
                  !body.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return body
        }
        XCTAssertFalse(visibleBodies.isEmpty, "Expected a visible live comment body")
        capture("episode-comments")
        let sheetSwitch = app.switches["显示本集弹幕"].switches.firstMatch
        XCTAssertTrue(sheetSwitch.wait(for: \.isHittable, toEqual: true, timeout: 5))
        XCTAssertTrue(app.staticTexts["discussion.timelineSource"].waitForExistence(timeout: 20))
        expectValue("1", of: sheetSwitch)
        sheetSwitch.tap()
        expectValue("0", of: sheetSwitch)
        XCTAssertTrue(commentBar.exists)
        closeComments()
        assertEpisode(1, in: app)
        assertPlayback("已暂停", in: app, timeout: 5)
        expectValue("关闭", of: toggle)
        let moreDone = openPlayerMore(in: app)
        openPlayerMoreDanmaku(in: app)
        let moreDanmakuSwitch = app.scrollViews["player.more.danmaku.options"].switches.firstMatch
        XCTAssertTrue(moreDanmakuSwitch.wait(for: \.isHittable, toEqual: true, timeout: 5))
        expectValue("0", of: moreDanmakuSwitch)
        let danmakuBack = app.buttons["player.more.danmaku.back"]
        XCTAssertTrue(danmakuBack.wait(for: \.isHittable, toEqual: true, timeout: 5))
        danmakuBack.tap()
        closePlayerMore(moreDone, in: app)
        app.terminate(); app.launch()
        XCTAssertTrue(toggle.wait(for: \.isHittable, toEqual: true, timeout: 45))
        XCTAssertTrue(toggle.wait(for: \.isEnabled, toEqual: true, timeout: 30))
        expectValue("关闭", of: toggle)

        XCTContext.runActivity(named: "Landscape home discussion controls") { _ in
            XCUIDevice.shared.orientation = .landscapeLeft
            let landscape = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                app.frame.width > app.frame.height
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [landscape], timeout: 10), .completed)
            XCTAssertTrue(toggle.wait(for: \.isHittable, toEqual: true, timeout: 10))
            XCTAssertTrue(toggle.wait(for: \.isEnabled, toEqual: true, timeout: 30))
            toggle.tap()
            expectValue("开启", of: toggle)
            capture("landscape-home-discussion-controls")
            XCTAssertTrue(openComments.wait(for: \.isHittable, toEqual: true, timeout: 10))
            openComments.tap()
            XCTAssertTrue(commentBar.waitForExistence(timeout: 8))
            capture("landscape-home-comments")
            closeComments()
            XCTAssertTrue(toggle.wait(for: \.isHittable, toEqual: true, timeout: 10))
            toggle.tap()
            expectValue("关闭", of: toggle)
        }
    }

    func testPlayerMoreDanmakuSettingsPersist() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["HONGGUO_QA_MODE"] == "--live")
        continueAfterFailure = false
        let device = XCUIDevice.shared
        let previousOrientation = device.orientation
        device.orientation = .portrait
        let app = testApplication()
        defer {
            app.terminate()
            device.orientation = previousOrientation
        }
        app.launchArguments = ["-theme", "immersive", "-hasChosenTheme", "YES", "-updates.checkOnLaunch", "NO",
                               "-autoNext", "NO", "-danmaku_enabled", "YES"]

        let scroll = app.scrollViews["player.more.danmaku.options"]
        func choices(for label: String) -> XCUIElementQuery {
            scroll.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "\(label) "))
        }
        let fonts = choices(for: "字体大小")
        let speeds = choices(for: "移动速度")
        let done = app.buttons["player.more.danmaku.done"]

        func select(_ option: XCUIElement, line: UInt = #line) {
            revealMoreOption(option, in: scroll, line: line)
            option.tap()
            assertPlayerChoice(option, line: line)
        }

        app.launch()
        openFirstEpisode(in: app, search: "灵葫仙缘")
        openPlayerMore(in: app)
        openPlayerMoreDanmaku(in: app)
        revealMoreOption(fonts["字体大小 大"], in: scroll)
        XCTAssertEqual(fonts.allElementsBoundByIndex.map(\.label), ["极小", "小", "标准", "大", "特大"].map { "字体大小 \($0)" })
        let originalFont = try XCTUnwrap(fonts.allElementsBoundByIndex.first(where: \.isSelected)?.label)
        let newFont = fonts[originalFont == "字体大小 大" ? "字体大小 小" : "字体大小 大"]
        select(newFont)
        XCTAssertTrue(done.isHittable, "Font selection must keep the More panel open")

        revealMoreOption(speeds["移动速度 快"], in: scroll)
        XCTAssertEqual(speeds.allElementsBoundByIndex.map(\.label), ["很慢", "慢", "标准", "快", "很快"].map { "移动速度 \($0)" })
        let originalSpeed = try XCTUnwrap(speeds.allElementsBoundByIndex.first(where: \.isSelected)?.label)
        let newSpeed = speeds[originalSpeed == "移动速度 快" ? "移动速度 慢" : "移动速度 快"]
        select(newSpeed)
        XCTAssertTrue(done.isHittable, "Danmaku speed selection must keep the More panel open")
        capture("player-more-danmaku-settings")
        closePlayerMore(done, in: app)

        for relaunch in [false, true] {
            if relaunch {
                app.terminate()
                app.launch()
                openFirstEpisode(in: app, search: "灵葫仙缘")
            }
            openPlayerMore(in: app)
            openPlayerMoreDanmaku(in: app)
            revealMoreOption(newFont, in: scroll)
            assertPlayerChoice(newFont)
            revealMoreOption(newSpeed, in: scroll)
            assertPlayerChoice(newSpeed)
            closePlayerMore(done, in: app)
        }
    }

    func testGestureHintAppearsOncePerOpenAndStopsAfterThree() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["HONGGUO_QA_MODE"] == "--live")
        try XCTSkipUnless(ProcessInfo.processInfo.environment["HONGGUO_QA_FRESH_HINT_COUNTER"] == "1",
                          "Reset playback.gestureHintDisplays on the QA simulator before this test.")
        continueAfterFailure = false
        let app = testApplication()
        app.launchArguments = ["-theme", "immersive", "-hasChosenTheme", "YES", "-updates.checkOnLaunch", "NO", "-autoNext", "NO"]
        app.launch()
        openFirstEpisode(in: app, search: "无限白粥")
        let hint = app.descendants(matching: .any)["player.gestureHint"].firstMatch
        let close = app.buttons["关闭播放器"]

        for opening in 1...4 {
            if opening > 1 { openFirstEpisodeFromDetail(in: app) }
            if opening <= 3 {
                XCTAssertTrue(hint.waitForExistence(timeout: 60), "Expected one hint on open \(opening)")
                capture("gesture-hint-open-\(opening)")
                XCTAssertTrue(hint.wait(for: \.exists, toEqual: false, timeout: 8))
            }
            if opening == 1 {
                let video = app.buttons["视频画面"]
                let point = video.coordinate(withNormalizedOffset: CGVector(dx: 0.27, dy: 0.44))
                let picker = app.buttons["player.episodes"]
                point.tap()
                XCTAssertTrue(picker.wait(for: \.isHittable, toEqual: false, timeout: 5))
                point.tap()
                XCTAssertTrue(picker.wait(for: \.isHittable, toEqual: true, timeout: 5))
                picker.tap()
                let second = app.buttons["2"]
                XCTAssertTrue(second.waitForExistence(timeout: 5))
                second.tap()
                assertEpisode(2, in: app)
                assertPlayback("播放中", in: app)
                assertNoGestureHint(hint, reason: "Revealing controls and changing episodes must not count as opening the player")
            }
            if opening == 4 {
                assertPlayback("播放中", in: app)
                assertNoGestureHint(hint, reason: "The fourth opening must not show a hint")
            }
            close.tap()
            XCTAssertTrue(app.navigationBars["剧集详情"].waitForExistence(timeout: 8))
        }
    }

    private func openDeathWandererPlayer(in app: XCUIApplication) {
        searchAndOpenDetail(in: app, search: "死亡游神")
        let resume = app.buttons["detail.playSelected"]
        XCTAssertTrue(resume.wait(for: \.isHittable, toEqual: true, timeout: 20))
        resume.tap()
        XCTAssertTrue(app.buttons["player.episodes"].waitForExistence(timeout: 15))
    }

    private func openFirstEpisode(in app: XCUIApplication, search: String) {
        searchAndOpenDetail(in: app, search: search)
        openFirstEpisodeFromDetail(in: app)
    }

    private func searchAndOpenDetail(in app: XCUIApplication, search: String) {
        let discover = app.tabBars.buttons["发现"]
        XCTAssertTrue(discover.waitForExistence(timeout: 25)); discover.tap()
        let searchButton = app.buttons["搜索短剧"]
        XCTAssertTrue(searchButton.waitForExistence(timeout: 15)); searchButton.tap()
        let input = app.textFields["搜索剧名或关键词"]
        XCTAssertTrue(input.waitForExistence(timeout: 10)); input.tap(); input.typeText(search)
        app.buttons["搜索"].firstMatch.tap()
        let result = app.buttons.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", search, "查看选集")).firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 40), "Missing live catalogue sample \(search)")
        result.tap()
    }

    private func openFirstEpisodeFromDetail(in app: XCUIApplication) {
        openEpisodeFromDetail(1, in: app)
    }

    private func openEpisodeFromDetail(_ episode: Int, in app: XCUIApplication) {
        XCTAssertTrue(app.navigationBars["剧集详情"].waitForExistence(timeout: 10))
        waitForDetailPlaybackOptions(in: app)
        let label = "播放第 \(episode) 集"
        let episodeButtons = app.buttons.matching(NSPredicate(format: "label == %@", label))
        if let play = episodeButtons.allElementsBoundByIndex.first(where: \.isHittable) {
            play.tap()
            assertEpisode(episode, in: app)
            return
        }

        let episodeList = app.scrollViews.containing(.staticText, identifier: "选集").firstMatch
        XCTAssertTrue(episodeList.waitForExistence(timeout: 5))
        let lower = episodeList.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.75))
        let upper = episodeList.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.40))
        let episodeRows = episodeList.buttons.matching(NSPredicate(format: "label == %@", label))
        for _ in 0..<8 {
            lower.press(forDuration: 0.05, thenDragTo: upper, withVelocity: .slow, thenHoldForDuration: 0)
            if let row = episodeRows.allElementsBoundByIndex.first(where: \.isHittable) {
                row.tap()
                assertEpisode(episode, in: app)
                return
            }
        }
        XCTFail("Could not find episode \(episode) in the detail page's episode list")
    }

    private func waitForDetailPlaybackOptions(in app: XCUIApplication) {
        let playButtons = app.buttons.matching(NSPredicate(format: "label MATCHES %@", "播放第 [0-9]+ 集"))
        XCTAssertTrue(playButtons.firstMatch.waitForExistence(timeout: 30))
    }

    private func swipeRight(in element: XCUIElement, from start: CGFloat, to end: CGFloat = 0.75, at y: CGFloat = 0.5) {
        let origin = element.coordinate(withNormalizedOffset: CGVector(dx: start, dy: y))
        let destination = element.coordinate(withNormalizedOffset: CGVector(dx: end, dy: y))
        origin.press(forDuration: start == 0 ? 0 : 0.05, thenDragTo: destination, withVelocity: .fast, thenHoldForDuration: 0)
    }

    private func returnFromThemeSettings(in app: XCUIApplication) {
        for title in ["外观设置", "软件设置"] {
            let back = app.navigationBars[title].buttons.firstMatch
            XCTAssertTrue(back.wait(for: \.isHittable, toEqual: true, timeout: 5))
            back.tap()
        }
    }

    @discardableResult
    private func openPlayerMore(in app: XCUIApplication, line: UInt = #line) -> XCUIElement {
        let more = app.buttons["player.more"]
        XCTAssertTrue(more.wait(for: \.isHittable, toEqual: true, timeout: 5), line: line)
        more.tap()
        let close = app.buttons["player.more.close"]
        XCTAssertTrue(close.wait(for: \.isHittable, toEqual: true, timeout: 5), line: line)
        return close
    }

    private func openPlayerMoreDanmaku(in app: XCUIApplication, line: UInt = #line) {
        let settings = app.buttons["player.more.danmakuSettings"]
        revealMoreOption(settings, in: app.scrollViews["player.more.options"], line: line)
        settings.tap()
        XCTAssertTrue(app.buttons["player.more.danmaku.done"].wait(for: \.isHittable, toEqual: true, timeout: 5), line: line)
    }

    private func revealMoreOption(_ option: XCUIElement, in scroll: XCUIElement, towardTop: Bool = false, line: UInt = #line) {
        if !option.isHittable, scroll.waitForExistence(timeout: 5) {
            for _ in 0..<3 where !option.isHittable {
                if towardTop { scroll.swipeDown() } else { scroll.swipeUp() }
            }
        }
        XCTAssertTrue(option.wait(for: \.isHittable, toEqual: true, timeout: 5), "Expected hittable option \(option)", line: line)
    }

    private func assertPlayerChoice(_ option: XCUIElement, line: UInt = #line) {
        XCTAssertTrue(option.wait(for: \.isSelected, toEqual: true, timeout: 5), "Expected selected option \(option)", line: line)
    }

    private func closePlayerMore(_ close: XCUIElement, in app: XCUIApplication, line: UInt = #line) {
        revealMoreOption(close, in: app.scrollViews["player.more.options"], towardTop: true, line: line)
        close.tap()
        XCTAssertTrue(close.wait(for: \.exists, toEqual: false, timeout: 5), line: line)
    }

    private func assertEpisode(_ episode: Int, in app: XCUIApplication, line: UInt = #line) {
        let title = app.buttons["player.dramaTitle"]
        let expected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label ENDSWITH %@", "，第 \(episode) 集"), object: title)
        XCTAssertEqual(XCTWaiter.wait(for: [expected], timeout: 15), .completed, "Expected episode \(episode)", line: line)
    }

    private func assertPlayback(_ state: String, in app: XCUIApplication, timeout: TimeInterval = 60, line: UInt = #line) {
        let video = app.buttons["视频画面"]
        let expected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", state), object: video)
        XCTAssertEqual(XCTWaiter.wait(for: [expected], timeout: timeout), .completed, "Expected video accessibility value \(state)", line: line)
    }

    private func assertNoGestureHint(_ hint: XCUIElement, reason: String, line: UInt = #line) {
        let unexpectedlyVisible = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in hint.exists }, object: nil)
        unexpectedlyVisible.isInverted = true
        XCTAssertEqual(XCTWaiter.wait(for: [unexpectedlyVisible], timeout: 5), .completed, reason, line: line)
    }

    private func commentCount(in value: String?) -> Int? {
        guard let value, value.hasSuffix(" 条") else { return nil }
        let number = value.dropLast(" 条".count)
        let previewPrefix = "公开预览 "
        return Int(number.hasPrefix(previewPrefix) ? number.dropFirst(previewPrefix.count) : number)
    }

    private func capture(_ name: String) {
        attach(XCUIScreen.main.screenshot(), named: name)
        let tree = XCTAttachment(string: XCUIApplication(bundleIdentifier: "com.ooiua.hongguo.ios").debugDescription)
        tree.name = name + "-accessibility"; tree.lifetime = .keepAlways; add(tree)
    }

    private func attach(_ screenshot: XCUIScreenshot, named name: String) {
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }
}
