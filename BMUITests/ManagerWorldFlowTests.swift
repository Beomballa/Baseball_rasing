import XCTest

final class ManagerWorldFlowTests: XCTestCase {
    @MainActor private func launch(_ scenario: String = "list", session: UUID, large: Bool = false) -> XCUIApplication {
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
        for _ in 0..<12 where !element.isHittable {
            let scroll = app.scrollViews["managerWorldScroll"]
            if scroll.exists { scroll.swipeUp() } else { app.swipeUp() }
        }
        XCTAssertTrue(element.isHittable); element.tap()
    }

    @MainActor private func row(_ club: String, in app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'managerCareer-' AND label CONTAINS %@", club)).firstMatch
    }

    @MainActor private func shot(_ app: XCUIApplication, _ name: String) {
        let evidence = XCTAttachment(screenshot: app.screenshot()); evidence.name = name; evidence.lifetime = .keepAlways; add(evidence)
    }

    @MainActor private func assertHomeWidth(_ app: XCUIApplication) {
        for element in [app.buttons["managerReturnToRoster"], app.staticTexts["managerOpenedClub"],
                        app.staticTexts["managerOpenedDate"], app.staticTexts["managerNextFixture"],
                        app.buttons["managerWorldPrepare"], app.buttons["managerWorld-roster"]] {
            XCTAssertTrue(element.exists)
            XCTAssertGreaterThanOrEqual(element.frame.minX, app.frame.minX - 1)
            XCTAssertLessThanOrEqual(element.frame.maxX, app.frame.maxX + 1)
        }
    }

    @MainActor private func open(_ club: String, in app: XCUIApplication, date: String = "2026-04-01") -> String {
        let target = row(club, in: app); tap(target, in: app)
        let managerID = target.identifier
        tap(app.buttons["managerContinue"], in: app)
        XCTAssertTrue(app.staticTexts["managerWorldSummary"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.staticTexts["managerOpenedClub"].label, club)
        XCTAssertEqual(app.staticTexts["managerOpenedDate"].label, "진행일 " + date)
        XCTAssertTrue(app.staticTexts["managerWorldSummary"].label.contains("26명"))
        XCTAssertTrue(app.staticTexts["managerWorldSummary"].label.contains("30경기"))
        XCTAssertEqual(app.buttons["managerReturnToRoster"].value as? String, managerID.replacingOccurrences(of: "managerCareer-", with: ""))
        return app.staticTexts["managerWorldSummary"].value as? String ?? ""
    }

    @MainActor func testActualWorldHomeRosterScheduleBothManagersAndDiskRelaunch() {
        let session = UUID(); let app = launch(session: session); defer { app.terminate() }
        tap(app.buttons["entryManagerMode"], in: app)
        let firstID = row("서울 스타즈", in: app).identifier
        let secondID = row("수원 기어즈", in: app).identifier
        XCTAssertNotEqual(firstID, secondID)
        let a = open("서울 스타즈", in: app); XCTAssertFalse(a.isEmpty)
        let fixtureID = app.staticTexts["managerNextFixture"].value as? String
        XCTAssertNotNil(fixtureID); XCTAssertFalse(fixtureID?.isEmpty ?? true)
        shot(app, "manager-world-A-main")
        assertHomeWidth(app)
        tap(app.buttons["managerWorldPrepare"], in: app)
        XCTAssertEqual(app.staticTexts["managerPreparedFixture"].value as? String, fixtureID)
        tap(app.buttons["managerWorldReturn"], in: app)
        tap(app.buttons["managerWorld-roster"], in: app)
        XCTAssertEqual(app.staticTexts["managerRosterCount"].label, "26명 · 투수 12명 · 야수 14명")
        let rosterIDs = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'managerWorldPlayer-'"))
        XCTAssertTrue(rosterIDs.firstMatch.waitForExistence(timeout: 10))
        let firstPlayer = rosterIDs.element(boundBy: 0).identifier
        shot(app, "manager-world-actual-roster")
        tap(app.buttons["managerWorldReturn"], in: app)
        tap(app.buttons["managerWorld-season"], in: app)
        XCTAssertTrue(app.staticTexts["managerSeasonCount"].label.contains("30경기"))
        XCTAssertEqual(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'managerWorldFixture-'" )).count, 30)
        shot(app, "manager-world-saved-schedule")
        tap(app.buttons["managerWorldReturn"], in: app)
        tap(app.buttons["managerReturnToRoster"], in: app)
        let b = open("수원 기어즈", in: app); XCTAssertNotEqual(a, b)
        tap(app.buttons["managerReturnToRoster"], in: app)
        app.terminate(); app.launch()
        tap(app.buttons["entryManagerMode"], in: app)
        XCTAssertEqual(row("서울 스타즈", in: app).identifier, firstID)
        XCTAssertEqual(row("수원 기어즈", in: app).identifier, secondID)
        XCTAssertEqual(open("서울 스타즈", in: app), a)
        XCTAssertEqual(app.staticTexts["managerNextFixture"].value as? String, fixtureID)
        tap(app.buttons["managerWorld-roster"], in: app)
        XCTAssertTrue(app.descendants(matching: .any)[firstPlayer].exists)
        let evidence = XCTAttachment(string: "session=\(session)\nmanagerA=\(firstID)\nmanagerB=\(secondID)\nworldA=\(a)\nworldB=\(b)\nfixture=\(fixtureID ?? "missing")\nfirstPlayer=\(firstPlayer)")
        evidence.name = "world-disk-relaunch-identities"; evidence.lifetime = .keepAlways; add(evidence)
    }

    @MainActor func testWorldInitialSaveFailureRetryAndCorruptFileStaySeparate() {
        let session = UUID(); let app = launch("world-write-failure", session: session); defer { app.terminate() }
        tap(app.buttons["entryManagerMode"], in: app)
        tap(row("서울 스타즈", in: app), in: app)
        tap(app.buttons["managerContinue"], in: app)
        XCTAssertTrue(app.staticTexts["managerWorldError"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.staticTexts["managerOpenedDate"].label, "진행일 조회 실패")
        XCTAssertFalse(app.staticTexts["managerWorldSummary"].exists)
        shot(app, "manager-world-write-failure")
        tap(app.buttons["managerWorldRetry"], in: app)
        XCTAssertTrue(app.staticTexts["managerWorldSummary"].waitForExistence(timeout: 10))
        let identity = app.staticTexts["managerWorldSummary"].value as? String
        app.terminate(); app.launch()
        tap(app.buttons["entryManagerMode"], in: app)
        XCTAssertEqual(open("서울 스타즈", in: app), identity)
        app.terminate()
        let broken = launch("world-corrupt", session: UUID()); defer { broken.terminate() }
        tap(broken.buttons["entryManagerMode"], in: broken)
        tap(row("서울 스타즈", in: broken), in: broken)
        tap(broken.buttons["managerContinue"], in: broken)
        XCTAssertTrue(broken.staticTexts["managerWorldError"].waitForExistence(timeout: 10))
        let message = broken.staticTexts["managerWorldError"].label
        tap(broken.buttons["managerWorldRetry"], in: broken)
        XCTAssertEqual(broken.staticTexts["managerWorldError"].label, message)
        XCTAssertFalse(broken.staticTexts["managerWorldSummary"].exists)
        shot(broken, "manager-world-corrupt-preserved")
        tap(broken.buttons["managerReturnToRoster"], in: broken)
        XCTAssertFalse(open("수원 기어즈", in: broken).isEmpty)
    }

    @MainActor func testWorldLargeTextReadOnlyMenusAndReturn() {
        let app = launch("world-rest-day", session: UUID(), large: true); defer { app.terminate() }
        tap(app.buttons["entryManagerMode"], in: app)
        let identity = open("서울 스타즈", in: app, date: "2026-04-02")
        XCTAssertEqual(app.staticTexts["managerFixtureHeading"].label, "다음 경기")
        XCTAssertTrue(app.staticTexts["managerNextFixture"].label.contains("2026-04-07"))
        shot(app, "manager-world-largest-A")
        assertHomeWidth(app)
        for key in ["training", "market", "roster", "season"] {
            tap(app.buttons["managerWorld-" + key], in: app)
            XCTAssertTrue(app.staticTexts["managerWorldPageTitle"].waitForExistence(timeout: 5))
            XCTAssertGreaterThanOrEqual(app.buttons["managerWorldReturn"].frame.height, 43.999)
            tap(app.buttons["managerWorldReturn"], in: app)
            XCTAssertEqual(app.staticTexts["managerWorldSummary"].value as? String, identity)
            XCTAssertEqual(app.staticTexts["managerOpenedDate"].label, "진행일 2026-04-02")
        }
        tap(app.buttons["managerReturnToRoster"], in: app)
        XCTAssertTrue(row("서울 스타즈", in: app).isSelected)
    }
}
