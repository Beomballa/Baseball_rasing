import XCTest

final class ManagerPitchingFlowTests: XCTestCase {
    @MainActor private func launch(_ scenario: String, session: UUID, large: Bool = false) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-app-entry-verification", "-entry-session", session.uuidString,
            "-entry-scenario", "empty", "-entry-manager-scenario", scenario,
            "-bm-music-enabled", "NO", "-bm-sound-enabled", "NO", "-bm-haptics-enabled", "NO", "-bm-umpire-voice-enabled", "NO"]
        if large { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] }
        app.launch(); return app
    }

    @MainActor private func element(_ id: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    @MainActor private func reveal(_ target: XCUIElement, in app: XCUIApplication) {
        XCTAssertTrue(target.waitForExistence(timeout: 10))
        func visible(_ frame: CGRect, in area: CGRect) -> Bool {
            if frame.height <= area.height { return frame.minY >= area.minY && frame.maxY <= area.maxY }
            return frame.intersection(area).height >= 44 && area.contains(CGPoint(x: frame.midX, y: frame.midY))
        }
        if target.isHittable && visible(target.frame, in: app.frame.insetBy(dx: 5, dy: 5)) { return }
        let preferred = ["managerPitchingScroll", "managerGameInformationScroll", "managerGameScroll", "managerWorldScroll"]
            .map { app.scrollViews[$0] }
        let scroll = preferred.first {
            $0.exists && $0.frame.intersection(app.frame).height > 44
                && $0.descendants(matching: .any).matching(identifier: target.identifier).firstMatch.exists
        } ?? app.scrollViews.allElementsBoundByIndex.filter {
            $0.frame.intersection(app.frame).height > 44
                && $0.descendants(matching: .any).matching(identifier: target.identifier).firstMatch.exists
        }.min { $0.frame.intersection(app.frame).height < $1.frame.intersection(app.frame).height }
        guard let scroll else {
            evidence(app.debugDescription, "pitching-no-actual-scroll")
            XCTFail("투수 교체 실제 상위 스크롤 없음: " + target.identifier); return
        }
        var trace: [String] = [], unchanged = 0
        for index in 0..<55 {
            let area = scroll.frame.intersection(app.frame).insetBy(dx: 5, dy: 5), before = target.frame
            if target.isHittable && visible(before, in: area) { return }
            let compactAlert = scroll.identifier == "managerPitchingScroll"
            let alignmentDistance = area.midY - before.midY
            // Traverse long candidate lists quickly, then avoid the observed fast-drag overshoot near the target.
            let coarse = compactAlert && abs(alignmentDistance) > area.height * 1.5
            let maximum = coarse ? min(220, area.height * 0.4) : compactAlert ? min(90, area.height * 0.25) : 220
            let distance = max(-maximum, min(maximum, alignmentDistance))
            let slow = compactAlert && !coarse
            let origin = app.coordinate(withNormalizedOffset: .zero)
            // The alert has 12pt content padding; its left 6pt avoids candidate buttons and the right scroll indicator.
            let originX = compactAlert ? scroll.frame.minX + 6 : area.midX
            let start = origin.withOffset(CGVector(dx: originX - app.frame.minX, dy: area.midY - app.frame.minY))
            start.press(forDuration: 0, thenDragTo: start.withOffset(CGVector(dx: 0, dy: distance)), withVelocity: slow ? .slow : .fast, thenHoldForDuration: 0)
            trace.append("\(index) scroll=\(scroll.identifier) \(before) area=\(area) distance=\(alignmentDistance) step=\(distance) velocity=\(slow ? "slow" : "fast") coarse=\(coarse) originX=\(originX) after=\(target.frame)")
            unchanged = abs(target.frame.minY - before.minY) < 0.5 ? unchanged + 1 : 0
            if unchanged >= 3 { break }
        }
        evidence("target=\(target.identifier) frame=\(target.frame)\n\(trace.joined(separator: "\n"))\n\(app.debugDescription)", "pitching-reveal-failure")
        shot(app, "pitching-reveal-failure")
        XCTAssertTrue(target.isHittable)
        XCTAssertTrue(visible(target.frame, in: scroll.frame.intersection(app.frame).insetBy(dx: 5, dy: 5)))
    }

    @MainActor private func tap(_ target: XCUIElement, in app: XCUIApplication, content: Bool = true) {
        XCTAssertTrue(target.waitForExistence(timeout: 10))
        if content { reveal(target, in: app) }
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true AND hittable == true"), object: target)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 5), .completed)
        target.tap()
    }

    @MainActor private func values(_ id: String, in app: XCUIApplication) -> [String: String] {
        let target = element(id, in: app)
        XCTAssertTrue(target.waitForExistence(timeout: 10))
        guard let string = target.value as? String, let data = string.data(using: .utf8),
              let values = try? JSONSerialization.jsonObject(with: data) as? [String: String] else {
            XCTFail("투수 교체 QA 값 없음: " + id); return [:]
        }
        return values
    }

    private func number(_ key: String, _ values: [String: String]) -> Int { Int(values[key] ?? "") ?? -1 }

    @MainActor @discardableResult private func openGame(_ app: XCUIApplication, managerID: String? = nil) -> String {
        let mode = app.buttons["entryManagerMode"]
        XCTAssertTrue(mode.waitForExistence(timeout: 10))
        tap(mode.staticTexts["감독 모드"], in: app, content: false)
        let row = managerID.map { app.buttons[$0] }
            ?? app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'managerCareer-'" )).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10)); let manager = row.identifier
        tap(row, in: app); tap(app.buttons["managerContinue"], in: app)
        XCTAssertTrue(app.staticTexts["managerWorldSummary"].waitForExistence(timeout: 10))
        tap(app.buttons["managerMatchResume"], in: app)
        XCTAssertTrue(app.staticTexts["managerGameIdentity"].waitForExistence(timeout: 10)); return manager
    }

    @MainActor private func state(_ app: XCUIApplication) -> [String: String] { values("managerGameIdentity", in: app) }
    @MainActor private func pitching(_ app: XCUIApplication) -> [String: String] { values("managerPitchingState", in: app) }

    @MainActor private func wait(_ message: String, seconds: Double = 15, _ condition: () -> Bool) {
        let end = ProcessInfo.processInfo.systemUptime + seconds
        while ProcessInfo.processInfo.systemUptime < end {
            if condition() { return }
            RunLoop.current.run(until: Date().addingTimeInterval(0.15))
        }
        XCTAssertTrue(condition(), message)
    }

    @MainActor private func spectator(_ app: XCUIApplication) -> [String: String] {
        values("managerSpectatorState", in: app)
    }

    @MainActor @discardableResult private func openPitching(_ app: XCUIApplication) -> [String: String] {
        tap(app.buttons["managerPitchingOpen"], in: app)
        let alert = element("managerPitchingAlert", in: app)
        XCTAssertTrue(alert.waitForExistence(timeout: 10))
        XCTAssertTrue(alert.descendants(matching: .any).matching(identifier: "managerPitchingScroll").firstMatch.exists)
        XCTAssertLessThan(alert.frame.width, app.frame.width - 12)
        XCTAssertLessThan(alert.frame.height, app.frame.height - 12)
        XCTAssertGreaterThanOrEqual(alert.frame.minX, app.frame.minX)
        XCTAssertLessThanOrEqual(alert.frame.maxX, app.frame.maxX)
        XCTAssertGreaterThanOrEqual(alert.frame.minY, app.frame.minY)
        XCTAssertLessThanOrEqual(alert.frame.maxY, app.frame.maxY)
        XCTAssertFalse(app.buttons["managerSpectatorPlayPause"].isHittable)
        evidence("alert=\(alert.frame) app=\(app.frame)\n" + app.debugDescription, "pitching-inplay-alert-actual-bounds")
        return pitching(app)
    }

    @MainActor private func openInformation(_ app: XCUIApplication) {
        tap(app.buttons["managerGameInformationOpen"], in: app, content: false)
        XCTAssertTrue(app.scrollViews["managerGameInformationScroll"].waitForExistence(timeout: 10))
    }

    @MainActor private func closeInformation(_ app: XCUIApplication) {
        tap(app.buttons["managerGameInformationClose"], in: app, content: false)
        wait("경기 정보 닫힘") { !app.scrollViews["managerGameInformationScroll"].exists }
    }

    @MainActor private func seekLatestWithoutAdvancing(_ app: XCUIApplication) {
        let original = state(app)
        guard number("events", original) > 0 else { return }
        if spectator(app)["replaying"] != "true" {
            tap(app.buttons["managerSpectatorPrevious"], in: app, content: false)
        }
        XCTAssertEqual(spectator(app)["replaying"], "true")
        let latest = app.buttons["managerSpectatorNextHalf"]
        XCTAssertTrue(latest.label.contains("최신으로"))
        tap(latest, in: app, content: false)
        wait("다시보기에서 최신 표시로만 복귀") {
            self.spectator(app)["replaying"] == "false" && self.spectator(app)["finished"] == "true"
        }
        XCTAssertEqual(state(app), original, "최신 표시 복귀로 반이닝을 새로 진행하지 않습니다.")
    }

    @MainActor private func advanceDefensiveHalf(_ app: XCUIApplication) -> [String: String] {
        seekLatestWithoutAdvancing(app)
        let before = state(app)
        tap(app.buttons["managerSpectatorSpeed-4"], in: app, content: false)
        tap(app.buttons["managerSpectatorPlayPause"], in: app, content: false)
        wait("실제 타석 관전 뒤 반이닝 정지", seconds: 120) {
            let current = self.state(app)
            return self.number("half", current) > self.number("half", before)
                && self.spectator(app)["playing"] == "false"
        }
        return state(app)
    }

    @MainActor private func closeEditor(_ app: XCUIApplication) {
        tap(app.buttons["managerPitchingCancel"], in: app, content: false)
        waitForEditorDismissal(app)
    }

    @MainActor private func waitForEditorDismissal(_ app: XCUIApplication) {
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: app.scrollViews["managerPitchingScroll"])
        XCTAssertEqual(XCTWaiter.wait(for: [gone], timeout: 10), .completed)
    }

    @MainActor private func bounds(_ target: XCUIElement, in app: XCUIApplication, content: Bool = true) {
        if content { reveal(target, in: app) }
        XCTAssertTrue(target.isHittable)
        XCTAssertGreaterThanOrEqual(target.frame.width, 43.5); XCTAssertGreaterThanOrEqual(target.frame.height, 43.5)
        XCTAssertGreaterThanOrEqual(target.frame.minX, app.frame.minX - 0.5)
        XCTAssertLessThanOrEqual(target.frame.maxX, app.frame.maxX + 0.5)
        evidence("target=\(target.identifier) frame=\(target.frame) app=\(app.frame)", "pitching-touch-bounds")
    }

    @MainActor private func shot(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot()); attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }

    private func evidence(_ text: String, _ name: String) {
        let attachment = XCTAttachment(string: text); attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }

    private func attach(_ data: [String: Any], _ name: String) {
        guard let encoded = try? JSONSerialization.data(withJSONObject: data, options: [.sortedKeys]),
              let text = String(data: encoded, encoding: .utf8) else { XCTFail("투수 교체 원문 직렬화 실패"); return }
        evidence(text, name)
    }

    @MainActor func testCancelFailedChangeSameIntentRetryActualRelieverAndReopen() {
        let session = UUID(), app = launch("pitching-failure", session: session)
        defer { app.terminate() }
        let manager = openGame(app), before = state(app)
        let initial = openPitching(app)
        XCTAssertEqual(before["pitchingPolicy"], "1"); XCTAssertEqual(initial["canChange"], "true")
        let bullpen = (initial["bullpen"] ?? "").split(separator: ",").map(String.init)
        let rotation = Set((initial["rotation"] ?? "").split(separator: ",").map(String.init))
        XCTAssertEqual(bullpen.count, 7); XCTAssertEqual(rotation.count, 5)
        XCTAssertTrue(rotation.isDisjoint(with: Set(bullpen)))
        guard let incoming = (initial["available"] ?? "").split(separator: ",").first.map(String.init) else {
            XCTFail("실제 미사용 불펜 없음"); return
        }
        XCTAssertNotNil(UUID(uuidString: incoming))
        let options = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'managerPitchingOption-'"))
        XCTAssertEqual(options.count, 7)
        XCTAssertFalse(app.buttons["managerPitchingConfirm"].isEnabled)
        tap(app.buttons["managerPitchingOption-" + incoming], in: app)
        XCTAssertTrue(element("managerPitchingAlert", in: app).exists, "후보 선택만으로 알림창이 닫히지 않습니다.")
        XCTAssertEqual(pitching(app), initial)
        XCTAssertTrue(app.buttons["managerPitchingOption-" + incoming].isSelected)
        XCTAssertTrue(element("managerPitchingSelection", in: app).exists)
        shot(app, "pitching-inplay-alert-selected-before-cancel")
        closeEditor(app)
        XCTAssertEqual(state(app), before)
        _ = openPitching(app)
        tap(app.buttons["managerPitchingOption-" + incoming], in: app)
        tap(app.buttons["managerPitchingConfirm"], in: app, content: false)
        let error = app.staticTexts["managerPitchingError"]
        XCTAssertTrue(error.waitForExistence(timeout: 10))
        XCTAssertTrue(element("managerPitchingAlert", in: app).exists)
        let failedID = error.value as? String ?? ""
        XCTAssertNotNil(UUID(uuidString: failedID))
        let failed = pitching(app)
        XCTAssertEqual(failed["pendingCommandID"], failedID)
        XCTAssertTrue(app.buttons["managerPitchingOption-" + incoming].isSelected)
        XCTAssertTrue(element("managerPitchingSelection", in: app).exists)
        for key in ["revision", "gameDate", "currentPitcherID", "changes", "events", "rngState", "half", "homeScore", "awayScore", "receiptCount"] {
            XCTAssertEqual(failed[key], initial[key], key)
        }
        XCTAssertTrue(app.buttons["managerPitchingConfirm"].isEnabled)
        shot(app, "pitching-inplay-alert-save-failure-preserved")
        tap(app.buttons["managerPitchingConfirm"], in: app, content: false)
        shot(app, "pitching-confirmed-visit")
        waitForEditorDismissal(app)
        let saved = state(app)
        XCTAssertEqual(saved["lastCommandID"], failedID)
        XCTAssertEqual(number("revision", saved), number("revision", before) + 1)
        XCTAssertEqual(number("receiptCount", saved), number("receiptCount", before) + 1)
        XCTAssertEqual(saved["controlledPitcherID"], incoming)
        XCTAssertEqual(number("manualChangeCount", saved), number("manualChangeCount", before) + 1)
        for key in ["events", "rngState", "half", "homeScore", "awayScore", "gameDate", "controlledStarterID", "controlledRotation"] {
            XCTAssertEqual(saved[key], before[key], key)
        }
        let changed = openPitching(app)
        XCTAssertEqual(changed["canChange"], "false")
        closeEditor(app)
        openInformation(app)
        tap(app.buttons["managerGameReload"], in: app)
        closeInformation(app)
        XCTAssertEqual(state(app), saved)
        shot(app, "pitching-change-saved-current-reliever")
        app.terminate(); app.launch()
        XCTAssertEqual(openGame(app, managerID: manager), manager)
        XCTAssertEqual(state(app), saved)
        let advanced = advanceDefensiveHalf(app)
        XCTAssertEqual(advanced["controlledPitcherID"], incoming)
        XCTAssertGreaterThan(number("controlledPitcherPitches", advanced), 0)
        XCTAssertGreaterThan(number("events", advanced), number("events", saved))
        XCTAssertEqual(advanced["controlledStarterID"], before["controlledStarterID"])
        XCTAssertEqual(advanced["controlledRotation"], before["controlledRotation"])
        openInformation(app)
        tap(element("managerGamePlayerRecordsToggle", in: app), in: app)
        let row = element("managerGamePitcher-" + incoming, in: app)
        reveal(row, in: app); XCTAssertTrue(row.label.contains("ERA 미집계"))
        shot(app, "pitching-change-actual-reliever-pitches")
        attach(["session": session.uuidString, "manager": manager, "incomingPitcherID": incoming,
            "failedCommandID": failedID, "before": before, "initialPitching": initial,
            "failure": failed, "saved": saved, "advanced": advanced], "pitching-manual-retry-and-actual-identities")
    }

    @MainActor func testLargestBullpenConfirmationBoundsAndOpponentAIUsesSavedPitcher() {
        let session = UUID(), app = launch("pitching", session: session, large: true)
        defer { app.terminate() }
        let manager = openGame(app), before = state(app)
        bounds(app.buttons["managerPitchingOpen"], in: app, content: false)
        let initial = openPitching(app)
        XCTAssertEqual(initial["canChange"], "true")
        guard let incoming = (initial["available"] ?? "").split(separator: ",").first.map(String.init) else {
            XCTFail("큰 글자 실제 불펜 없음"); return
        }
        let option = app.buttons["managerPitchingOption-" + incoming]
        bounds(option, in: app)
        tap(option, in: app)
        XCTAssertTrue(element("managerPitchingAlert", in: app).exists)
        for target in [app.buttons["managerPitchingConfirm"], app.buttons["managerPitchingCancel"]] {
            bounds(target, in: app, content: false)
        }
        shot(app, "pitching-largest-inplay-alert-selected-confirm-and-cancel")
        closeEditor(app)
        XCTAssertEqual(state(app), before)
        _ = openPitching(app)
        tap(option, in: app)
        tap(app.buttons["managerPitchingConfirm"], in: app, content: false)
        waitForEditorDismissal(app)
        let changed = state(app)
        XCTAssertEqual(changed["controlledPitcherID"], incoming)
        XCTAssertEqual(changed["controlledStarterID"], before["controlledStarterID"])
        XCTAssertEqual(changed["controlledRotation"], before["controlledRotation"])
        _ = advanceDefensiveHalf(app)
        tap(app.buttons["managerSpectatorPlayPause"], in: app, content: false)
        wait("실제 상대 AI 구원 투수", seconds: 30) { self.number("aiChangeCount", self.state(app)) >= 1 }
        if spectator(app)["playing"] == "true" { tap(app.buttons["managerSpectatorPlayPause"], in: app, content: false) }
        seekLatestWithoutAdvancing(app)
        let advanced = state(app)
        XCTAssertGreaterThanOrEqual(number("aiChangeCount", advanced), 1)
        XCTAssertEqual(advanced["lastAIReason"], "workload")
        XCTAssertNotNil(UUID(uuidString: advanced["lastAIIncomingPitcherID"] ?? ""))
        XCTAssertNotEqual(advanced["lastAIIncomingPitcherID"], advanced["lastAIOutgoingPitcherID"])
        XCTAssertEqual(advanced["controlledPitcherID"], incoming)
        XCTAssertGreaterThan(number("controlledPitcherPitches", advanced), 0)
        _ = openPitching(app)
        tap(element("managerPitchingDetailsToggle", in: app), in: app)
        reveal(element("managerPitchingOpponent", in: app), in: app)
        shot(app, "pitching-largest-actual-ai-reliever-and-workload")
        attach(["session": session.uuidString, "manager": manager, "incomingPitcherID": incoming,
            "before": before, "initialPitching": initial, "changed": changed, "advanced": advanced], "pitching-largest-actual-ai-and-bounds")
    }
}
