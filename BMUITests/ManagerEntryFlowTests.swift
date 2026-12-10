import XCTest

final class ManagerEntryFlowTests: XCTestCase {
    @MainActor private func launch(_ scenario: String = "empty", session: UUID = UUID(), large: Bool = false) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-app-entry-verification", "-entry-session", session.uuidString, "-entry-scenario", "list",
                               "-entry-manager-scenario", scenario, "-bm-music-enabled", "NO", "-bm-sound-enabled", "NO",
                               "-bm-haptics-enabled", "NO", "-bm-umpire-voice-enabled", "NO"]
        if large { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] }
        app.launch(); return app
    }

    @MainActor private func tap(_ element: XCUIElement, in app: XCUIApplication) {
        XCTAssertTrue(element.waitForExistence(timeout: 10))
        let roster = app.scrollViews["managerRosterScroll"]
        if roster.exists, roster.descendants(matching: .any).matching(identifier: element.identifier).firstMatch.exists {
            for _ in 0..<15 {
                let viewport = roster.frame.intersection(app.frame), frame = element.frame
                if element.isHittable && viewport.contains(frame) { break }
                let step = min(viewport.height * 0.27, 126)
                let movement = max(-step, min(step, viewport.midY - frame.midY))
                let start = roster.coordinate(withNormalizedOffset: CGVector(dx: 0.48, dy: 0.5))
                start.press(forDuration: 0.06, thenDragTo: start.withOffset(CGVector(dx: 0, dy: movement)),
                            withVelocity: .slow, thenHoldForDuration: 0.05)
            }
            XCTAssertTrue(roster.frame.intersection(app.frame).contains(element.frame))
            XCTAssertGreaterThanOrEqual(element.frame.height, 44)
        } else {
            for _ in 0..<10 where !element.isHittable { app.swipeUp() }
        }
        XCTAssertTrue(element.isHittable); element.tap()
    }

    @MainActor private func shot(_ app: XCUIApplication, _ name: String) {
        let evidence = XCTAttachment(screenshot: app.screenshot()); evidence.name = name; evidence.lifetime = .keepAlways; add(evidence)
    }

    @MainActor private func rows(_ app: XCUIApplication) -> XCUIElementQuery {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'managerCareer-'"))
    }

    @MainActor private func row(_ team: String, in app: XCUIApplication) -> XCUIElement {
        rows(app).matching(NSPredicate(format: "label CONTAINS %@", team)).firstMatch
    }

    @MainActor private func prepare(_ name: String, club: String, in app: XCUIApplication) {
        let field = app.textFields["managerName"]
        tap(field, in: app); field.typeText(name)
        tap(app.buttons["입력 완료"], in: app)
        let target = app.buttons["managerClub-" + club]
        let scroll = app.scrollViews["managerCreationScroll"]
        XCTAssertTrue(target.waitForExistence(timeout: 8))
        XCTAssertTrue(scroll.exists)
        for _ in 0..<8 {
            let top = max(scroll.frame.minY, app.buttons["managerCloseCreation"].frame.maxY) + 8
            let bottom = min(scroll.frame.maxY, app.frame.maxY - 44) - 8
            if target.isHittable && target.frame.minY >= top && target.frame.maxY <= bottom { break }
            if target.frame.minY < top { scroll.swipeDown() } else { scroll.swipeUp() }
        }
        XCTAssertGreaterThanOrEqual(target.frame.minY, max(scroll.frame.minY, app.buttons["managerCloseCreation"].frame.maxY) + 8)
        XCTAssertLessThanOrEqual(target.frame.maxY, min(scroll.frame.maxY, app.frame.maxY - 44) - 8)
        target.tap()
        let applied = XCTNSPredicateExpectation(predicate: NSPredicate(format: "selected == true"), object: target)
        let result = XCTWaiter.wait(for: [applied], timeout: 3)
        if result != .completed {
            let evidence = XCTAttachment(string: app.debugDescription); evidence.name = "manager-club-selection-failure-AX"
            evidence.lifetime = .keepAlways; add(evidence); shot(app, "manager-club-selection-failure")
        }
        XCTAssertEqual(result, .completed)
        tap(app.buttons["managerReviewCreation"], in: app)
        XCTAssertTrue(app.buttons["감독 생성 확정"].waitForExistence(timeout: 5))
    }

    @MainActor func testManagerCreationCancellationTwoIdentitiesCapAndDiskRelaunchPreservePlayers() {
        let app = launch(); defer { app.terminate() }
        tap(app.buttons["entryPlayerMode"], in: app)
        let playerQuery = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'entryPlayer-'"))
        XCTAssertEqual(playerQuery.count, 2)
        let playerIDs = playerQuery.allElementsBoundByIndex.map(\.identifier)
        let playerLabels = playerQuery.allElementsBoundByIndex.map(\.label)
        tap(app.buttons["entryBackToModes"], in: app)
        tap(app.buttons["entryManagerMode"].staticTexts["감독 모드"], in: app)
        XCTAssertTrue(app.staticTexts["managerEmptyRoster"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["managerContinue"].exists)
        XCTAssertTrue(app.buttons["managerBackupOpen"].isHittable)
        XCTAssertEqual(app.buttons["managerBackupOpen"].label, "백업에서 복원")
        XCTAssertTrue(app.staticTexts["managerCapacity"].label.contains("0개"))
        shot(app, "manager-v18-zero-slots")
        tap(app.buttons["managerCreate"], in: app)
        prepare("취소감독", club: "pro-stars", in: app)
        tap(app.buttons["취소"], in: app)
        tap(app.buttons["managerCloseCreation"], in: app)
        XCTAssertEqual(rows(app).count, 0)
        var identities: [String] = []
        for (club, teamName) in [("pro-stars", "서울 스타즈"), ("pro-gears", "수원 기어즈")] {
            tap(app.buttons["managerCreate"], in: app)
            prepare("한지훈", club: club, in: app)
            tap(app.buttons["감독 생성 확정"], in: app)
            let target = row(teamName, in: app)
            XCTAssertTrue(target.waitForExistence(timeout: 10)); XCTAssertTrue(target.isSelected)
            XCTAssertFalse(target.label.contains("오버롤")); XCTAssertTrue(target.label.contains("2026-04-01"))
            let id = target.identifier; identities.append(id)
            XCTAssertEqual(rows(app).count, identities.count)
            XCTAssertEqual(app.buttons["managerCreate"].exists, identities.count == 1)
            XCTAssertTrue(app.buttons["managerBackupOpen"].exists)
            XCTAssertTrue(app.staticTexts["managerCapacity"].label.contains("\(identities.count)개"))
            XCTAssertEqual(app.buttons["managerContinue"].label, "한지훈 계속하기")
            if identities.count == 1 { shot(app, "manager-v18-one-slot-selected") }
            tap(app.buttons["managerContinue"], in: app)
            XCTAssertTrue(app.staticTexts["managerOpenedName"].waitForExistence(timeout: 8))
            XCTAssertEqual(app.staticTexts["managerOpenedName"].label, "한지훈 감독")
            XCTAssertEqual(app.staticTexts["managerOpenedClub"].label, teamName)
            XCTAssertEqual(app.staticTexts["managerOpenedDate"].label, "진행일 2026-04-01")
            let back = app.buttons["managerReturnToRoster"]
            XCTAssertEqual(back.value as? String, String(id.dropFirst("managerCareer-".count)))
            tap(back, in: app)
            XCTAssertTrue(row(teamName, in: app).isSelected)
            XCTAssertEqual(row(teamName, in: app).identifier, id)
        }
        XCTAssertEqual(Set(identities).count, 2)
        XCTAssertFalse(app.buttons["managerCreate"].exists)
        XCTAssertTrue(app.buttons["managerContinue"].isEnabled)
        shot(app, "manager-two-actual-careers")
        app.terminate(); app.launch()
        tap(app.buttons["entryManagerMode"].staticTexts["감독 모드"], in: app)
        XCTAssertFalse(app.buttons["managerContinue"].exists)
        XCTAssertEqual(rows(app).allElementsBoundByIndex.map(\.identifier), identities)
        XCTAssertTrue(app.buttons["managerBackupOpen"].exists)
        XCTAssertFalse(app.buttons["managerCreate"].exists)
        tap(app.buttons["managerBackToModes"], in: app)
        tap(app.buttons["entryPlayerMode"], in: app)
        XCTAssertEqual(playerQuery.allElementsBoundByIndex.map(\.identifier), playerIDs)
        XCTAssertEqual(playerQuery.allElementsBoundByIndex.map(\.label), playerLabels)
    }

    @MainActor func testManagerWriteFailureKeepsDraftThenRetryAndReopenUseOneIdentity() {
        let app = launch("write-failure"); defer { app.terminate() }
        tap(app.buttons["entryManagerMode"].staticTexts["감독 모드"], in: app)
        tap(app.buttons["managerCreate"], in: app)
        prepare("재시도감독", club: "pro-crowns", in: app)
        tap(app.buttons["감독 생성 확정"], in: app)
        XCTAssertTrue(app.staticTexts["managerCreationError"].waitForExistence(timeout: 8))
        XCTAssertEqual(app.textFields["managerName"].value as? String, "재시도감독")
        XCTAssertTrue(app.buttons["managerClub-pro-crowns"].isSelected)
        XCTAssertEqual(rows(app).count, 0)
        shot(app, "manager-save-failure")
        tap(app.buttons["managerReviewCreation"], in: app)
        tap(app.buttons["감독 생성 확정"], in: app)
        let target = row("전주 크라운즈", in: app)
        XCTAssertTrue(target.waitForExistence(timeout: 10)); XCTAssertTrue(target.isSelected)
        let id = target.identifier
        XCTAssertEqual(rows(app).count, 1)
        app.terminate(); app.launch()
        tap(app.buttons["entryManagerMode"].staticTexts["감독 모드"], in: app)
        XCTAssertEqual(rows(app).count, 1); XCTAssertEqual(row("전주 크라운즈", in: app).identifier, id)
        XCTAssertFalse(app.buttons["managerContinue"].exists)
    }

    @MainActor func testManagerUnreadableRosterLocksCreationAndLargeTextRealCreationRemainsReachable() {
        let bad = launch("failure"); defer { bad.terminate() }
        tap(bad.buttons["entryManagerMode"].staticTexts["감독 모드"], in: bad)
        XCTAssertTrue(bad.staticTexts["managerRosterFailure"].waitForExistence(timeout: 8))
        XCTAssertFalse(bad.buttons["managerCreate"].exists)
        XCTAssertFalse(bad.buttons["managerContinue"].exists)
        tap(bad.buttons["managerRetryRoster"], in: bad)
        XCTAssertTrue(bad.staticTexts["managerRosterFailure"].exists)
        shot(bad, "manager-unreadable-roster"); bad.terminate()
        let large = launch(large: true); defer { large.terminate() }
        tap(large.buttons["entryManagerMode"].staticTexts["감독 모드"], in: large)
        XCTAssertFalse(large.buttons["managerContinue"].exists)
        XCTAssertTrue(large.buttons["managerBackupOpen"].exists)
        shot(large, "manager-v18-largest-empty")
        tap(large.buttons["managerCreate"], in: large)
        prepare("큰글자감독", club: "pro-harbors", in: large)
        tap(large.buttons["감독 생성 확정"], in: large)
        let target = row("인천 하버스", in: large)
        XCTAssertTrue(target.waitForExistence(timeout: 10)); XCTAssertTrue(target.isSelected)
        shot(large, "manager-largest-text")
        tap(large.buttons["managerContinue"], in: large)
        XCTAssertTrue(large.buttons["managerReturnToRoster"].waitForExistence(timeout: 8))
    }
}
