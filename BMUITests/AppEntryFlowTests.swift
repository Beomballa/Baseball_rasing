import XCTest

final class AppEntryFlowTests: XCTestCase {
    @MainActor private func launch(_ scenario: String = "list", session: UUID = UUID(), large: Bool = false) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-app-entry-verification", "-entry-session", session.uuidString,
                               "-entry-scenario", scenario, "-bm-music-enabled", "NO", "-bm-sound-enabled", "NO", "-bm-haptics-enabled", "NO"]
        if large { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] }
        app.launch(); return app
    }
    @MainActor private func tap(_ element: XCUIElement, in app: XCUIApplication) {
        XCTAssertTrue(element.waitForExistence(timeout: 10))
        for _ in 0..<6 where !element.isHittable { app.swipeUp() }
        XCTAssertTrue(element.isHittable); element.tap()
    }
    @MainActor private func shot(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot()); attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }
    @MainActor private func entry(_ name: String, in app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'entryPlayer-' AND label CONTAINS %@", name)).firstMatch
    }
    @MainActor func testLockerModesBothActualPlayersBackAndDiskRelaunch() {
        let app = launch(); defer { app.terminate() }
        tap(app.buttons["entryManagerMode"], in: app)
        XCTAssertTrue(app.staticTexts["entryManagerNotice"].waitForExistence(timeout: 8))
        shot(app, "entry-manager-notice")
        tap(app.buttons["entryManagerBack"], in: app)
        shot(app, "entry-mode-locker")
        tap(app.buttons["entryPlayerMode"], in: app)
        XCTAssertFalse(app.buttons["entryContinue"].isEnabled)
        for name in ["EntryBat", "EntryPitch"] {
            let target = entry(name, in: app)
            let targetID = target.identifier
            XCTAssertNotNil(UUID(uuidString: String(targetID.dropFirst("entryPlayer-".count))))
            tap(target, in: app); XCTAssertTrue(target.isSelected)
            shot(app, "entry-selected-" + name)
            tap(app.buttons["entryContinue"], in: app)
            let back = app.buttons["entryReturnToPlayers"]
            XCTAssertTrue(back.waitForExistence(timeout: 15)); XCTAssertEqual(back.value as? String, name)
            shot(app, "entry-home-" + name)
            tap(back, in: app); XCTAssertTrue(entry(name, in: app).isSelected)
            XCTAssertEqual(entry(name, in: app).identifier, targetID)
            shot(app, "entry-returned-" + name)
        }
        tap(app.buttons["entryBackToModes"], in: app)
        tap(app.buttons["entryPlayerMode"], in: app)
        XCTAssertFalse(app.buttons["entryContinue"].isEnabled)
        let before = [entry("EntryBat", in: app).label, entry("EntryPitch", in: app).label]
        let beforeIDs = [entry("EntryBat", in: app).identifier, entry("EntryPitch", in: app).identifier]
        XCTAssertEqual(Set(beforeIDs).count, 2)
        app.terminate(); app.launch()
        tap(app.buttons["entryPlayerMode"], in: app)
        XCTAssertFalse(app.buttons["entryContinue"].isEnabled)
        XCTAssertEqual([entry("EntryBat", in: app).label, entry("EntryPitch", in: app).label], before)
        XCTAssertEqual([entry("EntryBat", in: app).identifier, entry("EntryPitch", in: app).identifier], beforeIDs)
    }
    @MainActor func testEmptyFailureAndRetirementDoNotAutoCreateOrAutoEnter() {
        for scenario in ["empty", "failure", "retired"] {
            let app = launch(scenario); defer { app.terminate() }
            tap(app.buttons["entryPlayerMode"], in: app)
            if scenario == "empty" {
                XCTAssertTrue(app.staticTexts["entryEmptyRoster"].exists)
                XCTAssertTrue(app.buttons["entryCreatePlayer"].exists)
                XCTAssertFalse(app.buttons["entryContinue"].isEnabled)
            } else if scenario == "failure" {
                XCTAssertTrue(app.buttons["entryRetryRoster"].exists)
                XCTAssertFalse(app.buttons["entryCreatePlayer"].exists)
                tap(app.buttons["entryRetryRoster"], in: app)
                XCTAssertFalse(app.buttons["entryContinue"].isEnabled)
            } else {
                let archive = app.descendants(matching: .any).matching(identifier: "entryRetiredRecords").firstMatch
                tap(archive, in: app)
                let record = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'entryArchive-'")).firstMatch
                tap(record, in: app)
                XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "retirementArchive").firstMatch.waitForExistence(timeout: 10))
                tap(app.buttons["entryReturnToPlayers"], in: app)
            }
            shot(app, "entry-state-" + scenario); app.terminate()
        }
    }
    @MainActor func testLargeTextAndMissingOverallStillAllowValidPlayerSelection() {
        let app = launch("unrated", large: true); defer { app.terminate() }
        tap(app.buttons["entryPlayerMode"], in: app)
        let target = entry("EntryBat", in: app)
        XCTAssertTrue(target.label.contains("미기록"))
        tap(target, in: app); shot(app, "entry-largest-missing-overall")
        tap(app.buttons["entryContinue"], in: app)
        XCTAssertTrue(app.buttons["entryReturnToPlayers"].waitForExistence(timeout: 15))
    }
    @MainActor func testApprovedLoadingArtAndStatus() {
        let app = launch("loading"); defer { app.terminate() }
        XCTAssertTrue(app.staticTexts["entryLoadingStatus"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["entryPlayerMode"].exists)
        shot(app, "entry-loading-locker")
    }
}
