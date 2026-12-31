import XCTest

final class ManagerSpectatorFlowTests: XCTestCase {
    @MainActor private func launch(_ scenario: String, session: UUID, large: Bool = false,
                                   profile: Bool = false, audio: Bool = false, phaseProfile: Bool = false,
                                   foulReduced: Bool? = nil) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-app-entry-verification", "-entry-session", session.uuidString,
            "-entry-scenario", "empty", "-entry-manager-scenario", scenario,
            "-bm-music-enabled", audio ? "YES" : "NO", "-bm-sound-enabled", audio ? "YES" : "NO",
            "-bm-haptics-enabled", "NO", "-bm-umpire-voice-enabled", audio ? "YES" : "NO"]
        if let foulReduced { app.launchArguments.append(foulReduced ? "-qa-foul-reduced" : "-qa-foul-full") }
        if profile { app.launchArguments += ["-manager-playback-profile"] }
        if phaseProfile { app.launchArguments += ["-manager-hitch-phase-profile"] }
        if audio {
            app.launchArguments += ["-manager-audio-output-profile", "-bm-sound-volume", "0.35", "-bm-music-volume", "0"]
        }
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
        let fieldDisplay = target.identifier == "managerSpectatorField"
        // The board is a read-only group; its separate toggle retains 44pt/hit checks.
        let displayOnly = fieldDisplay || target.identifier == "managerSpectatorStadiumScoreboard"
            || target.identifier == "managerSpectatorPitchReceipt" || target.identifier == "managerBatterSpriteBounds"
        let names = ["managerBatterChangeScroll", "managerTacticsScroll", "managerPitchingScroll", "managerGameInformationScroll", "managerGameScroll", "managerWorldScroll"]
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
            let area = fieldDisplay ? viewport : viewport.insetBy(dx: 3, dy: 3), frame = target.frame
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
            let batterDisplay = target.identifier == "managerBatterSpriteBounds" || target.identifier.hasPrefix("managerBatterChangeOption-")
                || target.identifier == "managerFieldDragMarker"
            let precise = batterDisplay || scroll.identifier == "managerTacticsScroll"
            let maximum: CGFloat = precise ? 90 : 220
            let distance = max(-maximum, min(maximum, area.midY - before.midY))
            let start = app.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: precise ? scroll.frame.minX + 8 : area.midX, dy: area.midY))
            start.press(forDuration: 0, thenDragTo: start.withOffset(CGVector(dx: 0, dy: distance)),
                        withVelocity: precise ? .slow : .fast, thenHoldForDuration: 0)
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
    @MainActor @discardableResult private func open(_ app: XCUIApplication, manager: String? = nil, completed: Bool = false) -> String {
        let mode = app.buttons["entryManagerMode"]
        XCTAssertTrue(mode.waitForExistence(timeout: 10))
        tap(mode.staticTexts["감독 모드"], app, content: false)
        let row = manager.map { app.buttons[$0] } ?? app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'managerCareer-'" )).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10)); let id = row.identifier
        tap(row, app); tap(app.buttons["managerContinue"], app)
        XCTAssertTrue(app.staticTexts["managerWorldSummary"].waitForExistence(timeout: 15))
        tap(app.buttons[completed ? "managerMatchResult" : "managerMatchResume"], app)
        wait("실제 저장·표시 상태") { !self.official(app).isEmpty && !self.spectator(app).isEmpty }
        return id
    }
    @MainActor private func seekLatest(_ app: XCUIApplication) {
        let before = official(app)
        if spectator(app)["replaying"] != "true" {
            tap(app.buttons["managerSpectatorPrevious"], app, content: false)
        }
        XCTAssertEqual(spectator(app)["replaying"], "true")
        let latest = app.buttons["managerSpectatorNextHalf"]
        XCTAssertTrue(latest.label.contains("최신으로"))
        tap(latest, app, content: false)
        wait("명시적 이전 플레이에서 최신 표시로 복귀") {
            let value = self.spectator(app)
            return value["replaying"] == "false" && value["finished"] == "true"
        }
        XCTAssertEqual(official(app), before, "다시보기의 최신 표시는 반이닝 명령을 저장하지 않습니다.")
    }
    @MainActor @discardableResult private func completedCurrent(_ app: XCUIApplication, saved: [String: String]) -> [String: String] {
        wait("완료한 경기의 현재 결과 유지") {
            let value = self.spectator(app)
            return value["displayedComplete"] == "true" && value["finished"] == "true"
                && value["playing"] == "false" && value["replaying"] == "false"
        }
        let value = spectator(app)
        for (displayed, official) in [("displayedHalf", "half"), ("displayedOuts", "outs"),
            ("displayedHomeScore", "homeScore"), ("displayedAwayScore", "awayScore")] {
            XCTAssertEqual(value[displayed], saved[official], displayed)
        }
        XCTAssertEqual(official(app), saved)
        XCTAssertEqual(app.staticTexts["managerSpectatorCountContext"].label, "경기 종료")
        let play = app.buttons["managerSpectatorPlayPause"]
        XCTAssertTrue(play.label.contains("경기 종료")); XCTAssertFalse(play.isEnabled)
        return value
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
        let ids = ["managerSpectatorPrevious", "managerSpectatorPlayPause", "managerSpectatorNextHalf",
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
        XCTAssertEqual(app.buttons["managerSpectatorNextHalf"].frame.midY, playbackY, accuracy: 0.5)
        attach(["buttons": frames, "appFrame": "\(app.frame)"], "spectator-fixed-dock-bounds")
    }

    @MainActor private func stadiumLayout(_ app: XCUIApplication, portrait: Bool) {
        // The display-only preparation callback may finish after selecting a saved event.
        // Capture the comparison baseline only after that event's pitch art is ready.
        wait("선택한 투구 원화 준비 완료") {
            let value = self.spectator(app)
            guard value["pitchPhase"] == "ready", (Double(value["pitchSequenceOffset"] ?? "") ?? 0) > 0 else { return true }
            return value["pitchPreparedEvent"] == value["displayedEvent"]
        }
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
        XCTAssertEqual(app.buttons.matching(identifier: "managerSpectatorScoreboardToggle").count, 1,
                       "초구 준비 구장에는 전광판 조작을 한 번만 노출합니다.")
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
               ready["finished"] == "false", ready["sceneAvailable"] == "true", ready["sceneKind"] == "homeRun" { break }
            guard app.buttons["managerSpectatorPrevious"].isEnabled else { break }
            tap(app.buttons["managerSpectatorPrevious"], app)
            ready = spectator(app)
        }
        guard let start = Double(ready["scoreboardAlertStart"] ?? ""),
              let end = Double(ready["scoreboardAlertEnd"] ?? ""), end - start >= 2.5,
              ready["sceneKind"] == "homeRun" else {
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
        XCTAssertEqual(ready["homeRunPhase"], "flight")
        XCTAssertEqual(ready["homeRunEventVisible"], "false")
        XCTAssertFalse(element("managerHomeRunEvent", app).exists, "타구 비행 중에 홈런 결과를 미리 표시하지 않습니다.")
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
        XCTAssertEqual(enlarged["homeRunEventVisible"], "true")
        XCTAssertTrue(["fence", "rounding", "confirmed"].contains(enlarged["homeRunPhase"] ?? ""))
        XCTAssertGreaterThanOrEqual(Double(enlarged["elapsed"] ?? "") ?? -1,
                                    Double(enlarged["homeRunFlightAt"] ?? "") ?? .infinity)
        XCTAssertGreaterThanOrEqual(Double(enlarged["elapsed"] ?? "") ?? -1, start)
        XCTAssertLessThan(Double(enlarged["elapsed"] ?? "") ?? .infinity, end)
        let enlargedFrame = board.frame
        XCTAssertGreaterThan(enlargedFrame.width, compactFrame.width)
        XCTAssertGreaterThan(enlargedFrame.height, compactFrame.height)
        XCTAssertEqual(canvas.frame, canvasFrame)
        shot(app, "manager-spectator-home-approach-expanded-scoreboard")
        let homeRun = element("managerHomeRunEvent", app)
        XCTAssertTrue(homeRun.exists)
        XCTAssertTrue(homeRun.label.contains("HOME RUN"))
        XCTAssertFalse(homeRun.label.contains("비거리"))
        let homeRunValues = read("managerHomeRunEvent", app)
        XCTAssertEqual(homeRunValues["event"], ready["displayedEvent"])
        XCTAssertEqual(homeRunValues["fixtureID"], before["fixtureID"])
        XCTAssertNotNil(UUID(uuidString: homeRunValues["batterID"] ?? ""))
        XCTAssertNil(homeRunValues["distance"])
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
            "enlarged": enlarged, "homeRunEvent": homeRunValues, "collapsed": collapsed, "compactFrame": "\(compactFrame)",
            "expandedFrame": "\(enlargedFrame)", "canvasFrame": "\(canvasFrame)"], "scoreboard-home-approach-timing-and-read-only")
    }
    private func orderedPitches(_ value: [String: String]) -> [String] {
        (value["orderedPitches"] ?? "").split(separator: ",").map(String.init)
    }

    private func cueEntries(_ value: [String: String]) -> [[String: String]] {
        guard let raw = value["cueLog"], let data = raw.data(using: .utf8),
              let entries = try? JSONSerialization.jsonObject(with: data) as? [[String: String]] else {
            XCTFail("실제 투구 cue 원문 없음"); return []
        }
        return entries
    }

    private func assertPitchFrame(_ value: [String: String], pitches: [String]) {
        let index = number("pitchIndex", value), phase = value["pitchPhase"] ?? ""
        guard pitches.indices.contains(index) else { XCTFail("실제 투구 순서 범위 없음"); return }
        XCTAssertEqual(number("pitchNumber", value), index + 1)
        let terminal = index == pitches.count - 1 && ["call", "field", "finished"].contains(phase)
        let through = terminal ? 0 : index + (phase == "call" ? 1 : 0)
        var balls = 0, strikes = 0
        for pitch in pitches.prefix(through) {
            switch pitch {
            case "ball": balls += 1
            case "calledStrike", "swingingStrike": strikes += 1
            case "foul": strikes = min(2, strikes + 1)
            case "inPlay": break
            default: XCTFail("저장된 투구 종류 확인: " + pitch)
            }
        }
        XCTAssertEqual(number("pitchBalls", value), min(3, balls))
        XCTAssertEqual(number("pitchStrikes", value), min(2, strikes))
        if phase == "ready" { XCTAssertEqual(value["pitchCaption"], "\(index + 1)구 준비") }
        if phase == "flight" { XCTAssertEqual(value["pitchCaption"], "\(index + 1)구 투구") }
        if phase == "call" && !terminal {
            let captions = ["ball": "볼", "calledStrike": "루킹 스트라이크", "swingingStrike": "헛스윙", "foul": "파울", "inPlay": "인플레이"]
            XCTAssertEqual(value["pitchCaption"], captions[pitches[index]])
        }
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
        // Use a known long play. A second tap after a short replay ends starts it again.
        seekLatest(app)
        // Starting from the completed latest position, the first tap replays the last event.
        tap(app.buttons["managerSpectatorPrevious"], app, content: false)
        XCTAssertEqual(spectator(app)["displayedEvent"], "26")
        let testScene = selectFivePitchReplay(app)
        XCTAssertEqual(testScene["sceneKind"], "field")
        dockBounds(app)
        reveal(element("managerSpectatorField", app), app); shot(app, "manager-spectator-actual-saved-field")
        for value in [2, 4, 1] {
            tap(app.buttons["managerSpectatorSpeed-\(value)"], app)
            XCTAssertEqual(spectator(app)["speed"], String(value))
        }
        let play = app.buttons["managerSpectatorPlayPause"]
        tap(play, app, content: false)
        wait("저장 장면의 시계가 실제로 진행") {
            let state = self.spectator(app)
            return state["playing"] == "true" && (Double(state["elapsed"] ?? "") ?? 0) > 0.1
        }
        XCTAssertEqual(play.label, "일시정지")
        play.tap()
        let immediate = spectator(app)
        wait("일시정지 입력 처리", seconds: 2) {
            let state = self.spectator(app)
            return state["playing"] == "false" && self.number("playbackTapCount", state) == self.number("playbackTapCount", testScene) + 2
        }
        let pausedScene = spectator(app)
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        let held = spectator(app)
        attach(["scene": testScene, "immediate": immediate, "paused": pausedScene, "held": held], "manager-pause-clock")
        XCTAssertEqual(pausedScene["finished"], "false")
        XCTAssertEqual(pausedScene["displayedEvent"], testScene["displayedEvent"])
        for key in ["playing", "elapsed", "pitchIndex", "cueLog", "displayedEvent"] {
            XCTAssertEqual(held[key], pausedScene[key], key)
        }
        reveal(element("managerSpectatorField", app), app)
        shot(app, "manager-spectator-real-field-paused-midplay")
        attach(["session": session.uuidString, "viewer": pausedScene, "official": official(app)], "spectator-paused-actual-event")
        let resetForSkip = spectator(app)["finished"] == "true"
        if resetForSkip {
            seekLatest(app)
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
        seekLatest(app)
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
        seekLatest(app)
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
        seekLatest(app)
        let before = official(app); XCTAssertEqual(before["complete"], "false")
        bounds(app.buttons["managerGameReturn"], app)
        XCTAssertGreaterThan(app.scrollViews["managerGameScroll"].frame.height, 44)
        stadiumLayout(app, portrait: false)
        dockBounds(app)
        let nextHalf = app.buttons["managerSpectatorNextHalf"]
        XCTAssertEqual(nextHalf.label, "이번 공격 넘기기")
        bounds(nextHalf, app)
        // SwiftUI exposes this control as one accessibility button; inspect glyphs in the full dock PNG.
        evidence("nextHalf=\(nextHalf.frame) label=\(nextHalf.label)\n" + app.debugDescription,
                 "largest-next-half-full-button-and-accessibility-label")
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
        completedCurrent(app, saved: saved)
        tap(app.buttons["managerGameInformationOpen"], app)
        XCTAssertTrue(app.scrollViews["managerGameInformationScroll"].waitForExistence(timeout: 10))
        wait("경기 정보창에서도 실제 음악 경로 무음") {
            (app.buttons["managerGameInformationClose"].value as? String) == "silence"
        }
        XCTAssertEqual(app.buttons["managerGameInformationClose"].value as? String, "silence")
        bounds(app.buttons["managerGameInformationClose"], app)
        XCTAssertTrue(element("managerGameInfoInning-9", app).exists)
        reveal(element("managerGameInfoInning-9", app), app); shot(app, "manager-spectator-largest-inning-result")
        reveal(element("managerPitchingHeading", app), app); shot(app, "manager-spectator-largest-pitching-information")
        XCTAssertFalse(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'managerGamePitcher-'" )).firstMatch.exists)
        tap(element("managerGamePlayerRecordsToggle", app), app)
        XCTAssertEqual(official(app), saved)
        let pitchers = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'managerGamePitcher-'"))
        XCTAssertGreaterThan(pitchers.count, 1)
        reveal(pitchers.firstMatch, app); shot(app, "manager-spectator-largest-actual-pitcher-records")
        tap(app.buttons["managerGameReload"], app)
        tap(app.buttons["managerGameInformationClose"], app, content: false)
        wait("정보 닫힘") { !app.scrollViews["managerGameInformationScroll"].exists }
        XCTAssertEqual(official(app), saved); XCTAssertEqual(spectator(app)["playing"], "false")
        completedCurrent(app, saved: saved)
        attach(["session": session.uuidString, "manager": manager, "before": before,
            "saved": saved, "atSave": atSave, "reopened": official(app)], "spectator-largest-result-and-bounds")
    }

    @MainActor private func fieldReadiness(_ app: XCUIApplication, name: String) -> [String: Any] {
        let began = ProcessInfo.processInfo.systemUptime
        var result: [String: Any] = [:]
        wait("실제 최종 장면의 이미지·텍스처·scene 준비", seconds: 60) {
            guard let raw = app.descendants(matching: .any)["managerFieldReadiness"].firstMatch.value as? String,
                  let data = raw.data(using: .utf8),
                  let value = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
            result = value
            return value["ready"] as? Bool == true
        }
        result["observedWaitSeconds"] = ProcessInfo.processInfo.systemUptime - began
        XCTAssertGreaterThan(result["imageCount"] as? Int ?? 0, 0)
        XCTAssertGreaterThanOrEqual(result["totalSeconds"] as? Double ?? -1, 0)
        attach(result, name)
        return result
    }

    @MainActor func testFinishedMatchDatesShowExactRangeAndCancelDoesNotWrite() {
        let app = launch("inplay-ending", session: UUID())
        defer { app.terminate() }
        _ = open(app)
        seekLatest(app)
        let before = official(app)
        tap(app.buttons["managerSpectatorSpeed-1"], app)
        tap(app.buttons["managerSpectatorPlayPause"], app)
        wait("공식 경기 종료", seconds: 20) { self.official(app)["complete"] == "true" }
        let saved = official(app)
        let next = app.buttons["managerGameNextAction"]
        XCTAssertTrue(next.waitForExistence(timeout: 45))
        XCTAssertEqual(saved["gameDate"], before["gameDate"])
        let target = next.value as? String ?? ""
        XCTAssertFalse(target.isEmpty); XCTAssertNotEqual(target, saved["gameDate"])
        tap(next, app)
        let range = app.staticTexts["managerGameNextActionDateRange"]
        XCTAssertTrue(range.waitForExistence(timeout: 10))
        XCTAssertEqual(range.label, (saved["gameDate"] ?? "") + " → " + target)
        shot(app, "manager-terminal-correct-confirm-date")
        tap(app.buttons["managerGameNextActionCancel"], app, content: false)
        XCTAssertEqual(official(app), saved)
    }

    @MainActor func testNinthInningLastOutRemainsCompleteAfterRepeatedControlsReloadAndReopen() {
        let session = UUID(), app = launch("inplay-ending", session: session, phaseProfile: true)
        defer { app.terminate() }
        let manager = open(app)
        seekLatest(app)
        let before = official(app)
        XCTAssertEqual(before["complete"], "false")
        XCTAssertTrue([16, 17].contains(number("half", before)), "실제 9회 마지막 아웃 직전 자료")
        XCTAssertEqual(number("outs", before), 2)
        tap(app.buttons["managerSpectatorSpeed-1"], app)
        tap(app.buttons["managerSpectatorPlayPause"], app)
        wait("마지막 아웃과 당일 5경기 결과 저장", seconds: 20) { self.official(app)["complete"] == "true" }
        let saved = official(app), atSave = spectator(app)
        let rawPhases = atSave["lastPAStageProfile"] ?? ""
        let phases = (try? JSONDecoder().decode([String: [Double]].self, from: Data(rawPhases.utf8))) ?? [:]
        XCTAssertEqual(phases["command"]?.count, 1)
        XCTAssertEqual(phases["dayGameCompletion"]?.count, 1)
        XCTAssertEqual(phases["atomicWorldWrite"]?.count, 1)
        XCTAssertEqual(number("events", saved), number("events", before) + 1)
        XCTAssertEqual(number("half", saved), number("half", before) + 1)
        XCTAssertEqual(number("outs", saved), 0)
        XCTAssertEqual(number("revision", saved), number("revision", before) + 1)
        XCTAssertEqual(number("receiptCount", saved), number("receiptCount", before) + 1)
        XCTAssertEqual(number("resultCount", saved), 5); XCTAssertEqual(number("matchCount", saved), 5)
        XCTAssertEqual(saved["completedRevision"], saved["revision"])
        XCTAssertEqual(saved["gameDate"], before["gameDate"])
        XCTAssertNotNil(UUID(uuidString: saved["lastCommandID"] ?? ""))
        if atSave["finished"] == "false" { XCTAssertEqual(atSave["displayedComplete"], "false") }
        wait("최종 아웃 장면 자연 재생 완료", seconds: 60) {
            let value = self.spectator(app)
            return value["finished"] == "true" && value["playing"] == "false"
        }
        let finished = completedCurrent(app, saved: saved)
        let finalScene = fieldReadiness(app, name: "terminal-natural-scene-preparation")
        shot(app, "manager-spectator-terminal-last-out-complete")

        let play = app.buttons["managerSpectatorPlayPause"]
        XCTAssertGreaterThanOrEqual(play.frame.width, 43.5); XCTAssertGreaterThanOrEqual(play.frame.height, 43.5)
        // A user can touch the disabled terminal control; those touches must not implicitly select a replay.
        let terminalTouch = play.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        for _ in 0..<3 { terminalTouch.tap() }
        let repeated = completedCurrent(app, saved: saved)
        tap(app.buttons["managerSpectatorSpeed-2"], app)
        tap(app.buttons["managerSpectatorSpeed-4"], app)
        completedCurrent(app, saved: saved)
        shot(app, "manager-spectator-terminal-repeated-control-no-rewind")

        tap(app.buttons["managerSpectatorPrevious"], app)
        let replay = spectator(app)
        XCTAssertEqual(replay["replaying"], "true"); XCTAssertEqual(replay["finished"], "false")
        XCTAssertFalse(app.buttons["managerGameNextAction"].exists)
        XCTAssertEqual(replay["displayedComplete"], "false"); XCTAssertEqual(replay["displayedOuts"], before["outs"])
        XCTAssertTrue(app.buttons["managerSpectatorPlayPause"].label.contains("이전 플레이"))
        XCTAssertEqual(official(app), saved)
        shot(app, "manager-spectator-terminal-explicit-previous-is-replay")
        seekLatest(app)
        completedCurrent(app, saved: saved)

        tap(app.buttons["managerGameInformationOpen"], app)
        let highlights = app.buttons["managerOpenHighlights"]
        XCTAssertTrue(highlights.waitForExistence(timeout: 10))
        if !highlights.isHittable { app.scrollViews["managerGameInformationScroll"].swipeUp() }
        highlights.tap()
        let all = app.buttons["highlightPlayAll"]
        XCTAssertTrue(all.waitForExistence(timeout: 10))
        let result = app.staticTexts["highlightFinalScore"].label
        shot(app, "manager-end-highlights")
        let credit = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "highlightContribution-")).firstMatch
        XCTAssertTrue(credit.waitForExistence(timeout: 5))
        let id = String(credit.identifier.dropFirst("highlightContribution-".count))
        credit.tap()
        let back = app.buttons["closeMatchHighlightReplay"]
        XCTAssertTrue(back.waitForExistence(timeout: 8))
        XCTAssertEqual(app.staticTexts["highlightPlaybackScore"].value as? String, id)
        XCTAssertFalse(app.buttons["highlightAdvance"].exists)
        back.tap()
        XCTAssertTrue(all.waitForExistence(timeout: 8))
        all.tap()
        XCTAssertTrue(app.buttons["highlightAdvance"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["highlightPlaybackScore"].exists)
        shot(app, "manager-recorded-highlight")
        app.buttons["closeMatchHighlightReplay"].tap()
        XCTAssertTrue(all.waitForExistence(timeout: 10))
        XCTAssertEqual(app.staticTexts["highlightFinalScore"].label, result)
        app.buttons["closeMatchHighlights"].tap()
        tap(app.buttons["managerGameInformationClose"], app, content: false)
        wait("하이라이트 닫힘") { !app.scrollViews["managerGameInformationScroll"].exists }
        completedCurrent(app, saved: saved)
        var reloaded: [[String: String]] = []
        for _ in 0..<2 {
            tap(app.buttons["managerGameInformationOpen"], app)
            tap(app.buttons["managerGameReload"], app)
            tap(app.buttons["managerGameInformationClose"], app, content: false)
            wait("완료 경기 정보 닫힘") { !app.scrollViews["managerGameInformationScroll"].exists }
            reloaded.append(completedCurrent(app, saved: saved))
        }
        tap(app.buttons["managerGameReturn"], app, content: false)
        tap(app.buttons["managerMatchResult"], app)
        let returned = completedCurrent(app, saved: saved)
        let returnedScene = fieldReadiness(app, name: "terminal-returned-scene-preparation")
        shot(app, "manager-terminal-returned-actual-ready-actors")
        app.terminate(); app.launch()
        XCTAssertEqual(open(app, manager: manager, completed: true), manager)
        let reopened = completedCurrent(app, saved: saved)
        let reopenedScene = fieldReadiness(app, name: "terminal-relaunched-scene-preparation")
        shot(app, "manager-spectator-terminal-reopened-same-complete-result")
        attach(["session": session.uuidString, "manager": manager, "before": before, "saved": saved,
            "atSave": atSave, "finished": finished, "repeated": repeated, "explicitReplay": replay,
            "reloaded": reloaded, "returned": returned, "reopened": reopened,
            "officialAfterReopen": official(app), "finalScene": finalScene, "lastPAStageSeconds": phases,
            "returnedScene": returnedScene, "reopenedScene": reopenedScene], "spectator-terminal-out-no-implicit-rewind-or-duplicate-write")
        let next = app.buttons["managerGameNextAction"]
        XCTAssertTrue(next.waitForExistence(timeout: 10))
        tap(next, app)
        tap(app.buttons["managerGameNextActionCancel"], app, content: false)
        XCTAssertEqual(official(app), saved)
        let target = next.value as? String ?? ""
        XCTAssertFalse(target.isEmpty)
        tap(next, app)
        tap(app.buttons["managerGameNextActionConfirm"], app, content: false)
        XCTAssertTrue(app.staticTexts["managerWorldSummary"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["managerOpenedDate"].label.contains(target))
        XCTAssertFalse(app.staticTexts["managerGameIdentity"].exists)
    }

    @MainActor func testRecordedPitchSequenceCountsCuesPauseAndSilentSeekAreReadOnly() {
        let session = UUID(), app = launch("inplay", session: session)
        defer { app.terminate() }
        let manager = open(app), before = official(app)
        tap(app.buttons["managerSpectatorPrevious"], app, content: false)
        var ready = spectator(app)
        func suitable(_ value: [String: String]) -> Bool {
            let pitches = orderedPitches(value)
            return value["sceneAvailable"] == "true" && (3...8).contains(pitches.count)
                && pitches.last == "inPlay" && pitches.dropLast().contains("ball")
                && pitches.dropLast().contains(where: { ["calledStrike", "swingingStrike", "foul"].contains($0) })
        }
        for _ in 0..<32 {
            if suitable(ready) { break }
            guard app.buttons["managerSpectatorPrevious"].isEnabled else { break }
            tap(app.buttons["managerSpectatorPrevious"], app, content: false)
            ready = spectator(app)
        }
        guard suitable(ready) else {
            attach(["session": session.uuidString, "ready": ready, "official": before], "pitch-sequence-missing-recorded-pitches")
            XCTFail("실제 저장한 볼·스트라이크·최종 인플레이가 있는 짧은 타석 필요"); return
        }
        let pitches = orderedPitches(ready), event = ready["displayedEvent"] ?? ""
        XCTAssertEqual(ready["replaying"], "true"); XCTAssertEqual(ready["pitchPhase"], "ready")
        XCTAssertEqual(number("pitchIndex", ready), 0); XCTAssertEqual(number("pitchCount", ready), pitches.count)
        XCTAssertEqual(ready["musicScope"], "match-silence")
        XCTAssertEqual(ready["musicTrack"], "silence")
        XCTAssertEqual(Double(ready["sceneElapsed"] ?? "") ?? -1, 0, accuracy: 0.001)
        XCTAssertEqual(Double(ready["pitchSequenceOffset"] ?? "") ?? -1, Double(pitches.count - 1) * 1.6 + 0.9 + Double(pitches.dropLast().filter { $0 == "foul" }.count) * 1.2, accuracy: 0.001)
        XCTAssertGreaterThan(Double(ready["totalDuration"] ?? "") ?? -1, Double(ready["pitchSequenceOffset"] ?? "") ?? .infinity)
        assertPitchFrame(ready, pitches: pitches)
        XCTAssertTrue(cueEntries(ready).isEmpty)
        XCTAssertEqual(official(app), before)
        dockBounds(app)
        shot(app, "manager-pitch-sequence-ready-real-count-zero")
        tap(app.buttons["managerSpectatorSpeed-1"], app, content: false)
        tap(app.buttons["managerSpectatorPlayPause"], app, content: false)
        var flight: [String: String] = [:], called: [String: String] = [:]
        wait("저장된 실제 투구의 비행 표시", seconds: 20) {
            let value = self.spectator(app)
            if value["pitchPhase"] == "flight" { flight = value; return true }
            return false
        }
        assertPitchFrame(flight, pitches: pitches)
        XCTAssertEqual(Double(flight["sceneElapsed"] ?? "") ?? -1, 0, accuracy: 0.001)
        wait("비최종구 판정 후 실제 볼카운트", seconds: 20) {
            let value = self.spectator(app)
            if value["pitchPhase"] == "call" && self.number("pitchIndex", value) < pitches.count - 1 {
                called = value; return true
            }
            return false
        }
        assertPitchFrame(called, pitches: pitches)
        let pause = app.buttons["managerSpectatorPlayPause"]
        XCTAssertTrue(pause.exists); XCTAssertTrue(pause.isEnabled); XCTAssertTrue(pause.isHittable)
        pause.tap()
        let paused = spectator(app)
        XCTAssertEqual(paused["playing"], "false"); assertPitchFrame(paused, pitches: pitches)
        XCTAssertEqual(element("managerSpectatorBalls", app).value as? String, paused["pitchBalls"])
        XCTAssertEqual(element("managerSpectatorStrikes", app).value as? String, paused["pitchStrikes"])
        XCTAssertEqual(spectator(app), paused)
        XCTAssertEqual(official(app), before)
        shot(app, "manager-pitch-sequence-paused-real-call-and-count")
        tap(app.buttons["managerSpectatorPlayPause"], app, content: false)
        wait("최종 투구 뒤 저장 장면 끝까지 재생", seconds: 45) {
            let value = self.spectator(app)
            return value["finished"] == "true" && value["playing"] == "false"
        }
        let finished = spectator(app)
        XCTAssertEqual(finished["displayedEvent"], event); XCTAssertEqual(finished["pitchPhase"], "finished")
        XCTAssertGreaterThanOrEqual(Double(finished["elapsed"] ?? "") ?? -1, Double(finished["totalDuration"] ?? "") ?? .infinity)
        let cues = cueEntries(finished).filter { $0["event"] == event }
        var expectedIDs: [String] = [], expectedKinds: [String] = []
        for (index, pitch) in pitches.enumerated() {
            if ["ball", "calledStrike", "swingingStrike"].contains(pitch) {
                expectedIDs += ["\(event):\(index):catch", "\(event):\(index):call"]
                expectedKinds += ["catch", pitch == "ball" ? "볼" : "스트라이크"]
            } else {
                expectedIDs.append("\(event):\(index):contact"); expectedKinds.append("contact")
            }
        }
        let expectedSet = Set(expectedIDs), pitchCues = cues.filter { expectedSet.contains($0["id"] ?? "") }
        XCTAssertEqual(pitchCues.compactMap { $0["id"] }, expectedIDs)
        XCTAssertEqual(pitchCues.compactMap { $0["kind"] }, expectedKinds)
        XCTAssertEqual(Set(cues.compactMap { $0["id"] }).count, cues.count)
        let cueTimes = cues.compactMap { Double($0["at"] ?? "") }
        XCTAssertEqual(cueTimes.count, cues.count); XCTAssertEqual(cueTimes, cueTimes.sorted())
        for cue in cues { XCTAssertGreaterThanOrEqual(Double(cue["elapsed"] ?? "") ?? -1, Double(cue["at"] ?? "") ?? .infinity) }
        XCTAssertEqual(official(app), before)
        tap(app.buttons["managerSpectatorPrevious"], app, content: false)
        let beforeSeek = spectator(app)
        XCTAssertTrue(cueEntries(beforeSeek).isEmpty)
        tap(app.buttons["managerSpectatorSkip"], app)
        let sought = spectator(app)
        XCTAssertEqual(sought["finished"], "true"); XCTAssertEqual(sought["cueLog"], beforeSeek["cueLog"])
        XCTAssertEqual(official(app), before)
        shot(app, "manager-pitch-sequence-silent-seek-no-official-write")
        attach(["session": session.uuidString, "manager": manager, "official": before, "ready": ready,
            "flight": flight, "called": called, "paused": paused, "finished": finished, "cues": cues,
            "beforeSeek": beforeSeek, "sought": sought, "officialAfter": official(app)], "recorded-pitch-order-count-cues-and-readonly-clock")
    }

    @MainActor func testNextHalfDisplayOnlyThenFailedSameIntentRetryAndReopen() {
        let session = UUID(), app = launch("inplay-half-failure", session: session)
        defer { app.terminate() }
        let manager = open(app), before = official(app), ready = spectator(app)
        XCTAssertEqual(ready["replaying"], "false"); XCTAssertEqual(ready["finished"], "false")
        XCTAssertLessThan(number("displayedHalf", ready), number("half", before))
        let next = app.buttons["managerSpectatorNextHalf"]
        bounds(next, app); XCTAssertTrue(next.label.contains("이번 공격 넘기기"))
        tap(next, app, content: false)
        let latest = spectator(app)
        XCTAssertEqual(official(app), before, "이미 저장된 다음 반이닝으로 표시는 이동만 합니다.")
        XCTAssertEqual(latest["finished"], "true"); XCTAssertEqual(latest["replaying"], "false")
        XCTAssertEqual(latest["displayedHalf"], before["half"])
        tap(next, app, content: false)
        XCTAssertTrue(app.staticTexts["managerGameError"].waitForExistence(timeout: 15))
        let failed = spectator(app), intent = failed["pendingHalfCommandID"] ?? ""
        XCTAssertNotNil(UUID(uuidString: intent)); XCTAssertEqual(failed["pendingCommandID"], "")
        XCTAssertEqual(official(app), before)
        XCTAssertFalse(app.buttons["managerSpectatorPlayPause"].isEnabled)
        XCTAssertFalse(app.buttons["managerSpectatorPrevious"].isEnabled)
        XCTAssertFalse(app.buttons["managerSpectatorSkip"].isEnabled)
        XCTAssertTrue(next.isEnabled); XCTAssertTrue(next.label.contains("재시도"))
        shot(app, "manager-next-half-failure-keeps-same-command")
        tap(next, app, content: false)
        wait("동일 공격 넘기기 명령 한 번 저장", seconds: 30) { self.official(app)["lastCommandID"] == intent }
        let saved = official(app), shown = spectator(app)
        XCTAssertEqual(number("revision", saved), number("revision", before) + 1)
        XCTAssertEqual(number("receiptCount", saved), number("receiptCount", before) + 1)
        XCTAssertEqual(number("half", saved), number("half", before) + 1)
        XCTAssertGreaterThan(number("events", saved), number("events", before))
        for key in ["worldID", "fixtureID", "gameDate", "resultCount", "matchCount", "controlledStarterID", "controlledRotation"] {
            XCTAssertEqual(saved[key], before[key], key)
        }
        XCTAssertEqual(shown["pendingHalfCommandID"], ""); XCTAssertEqual(shown["playing"], "false")
        XCTAssertEqual(shown["displayedHalf"], saved["half"])
        shot(app, "manager-next-half-same-intent-saved-one-receipt")
        app.terminate(); app.launch(); XCTAssertEqual(open(app, manager: manager), manager)
        XCTAssertEqual(official(app), saved); XCTAssertEqual(spectator(app)["playing"], "false")
        seekLatest(app)
        XCTAssertEqual(official(app), saved)
        attach(["session": session.uuidString, "manager": manager, "ready": ready, "latest": latest,
            "before": before, "failed": failed, "intent": intent, "saved": saved,
            "shown": shown, "reopened": official(app), "reopenedViewer": spectator(app)], "next-half-display-only-failure-same-intent-and-reopen")
    }

    private func playbackProfile(_ value: [String: String]) -> [String: Any] {
        guard let text = value["playbackProfile"], let data = text.data(using: .utf8),
              let profile = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        return profile
    }

    @MainActor private func selectFivePitchReplay(_ app: XCUIApplication) -> [String: String] {
        tap(app.buttons["managerSpectatorPrevious"], app, content: false)
        let value = spectator(app)
        XCTAssertEqual(value["displayedEvent"], "25")
        XCTAssertEqual(orderedPitches(value), ["foul", "foul", "foul", "ball", "inPlay"])
        XCTAssertEqual(value["replaying"], "true")
        return value
    }

    @MainActor func testSavedRunnerMarkerUsesDisplayedBaseAndClosesWithoutWriting() throws {
        let app = launch("inplay", session: UUID())
        defer { app.terminate() }
        open(app)
        let before = official(app)
        let scene = selectFivePitchReplay(app)
        let bases = try XCTUnwrap(scene["displayedBases"]).components(separatedBy: ",")
        let base = try XCTUnwrap(bases.firstIndex { !$0.isEmpty }) + 1
        let marker = app.buttons["inplayRunner-\(base)"]
        reveal(marker, app)
        let name = marker.label
        XCTAssertTrue(name.hasPrefix("\(base)루 · #"))
        XCTAssertGreaterThanOrEqual(marker.frame.width, 44)
        XCTAssertGreaterThanOrEqual(marker.frame.height, 44)
        let occupancy = element("managerSpectatorBases", app)
        let occupied = bases.indices.filter { !bases[$0].isEmpty }.map { "\($0 + 1)루" }.joined(separator: ", ")
        XCTAssertEqual(occupancy.value as? String, occupied)
        shot(app, "runner-marker-field")
        marker.tap()
        let close = app.buttons["inplayRunnerClose"]
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts[name].exists)
        shot(app, "runner-marker-detail")
        close.tap()
        wait("주자 상세 닫힘") { !close.exists }
        let toggle = app.buttons["inplayRunnerToggle"]
        tap(toggle, app)
        XCTAssertFalse(marker.exists)
        XCTAssertEqual(occupancy.value as? String, occupied)
        shot(app, "runner-marker-hidden-diamond-visible")
        tap(toggle, app)
        XCTAssertTrue(marker.waitForExistence(timeout: 5))
        XCTAssertEqual(marker.label, name)
        XCTAssertEqual(spectator(app)["displayedBases"], scene["displayedBases"])
        XCTAssertEqual(official(app), before)
    }

    @MainActor func testRecordedFoulsTraceInTheFieldBeforeTheNextPitchWithoutSaveWrites() {
        checkFoulReplay(reduced: false)
    }

    @MainActor func testReducedFoulsHoldTheEndpointAndClearBeforeNextPitch() {
        checkFoulReplay(reduced: true)
    }

    @MainActor private func checkFoulReplay(reduced: Bool) {
        let session = UUID(), app = launch("inplay", session: session, foulReduced: reduced)
        defer { app.terminate() }
        let manager = open(app), officialBefore = official(app), ready = selectFivePitchReplay(app)
        let trace = element("managerFoulTrace", app)
        tap(app.buttons["managerSpectatorSpeed-1"], app, content: false)
        tap(app.buttons["managerSpectatorPlayPause"], app, content: false)
        var tracking: [Int: [String: String]] = [:], seen: [Int: [String: String]] = [:], next: [String: String] = [:]
        var samples: [String] = [], captured = false
        wait("연속 파울의 추적 표시 및 4구 복귀", seconds: 20) {
            let state = self.spectator(app)
            let index = self.number("pitchIndex", state)
            if (0...2).contains(index), state["pitchPhase"] == "call" { seen[index] = state }
            if (0...2).contains(index), state["pitchPhase"] == "tracking", trace.exists,
               let raw = trace.value as? String {
                let sample = raw.split(separator: "/").compactMap { Double($0) }
                if sample.count == 4, sample[0] == Double(index) {
                    samples.append(raw)
                    tracking[index] = state
                    if !captured && sample[3] >= 2 {
                        captured = true
                        self.shot(app, "manager-foul-moving-ball")
                    }
                }
            }
            if index == 3, ["ready", "flight"].contains(state["pitchPhase"] ?? "") {
                next = state
                return true
            }
            return false
        }
        let after = official(app)
        let cleared = trace.exists && (trace.value as? String) == ""
        attach(["session": session.uuidString, "manager": manager, "ready": ready, "fouls": seen.keys.sorted().compactMap { seen[$0] },
                "tracking": tracking.keys.sorted().compactMap { tracking[$0] },
                "next": next, "samples": samples, "cleared": cleared, "officialBefore": officialBefore, "officialAfter": after],
                "manager-foul-trace-and-next-pitch")
        XCTAssertEqual(ready["foulReduced"], String(reduced))
        XCTAssertEqual(tracking.keys.sorted(), [0, 1, 2])
        XCTAssertEqual((0...2).compactMap { tracking[$0]?["pitchStrikes"] }, ["0", "1", "2"])
        XCTAssertEqual(seen.keys.sorted(), [0, 1, 2])
        XCTAssertEqual((0...2).compactMap { seen[$0]?["pitchStrikes"] }, ["1", "2", "2"])
        XCTAssertEqual(next["pitchStrikes"], "2")
        XCTAssertEqual(next["displayedEvent"], ready["displayedEvent"])
        if reduced {
            XCTAssertTrue(samples.allSatisfy { $0.hasSuffix("/0") })
            for index in 0...2 {
                XCTAssertEqual(Set(samples.filter { $0.hasPrefix("\(index)/") }).count, 1)
            }
        } else {
            XCTAssertTrue(captured)
            XCTAssertGreaterThan(Set(samples.map { $0.split(separator: "/").dropFirst().prefix(2).joined(separator: "/") }).count, 1)
        }
        XCTAssertTrue(cleared)
        XCTAssertEqual(after, officialBefore)
    }

    /// Identical baseline/candidate harness: callback spacing is a main-run-loop diagnostic, not rendered FPS.
    @MainActor func testPlaybackCadenceAndSinglePAStorageProfile() {
        let session = UUID(), app = launch("inplay", session: session, profile: true)
        defer { app.terminate() }
        let manager = open(app), before = official(app), ready = selectFivePitchReplay(app)
        tap(app.buttons["managerSpectatorSpeed-1"], app, content: false)
        tap(app.buttons["managerSpectatorPlayPause"], app, content: false)
        wait("계측할 저장 투구의 재생 시계 출발", seconds: 20) {
            let value = self.spectator(app)
            return value["playing"] == "true" && (Double(value["elapsed"] ?? "") ?? 0) > 0.1
        }
        RunLoop.current.run(until: Date().addingTimeInterval(4.5))
        tap(app.buttons["managerSpectatorPlayPause"], app, content: false)
        let paused = spectator(app), cadence = playbackProfile(paused)
        attach(["session": session.uuidString, "manager": manager, "official": before,
            "ready": ready, "paused": paused, "profile": cadence], "playback-readonly-callback-profile")
        XCTAssertEqual(paused["playing"], "false"); XCTAssertEqual(official(app), before)
        XCTAssertEqual(cadence["enabled"] as? Bool, true)
        XCTAssertGreaterThan((cadence["callbackCount"] as? NSNumber)?.intValue ?? 0, 0)
        for key in ["medianGapMs", "p95GapMs", "maxGapMs"] {
            let milliseconds = (cadence[key] as? NSNumber)?.doubleValue ?? -1
            XCTAssertTrue(milliseconds.isFinite && milliseconds >= 0, key)
        }
        XCTAssertEqual((cadence["commands"] as? [[String: Any]])?.count, 0)

        seekLatest(app)
        tap(app.buttons["managerSpectatorSpeed-1"], app, content: false)
        tap(app.buttons["managerSpectatorPlayPause"], app, content: false)
        wait("기존 명령으로 실제 타석 한 번 저장", seconds: 30) {
            self.number("events", self.official(app)) == self.number("events", before) + 1
        }
        if spectator(app)["playing"] == "true" {
            tap(app.buttons["managerSpectatorPlayPause"], app, content: false)
        }
        let saved = official(app), after = spectator(app), storage = playbackProfile(after)
        let commands = storage["commands"] as? [[String: Any]] ?? []
        attach(["session": session.uuidString, "manager": manager, "before": before,
            "saved": saved, "viewer": after, "profile": storage], "playback-one-pa-storage-and-callback-profile")
        XCTAssertEqual(number("events", saved), number("events", before) + 1)
        XCTAssertEqual(number("revision", saved), number("revision", before) + 1)
        XCTAssertEqual(number("receiptCount", saved), number("receiptCount", before) + 1)
        XCTAssertEqual(saved["gameDate"], before["gameDate"])
        XCTAssertEqual(after["playing"], "false")
        XCTAssertEqual(commands.count, 1)
        XCTAssertEqual(commands.first?["kind"] as? String, "plateAppearance")
        XCTAssertGreaterThan((commands.first?["seconds"] as? NSNumber)?.doubleValue ?? -1, 0)

        // Measure the next real command in the same screen, separately from the cold first PA.
        seekLatest(app)
        tap(app.buttons["managerSpectatorPlayPause"], app, content: false)
        wait("같은 화면에서 두 번째 실제 타석 저장", seconds: 30) {
            self.number("events", self.official(app)) == self.number("events", saved) + 1
        }
        if spectator(app)["playing"] == "true" {
            tap(app.buttons["managerSpectatorPlayPause"], app, content: false)
        }
        let second = official(app), secondViewer = spectator(app)
        XCTAssertEqual(number("events", second), number("events", saved) + 1)
        XCTAssertEqual(number("revision", second), number("revision", saved) + 1)
        XCTAssertEqual(number("receiptCount", second), number("receiptCount", saved) + 1)
        XCTAssertEqual(second["gameDate"], saved["gameDate"])
        XCTAssertEqual((playbackProfile(secondViewer)["commands"] as? [[String: Any]])?.count, 2)
        attach(["session": session.uuidString, "manager": manager, "before": before,
            "first": saved, "second": second, "firstViewer": after, "secondViewer": secondViewer,
            "profile": playbackProfile(secondViewer)], "playback-two-real-pa-storage-and-callback-profile")
    }

    private func audioOutputProfile(_ value: [String: String]) -> [[String: Any]] {
        guard let text = value["audioOutputProfile"], let data = text.data(using: .utf8),
              let rows = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        return rows
    }

    /// AVAudioPlayer acceptance and progress are output-path evidence, not a speaker-listening verdict.
    @MainActor func testActualAudioPlayerProgressAndSilentInformationRoute() {
        let session = UUID(), app = launch("inplay", session: session, profile: true, audio: true)
        defer { app.terminate() }
        let manager = open(app), before = official(app), ready = selectFivePitchReplay(app)
        tap(app.buttons["managerSpectatorSpeed-1"], app, content: false)
        tap(app.buttons["managerSpectatorPlayPause"], app, content: false)
        var sounding: [String: String] = [:], rows: [[String: Any]] = []
        let limit = ProcessInfo.processInfo.systemUptime + 20
        func ballAdvanced(_ row: [String: Any]) -> Bool {
            row["kind"] as? String == "볼" && row["status"] as? String == "play-requested"
                && row["playbackAccepted"] as? Bool == true && row["sampleStatus"] as? String == "sampled"
                && ((row["currentTime"] as? NSNumber)?.doubleValue ?? 0) > 0
                && row["isPlaying"] as? Bool == true
        }
        while ProcessInfo.processInfo.systemUptime < limit {
            sounding = spectator(app); rows = audioOutputProfile(sounding)
            if rows.contains(where: ballAdvanced) { break }
            RunLoop.current.run(until: Date().addingTimeInterval(0.15))
        }
        attach(["session": session.uuidString, "manager": manager, "official": before,
            "ready": ready, "whilePlaying": sounding, "actualOutputRows": rows,
            "evidenceScope": "AVAudioPlayer acceptance/progress only; no speaker-listening claim"], "actual-audio-player-progress-before-pause")
        XCTAssertTrue(rows.contains(where: ballAdvanced), "실제 볼 콜 플레이어의 예약 성공과 재생 진행이 필요합니다.")
        for kind in ["fabric", "cleat"] {
            XCTAssertTrue(rows.contains {
                $0["kind"] as? String == kind && $0["playbackAccepted"] as? Bool == true
                    && $0["sampleStatus"] as? String == "sampled"
                    && (($0["currentTime"] as? NSNumber)?.doubleValue ?? 0) > 0
            }, "보조 효과음 재생 진행 확인 · \(kind)")
        }
        let expectedVolumes = ["볼": 0.35, "contact": 0.35, "catchBall": 0.35, "fabric": 0.0315, "cleat": 0.084]
        for row in rows where row["playbackAccepted"] as? Bool == true {
            guard let kind = row["kind"] as? String, let expected = expectedVolumes[kind] else { continue }
            XCTAssertEqual((row["volume"] as? NSNumber)?.doubleValue ?? -1, expected, accuracy: 0.00001, kind)
        }
        let acceptedBall = rows.filter { $0["kind"] as? String == "볼" && $0["playbackAccepted"] as? Bool == true }
        XCTAssertEqual(acceptedBall.count, 1)
        XCTAssertGreaterThanOrEqual(rows.filter { $0["kind"] as? String == "contact" && $0["playbackAccepted"] as? Bool == true }.count, 3)
        for row in acceptedBall {
            XCTAssertEqual(row["sessionReady"] as? Bool, true)
            XCTAssertEqual(row["prepared"] as? Bool, true)
            XCTAssertGreaterThan((row["volume"] as? NSNumber)?.doubleValue ?? 0, 0)
            XCTAssertFalse((row["routeTypes"] as? [String] ?? []).isEmpty)
            XCTAssertGreaterThan((row["duration"] as? NSNumber)?.doubleValue ?? 0, 0)
        }
        let cues = cueEntries(sounding)
        XCTAssertEqual(Set(cues.compactMap { $0["id"] }).count, cues.count)
        XCTAssertEqual(sounding["musicTrack"], "silence")
        XCTAssertEqual(sounding["playing"], "true")
        XCTAssertEqual(official(app), before)
        tap(app.buttons["managerSpectatorPlayPause"], app, content: false)
        XCTAssertEqual(spectator(app)["playing"], "false")
        tap(app.buttons["managerGameInformationOpen"], app)
        XCTAssertTrue(app.scrollViews["managerGameInformationScroll"].waitForExistence(timeout: 10))
        wait("음악을 켠 실행에서도 정보창의 실제 경로 무음") {
            app.buttons["managerGameInformationClose"].value as? String == "silence"
        }
        evidence("music-enabled=YES; music-volume=0 argv override\ninformationClose.value="
            + (app.buttons["managerGameInformationClose"].value as? String ?? "missing"), "actual-audio-information-music-route")
        tap(app.buttons["managerGameInformationClose"], app, content: false)
        wait("정보창 닫힘") { !app.scrollViews["managerGameInformationScroll"].exists }
        let returned = spectator(app)
        XCTAssertEqual(returned["musicTrack"], "silence")
        XCTAssertEqual(returned["playing"], "false")
        XCTAssertEqual(official(app), before)
        attach(["session": session.uuidString, "manager": manager, "before": before,
            "returned": returned, "after": official(app)], "actual-audio-pause-information-return-no-save")
    }

    @MainActor private func checkCountStrip(_ app: XCUIApplication, frame: [String: String]) {
        let bar = element("managerSpectatorCompactScore", app).frame
        var previousEdge = bar.minX
        var widths: [CGFloat] = []
        for (id, label, key) in [("managerSpectatorBalls", "B", "pitchBalls"),
                                 ("managerSpectatorStrikes", "S", "pitchStrikes"),
                                 ("managerGameOuts", "O", "displayedOuts")] {
            let group = element(id, app)
            XCTAssertEqual(group.label, label)
            XCTAssertEqual(group.value as? String, frame[key])
            XCTAssertGreaterThanOrEqual(group.frame.minX, previousEdge)
            XCTAssertTrue(bar.insetBy(dx: -0.5, dy: -0.5).contains(group.frame))
            previousEdge = group.frame.maxX
            let letter = group.staticTexts[label]
            guard letter.exists else { return XCTFail("카운트 글자 확인 실패 " + label) }
            widths.append(letter.frame.width)
        }
        // 같은 고정폭 글꼴에서 B만 먼저 압축되면 오른쪽이 잘린다.
        XCTAssertEqual(widths[0], widths[1], accuracy: 0.5)
        XCTAssertEqual(widths[1], widths[2], accuracy: 0.5)
    }

    @MainActor private func storedBatterSides(large: Bool) {
        let session = UUID(), app = launch("inplay", session: session, large: large)
        defer { app.terminate() }
        let manager = open(app), before = official(app)
        XCTAssertEqual(before["worldVersion"], "4"); XCTAssertEqual(before["battingSideCount"], "260")
        XCTAssertEqual(before["homeSideCount"], "26"); XCTAssertEqual(before["awaySideCount"], "26")
        var seen: [String: [String: String]] = [:]
        for _ in 0..<32 {
            guard app.buttons["managerSpectatorPrevious"].isEnabled else { break }
            tap(app.buttons["managerSpectatorPrevious"], app, content: false)
            let selected = spectator(app)
            wait("선택된 실제 타자의 방향별 원화 준비") {
                let value = self.read("managerBatterPresentation", app)
                return value["eventNumber"] == selected["displayedEvent"]
                    && value["preparedKey"] == value["preparationKey"] && !(value["preparedKey"] ?? "").isEmpty
            }
            let value = read("managerBatterPresentation", app), side = value["side"] ?? ""
            XCTAssertTrue(["left", "right"].contains(side)); XCTAssertEqual(value["visualHand"], side)
            XCTAssertNotNil(UUID(uuidString: value["batterID"] ?? ""))
            XCTAssertEqual(value["stanceX"], side == "left" ? "1.8" : "-1.8")
            XCTAssertEqual(value["mirrored"], String(side == "left"))
            XCTAssertEqual(value["pitchPhase"], "ready"); XCTAssertEqual(value["frame"], "0")
            XCTAssertEqual(value["battingVisible"], "true")
            if seen[side] == nil {
                seen[side] = value
                checkCountStrip(app, frame: selected)
                let sprite = element("managerBatterSpriteBounds", app)
                XCTAssertTrue(sprite.waitForExistence(timeout: 10))
                reveal(sprite, app)
                let area = app.scrollViews["managerGameScroll"].frame.intersection(app.frame)
                XCTAssertGreaterThanOrEqual(sprite.frame.minY, area.minY - 0.5)
                XCTAssertLessThanOrEqual(sprite.frame.maxY, area.maxY + 0.5)
                evidence("sprite=\(sprite.frame) viewport=\(area) side=\(side)\n" + app.debugDescription,
                         "manager-" + side + (large ? "-largest-visible-batter-bounds" : "-visible-batter-bounds"))
                shot(app, "manager-stored-" + side + (large ? "-largest-batter-box" : "-batter-box"))
            }
            XCTAssertEqual(official(app), before, "다른 타석·방향을 조회해도 공식 저장은 바뀌지 않습니다.")
            if seen.count == 2 { break }
        }
        XCTAssertEqual(Set(seen.keys), Set(["left", "right"]))
        let prior = spectator(app), sideBefore = read("managerBatterPresentation", app)
        tap(app.buttons["managerGameInformationOpen"], app, content: false)
        tap(app.buttons["managerGameReload"], app)
        tap(app.buttons["managerGameInformationClose"], app, content: false)
        XCTAssertEqual(official(app), before)
        XCTAssertEqual(before["battingSideCount"], official(app)["battingSideCount"])
        attach(["session": session.uuidString, "manager": manager, "official": before, "sides": seen,
                "beforeReloadViewer": prior, "beforeReloadBatter": sideBefore,
                "afterReload": official(app)], "stored-batter-direction-and-readonly-replay")
    }

    @MainActor func testStoredLeftAndRightBatterBoxesReplayAndReloadPreserveOfficialGame() {
        storedBatterSides(large: false)
    }

    @MainActor func testLargestStoredBatterBoxesAndJerseyRemainVisible() {
        storedBatterSides(large: true)
    }

    @MainActor private func openTactics(_ app: XCUIApplication) -> [String: String] {
        tap(app.buttons["managerTacticsOpen"], app, content: false)
        let alert = element("managerTacticsAlert", app)
        XCTAssertTrue(alert.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["managerSpectatorPlayPause"].isHittable)
        let field = element("managerQuickSignField", app), drawer = element("managerQuickSignDrawer", app)
        let score = element("managerQuickSignScore", app)
        XCTAssertTrue(field.exists); XCTAssertTrue(drawer.exists); XCTAssertTrue(score.exists)
        let stadiumViewport = CGRect(x: app.frame.minX, y: score.frame.maxY, width: app.frame.width,
                                     height: max(0, drawer.frame.minY - score.frame.maxY))
        evidence("app=\(app.frame) alert=\(alert.frame) score=\(score.frame) field=\(field.frame) drawer=\(drawer.frame)",
                 "manager-quick-sign-visible-frames")
        shot(app, "manager-quick-sign-open")
        // SwiftUI's composite modal accessibility rect can include cropped scenery and offscreen scroll children.
        // Check the real score, field and fixed action surfaces, not the accessibility container's union.
        XCTAssertTrue(app.frame.insetBy(dx: -1, dy: -1).contains(score.frame))
        XCTAssertGreaterThan(field.frame.intersection(stadiumViewport).height, 85)
        for id in ["managerTacticsCancel", "managerTacticsConfirm"] {
            let button = app.buttons[id]
            XCTAssertTrue(button.exists)
            XCTAssertGreaterThanOrEqual(button.frame.width, 43.5)
            XCTAssertGreaterThanOrEqual(button.frame.height, 43.5)
            XCTAssertTrue(app.frame.insetBy(dx: -0.5, dy: -0.5).contains(button.frame))
            if button.isEnabled { XCTAssertTrue(button.isHittable) }
        }
        return read("managerTacticsState", app)
    }

    @MainActor private func assertTacticsKeepPA(_ before: [String: String], _ after: [String: String]) {
        for key in ["worldID", "fixtureID", "gameDate", "half", "outs", "homeScore", "awayScore", "events", "rngState",
                    "resultCount", "matchCount", "controlledStarterID", "controlledPitcherID", "controlledRotation",
                    "homeSideCount", "awaySideCount", "battingSideCount"] {
            XCTAssertEqual(after[key], before[key], "전술 설정으로 기존 PA/선수/방향을 바꾸지 않습니다: " + key)
        }
    }

    @MainActor func testTacticsCancelSaveActualNextPAAndReopenKeepSavedSceneAndRNG() {
        let session = UUID(), app = launch("tactics", session: session); defer { app.terminate() }
        let manager = open(app), before = official(app), viewer = spectator(app)
        XCTAssertEqual(before["tacticsPolicy"], "1"); XCTAssertEqual(before["nextBattingTactic"], "balanced")
        bounds(app.buttons["managerTacticsOpen"], app)
        _ = openTactics(app)
        tapLiveTacticsOption("managerTacticsBatting-contact", app)
        tapLiveTacticsOption("managerTacticsPitching-attack", app)
        tap(app.buttons["managerTacticsCancel"], app, content: false)
        wait("전술 취소로 관전 복귀") { !self.element("managerTacticsAlert", app).exists }
        XCTAssertEqual(official(app), before)
        XCTAssertEqual(spectator(app)["elapsed"], viewer["elapsed"])
        let reset = openTactics(app)
        XCTAssertEqual(reset["draftBatting"], "balanced"); XCTAssertEqual(reset["draftPitching"], "balanced")
        tapLiveTacticsOption("managerTacticsBatting-contact", app)
        tapLiveTacticsOption("managerTacticsPitching-attack", app)
        shot(app, "manager-tactics-selected-inplay-plan")
        tap(app.buttons["managerTacticsConfirm"], app, content: false)
        wait("전술 저장 후 관전 복귀") { !self.element("managerTacticsAlert", app).exists }
        let saved = official(app), oldScene = spectator(app)
        assertTacticsKeepPA(before, saved)
        XCTAssertEqual(number("revision", saved), number("revision", before) + 1)
        XCTAssertEqual(number("receiptCount", saved), number("receiptCount", before) + 1)
        XCTAssertEqual(number("tacticsChangeCount", saved), 1)
        XCTAssertEqual(saved["nextBattingTactic"], "contact"); XCTAssertEqual(saved["nextPitchingTactic"], "attack")
        XCTAssertEqual(oldScene["actualBattingTactic"], "balanced")
        XCTAssertEqual(oldScene["actualPitchingTactic"], "balanced")
        XCTAssertEqual(oldScene["elapsed"], viewer["elapsed"], "저장한 현재 플레이를 재시작하거나 재판정하지 않습니다.")
        seekLatest(app)
        tap(app.buttons["managerSpectatorPlayPause"], app, content: false)
        wait("저장한 지시를 다음 실제 타석에 적용", seconds: 30) {
            self.number("events", self.official(app)) > self.number("events", saved)
        }
        if spectator(app)["playing"] == "true" { tap(app.buttons["managerSpectatorPlayPause"], app, content: false) }
        let advanced = official(app), own = advanced["controlledTeamID"]
        XCTAssertNotNil(own); XCTAssertFalse((own ?? "").isEmpty)
        XCTAssertEqual(advanced["lastActualBattingTactic"], advanced["lastTacticsBattingTeamID"] == own ? "contact" : "balanced")
        XCTAssertEqual(advanced["lastActualPitchingTactic"], advanced["lastTacticsPitchingTeamID"] == own ? "attack" : "balanced")
        XCTAssertEqual(number("tacticsChangeCount", advanced), 1)
        tap(app.buttons["managerGameInformationOpen"], app, content: false)
        tap(app.buttons["managerGameReload"], app)
        tap(app.buttons["managerGameInformationClose"], app, content: false)
        XCTAssertEqual(official(app), advanced)
        app.terminate(); app.launch(); _ = open(app)
        XCTAssertEqual(official(app), advanced)
        attach(["session": session.uuidString, "manager": manager, "before": before, "saved": saved,
                "oldScene": oldScene, "advanced": advanced, "reopened": official(app)], "actual-tactics-next-pa-and-readonly-current-scene")
    }

    @MainActor private func tapLiveTacticsOption(_ id: String, _ app: XCUIApplication) {
        let target = app.buttons[id]
        if !id.hasPrefix("managerLiveAttack-"), !target.exists {
            tap(app.buttons["managerLiveTeamTacticsToggle"], app)
        }
        let scroll = app.scrollViews["managerTacticsScroll"]
        XCTAssertTrue(scroll.waitForExistence(timeout: 10))
        for _ in 0..<8 where !target.exists { scroll.swipeUp(velocity: .slow) }
        tap(target, app)
    }

    @MainActor func testLiveManualFielderDragSavesOnlyNextPlateAppearance() {
        let app = launch("tactics", session: UUID()); defer { app.terminate() }
        _ = open(app); seekLatest(app)
        let before = official(app)
        _ = openTactics(app)
        tap(app.buttons["managerIndividualFielderPicker"], app, content: false)
        tap(app.buttons["managerIndividualFielder-SS"], app, content: false)
        let marker = element("managerFieldDragMarker", app)
        XCTAssertFalse(marker.exists)
        tap(app.buttons["managerQuickSignManual"], app)
        XCTAssertTrue(marker.waitForExistence(timeout: 10))
        XCTAssertTrue(marker.isHittable)
        XCTAssertEqual(marker.value as? String, "좌우 -10, 깊이 35")
        let origin = marker.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        origin.press(forDuration: 0.12, thenDragTo: origin.withOffset(CGVector(dx: 62, dy: 44)),
                     withVelocity: .slow, thenHoldForDuration: 0.15)
        XCTAssertEqual(marker.value as? String, "좌우 -2, 깊이 35")
        XCTAssertTrue(element("managerIndividualFielderOrder", app).label.contains("직접 배치"))
        XCTAssertEqual(official(app), before)
        shot(app, "manager-live-manual-fielding-clamped")
        tap(app.buttons["managerTacticsConfirm"], app, content: false)
        let saved = official(app)
        assertTacticsKeepPA(before, saved)
        XCTAssertEqual(number("receiptCount", saved), number("receiptCount", before) + 1)
        _ = openTactics(app)
        XCTAssertTrue(element("managerPersonalOrderSaved", app).label.contains("직접 배치"))
        XCTAssertEqual(element("managerFieldDragMarker", app).value as? String, "좌우 -2, 깊이 35")
        tap(app.buttons["managerTacticsCancel"], app, content: false)
        tap(app.buttons["managerSpectatorPlayPause"], app, content: false)
        wait("직접 위치 지시가 적용된 다음 타석 저장", seconds: 30) {
            self.number("events", self.official(app)) > self.number("events", saved)
        }
        if spectator(app)["playing"] == "true" { tap(app.buttons["managerSpectatorPlayPause"], app, content: false) }
        let applied = official(app)
        XCTAssertEqual(number("events", applied), number("events", saved) + 1)
        _ = openTactics(app)
        XCTAssertFalse(element("managerPersonalOrderSaved", app).exists)
        tap(app.buttons["managerTacticsCancel"], app, content: false)
        XCTAssertEqual(official(app), applied)
    }

    @MainActor func testLiveDefenseAndStrongAttackAffectSeparateActualPlateAppearances() {
        let session = UUID(), app = launch("tactics", session: session); defer { app.terminate() }
        let manager = open(app), initial = official(app)
        seekLatest(app)
        _ = openTactics(app)
        let picker = app.buttons["managerIndividualFielderPicker"]
        XCTAssertTrue(picker.isHittable)
        XCTAssertEqual(picker.label, "지시 대상 변경")
        XCTAssertFalse(app.buttons["managerLiveDefense-deep"].exists)
        tap(picker, app, content: false)
        tap(app.buttons["managerIndividualFielder-SS"], app, content: false)
        let left = app.buttons["managerIndividualAlignment-left"]
        tap(left, app)
        XCTAssertTrue(left.isSelected)
        XCTAssertTrue(element("managerIndividualFielderOrder", app).label.contains("좌측 시프트"))
        XCTAssertEqual(official(app), initial)
        shot(app, "manager-quick-sign-defense")
        tapLiveTacticsOption("managerLiveDefense-deep", app)
        shot(app, "manager-live-deep-field-alignment")
        tap(app.buttons["managerTacticsConfirm"], app, content: false)
        let defensive = official(app)
        assertTacticsKeepPA(initial, defensive)
        XCTAssertEqual(defensive["nextDefensiveAlignment"], "deep")
        XCTAssertEqual(number("receiptCount", defensive), number("receiptCount", initial) + 1)
        _ = openTactics(app)
        XCTAssertTrue(element("managerPersonalOrderSaved", app).label.contains("유격수"))
        tap(app.buttons["managerTacticsCancel"], app, content: false)
        XCTAssertEqual(official(app), defensive)
        tap(app.buttons["managerSpectatorNextHalf"], app, content: false)
        wait("수비 반이닝 저장 및 공격 시작") { self.number("half", self.official(app)) == self.number("half", defensive) + 1 }
        let offense = official(app)
        XCTAssertEqual(offense["lastActualDefense"], "deep")
        _ = openTactics(app)
        XCTAssertTrue(element("managerIndividualBatter", app).exists)
        XCTAssertFalse(app.buttons["managerTacticsBatting-contact"].exists)
        let bunt = app.buttons["managerLiveAttack-bunt"], fly = app.buttons["managerLiveAttack-sacrificeFly"]
        XCTAssertFalse(bunt.isEnabled); XCTAssertTrue(bunt.label.contains("주자 필요"))
        XCTAssertFalse(fly.isEnabled); XCTAssertTrue(fly.label.contains("3루 주자 필요"))
        tapLiveTacticsOption("managerLiveAttack-aggressive", app)
        XCTAssertTrue(app.buttons["managerLiveAttack-aggressive"].isSelected)
        XCTAssertEqual(official(app), offense)
        shot(app, "manager-quick-sign-offense")
        tap(app.buttons["managerTacticsConfirm"], app, content: false)
        let queued = official(app)
        assertTacticsKeepPA(offense, queued)
        XCTAssertEqual(queued["queuedAttack"], "aggressive")
        tap(app.buttons["managerSpectatorPlayPause"], app, content: false)
        wait("강공 지시한 실제 타석 저장") { self.number("events", self.official(app)) > self.number("events", queued) }
        if spectator(app)["playing"] == "true" { tap(app.buttons["managerSpectatorPlayPause"], app, content: false) }
        let actual = official(app)
        XCTAssertEqual(number("events", actual), number("events", queued) + 1)
        XCTAssertEqual(actual["lastActualAttack"], "aggressive")
        XCTAssertEqual(actual["queuedAttack"], "")
        app.terminate(); app.launch(); _ = open(app, manager: manager)
        XCTAssertEqual(official(app), actual)
        attach(["session": session.uuidString, "defensive": defensive, "offense": offense, "queued": queued,
                "actual": actual], "manager-live-field-alignment-and-one-pa-order")
    }

    @MainActor func testTacticsFailedWriteSameIntentRetryKeepsDraftAndAddsOneReceipt() {
        let session = UUID(), app = launch("tactics-failure", session: session); defer { app.terminate() }
        _ = open(app); let before = official(app)
        _ = openTactics(app)
        tapLiveTacticsOption("managerTacticsBatting-power", app)
        tapLiveTacticsOption("managerTacticsPitching-lure", app)
        tap(app.buttons["managerTacticsConfirm"], app, content: false)
        XCTAssertTrue(element("managerTacticsFailure", app).waitForExistence(timeout: 10))
        let failed = read("managerTacticsState", app), id = failed["pendingCommandID"] ?? ""
        XCTAssertNotNil(UUID(uuidString: id))
        XCTAssertEqual(failed["draftBatting"], "power"); XCTAssertEqual(failed["draftPitching"], "lure")
        XCTAssertEqual(official(app), before)
        XCTAssertFalse(app.buttons["managerTacticsBatting-contact"].isEnabled)
        shot(app, "manager-tactics-write-failure-retained-draft")
        tap(app.buttons["managerTacticsConfirm"], app, content: false)
        wait("같은 전술 요청 재시도 성공") { !self.element("managerTacticsAlert", app).exists }
        let saved = official(app)
        assertTacticsKeepPA(before, saved)
        XCTAssertEqual(saved["lastTacticsCommandID"], id)
        XCTAssertEqual(number("tacticsChangeCount", saved), 1)
        XCTAssertEqual(number("receiptCount", saved), number("receiptCount", before) + 1)
        XCTAssertEqual(number("revision", saved), number("revision", before) + 1)
        _ = openTactics(app)
        XCTAssertFalse(app.buttons["managerTacticsConfirm"].isEnabled)
        tap(app.buttons["managerTacticsCancel"], app, content: false)
        XCTAssertEqual(official(app), saved)
        attach(["session": session.uuidString, "before": before, "failed": failed, "saved": saved], "tactics-same-intent-single-receipt")
    }

    @MainActor func testLargestTacticsPlanControlsAndCurrentSceneStayReadable() {
        let session = UUID(), app = launch("tactics", session: session, large: true); defer { app.terminate() }
        _ = open(app); let before = official(app)
        bounds(app.buttons["managerTacticsOpen"], app)
        _ = openTactics(app)
        tap(app.buttons["managerQuickSignManual"], app)
        XCTAssertTrue(element("managerFieldDragMarker", app).waitForExistence(timeout: 10))
        shot(app, "manager-quick-sign-largest-manual")
        tapLiveTacticsOption("managerTacticsBatting-power", app)
        tapLiveTacticsOption("managerTacticsPitching-lure", app)
        for id in ["managerTacticsConfirm", "managerTacticsCancel"] { bounds(app.buttons[id], app) }
        XCTAssertEqual(read("managerTacticsState", app)["draftBatting"], "power")
        XCTAssertEqual(read("managerTacticsState", app)["draftPitching"], "lure")
        shot(app, "manager-tactics-largest-selected-plan-and-buttons")
        tap(app.buttons["managerTacticsConfirm"], app, content: false)
        wait("큰 글자 전술 저장과 복귀") { !self.element("managerTacticsAlert", app).exists }
        let saved = official(app)
        assertTacticsKeepPA(before, saved)
        XCTAssertEqual(saved["nextBattingTactic"], "power"); XCTAssertEqual(saved["nextPitchingTactic"], "lure")
        dockBounds(app); bounds(app.buttons["managerTacticsOpen"], app)
        shot(app, "manager-tactics-largest-returned-inplay-dock")
        attach(["session": session.uuidString, "before": before, "saved": saved], "largest-tactics-plan-actual-values")
    }

    @MainActor private func openBatterChange(_ app: XCUIApplication, finishCurrent: Bool = true) -> [String: String] {
        tap(app.buttons["managerPitchingOpen"], app, content: false)
        tap(app.buttons["managerSubstitutionBatterTab"], app, content: false)
        XCTAssertTrue(app.scrollViews["managerBatterChangeScroll"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["managerSpectatorPlayPause"].isHittable)
        if finishCurrent && app.buttons["managerBatterChangeFinishScene"].exists {
            let before = official(app)
            tap(app.buttons["managerBatterChangeFinishScene"], app)
            wait("표시만 최신 플레이 끝으로 이동") { !self.appHasBatterFinish(app) }
            XCTAssertEqual(official(app), before)
        }
        return read("managerBatterChangeState", app)
    }

    @MainActor private func appHasBatterFinish(_ app: XCUIApplication) -> Bool {
        app.buttons["managerBatterChangeFinishScene"].exists
    }

    @MainActor private func firstBatterOption(_ app: XCUIApplication) -> XCUIElement {
        let option = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'managerBatterChangeOption-'" )).firstMatch
        XCTAssertTrue(option.waitForExistence(timeout: 10))
        return option
    }

    @MainActor private func assertBatterChangeKeepsPA(_ before: [String: String], _ after: [String: String]) {
        for key in ["worldID", "fixtureID", "gameDate", "half", "outs", "homeScore", "awayScore", "events", "rngState",
                    "resultCount", "matchCount", "controlledStarterID", "controlledPitcherID", "controlledRotation",
                    "homeSideCount", "awaySideCount", "battingSideCount", "tacticsChangeCount"] {
            XCTAssertEqual(after[key], before[key], "대타는 이미 저장된 경기·투수·전술을 바꾸지 않습니다: " + key)
        }
    }

    @MainActor func testIncomingBatterFaceAppearsBeforeNewPlateAndReplaysFromSavedLineup() {
        let session = UUID(), app = launch("batting-change", session: session)
        defer { app.terminate() }
        let manager = open(app), before = official(app)
        let state = openBatterChange(app)
        let candidate = firstBatterOption(app)
        let incoming = String(candidate.identifier.dropFirst("managerBatterChangeOption-".count))
        XCTAssertNotNil(UUID(uuidString: incoming))
        XCTAssertNotEqual(incoming, state["nextBatterID"])
        tap(candidate, app)
        tap(app.buttons["managerBatterChangeConfirm"], app, content: false)
        wait("대타 저장 후 인플레이 복귀") { !app.scrollViews["managerBatterChangeScroll"].exists }
        let saved = official(app)
        assertBatterChangeKeepsPA(before, saved)
        XCTAssertEqual(saved["lastBattingChangeIncoming"], incoming)
        XCTAssertEqual(saved["lastBattingChangeOutgoing"], state["nextBatterID"])
        XCTAssertEqual(number("receiptCount", saved), number("receiptCount", before) + 1)
        wait("교체 직후, 다음 타석을 저장하기 전의 새 타자") {
            let preview = self.read("managerBatterPresentation", app)
            return preview["eventNumber"] == "-1" && preview["batterID"] == incoming
                && preview["preparedKey"] == preview["preparationKey"]
        }
        reveal(element("managerBatterSpriteBounds", app), app)
        XCTAssertFalse(app.buttons["managerSpectatorSkip"].exists)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label == %@", "교체 완료 · 다음 타석 준비")).firstMatch.exists)
        shot(app, "manager-pinch-hitter-preview-before-next-PA")
        XCTAssertEqual(official(app), saved)
        tap(app.buttons["managerSpectatorPlayPause"], app, content: false)
        wait("투입 선수의 실제 다음 타석 저장", seconds: 30) { self.number("events", self.official(app)) > self.number("events", saved) }
        if spectator(app)["playing"] == "true" { tap(app.buttons["managerSpectatorPlayPause"], app, content: false) }
        let advanced = official(app)
        XCTAssertEqual(advanced["lastEventBatterID"], incoming)
        XCTAssertEqual(number("battingChangeCount", advanced), 1)
        wait("실제 대타 선수의 원화 준비") {
            let value = self.read("managerBatterPresentation", app)
            return value["batterID"] == incoming && value["preparedKey"] == value["preparationKey"]
        }
        reveal(element("managerBatterSpriteBounds", app), app)
        shot(app, "manager-incoming-batter-live")
        tap(app.buttons["managerSpectatorPrevious"], app, content: false)
        let previous = spectator(app)
        wait("직전 타석은 교체 전 선수의 모습") {
            let view = self.read("managerBatterPresentation", app)
            return view["eventNumber"] == previous["displayedEvent"] && view["preparedKey"] == view["preparationKey"]
                && view["batterID"] == saved["lastEventBatterID"]
        }
        XCTAssertNotEqual(saved["lastEventBatterID"], incoming)
        XCTAssertEqual(official(app), advanced)
        app.terminate(); app.launch(); _ = open(app, manager: manager)
        XCTAssertEqual(official(app), advanced)
        attach(["session": session.uuidString, "before": before, "saved": saved, "actualPA": advanced,
                "previous": previous, "reopened": official(app)], "incoming-batter-appearance")
    }

    @MainActor func testPinchHitterFinishesDisplayThenCancelCommitActualPAReplayAndReopen() {
        let session = UUID(), app = launch("batting-change", session: session); defer { app.terminate() }
        let manager = open(app), before = official(app)
        XCTAssertEqual(before["battingChangePolicy"], "1")
        let unopened = openBatterChange(app, finishCurrent: false)
        XCTAssertEqual(unopened["nextBatterID"], "", "현재 장면이 끝나기 전 다음 타자 이름을 노출하지 않습니다.")
        XCTAssertEqual(unopened["recommended"], "")
        XCTAssertTrue(app.buttons["managerBatterChangeFinishScene"].exists)
        XCTAssertFalse(element("managerBatterChangeOutgoing", app).exists)
        shot(app, "manager-pinch-hitter-before-current-play-finished")
        tap(app.buttons["managerBatterChangeFinishScene"], app)
        wait("교체할 실제 다음 타석 확인") { !self.appHasBatterFinish(app) }
        XCTAssertEqual(official(app), before)
        let state = read("managerBatterChangeState", app), outgoing = state["nextBatterID"] ?? ""
        XCTAssertNotNil(UUID(uuidString: outgoing))
        let candidate = firstBatterOption(app), optionID = candidate.identifier
        let incoming = String(optionID.dropFirst("managerBatterChangeOption-".count))
        XCTAssertNotNil(UUID(uuidString: incoming)); XCTAssertNotEqual(incoming, outgoing)
        XCTAssertEqual(state["recommended"], incoming)
        XCTAssertTrue(candidate.label.contains("추천"))
        XCTAssertFalse(candidate.isSelected)
        XCTAssertFalse(app.buttons["managerBatterChangeConfirm"].isEnabled)
        shot(app, "manager-pinch-hitter-recommended-not-selected")
        tap(candidate, app)
        tap(app.buttons["managerBatterChangeCancel"], app, content: false)
        wait("대타 취소 후 인플레이 복귀") { !app.scrollViews["managerBatterChangeScroll"].exists }
        XCTAssertEqual(official(app), before)
        _ = openBatterChange(app)
        XCTAssertEqual(read("managerBatterChangeState", app)["selected"], "")
        tap(app.buttons[optionID], app)
        shot(app, "manager-pinch-hitter-candidate-comparison")
        tap(app.buttons["managerBatterChangeConfirm"], app, content: false)
        shot(app, "pinch-hitter-confirmed-visit")
        wait("대타 저장 후 인플레이 복귀") { !app.scrollViews["managerBatterChangeScroll"].exists }
        let saved = official(app)
        assertBatterChangeKeepsPA(before, saved)
        XCTAssertEqual(number("revision", saved), number("revision", before) + 1)
        XCTAssertEqual(number("receiptCount", saved), number("receiptCount", before) + 1)
        XCTAssertEqual(saved["lastBattingChangeIncoming"], incoming); XCTAssertEqual(saved["lastBattingChangeOutgoing"], outgoing)
        XCTAssertEqual(number("battingChangeCount", saved), 1)
        tap(app.buttons["managerSpectatorPlayPause"], app, content: false)
        wait("투입 선수의 실제 다음 타석 저장", seconds: 30) { self.number("events", self.official(app)) > self.number("events", saved) }
        if spectator(app)["playing"] == "true" { tap(app.buttons["managerSpectatorPlayPause"], app, content: false) }
        let advanced = official(app)
        XCTAssertEqual(advanced["lastEventBatterID"], incoming)
        XCTAssertEqual(number("battingChangeCount", advanced), 1)
        wait("실제 대타 선수의 원화 준비") {
            let value = self.read("managerBatterPresentation", app)
            return value["batterID"] == incoming && value["preparedKey"] == value["preparationKey"]
        }
        let sprite = element("managerBatterSpriteBounds", app)
        reveal(sprite, app)
        shot(app, "manager-pinch-hitter-actual-incoming-on-field")
        tap(app.buttons["managerSpectatorPrevious"], app, content: false)
        let selected = spectator(app)
        wait("과거 장면의 실제 타자 원화 준비") {
            let value = self.read("managerBatterPresentation", app)
            return value["eventNumber"] == selected["displayedEvent"] && value["preparedKey"] == value["preparationKey"]
        }
        XCTAssertNotEqual(read("managerBatterPresentation", app)["batterID"], incoming)
        XCTAssertEqual(official(app), advanced)
        tap(app.buttons["managerGameInformationOpen"], app, content: false)
        tap(app.buttons["managerGameReload"], app)
        tap(app.buttons["managerGameInformationClose"], app, content: false)
        XCTAssertEqual(official(app), advanced)
        app.terminate(); app.launch(); _ = open(app)
        XCTAssertEqual(official(app), advanced)
        attach(["session": session.uuidString, "manager": manager, "before": before, "boundary": state,
                "saved": saved, "actualIncomingPA": advanced, "reopened": official(app)], "actual-pinch-hitter-next-pa-prefix-and-reopen")
    }

    @MainActor func testPinchHitterFailedSaveRetainsSameIntentAndOneReceipt() {
        let session = UUID(), app = launch("batting-change-failure", session: session); defer { app.terminate() }
        _ = open(app); let before = official(app)
        _ = openBatterChange(app)
        let candidate = firstBatterOption(app), optionID = candidate.identifier
        tap(candidate, app); tap(app.buttons["managerBatterChangeConfirm"], app, content: false)
        XCTAssertTrue(element("managerBatterChangeFailure", app).waitForExistence(timeout: 10))
        let failed = read("managerBatterChangeState", app), commandID = failed["pendingCommandID"] ?? ""
        XCTAssertNotNil(UUID(uuidString: commandID))
        XCTAssertEqual(failed["selected"], String(optionID.dropFirst("managerBatterChangeOption-".count)))
        XCTAssertFalse(app.buttons[optionID].isEnabled)
        XCTAssertFalse(app.buttons["managerSubstitutionPitcherTab"].isEnabled)
        XCTAssertEqual(official(app), before)
        shot(app, "manager-pinch-hitter-write-failure-preserved-selection")
        tap(app.buttons["managerBatterChangeConfirm"], app, content: false)
        wait("같은 대타 요청 재시도 성공") { !app.scrollViews["managerBatterChangeScroll"].exists }
        let saved = official(app)
        assertBatterChangeKeepsPA(before, saved)
        XCTAssertEqual(saved["lastBattingChangeCommandID"], commandID)
        XCTAssertEqual(number("battingChangeCount", saved), 1)
        XCTAssertEqual(number("receiptCount", saved), number("receiptCount", before) + 1)
        XCTAssertEqual(number("revision", saved), number("revision", before) + 1)
        attach(["session": session.uuidString, "before": before, "failed": failed, "saved": saved], "pinch-hitter-same-intent-single-save")
    }

    @MainActor func testLargestPinchHitterComparisonConfirmCancelAndReturnedDockBounds() {
        let session = UUID(), app = launch("batting-change", session: session, large: true); defer { app.terminate() }
        _ = open(app); let before = official(app)
        bounds(app.buttons["managerPitchingOpen"], app)
        _ = openBatterChange(app)
        let candidate = firstBatterOption(app)
        tap(candidate, app)
        for id in ["managerBatterChangeConfirm", "managerBatterChangeCancel"] { bounds(app.buttons[id], app) }
        shot(app, "manager-pinch-hitter-largest-comparison-and-footer")
        tap(app.buttons["managerBatterChangeConfirm"], app, content: false)
        wait("큰 글자 대타 저장 후 복귀") { !app.scrollViews["managerBatterChangeScroll"].exists }
        let saved = official(app)
        assertBatterChangeKeepsPA(before, saved)
        XCTAssertEqual(number("battingChangeCount", saved), 1)
        dockBounds(app); bounds(app.buttons["managerPitchingOpen"], app)
        shot(app, "manager-pinch-hitter-largest-returned-dock")
        attach(["session": session.uuidString, "before": before, "saved": saved], "largest-pinch-hitter-controls-and-single-commit")
    }

}
