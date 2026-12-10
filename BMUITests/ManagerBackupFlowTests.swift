import XCTest

final class ManagerBackupFlowTests: XCTestCase {
    private let firstID = "A0B00001-0000-4000-8000-000000000001"
    private let secondID = "A0B00002-0000-4000-8000-000000000002"

    @MainActor private func launch(_ scenario: String = "backup-normal", session: UUID, players: Bool = false, large: Bool = false) -> XCUIApplication {
        continueAfterFailure = false; executionTimeAllowance = 300
        let app = XCUIApplication()
        app.launchArguments = ["-app-entry-verification", "-entry-session", session.uuidString,
            "-entry-scenario", players ? "list" : "empty", "-entry-manager-scenario", scenario,
            "-bm-music-enabled", "NO", "-bm-sound-enabled", "NO", "-bm-haptics-enabled", "NO", "-bm-umpire-voice-enabled", "NO"]
        if large { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] }
        app.launch(); return app
    }

    @MainActor private func reveal(_ target: XCUIElement, in app: XCUIApplication) {
        guard target.waitForExistence(timeout: 10) else {
            navigationEvidence(app, target: target, scroll: nil); XCTFail("탐색할 조작점 없음: " + target.identifier); return
        }
        let backup = app.scrollViews["managerBackupScroll"]
        let scroll: XCUIElement?
        if backup.exists, backup.descendants(matching: .any).matching(identifier: target.identifier).firstMatch.exists {
            scroll = backup
        } else {
            scroll = app.scrollViews.allElementsBoundByIndex.filter {
                $0.frame.width > 44 && $0.frame.height > 44 &&
                $0.descendants(matching: .any).matching(identifier: target.identifier).firstMatch.exists
            }.min { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
        }
        guard let scroll else { navigationEvidence(app, target: target, scroll: nil); XCTFail("목표의 실제 스크롤 없음"); return }
        func area() -> CGRect { scroll.frame.intersection(app.frame).insetBy(dx: 4, dy: 4) }
        func visible(_ frame: CGRect, _ viewport: CGRect) -> Bool {
            if frame.height <= viewport.height { return frame.minY >= viewport.minY && frame.maxY <= viewport.maxY }
            let hit = frame.intersection(viewport)
            return hit.width >= 44 && hit.height >= 44 && frame.midY >= viewport.minY + 22 && frame.midY <= viewport.maxY - 22
        }
        let initial = area()
        guard initial.height > 44 else { navigationEvidence(app, target: target, scroll: scroll); XCTFail("유효 탐색 높이 없음"); return }
        let step = min(220, initial.height * 0.4)
        let limit = min(40, max(12, Int((abs(target.frame.midY - initial.midY) / step).rounded(.up)) + 8))
        var unchanged = 0
        for _ in 0..<limit {
            let viewport = area(), before = target.frame
            if visible(before, viewport) { break }
            let distance = max(-step, min(step, viewport.midY - before.midY))
            let origin = scroll.coordinate(withNormalizedOffset: .zero)
            let start = origin.withOffset(CGVector(dx: viewport.midX - scroll.frame.minX, dy: viewport.midY - scroll.frame.minY))
            start.press(forDuration: 0.08, thenDragTo: start.withOffset(CGVector(dx: 0, dy: distance)), withVelocity: .slow, thenHoldForDuration: 0.1)
            unchanged = abs(target.frame.minY - before.minY) < 0.5 ? unchanged + 1 : 0
            if unchanged >= 2 { break }
        }
        if !visible(target.frame, area()) || !target.isHittable { navigationEvidence(app, target: target, scroll: scroll) }
        XCTAssertTrue(visible(target.frame, area())); XCTAssertTrue(target.isHittable)
    }

    @MainActor private func tap(_ target: XCUIElement, in app: XCUIApplication, content: Bool = false) {
        XCTAssertTrue(target.waitForExistence(timeout: 10))
        if content { reveal(target, in: app) }
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true AND hittable == true"), object: target)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 5), .completed)
        XCTAssertTrue(target.isEnabled); XCTAssertTrue(target.isHittable); target.tap()
    }

    @MainActor private func waitGone(_ element: XCUIElement) {
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [gone], timeout: 10), .completed)
    }

    @MainActor private func openManagers(_ app: XCUIApplication) {
        tap(app.buttons["entryManagerMode"].staticTexts["감독 모드"], in: app)
        XCTAssertTrue(app.staticTexts["managerRosterHeading"].waitForExistence(timeout: 10))
    }
    @MainActor private func managerIDs(_ app: XCUIApplication) -> [String] {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'managerCareer-'" )).allElementsBoundByIndex.map(\.identifier).sorted()
    }
    @MainActor private func assertUnselected(_ app: XCUIApplication, ids: [String]) {
        XCTAssertEqual(managerIDs(app), ids.map { "managerCareer-" + $0 }.sorted())
        XCTAssertFalse(app.buttons["managerContinue"].exists)
        for id in ids { XCTAssertFalse(app.buttons["managerCareer-" + id].isSelected) }
    }
    @MainActor private func openBackup(_ app: XCUIApplication) {
        tap(app.buttons["managerBackupOpen"], in: app, content: true)
        XCTAssertTrue(app.staticTexts["managerBackupHeading"].waitForExistence(timeout: 10))
    }
    @MainActor private func closeBackup(_ app: XCUIApplication) {
        tap(app.buttons["managerBackupClose"], in: app)
        waitGone(app.scrollViews["managerBackupScroll"])
        XCTAssertTrue(app.staticTexts["managerRosterHeading"].waitForExistence(timeout: 10))
    }
    @MainActor private func values(_ element: XCUIElement) -> [String: String] {
        XCTAssertTrue(element.waitForExistence(timeout: 10))
        guard let text = element.value as? String, let data = text.data(using: .utf8),
              let value = try? JSONSerialization.jsonObject(with: data) as? [String: String] else {
            XCTFail("실제 감독 백업 QA 요약 없음"); return [:]
        }
        return value
    }
    @MainActor private func careers(_ prefix: String, in app: XCUIApplication) -> [[String: String]] {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix + "Career-"))
            .allElementsBoundByIndex.map(values).sorted { ($0["id"] ?? "") < ($1["id"] ?? "") }
    }
    @MainActor private func importPreview(_ app: XCUIApplication) -> [String: String] {
        tap(app.buttons["managerBackupImport"], in: app, content: true)
        let preview = values(app.staticTexts["managerBackupPreview"])
        XCTAssertNotNil(UUID(uuidString: preview["operationID"] ?? ""))
        XCTAssertEqual(preview["digest"]?.count, 64); XCTAssertEqual(preview["currentFingerprint"]?.count, 64)
        XCTAssertEqual(preview["count"], "1"); XCTAssertEqual(preview["undo"], "false")
        return preview
    }
    @MainActor private func review(_ app: XCUIApplication, undo: Bool = false) {
        tap(app.buttons[undo ? "managerBackupReviewUndo" : "managerBackupReviewRestore"], in: app, content: true)
        XCTAssertTrue(app.buttons[undo ? "managerBackupConfirmUndo" : "managerBackupConfirmRestore"].waitForExistence(timeout: 10))
    }
    @MainActor private func confirm(_ app: XCUIApplication, undo: Bool = false) {
        tap(app.buttons[undo ? "managerBackupConfirmUndo" : "managerBackupConfirmRestore"], in: app)
    }
    @MainActor private func assertTouchBounds(_ button: XCUIElement, app: XCUIApplication) {
        XCTAssertGreaterThanOrEqual(button.frame.height, 43.999)
        XCTAssertGreaterThanOrEqual(button.frame.minX, app.frame.minX - 1)
        XCTAssertLessThanOrEqual(button.frame.maxX, app.frame.maxX + 1)
        XCTAssertTrue(button.isHittable)
    }
    @MainActor private func navigationEvidence(_ app: XCUIApplication, target: XCUIElement, scroll: XCUIElement?) {
        evidence("target=\(target.identifier) frame=\(target.frame)\nscroll=\(scroll?.identifier ?? "missing") frame=\(String(describing: scroll?.frame))\n\(app.debugDescription)", "manager-backup-navigation-failure")
        shot(app, "manager-backup-navigation-failure")
    }
    @MainActor private func shot(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot()); attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }
    private func evidence(_ text: String, _ name: String) {
        let attachment = XCTAttachment(string: text); attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }

    @MainActor func testWholeManagerExportCancelledPreviewRestoreUndoAndRelaunchPreservePlayers() {
        let session = UUID(), app = launch(session: session, players: true)
        defer { app.terminate() }
        tap(app.buttons["entryPlayerMode"], in: app)
        let players = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'entryPlayer-'"))
        XCTAssertEqual(players.count, 2)
        let playerIDs = players.allElementsBoundByIndex.map(\.identifier).sorted()
        let playerLabels = players.allElementsBoundByIndex.map(\.label).sorted()
        tap(app.buttons["entryBackToModes"], in: app)
        openManagers(app); assertUnselected(app, ids: [firstID, secondID]); openBackup(app)
        let before = careers("managerBackupCurrent", in: app)
        XCTAssertEqual(before.map { $0["id"] ?? "" }, [firstID, secondID])
        XCTAssertEqual(before.first?["completed"], "10"); XCTAssertEqual(before.last?["completed"], "0")
        tap(app.buttons["managerBackupExport"], in: app, content: true)
        XCTAssertTrue(app.staticTexts["managerBackupStatus"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["managerBackupStatus"].label.contains("내보냈습니다"))
        let cancelled = importPreview(app)
        tap(app.buttons["managerBackupCancelPreview"], in: app, content: true)
        waitGone(app.staticTexts["managerBackupPreview"])
        XCTAssertEqual(careers("managerBackupCurrent", in: app), before)
        let preview = importPreview(app), restored = careers("managerBackupPreview", in: app)
        XCTAssertNotEqual(preview["operationID"], cancelled["operationID"])
        XCTAssertEqual(restored.count, 1); XCTAssertEqual(restored.first?["id"], firstID)
        XCTAssertEqual(restored.first?["teamID"], "pro-stars"); XCTAssertEqual(restored.first?["completed"], "10")
        XCTAssertNotNil(UUID(uuidString: restored.first?["activeFixtureID"] ?? ""))
        XCTAssertEqual(restored.first?["activeFixtureID"], before.first?["activeFixtureID"])
        XCTAssertEqual(Int(before.first?["revision"] ?? ""), (Int(restored.first?["revision"] ?? "") ?? -2) + 1)
        review(app); tap(app.buttons["managerBackupCancelConfirmation"], in: app)
        waitGone(app.buttons["managerBackupConfirmRestore"])
        XCTAssertEqual(values(app.staticTexts["managerBackupPreview"]), preview)
        XCTAssertEqual(careers("managerBackupCurrent", in: app), before)
        review(app); confirm(app); waitGone(app.scrollViews["managerBackupScroll"])
        assertUnselected(app, ids: [firstID])
        tap(app.buttons["managerCareer-" + firstID], in: app, content: true)
        tap(app.buttons["managerContinue"], in: app, content: true)
        XCTAssertTrue(app.staticTexts["managerWorldSummary"].waitForExistence(timeout: 10))
        let home = app.staticTexts["managerWorldSummary"].value as? String ?? ""
        XCTAssertEqual(home.split(separator: "/").last.map(String.init), restored.first?["revision"])
        XCTAssertEqual(app.staticTexts["managerOpenedDate"].label, "진행일 " + (restored.first?["gameDate"] ?? "missing"))
        XCTAssertEqual(app.buttons["managerMatchResume"].value as? String, restored.first?["activeFixtureID"])
        XCTAssertTrue(app.buttons["managerReturnToRoster"].isHittable)
        shot(app, "manager-backup-restored-actual-home")
        tap(app.buttons["managerReturnToRoster"], in: app)
        XCTAssertTrue(app.staticTexts["managerRosterHeading"].waitForExistence(timeout: 10))
        openBackup(app); tap(app.buttons["managerBackupUndo"], in: app, content: true)
        let undo = values(app.staticTexts["managerBackupPreview"])
        XCTAssertEqual(undo["undo"], "true"); XCTAssertEqual(undo["count"], "2")
        XCTAssertEqual(careers("managerBackupPreview", in: app), before)
        review(app, undo: true); confirm(app, undo: true); waitGone(app.scrollViews["managerBackupScroll"])
        assertUnselected(app, ids: [firstID, secondID])
        app.terminate(); app.launch(); openManagers(app); assertUnselected(app, ids: [firstID, secondID])
        openBackup(app); XCTAssertEqual(careers("managerBackupCurrent", in: app), before); closeBackup(app)
        tap(app.buttons["managerBackToModes"], in: app)
        tap(app.buttons["entryPlayerMode"], in: app)
        XCTAssertEqual(players.allElementsBoundByIndex.map(\.identifier).sorted(), playerIDs)
        XCTAssertEqual(players.allElementsBoundByIndex.map(\.label).sorted(), playerLabels)
        evidence("session=\(session)\nscenario=backup-normal\nfilePicker=QA-injected-not-OS-picker\ncurrent=\(before)\ncancelled=\(cancelled)\npreview=\(preview)\nrestored=\(restored)\nrestoredHome=\(home)\nundo=\(undo)\nplayers=\(playerIDs)", "manager-backup-restore-undo-identities")
    }

    @MainActor func testPointerFailureKeepsCandidateAndCurrentThenSameCandidateRetrySucceeds() {
        let session = UUID(), app = launch("backup-pointer-failure", session: session)
        defer { app.terminate() }
        openManagers(app); openBackup(app)
        let before = careers("managerBackupCurrent", in: app), preview = importPreview(app)
        review(app); confirm(app)
        XCTAssertTrue(app.staticTexts["managerBackupError"].waitForExistence(timeout: 10))
        let failure = app.staticTexts["managerBackupError"].label
        XCTAssertEqual(values(app.staticTexts["managerBackupPreview"]), preview)
        XCTAssertEqual(before.count, 2)
        XCTAssertFalse(app.staticTexts["managerWorldSummary"].exists)
        shot(app, "manager-backup-pointer-failure-same-preview")
        tap(app.buttons["managerBackupReload"], in: app, content: true)
        XCTAssertEqual(careers("managerBackupCurrent", in: app), before)
        XCTAssertEqual(values(app.staticTexts["managerBackupPreview"]), preview)
        review(app); confirm(app); waitGone(app.scrollViews["managerBackupScroll"])
        assertUnselected(app, ids: [firstID])
        openBackup(app)
        let restored = careers("managerBackupCurrent", in: app)
        XCTAssertEqual(restored.count, 1); XCTAssertEqual(restored.first?["id"], firstID)
        closeBackup(app)
        evidence("session=\(session)\nscenario=backup-pointer-failure\nfilePicker=QA-injected-not-OS-picker\ncurrent=\(before)\nfailure=\(failure)\nretainedCandidate=\(preview)\nretryCurrent=\(restored)", "manager-backup-same-candidate-retry")
    }

    @MainActor func testCorruptCurrentRecoveryHasNoValidUndoAndInvalidImportKeepsCurrent() {
        let corruptSession = UUID(), app = launch("backup-corrupt-current", session: corruptSession)
        defer { app.terminate() }
        openManagers(app); openBackup(app)
        XCTAssertTrue(app.staticTexts["managerBackupError"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["managerBackupCurrentSummary"].exists)
        let preview = importPreview(app)
        review(app); confirm(app); waitGone(app.scrollViews["managerBackupScroll"])
        assertUnselected(app, ids: [firstID]); openBackup(app)
        let recovered = careers("managerBackupCurrent", in: app)
        XCTAssertEqual(recovered.count, 1); XCTAssertEqual(recovered.first?["completed"], "10")
        XCTAssertFalse(app.buttons["managerBackupUndo"].exists)
        shot(app, "manager-backup-corrupt-source-recovered-no-valid-undo")
        closeBackup(app); app.terminate()

        let invalidSession = UUID(), invalid = launch("backup-invalid-import", session: invalidSession)
        defer { invalid.terminate() }
        openManagers(invalid); openBackup(invalid)
        let before = careers("managerBackupCurrent", in: invalid)
        XCTAssertEqual(before.count, 2)
        tap(invalid.buttons["managerBackupImport"], in: invalid, content: true)
        XCTAssertTrue(invalid.staticTexts["managerBackupError"].waitForExistence(timeout: 10))
        XCTAssertFalse(invalid.staticTexts["managerBackupPreview"].exists)
        shot(invalid, "manager-backup-invalid-archive-no-preview")
        tap(invalid.buttons["managerBackupReload"], in: invalid, content: true)
        XCTAssertEqual(careers("managerBackupCurrent", in: invalid), before)
        XCTAssertFalse(invalid.staticTexts["managerBackupPreview"].exists)
        closeBackup(invalid); assertUnselected(invalid, ids: [firstID, secondID])
        evidence("corruptSession=\(corruptSession)\ncorruptPreview=\(preview)\nrecovered=\(recovered)\ninvalidSession=\(invalidSession)\ninvalidCurrent=\(before)\nfilePicker=QA-injected-not-OS-picker", "manager-backup-corrupt-and-invalid-boundaries")
    }

    @MainActor func testLargestPreviewConfirmationCancellationAndCloseKeepSelectionAndBounds() {
        let session = UUID(), app = launch(session: session, large: true)
        defer { app.terminate() }
        openManagers(app); assertUnselected(app, ids: [firstID, secondID]); openBackup(app)
        let close = app.buttons["managerBackupClose"], headerY = close.frame.minY
        assertTouchBounds(close, app: app)
        let importButton = app.buttons["managerBackupImport"]
        reveal(importButton, in: app); assertTouchBounds(importButton, app: app)
        tap(importButton, in: app)
        let preview = values(app.staticTexts["managerBackupPreview"])
        XCTAssertEqual(preview["count"], "1")
        let reviewButton = app.buttons["managerBackupReviewRestore"]
        reveal(reviewButton, in: app); assertTouchBounds(reviewButton, app: app)
        XCTAssertEqual(close.frame.minY, headerY, accuracy: 1); XCTAssertTrue(close.isHittable)
        shot(app, "manager-backup-largest-preview-controls")
        tap(reviewButton, in: app)
        let confirmation = app.buttons["managerBackupConfirmRestore"], cancel = app.buttons["managerBackupCancelConfirmation"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 10))
        for action in [confirmation, cancel] {
            let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hittable == true"), object: action)
            if XCTWaiter.wait(for: [ready], timeout: 2) != .completed {
                navigationEvidence(app, target: action, scroll: nil)
                reveal(action, in: app)
            }
            assertTouchBounds(action, app: app)
        }
        shot(app, "manager-backup-largest-whole-restore-confirmation")
        tap(cancel, in: app); waitGone(confirmation)
        XCTAssertEqual(values(app.staticTexts["managerBackupPreview"]), preview)
        let cancelPreview = app.buttons["managerBackupCancelPreview"]
        reveal(cancelPreview, in: app); assertTouchBounds(cancelPreview, app: app)
        tap(cancelPreview, in: app); waitGone(app.staticTexts["managerBackupPreview"])
        XCTAssertEqual(careers("managerBackupCurrent", in: app).count, 2)
        closeBackup(app); assertUnselected(app, ids: [firstID, secondID])
        shot(app, "manager-backup-largest-cancelled-stable-roster")
        evidence("session=\(session)\nscenario=backup-normal/AXXXL\npreview=\(preview)\nfilePicker=QA-injected-not-OS-picker\nselection=none", "manager-backup-largest-cancellation")
    }
}
