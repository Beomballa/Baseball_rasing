import XCTest

final class ManagerMatchFlowTests: XCTestCase {
    @MainActor private func launch(_ scenario: String = "match-ready", session: UUID, large: Bool = false) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-app-entry-verification", "-entry-session", session.uuidString, "-entry-scenario", "empty",
            "-entry-manager-scenario", scenario, "-bm-music-enabled", "NO", "-bm-sound-enabled", "NO",
            "-bm-haptics-enabled", "NO", "-bm-umpire-voice-enabled", "NO"]
        if large { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] }
        app.launch(); return app
    }

    @MainActor private func reveal(_ target: XCUIElement, in app: XCUIApplication) {
        XCTAssertTrue(target.waitForExistence(timeout: 10))
        let scrolls = app.scrollViews.allElementsBoundByIndex
        let actual = scrolls.filter { $0.descendants(matching: .any).matching(identifier: target.identifier).firstMatch.exists }
            .min { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
        guard let scroll = actual ?? scrolls.first else { XCTFail("목표 스크롤 없음: " + target.identifier); return }
        func area() -> CGRect { scroll.frame.intersection(app.frame).insetBy(dx: 4, dy: 4) }
        func visible(_ frame: CGRect, _ viewport: CGRect) -> Bool {
            if frame.height <= viewport.height { return frame.minY >= viewport.minY && frame.maxY <= viewport.maxY }
            let exposed = frame.intersection(viewport)
            return exposed.width >= 44 && exposed.height >= 44 && frame.midY >= viewport.minY + 22 && frame.midY <= viewport.maxY - 22
        }
        let initial = area()
        guard initial.height > 44 else { XCTFail("유효 스크롤 높이 없음"); return }
        let step = min(220, initial.height * 0.4)
        let limit = min(100, max(12, Int((abs(target.frame.midY - initial.midY) / step).rounded(.up)) + 12))
        var trace: [String] = [], unchanged = 0
        for index in 0..<limit {
            let viewport = area(), before = target.frame
            if visible(before, viewport) { break }
            let maximum = min(220, viewport.height * 0.4)
            let distance = max(-maximum, min(maximum, viewport.midY - before.midY))
            let origin = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0))
            let start = origin.withOffset(CGVector(dx: viewport.midX - scroll.frame.minX, dy: viewport.midY - scroll.frame.minY))
            start.press(forDuration: 0.08, thenDragTo: start.withOffset(CGVector(dx: 0, dy: distance)), withVelocity: .slow, thenHoldForDuration: 0.15)
            let after = target.frame
            trace.append("\(index): \(before) / viewport \(viewport) / drag \(distance) / \(after)")
            unchanged = abs(after.minY - before.minY) < 0.5 ? unchanged + 1 : 0
            if unchanged >= 2 { break }
        }
        if !visible(target.frame, area()) || !target.isHittable {
            evidence("target=\(target.identifier) frame=\(target.frame)\nscroll=\(scroll.identifier) \(scroll.frame)\n\(trace.joined(separator: "\n"))\n\(app.debugDescription)", "manager-match-navigation")
            shot(app, "manager-match-navigation-failure")
        }
        XCTAssertTrue(visible(target.frame, area()))
        XCTAssertTrue(target.isHittable)
    }

    @MainActor private func tap(_ target: XCUIElement, in app: XCUIApplication, content: Bool = false) {
        XCTAssertTrue(target.waitForExistence(timeout: 10))
        if content { reveal(target, in: app) }
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true AND hittable == true"), object: target)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 5), .completed)
        XCTAssertTrue(target.isEnabled); XCTAssertTrue(target.isHittable); target.tap()
    }

    @MainActor @discardableResult private func openHome(_ app: XCUIApplication, id: String? = nil) -> String {
        tap(app.buttons["entryManagerMode"], in: app)
        let row = id.map { app.buttons[$0] } ?? app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'managerCareer-'" )).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        let identity = row.identifier
        tap(row, in: app, content: true); tap(app.buttons["managerContinue"], in: app, content: true)
        XCTAssertTrue(app.staticTexts["managerWorldSummary"].waitForExistence(timeout: 10))
        return identity
    }

    @MainActor private func state(_ app: XCUIApplication) -> [String: String] {
        let value = app.staticTexts["managerGameIdentity"]
        XCTAssertTrue(value.waitForExistence(timeout: 10))
        guard let text = value.value as? String, let data = text.data(using: .utf8),
              let result = try? JSONSerialization.jsonObject(with: data) as? [String: String] else {
            XCTFail("저장된 경기 메타데이터 없음"); return [:]
        }
        return result
    }

    private func number(_ key: String, _ value: [String: String]) -> Int { Int(value[key] ?? "") ?? -1 }
    @MainActor private func value(_ element: XCUIElement) -> String { element.value as? String ?? "" }

    @MainActor private func closeGame(_ app: XCUIApplication) {
        tap(app.buttons["managerGameReturn"], in: app)
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: app.scrollViews["managerGameScroll"])
        XCTAssertEqual(XCTWaiter.wait(for: [gone], timeout: 10), .completed)
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND hittable == true"), object: app.buttons["managerReturnToRoster"])
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 10), .completed)
    }

    @MainActor private func finish(_ app: XCUIApplication, stoppingAtFailure: Bool = false) -> [String: String] {
        for _ in 0..<20 {
            let before = state(app)
            if before["complete"] == "true" { return before }
            tap(app.buttons["managerGameNextHalf"], in: app)
            if app.staticTexts["managerGameError"].exists {
                if stoppingAtFailure { return before }
                XCTFail(app.staticTexts["managerGameError"].label); return state(app)
            }
            let after = state(app)
            XCTAssertEqual(number("revision", after), number("revision", before) + 1)
            XCTAssertGreaterThan(number("events", after), number("events", before))
            XCTAssertEqual(after["gameDate"], before["gameDate"])
        }
        XCTFail("정규 9이닝 경기 종료를 확인하지 못했습니다."); return state(app)
    }

    @MainActor private func shot(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot()); attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }
    private func evidence(_ text: String, _ name: String) {
        let attachment = XCTAttachment(string: text); attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }

    @MainActor func testMatchHalfResumeResultsExplicitDatesAndActualStarterRotation() {
        let session = UUID(), app = launch(session: session)
        defer { app.terminate() }
        let manager = openHome(app)
        let fixture = value(app.buttons["managerMatchStart"]), starter = value(app.staticTexts["managerConfirmedStarter"])
        let date = app.staticTexts["managerOpenedDate"].label
        XCTAssertNotNil(UUID(uuidString: fixture)); XCTAssertNotNil(UUID(uuidString: starter))
        XCTAssertFalse(app.buttons["managerAdvanceOneDay"].isEnabled)
        tap(app.buttons["managerMatchStart"], in: app, content: true)
        let begun = state(app)
        XCTAssertEqual(begun["fixtureID"], fixture); XCTAssertEqual(begun["controlledStarterID"], starter)
        XCTAssertEqual(number("events", begun), 0); XCTAssertEqual(begun["complete"], "false")
        tap(app.buttons["managerGameNextHalf"], in: app)
        let checkpoint = state(app)
        XCTAssertEqual(number("half", checkpoint), 1); XCTAssertGreaterThan(number("events", checkpoint), 0)
        closeGame(app)
        XCTAssertFalse(app.buttons["managerWorldPrepare"].isEnabled)
        XCTAssertFalse(app.buttons["managerAdvanceNextGameDate"].isEnabled)
        app.terminate(); app.launch()
        XCTAssertEqual(openHome(app, id: manager), manager)
        tap(app.buttons["managerMatchResume"], in: app, content: true)
        XCTAssertEqual(state(app), checkpoint)
        let completed = finish(app)
        XCTAssertEqual(completed["complete"], "true")
        XCTAssertEqual(number("resultCount", completed), 5); XCTAssertEqual(number("matchCount", completed), 5)
        XCTAssertEqual(completed["completedRevision"], completed["revision"])
        XCTAssertFalse(app.buttons["managerGameNextHalf"].exists)
        tap(app.buttons["managerGameReload"], in: app)
        XCTAssertEqual(state(app), completed)
        shot(app, "manager-match-completed-result")
        let rotation = (completed["controlledRotation"] ?? "").split(separator: ",").map(String.init)
        XCTAssertEqual(rotation.count, 5)
        guard let used = rotation.firstIndex(of: starter) else { XCTFail("실제 선발이 선발진에 없음"); return }
        let expectedNext = rotation[(used + 1) % 5]
        closeGame(app)
        XCTAssertEqual(app.staticTexts["managerOpenedDate"].label, date)
        XCTAssertEqual(value(app.staticTexts["managerNextStarter"]), expectedNext)
        tap(app.buttons["managerMatchResult"], in: app, content: true)
        XCTAssertEqual(state(app), completed)
        closeGame(app)

        let beforeDate = value(app.staticTexts["managerWorldSummary"])
        let tomorrow = value(app.buttons["managerAdvanceOneDay"])
        tap(app.buttons["managerAdvanceOneDay"], in: app)
        tap(app.buttons["managerDateAdvanceCancel"], in: app)
        XCTAssertEqual(value(app.staticTexts["managerWorldSummary"]), beforeDate)
        XCTAssertEqual(app.staticTexts["managerOpenedDate"].label, date)
        tap(app.buttons["managerAdvanceOneDay"], in: app)
        tap(app.buttons["managerConfirmDateAdvance"], in: app)
        XCTAssertEqual(app.staticTexts["managerOpenedDate"].label, "진행일 " + tomorrow)
        let nextDate = value(app.buttons["managerAdvanceNextGameDate"])
        XCTAssertNotEqual(nextDate, tomorrow)
        tap(app.buttons["managerAdvanceNextGameDate"], in: app)
        tap(app.buttons["managerConfirmDateAdvance"], in: app)
        XCTAssertEqual(app.staticTexts["managerOpenedDate"].label, "진행일 " + nextDate)
        XCTAssertFalse(app.buttons["managerMatchStart"].isEnabled)
        XCTAssertEqual(value(app.staticTexts["managerNextStarter"]), expectedNext)
        tap(app.buttons["managerWorldPrepare"], in: app, content: true)
        if !app.buttons["managerLineupUseNextStarter"].exists {
            tap(app.buttons["managerLineupSuggest"], in: app, content: true)
        }
        XCTAssertEqual(value(app.staticTexts["managerLineupNextStarter"]), expectedNext)
        tap(app.buttons["managerLineupUseNextStarter"], in: app, content: true)
        XCTAssertEqual(value(app.buttons["managerLineupStarter"]), expectedNext)
        tap(app.buttons["managerLineupConfirm"], in: app)
        tap(app.buttons["managerWorldReturn"], in: app)
        let dismissed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: app.scrollViews["managerPreparationScroll"])
        XCTAssertEqual(XCTWaiter.wait(for: [dismissed], timeout: 10), .completed)
        XCTAssertEqual(value(app.staticTexts["managerConfirmedStarter"]), expectedNext)
        XCTAssertTrue(app.buttons["managerMatchStart"].isEnabled)
        shot(app, "manager-match-next-date-actual-next-starter")
        evidence("session=\(session)\nmanager=\(manager)\ncheckpoint=\(checkpoint)\ncompleted=\(completed)\nnextStarter=\(expectedNext)\nnextDate=\(nextDate)", "manager-match-actual-identities-and-receipts")
    }

    @MainActor func testFinalResultWriteFailureRetainsStateAndSameCommandRetry() {
        let app = launch("match-write-failure", session: UUID())
        defer { app.terminate() }
        openHome(app); tap(app.buttons["managerMatchStart"], in: app, content: true)
        let previous = finish(app, stoppingAtFailure: true)
        let error = app.staticTexts["managerGameError"]
        XCTAssertTrue(error.waitForExistence(timeout: 5))
        let commandID = value(error)
        XCTAssertNotNil(UUID(uuidString: commandID))
        XCTAssertEqual(state(app), previous)
        XCTAssertEqual(previous["complete"], "false")
        XCTAssertEqual(number("resultCount", previous), 0)
        shot(app, "manager-match-final-write-failure")
        tap(app.buttons["managerGameNextHalf"], in: app)
        let saved = state(app)
        XCTAssertEqual(saved["complete"], "true")
        XCTAssertEqual(saved["lastCommandID"], commandID)
        XCTAssertEqual(number("revision", saved), number("revision", previous) + 1)
        XCTAssertEqual(number("receiptCount", saved), number("receiptCount", previous) + 1)
        XCTAssertEqual(number("resultCount", saved), 5)
        XCTAssertEqual(saved["gameDate"], previous["gameDate"])
        tap(app.buttons["managerGameReload"], in: app)
        XCTAssertEqual(state(app), saved)
        evidence("failedCommand=\(commandID)\nbefore=\(previous)\nafter=\(saved)", "manager-match-final-same-command-retry")
        shot(app, "manager-match-final-retry-once")
    }

    @MainActor func testLargestMatchFixedControlsRealStatsAndStableHomeReturn() {
        let app = launch(session: UUID(), large: true)
        defer { app.terminate() }
        openHome(app)
        tap(app.buttons["managerMatchStart"], in: app, content: true)
        let back = app.buttons["managerGameReturn"], next = app.buttons["managerGameNextHalf"]
        let before = state(app), headerY = back.frame.minY, footerY = next.frame.maxY
        for button in [back, next, app.buttons["managerGameReload"]] {
            XCTAssertGreaterThanOrEqual(button.frame.height, 43.999)
            XCTAssertGreaterThanOrEqual(button.frame.minX, app.frame.minX - 1)
            XCTAssertLessThanOrEqual(button.frame.maxX, app.frame.maxX + 1)
            XCTAssertTrue(button.isHittable)
        }
        tap(next, in: app)
        XCTAssertEqual(number("half", state(app)), 1)
        shot(app, "manager-match-largest-half-inning")
        let pitcher = app.descendants(matching: .any)["managerGamePitcher-" + (before["controlledStarterID"] ?? "")]
        reveal(pitcher, in: app)
        XCTAssertTrue(pitcher.label.contains("ERA 미집계")); XCTAssertTrue(pitcher.label.contains("자책점 미집계"))
        XCTAssertEqual(back.frame.minY, headerY, accuracy: 1); XCTAssertEqual(next.frame.maxY, footerY, accuracy: 1)
        shot(app, "manager-match-largest-actual-stats")
        closeGame(app)
        XCTAssertTrue(app.buttons["managerMatchResume"].exists)
        XCTAssertFalse(app.buttons["managerAdvanceOneDay"].isEnabled)
        reveal(app.buttons["managerMatchResume"], in: app)
        shot(app, "manager-match-largest-stable-home")
    }
}
