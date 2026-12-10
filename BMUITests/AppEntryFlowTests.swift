import XCTest

final class AppEntryFlowTests: XCTestCase {
    @MainActor private func launch(_ scenario: String = "list", session: UUID = UUID(), large: Bool = false,
                                  extraArguments: [String] = []) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-app-entry-verification", "-entry-session", session.uuidString,
                               "-entry-scenario", scenario, "-bm-music-enabled", "NO", "-bm-sound-enabled", "NO", "-bm-haptics-enabled", "NO", "-bm-umpire-voice-enabled", "NO"]
        if large { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] }
        app.launchArguments += extraArguments
        app.launch(); return app
    }
    @MainActor private func tap(_ element: XCUIElement, in app: XCUIApplication) {
        XCTAssertTrue(element.waitForExistence(timeout: 10))
        for _ in 0..<8 {
            let top = max(app.frame.minY, app.navigationBars.firstMatch.exists ? app.navigationBars.firstMatch.frame.maxY : app.frame.minY) + 8
            let bottom = app.frame.maxY - 44
            if element.isHittable && element.frame.midY > top && element.frame.midY < bottom { break }
            if element.frame.midY <= top { app.swipeDown() } else { app.swipeUp() }
        }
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
        tap(app.buttons["entryManagerMode"].staticTexts["감독 모드"], in: app)
        XCTAssertTrue(app.staticTexts["managerRosterHeading"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["managerContinue"].exists)
        shot(app, "entry-manager-empty-roster")
        tap(app.buttons["managerBackToModes"], in: app)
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

    @MainActor private func prepareNewPlayer(_ name: String, in app: XCUIApplication) {
        let field = app.textFields["playerName"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        tap(field, in: app); field.typeText(name)
        tap(app.buttons["입력 완료"], in: app)
        let randomSchool = app.buttons["randomSchool"]
        let scroll = app.scrollViews["creationScroll"]
        for _ in 0..<8 {
            let top = app.buttons["creationSection-review"].frame.maxY + 8
            let bottom = app.buttons["creationNext-information"].frame.minY - 8
            if randomSchool.isHittable && randomSchool.frame.midY > top && randomSchool.frame.midY < bottom { break }
            if randomSchool.frame.midY <= top { scroll.swipeDown() } else { scroll.swipeUp() }
        }
        XCTAssertGreaterThan(randomSchool.frame.midY, app.buttons["creationSection-review"].frame.maxY + 8)
        XCTAssertLessThan(randomSchool.frame.midY, app.buttons["creationNext-information"].frame.minY - 8)
        randomSchool.tap()
        let applied = XCTNSPredicateExpectation(predicate: NSPredicate(format: "NOT (label CONTAINS %@)", "학교 선택"),
                                               object: app.buttons["schoolPicker"])
        XCTAssertEqual(XCTWaiter.wait(for: [applied], timeout: 5), .completed)
        tap(app.buttons["creationSection-review"], in: app)
        XCTAssertTrue(app.staticTexts["creationReadiness"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["creationReadiness"].label.contains("확인 완료"))
    }

    @MainActor func testNewCreationCancelThenBothRolesRefreshRosterAndDiskRelaunch() {
        let app = launch("empty"); defer { app.terminate() }
        tap(app.buttons["entryPlayerMode"], in: app)
        tap(app.buttons["entryCreatePlayer"], in: app)
        let field = app.textFields["playerName"]
        XCTAssertTrue(field.waitForExistence(timeout: 10)); tap(field, in: app); field.typeText("Cancelled")
        tap(app.buttons["entryCloseCreation"], in: app)
        XCTAssertTrue(app.staticTexts["entryEmptyRoster"].waitForExistence(timeout: 8))
        XCTAssertFalse(entry("Cancelled", in: app).exists)
        XCTAssertFalse(app.buttons["entryContinue"].isEnabled)
        var identities: [String] = []
        for name in ["CreatedBat", "CreatedPitch"] {
            tap(app.buttons["entryCreatePlayer"], in: app)
            prepareNewPlayer(name, in: app)
            tap(app.buttons["createPlayer"], in: app)
            let row = entry(name, in: app)
            XCTAssertTrue(row.waitForExistence(timeout: 15)); XCTAssertTrue(row.isSelected)
            identities.append(row.identifier)
            XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'entryPlayer-' AND label CONTAINS %@", name)).count, 1)
            XCTAssertFalse(app.buttons["entryReturnToPlayers"].exists)
            tap(app.buttons["entryContinue"], in: app)
            let back = app.buttons["entryReturnToPlayers"]
            XCTAssertTrue(back.waitForExistence(timeout: 15)); XCTAssertEqual(back.value as? String, name)
            tap(back, in: app)
            XCTAssertEqual(entry(name, in: app).identifier, identities.last)
        }
        XCTAssertEqual(Set(identities).count, 2)
        shot(app, "entry-created-both-roles")
        app.terminate(); app.launch()
        tap(app.buttons["entryPlayerMode"], in: app)
        XCTAssertEqual([entry("CreatedBat", in: app).identifier, entry("CreatedPitch", in: app).identifier], identities)
        XCTAssertFalse(app.buttons["entryContinue"].isEnabled)
        XCTAssertFalse(app.buttons["entryCreatePlayer"].exists)
    }

    @MainActor func testCreationSaveFailureKeepsDraftAndRetryCreatesOnePlayer() {
        let app = launch("creation-failure"); defer { app.terminate() }
        tap(app.buttons["entryPlayerMode"], in: app)
        tap(app.buttons["entryCreatePlayer"], in: app)
        prepareNewPlayer("RetryBat", in: app)
        tap(app.buttons["createPlayer"], in: app)
        XCTAssertTrue(app.staticTexts["creationError"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["entryContinue"].isEnabled)
        XCTAssertTrue(app.buttons["createPlayer"].isEnabled)
        XCTAssertFalse(app.buttons["entryReturnToPlayers"].exists)
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'entryPlayer-'")).count, 0)
        tap(app.buttons["creationSection-information"], in: app)
        XCTAssertEqual(app.textFields["playerName"].value as? String, "RetryBat")
        tap(app.buttons["creationSection-review"], in: app)
        tap(app.buttons["createPlayer"], in: app)
        let row = entry("RetryBat", in: app)
        XCTAssertTrue(row.waitForExistence(timeout: 15)); XCTAssertTrue(row.isSelected)
        let identity = row.identifier
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'entryPlayer-'")).count, 1)
        shot(app, "entry-creation-retry-one-player")
        app.terminate(); app.launch()
        tap(app.buttons["entryPlayerMode"], in: app)
        XCTAssertEqual(entry("RetryBat", in: app).identifier, identity)
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'entryPlayer-'")).count, 1)
        XCTAssertFalse(app.buttons["entryContinue"].isEnabled)
    }

    @MainActor func testBackupRestoreCancellationThenRefreshesRosterAndDiskPointer() {
        let app = launch("restore", extraArguments: ["-save-protection-preview"]); defer { app.terminate() }
        tap(app.buttons["entryPlayerMode"], in: app)
        let batterID = entry("EntryBat", in: app).identifier
        let pitcherID = entry("EntryPitch", in: app).identifier
        tap(entry("EntryPitch", in: app), in: app)
        tap(app.buttons["entrySaveProtection"], in: app)
        tap(app.buttons["confirmRestoreSave"], in: app)
        tap(app.buttons["취소"], in: app)
        tap(app.buttons["closeSettings"], in: app)
        XCTAssertTrue(entry("EntryPitch", in: app).waitForExistence(timeout: 8))
        XCTAssertEqual(entry("EntryPitch", in: app).identifier, pitcherID)
        XCTAssertTrue(entry("EntryPitch", in: app).isSelected)
        tap(app.buttons["entrySaveProtection"], in: app)
        tap(app.buttons["confirmRestoreSave"], in: app)
        tap(app.buttons["전체 복원"], in: app)
        tap(app.buttons["entryPlayerMode"], in: app)
        XCTAssertTrue(entry("EntryBat", in: app).waitForExistence(timeout: 10))
        XCTAssertEqual(entry("EntryBat", in: app).identifier, batterID)
        XCTAssertFalse(entry("EntryPitch", in: app).exists)
        XCTAssertFalse(app.buttons["entryContinue"].isEnabled)
        shot(app, "entry-restored-backup-roster")
        app.terminate(); app.launch()
        tap(app.buttons["entryPlayerMode"], in: app)
        XCTAssertEqual(entry("EntryBat", in: app).identifier, batterID)
        XCTAssertFalse(entry("EntryPitch", in: app).exists)
        XCTAssertFalse(app.buttons["entryContinue"].isEnabled)
        tap(entry("EntryBat", in: app), in: app)
        tap(app.buttons["entryContinue"], in: app)
        XCTAssertTrue(app.buttons["entryReturnToPlayers"].waitForExistence(timeout: 15))
        XCTAssertEqual(app.buttons["entryReturnToPlayers"].value as? String, "EntryBat")
    }

    @MainActor func testActualVoiceOverEntrySelectionActivationAndReturnFocus() throws {
        guard #available(iOS 27.0, *) else { throw XCTSkip("실제 VoiceOver 서비스는 iOS27 이상에서 검사") }
        let app = launch(); defer { app.terminate() }
        let reader = try EntryVoiceOverNavigation(app, test: self); defer { reader.finish(test: self) }
        try reader.activate("감독 모드")
        let heading = app.staticTexts["managerRosterHeading"]
        XCTAssertTrue(heading.waitForExistence(timeout: 8))
        try reader.focus(heading, token: "진행할 감독 선택")
        try reader.activate("모드 선택")
        XCTAssertTrue(app.buttons["entryManagerMode"].waitForExistence(timeout: 8))
        try reader.requireSpeech(["감독 모드"])
        try reader.activate("선수 모드", backwards: true)
        let batter = entry("EntryBat", in: app)
        XCTAssertTrue(batter.waitForExistence(timeout: 8)); let identity = batter.identifier
        XCTAssertFalse(app.buttons["entryContinue"].isEnabled)
        try reader.find(["EntryBat", "오버롤"])
        app.doubleTap()
        XCTAssertTrue(batter.isSelected); XCTAssertFalse(app.buttons["entryReturnToPlayers"].exists)
        try reader.activate("EntryBat 계속하기")
        let back = app.buttons["entryReturnToPlayers"]
        XCTAssertTrue(back.waitForExistence(timeout: 15)); XCTAssertEqual(back.value as? String, "EntryBat")
        try reader.focus(back, token: "선수 선택"); app.doubleTap()
        XCTAssertTrue(batter.waitForExistence(timeout: 8)); XCTAssertTrue(batter.isSelected)
        XCTAssertEqual(batter.identifier, identity)
        try reader.requireSpeech(["EntryBat", "오버롤"])
        shot(app, "entry-actual-voiceover-return")
        try reader.activate("모드 선택")
        XCTAssertTrue(app.buttons["entryPlayerMode"].waitForExistence(timeout: 8))
        try reader.requireSpeech(["선수 모드"])
        XCTAssertFalse(app.buttons["entryContinue"].exists)
    }

    @MainActor func testWoodLockerFrameKeepsHeaderActionsAndSettingsReachableDuringDetailScroll() {
        let app = launch(); defer { app.terminate() }
        tap(app.buttons["entryPlayerMode"], in: app)
        let target = entry("EntryBat", in: app)
        let identity = target.identifier
        tap(target, in: app)
        let settings = app.buttons["entrySaveProtection"]
        let back = app.buttons["entryBackToModes"], next = app.buttons["entryContinue"]
        // Accessibility coordinates can represent 44pt as 43.999999999999986.
        XCTAssertGreaterThanOrEqual(settings.frame.height + 0.001, 44)
        XCTAssertLessThanOrEqual(settings.frame.maxX, app.frame.maxX - 10)
        shot(app, "wood-locker-closed-selected")
        tap(app.buttons["entryDetails-" + String(identity.dropFirst("entryPlayer-".count))], in: app)
        let scroll = app.scrollViews["entryRosterScroll"]
        XCTAssertTrue(scroll.waitForExistence(timeout: 5))
        let headerFrame = settings.frame, footerFrame = back.frame
        XCTAssertGreaterThanOrEqual(scroll.frame.minY, headerFrame.maxY)
        XCTAssertLessThanOrEqual(scroll.frame.maxY, footerFrame.minY)
        let season = app.staticTexts["entryDetailSeasonHeading"]
        for _ in 0..<6 where !season.isHittable { scroll.swipeUp() }
        XCTAssertTrue(season.isHittable)
        XCTAssertEqual(settings.frame.minY, headerFrame.minY, accuracy: 1)
        XCTAssertEqual(settings.frame.maxY, headerFrame.maxY, accuracy: 1)
        XCTAssertEqual(back.frame.minY, footerFrame.minY, accuracy: 1)
        XCTAssertEqual(back.frame.maxY, footerFrame.maxY, accuracy: 1)
        XCTAssertTrue(settings.isHittable); XCTAssertTrue(back.isHittable); XCTAssertTrue(next.isHittable)
        XCTAssertTrue(target.isSelected); XCTAssertTrue(next.isEnabled)
        shot(app, "wood-locker-season-with-fixed-actions")
        tap(settings, in: app)
        XCTAssertTrue(app.buttons["closeSettings"].waitForExistence(timeout: 8))
        tap(app.buttons["closeSettings"], in: app)
        XCTAssertTrue(target.isSelected); XCTAssertEqual(target.identifier, identity)
        XCTAssertEqual(app.buttons["entryDetails-" + String(identity.dropFirst("entryPlayer-".count))].value as? String, "펼쳐짐")
        tap(app.buttons["entryDetailClose"], in: app)
        XCTAssertTrue(next.isEnabled)
        tap(back, in: app)
        XCTAssertTrue(app.buttons["entryPlayerMode"].waitForExistence(timeout: 8))
    }

    @MainActor func testEntryDetailToggleKeepsSelectionIndependentAndShowsBothActualIdentities() {
        let app = launch(); defer { app.terminate() }
        tap(app.buttons["entryPlayerMode"], in: app)
        let batter = entry("EntryBat", in: app), pitcher = entry("EntryPitch", in: app)
        let batterID = String(batter.identifier.dropFirst("entryPlayer-".count))
        let pitcherID = String(pitcher.identifier.dropFirst("entryPlayer-".count))
        let batToggle = app.buttons["entryDetails-" + batterID]
        tap(batToggle, in: app)
        XCTAssertFalse(batter.isSelected); XCTAssertFalse(app.buttons["entryContinue"].isEnabled)
        XCTAssertEqual(batToggle.value as? String, "펼쳐짐")
        let radar = app.descendants(matching: .any).matching(identifier: "entryDetailRadar").firstMatch
        XCTAssertTrue(radar.waitForExistence(timeout: 5)); XCTAssertTrue(radar.label.contains("컨택"))
        XCTAssertFalse(radar.label.contains("구속 능력"))
        XCTAssertTrue(app.staticTexts["entryDetailSeasonEmpty"].exists)
        shot(app, "entry-detail-batter")
        let season = app.staticTexts["entryDetailSeasonHeading"]
        for _ in 0..<6 where !season.isHittable { app.swipeUp() }
        XCTAssertTrue(season.isHittable)
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "entryDetailMetric-출전").firstMatch.exists)
        shot(app, "entry-detail-batter-season")
        tap(app.buttons["entryDetailClose"], in: app)
        XCTAssertEqual(batToggle.value as? String, "접힘")
        XCTAssertFalse(radar.exists)
        tap(batter, in: app)
        XCTAssertTrue(batter.isSelected)
        tap(app.buttons["entryDetails-" + pitcherID], in: app)
        XCTAssertTrue(batter.isSelected); XCTAssertFalse(pitcher.isSelected)
        XCTAssertTrue(radar.label.contains("구속 능력")); XCTAssertFalse(radar.label.contains("컨택"))
        let identity = app.descendants(matching: .any).matching(identifier: "entryDetailIdentity").firstMatch
        XCTAssertEqual(identity.value as? String, pitcherID)
        shot(app, "entry-detail-pitcher-selection-stays-batter")
        tap(app.buttons["entryDetailClose"], in: app)
        tap(app.buttons["entryContinue"], in: app)
        XCTAssertTrue(app.buttons["entryReturnToPlayers"].waitForExistence(timeout: 15))
        XCTAssertEqual(app.buttons["entryReturnToPlayers"].value as? String, "EntryBat")
        tap(app.buttons["entryReturnToPlayers"], in: app)
        XCTAssertTrue(entry("EntryBat", in: app).isSelected)
        XCTAssertEqual(batToggle.value as? String, "접힘")
        shot(app, "entry-detail-closed-after-return")
        app.terminate(); app.launch()
        tap(app.buttons["entryPlayerMode"], in: app)
        XCTAssertFalse(app.buttons["entryContinue"].isEnabled)
        XCTAssertEqual(app.buttons["entryDetails-" + batterID].value as? String, "접힘")
        XCTAssertEqual(entry("EntryPitch", in: app).identifier, "entryPlayer-" + pitcherID)
    }

    @MainActor func testEntryDetailMissingAndTransientFailureDoNotBlockSelectionOrInventRadar() {
        for scenario in ["unrated", "detail-failure"] {
            let app = launch(scenario); defer { app.terminate() }
            tap(app.buttons["entryPlayerMode"], in: app)
            let target = entry("EntryBat", in: app)
            let id = String(target.identifier.dropFirst("entryPlayer-".count))
            tap(app.buttons["entryDetails-" + id], in: app)
            XCTAssertFalse(target.isSelected); XCTAssertFalse(app.buttons["entryContinue"].isEnabled)
            if scenario == "unrated" {
                XCTAssertTrue(app.staticTexts["entryDetailAbilityStatus"].label.contains("미기록"))
                XCTAssertFalse(app.descendants(matching: .any).matching(identifier: "entryDetailRadar").firstMatch.exists)
            } else {
                XCTAssertTrue(app.staticTexts["entryDetailFailure"].exists)
                tap(app.buttons["entryDetailRetry"], in: app)
                XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "entryDetailRadar").firstMatch.waitForExistence(timeout: 5))
            }
            shot(app, "entry-detail-" + scenario)
            tap(app.buttons["entryDetailClose"], in: app)
            tap(target, in: app); XCTAssertTrue(app.buttons["entryContinue"].isEnabled)
            app.terminate()
        }
    }

    @MainActor func testEntryDetailLargeTextKeepsHexagonZeroAndSeparateTargets() {
        let app = launch("detail-zero", large: true); defer { app.terminate() }
        tap(app.buttons["entryPlayerMode"], in: app)
        let target = entry("EntryBat", in: app)
        XCTAssertTrue(target.label.contains("오버롤 0"))
        let toggle = app.buttons["entryDetails-" + String(target.identifier.dropFirst("entryPlayer-".count))]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        XCTAssertGreaterThanOrEqual(toggle.frame.height, 44)
        tap(toggle, in: app)
        let radar = app.descendants(matching: .any).matching(identifier: "entryDetailRadar").firstMatch
        XCTAssertTrue(radar.waitForExistence(timeout: 5)); XCTAssertTrue(radar.label.contains("컨택 0.0"))
        XCTAssertFalse(target.isSelected); XCTAssertFalse(app.buttons["entryContinue"].isEnabled)
        shot(app, "entry-detail-largest-valid-zero")
        tap(app.buttons["entryDetailClose"], in: app)
        XCTAssertEqual(toggle.value as? String, "접힘")
        tap(target, in: app); XCTAssertTrue(target.isSelected)
    }

    @MainActor func testManagerWideNameplatesKeepActualIDsWithoutPlayerDetails() {
        let app = launch(extraArguments: ["-entry-manager-scenario", "list"]); defer { app.terminate() }
        tap(app.buttons["entryManagerMode"].staticTexts["감독 모드"], in: app)
        let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'managerCareer-'"))
        XCTAssertEqual(rows.count, 2)
        let first = rows.element(boundBy: 0), second = rows.element(boundBy: 1)
        XCTAssertNotEqual(first.identifier, second.identifier)
        XCTAssertTrue(first.label.contains("서울 스타즈")); XCTAssertTrue(second.label.contains("수원 기어즈"))
        XCTAssertFalse(first.label.contains("오버롤"))
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'entryDetails-'")).count, 0)
        XCTAssertFalse(app.buttons["managerContinue"].exists)
        tap(first, in: app)
        XCTAssertTrue(first.isSelected); XCTAssertFalse(second.isSelected)
        tap(second, in: app)
        XCTAssertTrue(second.isSelected); XCTAssertFalse(first.isSelected)
        shot(app, "manager-wide-selected")
        tap(app.buttons["managerContinue"], in: app)
        XCTAssertEqual(app.staticTexts["managerOpenedClub"].label, "수원 기어즈")
        tap(app.buttons["managerReturnToRoster"], in: app)
        XCTAssertTrue(second.isSelected)
    }

    @MainActor func testActualVoiceOverEntryDetailsDoNotSelectOrAdvanceCareer() throws {
        guard #available(iOS 27.0, *) else { throw XCTSkip("실제 VoiceOver 서비스는 iOS27 이상에서 검사") }
        let app = launch(); defer { app.terminate() }
        let reader = try EntryVoiceOverNavigation(app, test: self); defer { reader.finish(test: self) }
        try reader.activate("선수 모드")
        let target = entry("EntryBat", in: app)
        let id = String(target.identifier.dropFirst("entryPlayer-".count))
        try reader.activate("EntryBat 상세 정보")
        XCTAssertEqual(app.buttons["entryDetails-" + id].value as? String, "펼쳐짐")
        XCTAssertFalse(target.isSelected); XCTAssertFalse(app.buttons["entryContinue"].isEnabled)
        try reader.find(["주요 6축 능력치"])
        try reader.find(["시즌 기록"])
        shot(app, "voiceover-entry-detail-read-only")
        try reader.activate("상세 정보 접기")
        XCTAssertEqual(app.buttons["entryDetails-" + id].value as? String, "접힘")
        try reader.requireSpeech(["EntryBat", "상세 정보"])
        XCTAssertFalse(target.isSelected); XCTAssertFalse(app.buttons["entryContinue"].isEnabled)
    }

    @MainActor func testActualVoiceOverCreationHomeTrainingAndRecords() throws {
        guard #available(iOS 27.0, *) else { throw XCTSkip("실제 VoiceOver 서비스는 iOS27 이상에서 검사") }
        let app = launch("empty"); defer { app.terminate() }
        let reader = try EntryVoiceOverNavigation(app, test: self); defer { reader.finish(test: self) }
        try reader.activate("선수 모드")
        try reader.activate("새 선수 만들기")
        let field = app.textFields["playerName"]
        try reader.focus(field, token: "선수 이름"); app.doubleTap(); field.typeText("VoiceBat")
        try reader.activate("입력 완료", backwards: true)
        try reader.activate("학교 무작위 선택")
        XCTAssertFalse(app.buttons["schoolPicker"].label.contains("학교 선택"))
        try reader.focus(app.buttons["creationSection-review"], token: "확인"); app.doubleTap()
        try reader.focus(app.staticTexts["creationReadiness"], token: "확인 완료")
        try reader.activate("커리어 시작")
        let row = entry("VoiceBat", in: app)
        XCTAssertTrue(row.waitForExistence(timeout: 15)); XCTAssertTrue(row.isSelected)
        try reader.focus(row, token: "VoiceBat")
        try reader.activate("VoiceBat 계속하기")
        XCTAssertTrue(app.buttons["entryReturnToPlayers"].waitForExistence(timeout: 15))
        try reader.focus(app.staticTexts["homePlayerName"], token: "VoiceBat")
        let before = ["calendarDate", "homeFatigue", "calendarAction"].map { app.staticTexts[$0].label }
        XCTAssertTrue(before.allSatisfy { !$0.isEmpty })
        try reader.focus(app.buttons["managementTab-training"], token: "훈련"); app.doubleTap()
        try reader.focus(app.buttons["facility-training"], token: "타격"); app.doubleTap()
        try reader.focus(app.buttons["openTraining"], token: "컨택")
        shot(app, "voiceover-training-preparation")
        try reader.focus(app.buttons["closeRoomDetail"], token: "닫기"); app.doubleTap()
        try reader.focus(app.buttons["managementTab-player"], token: "선수"); app.doubleTap()
        try reader.focus(app.buttons["facility-records"], token: "선수 수첩"); app.doubleTap()
        try reader.focus(app.buttons["playerOpenCareerJournal"], token: "커리어 일지")
        shot(app, "voiceover-player-records")
        try reader.focus(app.buttons["closeRoomDetail"], token: "닫기"); app.doubleTap()
        try reader.focus(app.buttons["managementTab-home"], token: "홈"); app.doubleTap()
        XCTAssertEqual(["calendarDate", "homeFatigue", "calendarAction"].map { app.staticTexts[$0].label }, before,
                       "준비·기록 조회는 날짜·피로·하루 행동을 소비하지 않습니다.")
    }

    @MainActor func testActualVoiceOverGamePreparationAndP08ExplicitNextPitch() throws {
        guard #available(iOS 27.0, *) else { throw XCTSkip("실제 VoiceOver 서비스는 iOS27 이상에서 검사") }
        guard let raw = ProcessInfo.processInfo.environment["BM_ENTRY_VO_GAME_SESSION"], UUID(uuidString: raw) != nil else {
            throw XCTSkip("새 UUID로 준비한 P08 대표 경기 fixture가 필요합니다.")
        }
        continueAfterFailure = false
        let app = XCUIApplication(); defer { app.terminate() }
        app.launchArguments = ["-live-career-autoplay", "-qa-session", raw, "-qa-full-career-root", "-qa-running-lifecycle",
                               "-bm-music-enabled", "NO", "-bm-sound-enabled", "NO", "-bm-umpire-voice-enabled", "NO", "-bm-haptics-enabled", "NO"]
        app.launch()
        XCTAssertTrue(app.staticTexts["homePlayerName"].waitForExistence(timeout: 20))
        let reader = try EntryVoiceOverNavigation(app, test: self); defer { reader.finish(test: self) }
        try reader.focus(app.buttons["managementTab-game"], token: "경기"); app.doubleTap()
        try reader.focus(app.buttons["roomPrimary"], token: "경기"); app.doubleTap()
        let open = app.buttons["openCareerGame"]
        try reader.focus(open, token: "경기"); shot(app, "voiceover-game-preparation"); app.doubleTap()
        let next = app.buttons["runningNextPitch"]
        XCTAssertTrue(next.waitForExistence(timeout: 20))
        let count = app.descendants(matching: .any).matching(identifier: "boardPitchCount").firstMatch
        let before = count.label
        XCTAssertFalse(before.isEmpty)
        Thread.sleep(forTimeInterval: 7)
        XCTAssertEqual(count.label, before, "VoiceOver가 켜지면 P08 자동 진행은 멈춥니다.")
        try reader.focus(app.buttons["reserveSteal"], token: "도루 예약")
        try reader.focus(next, token: "다음 공")
        XCTAssertEqual(count.label, before, "탐색·낭독만으로 공이 진행되면 안 됩니다.")
        shot(app, "voiceover-p08-paused")
        app.doubleTap()
        Thread.sleep(forTimeInterval: 3)
        let state = XCTAttachment(string: "before=" + before + "\nafter=" + count.label + "\nsession=" + raw)
        state.name = "voiceover-explicit-next-pitch-state"; state.lifetime = .keepAlways; add(state)
        // The matching lifecycle log proves one running-advanced/revision transition and zero automatic commands.
        shot(app, "voiceover-p08-after-explicit-input")
    }

}

@available(iOS 27.0, *)
@MainActor private final class EntryVoiceOverNavigation {
    let app: XCUIApplication
    private let owner: XCTestCase
    let voice = XCUIDevice.shared.voiceOverService
    let initiallyEnabled: Bool
    private var spoken: [String] = []

    init(_ app: XCUIApplication, test: XCTestCase) throws {
        self.app = app
        owner = test
        initiallyEnabled = XCUIDevice.shared.voiceOverService.isEnabled
        let original = initiallyEnabled
        test.addTeardownBlock {
            await MainActor.run {
                if #available(iOS 27.0, *) {
                    let service = XCUIDevice.shared.voiceOverService
                    do {
                        if original && !service.isEnabled { try service.enable() }
                        if !original && service.isEnabled { try service.disable() }
                        XCTAssertEqual(service.isEnabled, original)
                        print("entry-voiceover-teardown initial=\(original) final=\(service.isEnabled)")
                    } catch { XCTFail("VoiceOver 원상태 복원 실패: \(error)") }
                }
            }
        }
        if !initiallyEnabled { try voice.enable() }
        XCTAssertTrue(voice.isEnabled)
    }

    func find(_ tokens: [String], backwards: Bool = false) throws {
        let current = try voice.currentSpeech().utterance
        observe(current)
        if tokens.allSatisfy({ current.contains($0) }) { return }
        for reverse in [backwards, !backwards] {
            var last: String?
            var repeated = 0
            for _ in 0..<45 {
                let output: String
                do { output = try (reverse ? voice.moveBackward() : voice.moveForward()).utterance }
                catch { print("entry-voiceover-navigation reverse=\(reverse) error=\(error)"); break }
                observe(output)
                if tokens.allSatisfy({ output.contains($0) }) { return }
                repeated = output == last ? repeated + 1 : 0
                last = output
                if repeated >= 2 { break }
            }
        }
        captureFailure("target-not-found")
        throw NSError(domain: "BM.QA.VoiceOver", code: 1,
                      userInfo: [NSLocalizedDescriptionKey: "실제 VoiceOver 탐색에서 찾지 못함: " + tokens.joined(separator: ", ")])
    }

    func activate(_ token: String, backwards: Bool = false) throws {
        try find([token], backwards: backwards)
        XCTAssertTrue(voice.isEnabled)
        app.doubleTap()
    }

    func requireSpeech(_ tokens: [String]) throws {
        for _ in 0..<15 {
            let output = try voice.currentSpeech().utterance
            observe(output)
            if tokens.allSatisfy({ output.contains($0) }) { return }
            Thread.sleep(forTimeInterval: 0.2)
        }
        captureFailure("speech-mismatch")
        throw NSError(domain: "BM.QA.VoiceOver", code: 2,
                      userInfo: [NSLocalizedDescriptionKey: "VoiceOver 발화 불일치: " + tokens.joined(separator: ", ")])
    }

    // Direct exploration focuses a visible element; only a subsequent VO double tap activates a command.
    func focus(_ element: XCUIElement, token: String) throws {
        guard element.waitForExistence(timeout: 10) else {
            captureFailure("element-not-found")
            throw NSError(domain: "BM.QA.VoiceOver", code: 3,
                          userInfo: [NSLocalizedDescriptionKey: "VoiceOver 대상 없음: " + element.identifier])
        }
        element.tap()
        try requireSpeech([token])
    }

    private func observe(_ output: String) {
        spoken.append(output)
        print("entry-voiceover-speech[\(spoken.count)] \(output)")
    }

    private func captureFailure(_ name: String) {
        let hierarchy = XCTAttachment(string: app.debugDescription)
        hierarchy.name = "voiceover-active-" + name; hierarchy.lifetime = .keepAlways; owner.add(hierarchy)
        let screen = XCTAttachment(screenshot: app.screenshot())
        screen.name = "voiceover-active-" + name; screen.lifetime = .keepAlways; owner.add(screen)
    }

    func finish(test: XCTestCase) {
        do {
            if initiallyEnabled && !voice.isEnabled { try voice.enable() }
            if !initiallyEnabled && voice.isEnabled { try voice.disable() }
            XCTAssertEqual(voice.isEnabled, initiallyEnabled)
        } catch { XCTFail("VoiceOver 원상태 복원 실패: \(error)") }
        let state = XCTAttachment(string: "initial=\(initiallyEnabled) final=\(voice.isEnabled)")
        state.name = "entry-voiceover-restored-state"; state.lifetime = .keepAlways; test.add(state)
        let speech = XCTAttachment(string: spoken.joined(separator: "\n"))
        speech.name = "entry-actual-voiceover-utterances"; speech.lifetime = .keepAlways; test.add(speech)
    }
}
