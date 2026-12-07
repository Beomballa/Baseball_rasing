import XCTest

final class ManagerSpectatorFlowTests: XCTestCase {
    @MainActor private func launch(_ scenario: String, session: UUID, large: Bool = false) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-app-entry-verification", "-entry-session", session.uuidString,
            "-entry-scenario", "empty", "-entry-manager-scenario", scenario,
            "-bm-music-enabled", "NO", "-bm-sound-enabled", "NO", "-bm-haptics-enabled", "NO", "-bm-umpire-voice-enabled", "NO"]
        if large { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] }
        app.launch(); return app
    }
    @MainActor private func element(_ id: String, _ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }
    @MainActor private func read(_ id: String, _ app: XCUIApplication) -> [String: String] {
        guard let text = element(id, app).value as? String, let data = text.data(using: .utf8),
              let value = try? JSONSerialization.jsonObject(with: data) as? [String: String] else { return [:] }
        return value
    }
    @MainActor private func official(_ app: XCUIApplication) -> [String: String] { read("managerGameIdentity", app) }
    @MainActor private func spectator(_ app: XCUIApplication) -> [String: String] { read("managerSpectatorState", app) }
    private func number(_ key: String, _ values: [String: String]) -> Int { Int(values[key] ?? "") ?? -1 }
    @MainActor private func wait(_ message: String, seconds: Double = 15, _ condition: () -> Bool) {
        let limit = ProcessInfo.processInfo.systemUptime + seconds
        while ProcessInfo.processInfo.systemUptime < limit {
            if condition() { return }
            RunLoop.current.run(until: Date().addingTimeInterval(0.15))
        }
        XCTAssertTrue(condition(), message)
    }
    @MainActor private func reveal(_ target: XCUIElement, _ app: XCUIApplication) {
        XCTAssertTrue(target.waitForExistence(timeout: 10))
        // The edge-to-edge field is a display group, not a control with a tappable inset.
        let displayOnly = target.identifier == "managerSpectatorField"
        let names = ["managerPitchingScroll", "managerGameInformationScroll", "managerGameScroll", "managerWorldScroll"]
        let preferred = names.map { app.scrollViews[$0] }.first {
            $0.exists && $0.frame.intersection(app.frame).height > 44
                && $0.descendants(matching: .any).matching(identifier: target.identifier).firstMatch.exists
        }
        let scroll = preferred ?? app.scrollViews.allElementsBoundByIndex.filter {
            $0.frame.intersection(app.frame).height > 44
                && $0.descendants(matching: .any).matching(identifier: target.identifier).firstMatch.exists
        }.min { $0.frame.intersection(app.frame).height < $1.frame.intersection(app.frame).height }
        guard let scroll else {
            if displayOnly {
                evidence("target=\(target.identifier) frame=\(target.frame)\n" + app.debugDescription, "spectator-display-no-actual-scroll")
                XCTFail("표시 구장의 실제 상위 스크롤을 확인해야 합니다.")
                return
            }
            if !target.isHittable {
                evidence("target=\(target.identifier) frame=\(target.frame)\n" + app.debugDescription, "spectator-no-actual-scroll")
                shot(app, "spectator-no-actual-scroll")
            }
            XCTAssertTrue(target.isHittable); return
        }
        func visible() -> Bool {
            let viewport = scroll.frame.intersection(app.frame)
            let area = displayOnly ? viewport : viewport.insetBy(dx: 3, dy: 3), frame = target.frame
            let exposedHeight = displayOnly ? min(150, area.height) : 44
            let horizontal = !displayOnly || (frame.minX >= area.minX - 0.5 && frame.maxX <= area.maxX + 0.5)
            return horizontal && frame.height > 0 && (displayOnly || target.isHittable) && (frame.height <= area.height
                ? frame.minY >= area.minY - 0.5 && frame.maxY <= area.maxY + 0.5
                : frame.intersection(area).height >= exposedHeight && area.contains(CGPoint(x: frame.midX, y: frame.midY)))
        }
        var trace: [String] = [], unchanged = 0
        for index in 0..<40 {
            if visible() { return }
            let area = scroll.frame.intersection(app.frame).insetBy(dx: 5, dy: 5), before = target.frame
            let distance = max(-220, min(220, area.midY - before.midY))
            let start = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: area.midX, dy: area.midY))
            start.press(forDuration: 0, thenDragTo: start.withOffset(CGVector(dx: 0, dy: distance)), withVelocity: .fast, thenHoldForDuration: 0)
            trace.append("\(index) target=\(before) area=\(area) dy=\(distance) after=\(target.frame)")
            unchanged = abs(target.frame.minY - before.minY) < 0.5 ? unchanged + 1 : 0
            if unchanged >= 3 { break }
        }
        evidence(trace.joined(separator: "\n") + "\n" + app.debugDescription, "spectator-reveal-failure")
        shot(app, "spectator-reveal-failure")
        XCTAssertTrue(visible(), "실제 상위 스크롤에서 목표 접근: " + target.identifier)
    }
    @MainActor private func tap(_ target: XCUIElement, _ app: XCUIApplication, content: Bool = true) {
        XCTAssertTrue(target.waitForExistence(timeout: 10))
        if content { reveal(target, app) }
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true AND hittable == true"), object: target)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 5), .completed)
        target.tap()
    }
    @MainActor @discardableResult private func open(_ app: XCUIApplication, manager: String? = nil) -> String {
        tap(app.buttons["entryManagerMode"], app, content: false)
        let row = manager.map { app.buttons[$0] } ?? app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'managerCareer-'" )).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10)); let id = row.identifier
        tap(row, app); tap(app.buttons["managerContinue"], app)
        XCTAssertTrue(app.staticTexts["managerWorldSummary"].waitForExistence(timeout: 15))
        tap(app.buttons["managerMatchResume"], app)
        wait("실제 저장·표시 상태") { !self.official(app).isEmpty && !self.spectator(app).isEmpty }
        return id
    }
    @MainActor private func bounds(_ target: XCUIElement, _ app: XCUIApplication) {
        reveal(target, app)
        XCTAssertGreaterThanOrEqual(target.frame.width, 43.5); XCTAssertGreaterThanOrEqual(target.frame.height, 43.5)
        XCTAssertGreaterThanOrEqual(target.frame.minX, app.frame.minX - 0.5)
        XCTAssertLessThanOrEqual(target.frame.maxX, app.frame.maxX + 0.5)
        XCTAssertGreaterThanOrEqual(target.frame.minY, app.frame.minY - 0.5)
        XCTAssertLessThanOrEqual(target.frame.maxY, app.frame.maxY + 0.5)
        evidence("\(target.identifier) frame=\(target.frame) app=\(app.frame)", "spectator-touch-bounds")
    }

    /// The dock is outside the scrolling field; disabled controls still retain their visible touch area.
    @MainActor private func dockBounds(_ app: XCUIApplication) {
        let ids = ["managerSpectatorPrevious", "managerSpectatorPlayPause", "managerSpectatorCurrent",
            "managerPitchingOpen", "managerGameInformationOpen", "managerSpectatorSpeed-1",
            "managerSpectatorSpeed-2", "managerSpectatorSpeed-4"]
        var frames: [String: String] = [:]
        for id in ids {
            let button = app.buttons[id]
            XCTAssertTrue(button.waitForExistence(timeout: 10), id)
            let frame = button.frame
            XCTAssertGreaterThanOrEqual(frame.width, 43.5, id)
            XCTAssertGreaterThanOrEqual(frame.height, 43.5, id)
            XCTAssertGreaterThanOrEqual(frame.minX, app.frame.minX - 0.5, id)
            XCTAssertLessThanOrEqual(frame.maxX, app.frame.maxX + 0.5, id)
            XCTAssertGreaterThanOrEqual(frame.minY, app.frame.minY - 0.5, id)
            XCTAssertLessThanOrEqual(frame.maxY, app.frame.maxY + 0.5, id)
            if button.isEnabled { XCTAssertTrue(button.isHittable, id) }
            frames[id] = "\(frame) enabled=\(button.isEnabled)"
        }
        let playbackY = app.buttons["managerSpectatorPlayPause"].frame.midY
        XCTAssertEqual(app.buttons["managerSpectatorPrevious"].frame.midY, playbackY, accuracy: 0.5)
        XCTAssertEqual(app.buttons["managerSpectatorCurrent"].frame.midY, playbackY, accuracy: 0.5)
        attach(["buttons": frames, "appFrame": "\(app.frame)"], "spectator-fixed-dock-bounds")
    }

    @MainActor private func stadiumLayout(_ app: XCUIApplication, portrait: Bool) {
        let before = official(app), viewer = spectator(app)
        XCTAssertEqual(viewer["playing"], "false")
        XCTAssertEqual(viewer["scoreboardExpanded"], "false")
        XCTAssertEqual(viewer["scoreboardManual"], "false")
        let field = element("managerSpectatorField", app)
        let canvas = element("managerSpectatorCanvas", app)
        let board = element("managerSpectatorStadiumScoreboard", app)
        XCTAssertTrue(canvas.waitForExistence(timeout: 10))
        XCTAssertTrue(board.waitForExistence(timeout: 10))
        XCTAssertTrue(field.descendants(matching: .any).matching(identifier: board.identifier).firstMatch.exists)
        if portrait {
            XCTAssertGreaterThan(canvas.frame.height, canvas.frame.width)
            XCTAssertEqual(canvas.frame.height / max(1, canvas.frame.width), 1.5, accuracy: 0.03)
        }
        XCTAssertGreaterThan(canvas.frame.height, 150)
        XCTAssertFalse(element("managerGameBase-1", app).exists)
        XCTAssertTrue(element("managerSpectatorCompactScore", app).exists)
        let balls = element("managerSpectatorBalls", app), strikes = element("managerSpectatorStrikes", app)
        XCTAssertTrue(balls.exists); XCTAssertTrue(strikes.exists)
        let ballsValue = balls.value as? String ?? "", strikesValue = strikes.value as? String ?? ""
        XCTAssertTrue(["0", "1", "2", "3", "—"].contains(ballsValue))
        XCTAssertTrue(["0", "1", "2", "—"].contains(strikesValue))
        let context = element("managerSpectatorCountContext", app)
        XCTAssertTrue(context.exists); XCTAssertFalse(context.label.isEmpty)

        let compactFrame = board.frame, canvasFrame = canvas.frame
        reveal(board, app)
        shot(app, "manager-spectator-compact-stadium-scoreboard")
        let toggle = app.buttons["managerSpectatorScoreboardToggle"]
        bounds(toggle, app)
        tap(toggle, app)
        wait("직접 전광판 확대") {
            self.spectator(app)["scoreboardManual"] == "true" && board.frame.width > compactFrame.width
        }
        let manualViewer = spectator(app), expandedFrame = board.frame
        XCTAssertEqual(manualViewer["scoreboardExpanded"], "true")
        XCTAssertGreaterThan(expandedFrame.width, compactFrame.width)
        XCTAssertGreaterThan(expandedFrame.height, compactFrame.height)
        XCTAssertEqual(canvas.frame, canvasFrame, "전광판 확대 중 구장과 선수의 좌표계 유지")
        XCTAssertEqual(manualViewer.filter { !$0.key.hasPrefix("scoreboard") },
            viewer.filter { !$0.key.hasPrefix("scoreboard") })
        let scroll = app.scrollViews["managerGameInningsScroll"]
        XCTAssertTrue(scroll.exists)
        let fixedIDs = ["managerStadiumClub-away", "managerStadiumClub-home", "managerGameScore"]
        let fixedFrames = fixedIDs.map { element($0, app).frame }
        for id in fixedIDs { XCTAssertTrue(element(id, app).exists, id) }
        let score = element("managerGameScore", app)
        XCTAssertEqual(score.label, "원정 \(viewer["displayedAwayScore"] ?? ""), 홈 \(viewer["displayedHomeScore"] ?? "")")
        let scoreLabel = score.label

        func visible(_ inning: XCUIElement) -> Bool {
            let area = scroll.frame.intersection(app.frame), frame = inning.frame
            let required = min(frame.width, max(8, area.width - 2))
            return inning.exists && frame.intersection(area).width >= required - 0.5
                && frame.intersection(area).height > 0
        }
        let ninth = element("managerGameInning-9", app), first = element("managerGameInning-1", app)
        XCTAssertTrue(ninth.exists); XCTAssertTrue(first.exists)
        for _ in 0..<9 {
            if visible(ninth) { break }
            scroll.swipeLeft()
        }
        XCTAssertTrue(visible(ninth), "전광판의 9회 열까지 좌우 스크롤")
        let ninthFrame = ninth.frame
        for _ in 0..<9 {
            if visible(first) { break }
            scroll.swipeRight()
        }
        XCTAssertTrue(visible(first), "전광판의 1회 열로 복귀")
        for (id, frame) in zip(fixedIDs, fixedFrames) {
            let current = element(id, app).frame
            XCTAssertEqual(current.minX, frame.minX, accuracy: 0.5, id)
            XCTAssertEqual(current.maxX, frame.maxX, accuracy: 0.5, id)
            XCTAssertEqual(current.minY, frame.minY, accuracy: 0.5, id)
            XCTAssertEqual(current.maxY, frame.maxY, accuracy: 0.5, id)
        }
        XCTAssertEqual(score.label, scoreLabel)
        XCTAssertEqual(official(app), before)
        XCTAssertEqual(spectator(app), manualViewer)
        attach(["official": before, "viewer": viewer, "manualViewer": manualViewer,
            "compactFrame": "\(compactFrame)", "canvasFrame": "\(canvas.frame)",
            "boardFrame": "\(board.frame)", "inningsScrollFrame": "\(scroll.frame)",
            "ninthFrame": "\(ninthFrame)", "firstFrame": "\(first.frame)",
            "fixedFrames": Dictionary(uniqueKeysWithValues: zip(fixedIDs, fixedFrames.map { "\($0)" })),
            "scoreLabel": scoreLabel, "balls": ballsValue, "strikes": strikesValue,
            "countContext": context.label], "spectator-stadium-layout-and-read-only-scroll")
        shot(app, "manager-spectator-manually-expanded-scoreboard")
        tap(app.buttons["managerSpectatorScoreboardToggle"], app)
        wait("직접 확대 닫기 뒤 작은 전광판 복귀") {
            self.spectator(app)["scoreboardExpanded"] == "false" && board.frame == compactFrame
        }
        XCTAssertEqual(board.frame, compactFrame)
        XCTAssertEqual(canvas.frame, canvasFrame)
        XCTAssertEqual(official(app), before)
        XCTAssertEqual(spectator(app), viewer)
    }

    @MainActor private func automaticScoreboardReplay(_ app: XCUIApplication, session: UUID) {
        let before = official(app)
        var ready = spectator(app)
        for _ in 0..<32 {
            if let start = Double(ready["scoreboardAlertStart"] ?? ""),
               let end = Double(ready["scoreboardAlertEnd"] ?? ""), end - start >= 2.5,
               ready["finished"] == "false", ready["sceneAvailable"] == "true" { break }
            guard app.buttons["managerSpectatorPrevious"].isEnabled else { break }
            tap(app.buttons["managerSpectatorPrevious"], app)
            ready = spectator(app)
        }
        guard let start = Double(ready["scoreboardAlertStart"] ?? ""),
              let end = Double(ready["scoreboardAlertEnd"] ?? ""), end - start >= 2.5 else {
            attach(["session": session.uuidString, "official": before, "viewer": ready], "scoreboard-no-home-approach-in-saved-events")
            XCTFail("실제 저장한 주자 동선의 홈 접근 장면이 필요합니다.")
            return
        }
        XCTAssertEqual(ready["playing"], "false")
        XCTAssertEqual(ready["replaying"], "true")
        XCTAssertEqual(ready["scoreboardManual"], "false")
        XCTAssertEqual(ready["scoreboardAutomatic"], "false")
        XCTAssertEqual(ready["scoreboardExpanded"], "false")
        XCTAssertLessThan(Double(ready["elapsed"] ?? "") ?? .infinity, start)
        let board = element("managerSpectatorStadiumScoreboard", app)
        let canvas = element("managerSpectatorCanvas", app)
        reveal(board, app)
        let compactFrame = board.frame, canvasFrame = canvas.frame
        tap(app.buttons["managerSpectatorSpeed-1"], app)
        tap(app.buttons["managerSpectatorPlayPause"], app)
        var enlarged: [String: String] = [:]
        wait("표시 주자가 홈으로 접근할 때 전광판 자동 확대", seconds: 45) {
            let value = self.spectator(app)
            if value["scoreboardAutomatic"] == "true" {
                enlarged = value
                return true
            }
            return false
        }
        XCTAssertEqual(enlarged["scoreboardExpanded"], "true")
        XCTAssertEqual(enlarged["scoreboardManual"], "false")
        XCTAssertEqual(enlarged["displayedEvent"], ready["displayedEvent"])
        XCTAssertGreaterThanOrEqual(Double(enlarged["elapsed"] ?? "") ?? -1, start)
        XCTAssertLessThan(Double(enlarged["elapsed"] ?? "") ?? .infinity, end)
        let enlargedFrame = board.frame
        XCTAssertGreaterThan(enlargedFrame.width, compactFrame.width)
        XCTAssertGreaterThan(enlargedFrame.height, compactFrame.height)
        XCTAssertEqual(canvas.frame, canvasFrame)
        shot(app, "manager-spectator-home-approach-expanded-scoreboard")
        wait("마지막 홈 승부 뒤 자동 축소", seconds: 45) {
            let value = self.spectator(app)
            return value["scoreboardExpanded"] == "false" && value["finished"] == "true"
                && value["playing"] == "false" && board.frame == compactFrame
        }
        let collapsed = spectator(app)
        XCTAssertEqual(collapsed["playing"], "false")
        XCTAssertEqual(collapsed["scoreboardAutomatic"], "false")
        XCTAssertEqual(collapsed["scoreboardManual"], "false")
        XCTAssertGreaterThanOrEqual(Double(collapsed["elapsed"] ?? "") ?? -1, end)
        XCTAssertEqual(board.frame, compactFrame)
        XCTAssertEqual(canvas.frame, canvasFrame)
        XCTAssertEqual(official(app), before, "저장된 장면의 전광판 재생은 경기 명령을 실행하지 않습니다.")
        shot(app, "manager-spectator-after-home-approach-compact-scoreboard")
        attach(["session": session.uuidString, "official": before, "ready": ready,
            "enlarged": enlarged, "collapsed": collapsed, "compactFrame": "\(compactFrame)",
            "expandedFrame": "\(enlargedFrame)", "canvasFrame": "\(canvasFrame)"], "scoreboard-home-approach-timing-and-read-only")
    }
    @MainActor private func shot(_ app: XCUIApplication, _ name: String) {
        let item = XCTAttachment(screenshot: app.screenshot()); item.name = name; item.lifetime = .keepAlways; add(item)
    }
    private func evidence(_ text: String, _ name: String) {
        let item = XCTAttachment(string: text); item.name = name; item.lifetime = .keepAlways; add(item)
    }
    private func attach(_ value: [String: Any], _ name: String) {
        guard let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]),
              let text = String(data: data, encoding: .utf8) else { XCTFail("JSON 증거 직렬화"); return }
        evidence(text, name)
    }

    @MainActor func testScoreboardMaskCompactManualAndHomeApproachTransition() {
        let session = UUID(), app = launch("inplay", session: session); defer { app.terminate() }
        _ = open(app)
        tap(app.buttons["managerSpectatorPrevious"], app)
        for _ in 0..<12 {
            if spectator(app)["sceneKind"] == "field" { break }
            if !app.buttons["managerSpectatorPrevious"].isEnabled { break }
            tap(app.buttons["managerSpectatorPrevious"], app)
        }
        stadiumLayout(app, portrait: true)
        automaticScoreboardReplay(app, session: session)
    }

    @MainActor func testLargestScoreboardMaskCompactManualAndClose() {
        let session = UUID(), app = launch("inplay-ending", session: session, large: true); defer { app.terminate() }
        _ = open(app)
        stadiumLayout(app, portrait: true)
    }

    @MainActor func testActualFieldReplayControlsReadOnlyAndAutomaticHalfStopsForBullpen() {
        let session = UUID(), app = launch("inplay", session: session); defer { app.terminate() }
        let manager = open(app), initial = official(app), loaded = spectator(app)
        XCTAssertEqual(loaded["playing"], "false"); XCTAssertGreaterThan(number("savedSceneCount", loaded), 1)
        XCTAssertTrue(element("managerSpectatorField", app).exists)
        tap(app.buttons["managerSpectatorPrevious"], app)
        for _ in 0..<12 {
            if spectator(app)["sceneKind"] == "field" { break }
            if !app.buttons["managerSpectatorPrevious"].isEnabled { break }
            tap(app.buttons["managerSpectatorPrevious"], app)
        }
        XCTAssertEqual(spectator(app)["sceneKind"], "field")
        stadiumLayout(app, portrait: true)
        automaticScoreboardReplay(app, session: session)
        // Return to a fresh paused saved scene for the existing playback/skip checks.
        if !app.buttons["managerSpectatorPrevious"].isEnabled {
            tap(app.buttons["managerSpectatorCurrent"], app)
        }
        tap(app.buttons["managerSpectatorPrevious"], app)
        dockBounds(app)
        reveal(element("managerSpectatorField", app), app); shot(app, "manager-spectator-actual-saved-field")
        for value in [2, 4, 1] {
            tap(app.buttons["managerSpectatorSpeed-\(value)"], app)
            XCTAssertEqual(spectator(app)["speed"], String(value))
        }
        tap(app.buttons["managerSpectatorPlayPause"], app)
        wait("저장 장면 재생 중") { self.spectator(app)["playing"] == "true" }
        tap(app.buttons["managerSpectatorPlayPause"], app)
        XCTAssertEqual(spectator(app)["playing"], "false")
        let pausedScene = spectator(app)
        reveal(element("managerSpectatorField", app), app)
        shot(app, "manager-spectator-real-field-paused-midplay")
        attach(["session": session.uuidString, "viewer": pausedScene, "official": official(app)], "spectator-paused-actual-event")
        let resetForSkip = spectator(app)["finished"] == "true"
        if resetForSkip {
            if app.buttons["managerSpectatorCurrent"].isEnabled { tap(app.buttons["managerSpectatorCurrent"], app) }
            tap(app.buttons["managerSpectatorPrevious"], app)
        }
        let readyToSkip = spectator(app)
        XCTAssertEqual(readyToSkip["playing"], "false")
        XCTAssertEqual(readyToSkip["replaying"], "true")
        XCTAssertEqual(readyToSkip["finished"], "false")
        XCTAssertEqual(readyToSkip["sceneAvailable"], "true")
        if resetForSkip { XCTAssertEqual(Double(readyToSkip["elapsed"] ?? "") ?? -1, 0, accuracy: 0.001) }
        XCTAssertEqual(official(app), initial)
        attach(["session": session.uuidString, "resetForSkip": resetForSkip,
            "pausedScene": pausedScene, "readyToSkip": readyToSkip, "official": official(app)], "spectator-ready-to-skip-saved-scene")
        tap(app.buttons["managerSpectatorSkip"], app)
        XCTAssertEqual(spectator(app)["finished"], "true")
        XCTAssertEqual(official(app), initial)
        tap(app.buttons["managerGameInformationOpen"], app)
        XCTAssertTrue(app.scrollViews["managerGameInformationScroll"].waitForExistence(timeout: 10))
        bounds(app.buttons["managerGameInformationClose"], app)
        shot(app, "manager-spectator-read-only-information")
        tap(app.buttons["managerGameInformationClose"], app, content: false)
        wait("정보 닫힘") { !app.scrollViews["managerGameInformationScroll"].exists }
        XCTAssertEqual(official(app), initial)
        tap(app.buttons["managerSpectatorCurrent"], app)
        XCTAssertEqual(spectator(app)["replaying"], "false")
        tap(app.buttons["managerPitchingOpen"], app)
        XCTAssertTrue(app.scrollViews["managerPitchingScroll"].waitForExistence(timeout: 10))
        let bullpen = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'managerPitchingOption-'"))
        XCTAssertEqual(bullpen.count, 7)
        shot(app, "manager-spectator-bullpen-before-defense")
        tap(app.buttons["managerPitchingCancel"], app, content: false)
        wait("불펜 닫힘") { !app.scrollViews["managerPitchingScroll"].exists }
        let before = official(app)
        tap(app.buttons["managerSpectatorSpeed-4"], app)
        tap(app.buttons["managerSpectatorPlayPause"], app)
        wait("실제 반이닝 자동 관전 후 공수교대 정지", seconds: 100) {
            self.spectator(app)["playing"] == "false" && self.number("half", self.official(app)) > self.number("half", before)
        }
        let advanced = official(app)
        XCTAssertGreaterThan(number("events", advanced), number("events", before))
        XCTAssertEqual(advanced["gameDate"], before["gameDate"])
        XCTAssertEqual(advanced["controlledStarterID"], before["controlledStarterID"])
        XCTAssertEqual(advanced["controlledRotation"], before["controlledRotation"])
        reveal(element("managerSpectatorField", app), app); shot(app, "manager-spectator-side-change-paused")
        attach(["session": session.uuidString, "manager": manager, "initial": initial,
            "loaded": loaded, "beforeHalf": before, "advanced": advanced, "viewer": spectator(app)], "spectator-replay-and-half-identities")
    }

    @MainActor func testFailedPASameIntentRetryBackgroundAndReopenDoNotAdvanceAgain() {
        let session = UUID(), app = launch("inplay-failure", session: session); defer { app.terminate() }
        let manager = open(app)
        tap(app.buttons["managerSpectatorCurrent"], app)
        let before = official(app)
        tap(app.buttons["managerSpectatorPlayPause"], app)
        XCTAssertTrue(app.staticTexts["managerGameError"].waitForExistence(timeout: 15))
        let failedID = app.staticTexts["managerGameError"].value as? String ?? ""
        XCTAssertNotNil(UUID(uuidString: failedID)); XCTAssertEqual(official(app), before)
        XCTAssertEqual(spectator(app)["pendingCommandID"], failedID)
        shot(app, "manager-spectator-save-failure-retained")
        tap(app.buttons["managerSpectatorPlayPause"], app)
        var retried: [String: String] = [:]
        wait("동일 타석 요청의 영수증", seconds: 20) {
            let saved = self.official(app)
            if saved["lastCommandID"] == failedID { retried = saved; return true }
            return false
        }
        XCTAssertEqual(number("revision", retried), number("revision", before) + 1)
        XCTAssertEqual(number("events", retried), number("events", before) + 1)
        XCUIDevice.shared.press(.home)
        app.activate()
        wait("복귀 뒤 자동 진행 중지") { self.spectator(app)["playing"] == "false" }
        let background = official(app)
        tap(app.buttons["managerGameInformationOpen"], app)
        tap(app.buttons["managerGameInformationClose"], app, content: false)
        wait("정보 닫힘") { !app.scrollViews["managerGameInformationScroll"].exists }
        XCTAssertEqual(official(app), background)
        app.terminate(); app.launch(); XCTAssertEqual(open(app, manager: manager), manager)
        XCTAssertEqual(official(app), background); XCTAssertEqual(spectator(app)["playing"], "false")
        reveal(element("managerSpectatorField", app), app); shot(app, "manager-spectator-reopened-same-play")
        attach(["session": session.uuidString, "manager": manager, "failedCommandID": failedID,
            "before": before, "retried": retried, "background": background,
            "reopened": official(app), "viewer": spectator(app)], "spectator-retry-background-reopen")
    }

    @MainActor func testLargestFinalSceneResultInningsPitchingAndInformationBounds() {
        let session = UUID(), app = launch("inplay-ending", session: session, large: true); defer { app.terminate() }
        let manager = open(app)
        tap(app.buttons["managerSpectatorCurrent"], app)
        let before = official(app); XCTAssertEqual(before["complete"], "false")
        bounds(app.buttons["managerGameReturn"], app)
        XCTAssertGreaterThan(app.scrollViews["managerGameScroll"].frame.height, 44)
        stadiumLayout(app, portrait: false)
        dockBounds(app)
        bounds(app.buttons["managerSpectatorPlayPause"], app)
        bounds(app.buttons["managerGameInformationOpen"], app)
        shot(app, "manager-spectator-largest-before-final-play")
        tap(app.buttons["managerSpectatorPlayPause"], app)
        wait("실제 마지막 타석과 당일 5경기 저장", seconds: 20) { self.official(app)["complete"] == "true" }
        let saved = official(app), atSave = spectator(app)
        XCTAssertEqual(number("events", saved), number("events", before) + 1)
        XCTAssertEqual(number("resultCount", saved), 5); XCTAssertEqual(number("matchCount", saved), 5)
        if atSave["finished"] == "false" { XCTAssertEqual(atSave["displayedComplete"], "false") }
        // Skip has its own read-only test. Here let the final saved scene finish naturally;
        // scrolling toward a skip button must not race its legitimate disabled-at-end state.
        wait("마지막 장면 자연 완료 이후 경기 종료 표시", seconds: 60) { self.spectator(app)["displayedComplete"] == "true" }
        wait("공식 종료 뒤 자동 진행 중지") { self.spectator(app)["playing"] == "false" }
        tap(app.buttons["managerGameInformationOpen"], app)
        XCTAssertTrue(app.scrollViews["managerGameInformationScroll"].waitForExistence(timeout: 10))
        bounds(app.buttons["managerGameInformationClose"], app)
        XCTAssertTrue(element("managerGameInfoInning-9", app).exists)
        reveal(element("managerGameInfoInning-9", app), app); shot(app, "manager-spectator-largest-inning-result")
        reveal(element("managerPitchingHeading", app), app); shot(app, "manager-spectator-largest-pitching-information")
        let pitchers = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'managerGamePitcher-'"))
        XCTAssertGreaterThan(pitchers.count, 1)
        reveal(pitchers.firstMatch, app); shot(app, "manager-spectator-largest-actual-pitcher-records")
        tap(app.buttons["managerGameReload"], app)
        tap(app.buttons["managerGameInformationClose"], app, content: false)
        wait("정보 닫힘") { !app.scrollViews["managerGameInformationScroll"].exists }
        XCTAssertEqual(official(app), saved); XCTAssertEqual(spectator(app)["playing"], "false")
        attach(["session": session.uuidString, "manager": manager, "before": before,
            "saved": saved, "atSave": atSave, "reopened": official(app)], "spectator-largest-result-and-bounds")
    }
}
