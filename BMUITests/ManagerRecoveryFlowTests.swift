import XCTest

final class ManagerRecoveryFlowTests: XCTestCase {
    private let firstID = "A0B00001-0000-4000-8000-000000000001"
    private let secondID = "A0B00002-0000-4000-8000-000000000002"

    @MainActor private func launch(_ scenario: String, session: UUID, players: Bool = false,
                                   large: Bool = false, allowance: TimeInterval = 300) -> XCUIApplication {
        continueAfterFailure = false; executionTimeAllowance = allowance
        let app = XCUIApplication()
        app.launchArguments = ["-app-entry-verification", "-entry-session", session.uuidString,
            "-entry-scenario", players ? "list" : "empty", "-entry-manager-scenario", scenario,
            "-bm-music-enabled", "NO", "-bm-sound-enabled", "NO", "-bm-haptics-enabled", "NO",
            "-bm-umpire-voice-enabled", "NO"]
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
        guard let scroll else {
            if app.frame.contains(target.frame), target.isHittable { return }
            navigationEvidence(app, target: target, scroll: nil); XCTFail("화면 안의 조작점 또는 실제 스크롤 없음"); return
        }
        func area() -> CGRect { scroll.frame.intersection(app.frame).insetBy(dx: 4, dy: 4) }
        func visible(_ frame: CGRect, _ viewport: CGRect) -> Bool {
            if frame.height <= viewport.height { return frame.minY >= viewport.minY && frame.maxY <= viewport.maxY }
            let hit = frame.intersection(viewport)
            return hit.width >= 44 && hit.height >= 44 && frame.midY >= viewport.minY + 22 && frame.midY <= viewport.maxY - 22
        }
        let initial = area()
        guard initial.height > 44 else { navigationEvidence(app, target: target, scroll: scroll); XCTFail("유효 탐색 높이 없음"); return }
        let step = min(220, initial.height * 0.4)
        let limit = min(80, max(12, Int((abs(target.frame.midY - initial.midY) / step).rounded(.up)) + 12))
        var unchanged = 0, trace: [String] = []
        for index in 0..<limit {
            let viewport = area(), before = target.frame
            if visible(before, viewport) { break }
            let distance = max(-step, min(step, viewport.midY - before.midY))
            let origin = app.coordinate(withNormalizedOffset: .zero)
            let start = origin.withOffset(CGVector(dx: viewport.midX - app.frame.minX, dy: viewport.midY - app.frame.minY))
            start.press(forDuration: 0, thenDragTo: start.withOffset(CGVector(dx: 0, dy: distance)), withVelocity: .fast, thenHoldForDuration: 0.2)
            trace.append("\(index): \(before) / \(viewport) / drag \(distance) / \(target.frame)")
            unchanged = abs(target.frame.minY - before.minY) < 0.5 ? unchanged + 1 : 0
            if unchanged >= 2 { break }
        }
        if !visible(target.frame, area()) || !target.isHittable {
            navigationEvidence(app, target: target, scroll: scroll, trace: trace)
        }
        XCTAssertTrue(visible(target.frame, area())); XCTAssertTrue(target.isHittable)
    }

    @MainActor private func tap(_ target: XCUIElement, in app: XCUIApplication, content: Bool = false) {
        require(target, in: app, timeout: 10)
        if content { reveal(target, in: app) }
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true AND hittable == true"), object: target)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 5), .completed)
        XCTAssertTrue(target.isEnabled); XCTAssertTrue(target.isHittable); target.tap()
    }

    @MainActor private func waitGone(_ element: XCUIElement) {
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [gone], timeout: 10), .completed)
    }

    @MainActor private func values(_ element: XCUIElement) -> [String: String] {
        XCTAssertTrue(element.waitForExistence(timeout: 10))
        guard let text = element.value as? String, let data = text.data(using: .utf8),
              let value = try? JSONSerialization.jsonObject(with: data) as? [String: String] else {
            XCTFail("실제 감독 복구 QA 요약 없음: " + element.identifier); return [:]
        }
        return value
    }

    @MainActor private func careers(_ prefix: String, in app: XCUIApplication) -> [[String: String]] {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix + "Career-"))
            .allElementsBoundByIndex.map(values).sorted { ($0["id"] ?? "") < ($1["id"] ?? "") }
    }

    @MainActor private func openManagers(_ app: XCUIApplication) {
        tap(app.buttons["entryManagerMode"].staticTexts["감독 모드"], in: app)
        XCTAssertTrue(app.staticTexts["managerRosterHeading"].waitForExistence(timeout: 10))
    }

    @MainActor private func assertUnselected(_ app: XCUIApplication, ids: [String]) {
        let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'managerCareer-'"))
        XCTAssertEqual(rows.allElementsBoundByIndex.map(\.identifier).sorted(), ids.map { "managerCareer-" + $0 }.sorted())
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

    @MainActor private func review(_ app: XCUIApplication, kind: String) {
        tap(app.buttons["managerBackupReview" + kind], in: app, content: true)
        XCTAssertTrue(app.buttons["managerBackupConfirm" + kind].waitForExistence(timeout: 10))
    }

    @MainActor private func confirm(_ app: XCUIApplication, kind: String) {
        tap(app.buttons["managerBackupConfirm" + kind], in: app, content: true)
    }

    @MainActor private func openRecovery(_ app: XCUIApplication) -> [String: String] {
        tap(app.buttons["managerRecoveryOpen"], in: app, content: true)
        let inventory = values(app.staticTexts["managerRecoveryInventory"])
        let sources = recoverySources(app)
        XCTAssertEqual(Int(inventory["sourceCount"] ?? ""), sources.count)
        XCTAssertTrue(sources.allSatisfy { $0["selected"] == "false" })
        XCTAssertFalse(app.buttons["managerRecoveryPrepare"].isEnabled)
        return inventory
    }

    @MainActor private func recoverySources(_ app: XCUIApplication) -> [[String: String]] {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'managerRecoverySource-'"))
            .allElementsBoundByIndex.map(values)
    }

    private func sourceCareers(_ source: [String: String]) -> [[String: String]] {
        guard let text = source["careers"], let data = text.data(using: .utf8),
              let result = try? JSONSerialization.jsonObject(with: data) as? [[String: String]] else {
            XCTFail("선택 사본의 검증된 감독 요약 없음"); return []
        }
        XCTAssertEqual(result.count, Int(source["count"] ?? ""))
        return result.sorted { ($0["id"] ?? "") < ($1["id"] ?? "") }
    }

    @MainActor private func selectSource(_ app: XCUIApplication, kind: String, count: String) -> [String: String] {
        let candidates = recoverySources(app).filter { $0["kind"] == kind && $0["count"] == count }
        XCTAssertEqual(candidates.count, 1, "검증한 종류와 인원으로 복구 사본을 명시 선택합니다.")
        guard let source = candidates.first, let id = source["sourceID"] else { XCTFail("지정한 복구 사본 없음"); return [:] }
        XCTAssertEqual(source["fingerprint"]?.count, 64)
        let button = app.buttons["managerRecoverySource-" + id]
        tap(button, in: app, content: true)
        let selected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "selected == true"), object: button)
        XCTAssertEqual(XCTWaiter.wait(for: [selected], timeout: 5), .completed)
        XCTAssertEqual(values(button)["selected"], "true")
        XCTAssertTrue(app.buttons["managerRecoveryPrepare"].isEnabled)
        return values(button)
    }

    @MainActor private func prepareRecovery(_ app: XCUIApplication, sourceID: String) -> [String: String] {
        let selected = app.buttons["managerRecoverySource-" + sourceID]
        let before = recoverySelectionTrace(app)
        let prepare = app.buttons["managerRecoveryPrepare"]
        require(prepare, in: app, timeout: 10)
        reveal(prepare, in: app)
        let after = recoverySelectionTrace(app)
        if !selected.exists || !selected.isSelected {
            evidence("expectedSourceID=\(sourceID)\nbeforePrepareReveal=\(before)\nafterPrepareReveal=\(after)\n\(app.debugDescription)", "manager-recovery-selection-changed-before-prepare")
            shot(app, "manager-recovery-selection-changed-before-prepare")
            XCTFail("준비 버튼 탐색 후 명시 선택한 사본이 달라졌습니다."); return [:]
        }
        tap(prepare, in: app)
        let preview = values(app.staticTexts["managerBackupPreview"])
        if preview["sourceID"] != sourceID {
            evidence("expectedSourceID=\(sourceID)\nbeforePrepareReveal=\(before)\nafterPrepareReveal=\(after)\npreview=\(preview)\n\(app.debugDescription)", "manager-recovery-preview-source-mismatch")
            shot(app, "manager-recovery-preview-source-mismatch")
        }
        XCTAssertEqual(preview["recovery"], "true"); XCTAssertEqual(preview["sourceID"], sourceID)
        XCTAssertEqual(preview["undo"], "false")
        XCTAssertNotNil(UUID(uuidString: preview["operationID"] ?? ""))
        XCTAssertEqual(preview["digest"]?.count, 64); XCTAssertEqual(preview["currentFingerprint"]?.count, 64)
        return preview
    }

    @MainActor private func recoverySelectionTrace(_ app: XCUIApplication) -> String {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'managerRecoverySource-'"))
            .allElementsBoundByIndex.map { "\($0.identifier) selected=\($0.isSelected) frame=\($0.frame) value=\(String(describing: $0.value))" }
            .joined(separator: "\n")
    }

    @MainActor private func playerIdentities(_ app: XCUIApplication) -> [String: String] {
        tap(app.buttons["entryPlayerMode"], in: app)
        let players = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'entryPlayer-'"))
        XCTAssertEqual(players.count, 2)
        let result = Dictionary(uniqueKeysWithValues: players.allElementsBoundByIndex.map { ($0.identifier, $0.label) })
        tap(app.buttons["entryBackToModes"], in: app)
        return result
    }

    @MainActor private func assertPlayers(_ app: XCUIApplication, equalTo expected: [String: String]) {
        tap(app.buttons["managerBackToModes"], in: app)
        XCTAssertEqual(playerIdentities(app), expected)
    }

    @MainActor private func fileProof(_ app: XCUIApplication, operation: String, outcome: String) -> [String: String] {
        let element = app.staticTexts["managerBackupFileProof"]
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND value CONTAINS %@", outcome), object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 15), .completed)
        let proof = values(element)
        evidence("operation=\(operation)\nproof=\(proof)", "manager-recovery-actual-file-proof-" + operation)
        XCTAssertEqual(proof["operation"], operation); XCTAssertEqual(proof["outcome"], outcome)
        XCTAssertEqual(proof["usedSystemPicker"], "true"); XCTAssertEqual(proof["sha256"]?.count, 64)
        return proof
    }

    @MainActor private func openGame(_ app: XCUIApplication, career: [String: String]) -> [String: String] {
        let id = career["id"] ?? "missing"
        tap(app.buttons["managerCareer-" + id], in: app, content: true)
        tap(app.buttons["managerContinue"], in: app, content: true)
        XCTAssertTrue(app.staticTexts["managerWorldSummary"].waitForExistence(timeout: 10))
        let home = app.staticTexts["managerWorldSummary"].value as? String ?? ""
        XCTAssertEqual(home.split(separator: "/").last.map(String.init), career["revision"])
        XCTAssertEqual(app.staticTexts["managerOpenedDate"].label, "진행일 " + (career["gameDate"] ?? "missing"))
        let resume = app.buttons["managerMatchResume"]
        require(resume, in: app, timeout: 10)
        XCTAssertEqual(resume.value as? String, career["activeFixtureID"])
        tap(resume, in: app, content: true)
        let game = values(app.staticTexts["managerGameIdentity"])
        XCTAssertEqual(game["revision"], career["revision"]); XCTAssertEqual(game["gameDate"], career["gameDate"])
        XCTAssertEqual(game["fixtureID"], career["activeFixtureID"])
        XCTAssertNotNil(UUID(uuidString: game["worldID"] ?? "")); XCTAssertNotNil(UInt64(game["rngState"] ?? ""))
        return game
    }

    @MainActor private func returnFromGame(_ app: XCUIApplication) {
        tap(app.buttons["managerGameReturn"], in: app)
        waitGone(app.scrollViews["managerGameScroll"])
        tap(app.buttons["managerReturnToRoster"], in: app)
        XCTAssertTrue(app.staticTexts["managerRosterHeading"].waitForExistence(timeout: 10))
    }

    @MainActor func testCorruptPointerExplicitPreservedRecoveryCancellationRelaunchPreservesPlayers() {
        let session = UUID(), app = launch("recovery-pointer", session: session, players: true)
        defer { app.terminate() }
        let players = playerIdentities(app)
        openManagers(app); openBackup(app)
        XCTAssertTrue(app.staticTexts["managerBackupCurrentUnknown"].waitForExistence(timeout: 10))
        let inventory = openRecovery(app)
        XCTAssertEqual(inventory["blocked"], "true")
        let source = selectSource(app, kind: "preserved", count: "2"), sourceID = source["sourceID"] ?? "missing"
        let expected = sourceCareers(source)
        XCTAssertEqual(expected.map { $0["id"] ?? "" }, [firstID, secondID])
        let cancelled = prepareRecovery(app, sourceID: sourceID)
        XCTAssertEqual(careers("managerBackupPreview", in: app), expected)
        tap(app.buttons["managerBackupCancelPreview"], in: app, content: true)
        waitGone(app.staticTexts["managerBackupPreview"])
        XCTAssertTrue(app.buttons["managerRecoverySource-" + sourceID].isSelected)
        XCTAssertEqual(values(app.buttons["managerRecoverySource-" + sourceID])["selected"], "true")
        XCTAssertFalse(app.staticTexts["managerBackupCurrentSummary"].exists)
        let preview = prepareRecovery(app, sourceID: sourceID)
        XCTAssertNotEqual(preview["operationID"], cancelled["operationID"])
        review(app, kind: "Recovery"); confirm(app, kind: "Recovery")
        waitGone(app.scrollViews["managerBackupScroll"])
        assertUnselected(app, ids: [firstID, secondID])
        openBackup(app); XCTAssertEqual(careers("managerBackupCurrent", in: app), expected); closeBackup(app)
        let actualGame = openGame(app, career: expected[0])
        XCTAssertEqual(actualGame["half"], "2")
        shot(app, "manager-recovery-preserved-actual-game")
        returnFromGame(app)
        app.terminate(); app.launch(); openManagers(app)
        assertUnselected(app, ids: [firstID, secondID])
        openBackup(app); XCTAssertEqual(careers("managerBackupCurrent", in: app), expected); closeBackup(app)
        assertPlayers(app, equalTo: players)
        evidence("session=\(session)\nscenario=recovery-pointer\ninventory=\(inventory)\nsource=\(source)\ncancelled=\(cancelled)\npreview=\(preview)\nexpected=\(expected)\nactualGame=\(actualGame)\nplayers=\(players)", "manager-recovery-explicit-preserved-identities")
    }

    @MainActor func testInterruptedRecoveryAfterOneWriteFailureResumesSameOperationOnce() {
        let session = UUID(), app = launch("recovery-retry", session: session)
        defer { app.terminate() }
        openManagers(app); openBackup(app)
        XCTAssertEqual(openRecovery(app)["blocked"], "true")
        let source = selectSource(app, kind: "preserved", count: "2"), sourceID = source["sourceID"] ?? "missing"
        let expected = sourceCareers(source)
        let preview = prepareRecovery(app, sourceID: sourceID)
        review(app, kind: "Recovery"); confirm(app, kind: "Recovery")
        XCTAssertTrue(app.staticTexts["managerBackupError"].waitForExistence(timeout: 10))
        XCTAssertEqual(values(app.staticTexts["managerBackupPreview"]), preview)
        XCTAssertFalse(app.staticTexts["managerBackupCurrentSummary"].exists)
        let failure = app.staticTexts["managerBackupError"].label
        shot(app, "manager-recovery-write-failure-retained-operation")
        app.terminate(); app.launch(); openManagers(app); openBackup(app)
        let inventory = openRecovery(app)
        let interrupted = selectSource(app, kind: "interruptedRecovery", count: "2")
        XCTAssertEqual(interrupted["sourceID"], "recovery:" + (preview["operationID"] ?? "missing"))
        let resumed = prepareRecovery(app, sourceID: interrupted["sourceID"] ?? "missing")
        XCTAssertEqual(resumed["operationID"], preview["operationID"])
        XCTAssertEqual(resumed["digest"], preview["digest"])
        XCTAssertEqual(careers("managerBackupPreview", in: app), expected)
        review(app, kind: "Recovery"); confirm(app, kind: "Recovery")
        waitGone(app.scrollViews["managerBackupScroll"])
        assertUnselected(app, ids: [firstID, secondID])
        openBackup(app); XCTAssertEqual(careers("managerBackupCurrent", in: app), expected); closeBackup(app)
        app.terminate(); app.launch(); openManagers(app)
        assertUnselected(app, ids: [firstID, secondID])
        openBackup(app); XCTAssertEqual(careers("managerBackupCurrent", in: app), expected)
        evidence("session=\(session)\nscenario=recovery-retry\nsource=\(source)\noriginalPreview=\(preview)\nfailure=\(failure)\nreopenedInventory=\(inventory)\ninterruptedSource=\(interrupted)\nresumed=\(resumed)\nexpected=\(expected)", "manager-recovery-same-operation-after-relaunch")
    }

    @MainActor func testSystemFilesRoundTripMatchesSelectedBytesRestoresAndUndoesProgress() {
        let session = UUID(), app = launch("recovery-files", session: session, players: true, allowance: 600)
        defer { app.terminate() }
        let players = playerIdentities(app)
        openManagers(app); assertUnselected(app, ids: [firstID, secondID]); openBackup(app)
        let before = careers("managerBackupCurrent", in: app)
        XCTAssertEqual(before.map { $0["id"] ?? "" }, [firstID, secondID])
        let filename = "BM-QA-Manager-Recovery-" + UUID().uuidString
        exportFile(app, filename: filename)
        let exported = fileProof(app, operation: "export", outcome: "export-complete")
        XCTAssertEqual(exported["hashSource"], "exported-file")
        XCTAssertTrue((exported["filename"] ?? "").hasPrefix(filename))
        XCTAssertTrue((exported["filename"] ?? "").hasSuffix(".json"))
        XCTAssertEqual(careers("managerBackupCurrent", in: app), before)
        closeBackup(app)
        let originalGame = openGame(app, career: before[0])
        tap(app.buttons["managerGameNextHalf"], in: app)
        let changedGame = values(app.staticTexts["managerGameIdentity"])
        XCTAssertEqual(Int(changedGame["revision"] ?? ""), (Int(originalGame["revision"] ?? "") ?? -2) + 1)
        XCTAssertGreaterThan(Int(changedGame["events"] ?? "") ?? -1, Int(originalGame["events"] ?? "") ?? -1)
        XCTAssertNotEqual(changedGame["rngState"], originalGame["rngState"])
        for key in ["worldID", "fixtureID", "gameDate"] { XCTAssertEqual(changedGame[key], originalGame[key]) }
        returnFromGame(app); openBackup(app)
        let changed = careers("managerBackupCurrent", in: app)
        XCTAssertEqual(changed[0]["revision"], changedGame["revision"]); XCTAssertNotEqual(changed, before)
        importFile(app, filename: filename)
        let imported = fileProof(app, operation: "import", outcome: "file-read-complete")
        XCTAssertEqual(imported["hashSource"], "selected-file")
        XCTAssertEqual(imported["filename"], exported["filename"])
        XCTAssertEqual(imported["sha256"], exported["sha256"])
        let preview = values(app.staticTexts["managerBackupPreview"])
        XCTAssertEqual(preview["undo"], "false"); XCTAssertEqual(preview["count"], "2")
        XCTAssertEqual(careers("managerBackupPreview", in: app), before)
        review(app, kind: "Restore"); confirm(app, kind: "Restore")
        waitGone(app.scrollViews["managerBackupScroll"])
        assertUnselected(app, ids: [firstID, secondID])
        openBackup(app); XCTAssertEqual(careers("managerBackupCurrent", in: app), before)
        tap(app.buttons["managerBackupUndo"], in: app, content: true)
        let undo = values(app.staticTexts["managerBackupPreview"])
        XCTAssertEqual(undo["undo"], "true"); XCTAssertEqual(careers("managerBackupPreview", in: app), changed)
        review(app, kind: "Undo"); confirm(app, kind: "Undo")
        waitGone(app.scrollViews["managerBackupScroll"])
        assertUnselected(app, ids: [firstID, secondID])
        let undoneGame = openGame(app, career: changed[0])
        XCTAssertEqual(undoneGame, changedGame)
        returnFromGame(app); assertPlayers(app, equalTo: players)
        evidence("session=\(session)\nscenario=recovery-files\nfile=\(filename)\nexport=\(exported)\nimport=\(imported)\nbefore=\(before)\noriginalGame=\(originalGame)\nchangedGame=\(changedGame)\nchanged=\(changed)\npreview=\(preview)\nundo=\(undo)\nundoneGame=\(undoneGame)\nplayers=\(players)", "manager-recovery-system-file-bytes-and-undo")
    }

    @MainActor func testSystemPickerCancellationsAndLargestRecoveryPreviewCancelKeepCurrentUnselected() {
        let session = UUID(), app = launch("recovery-files", session: session, large: true)
        defer { app.terminate() }
        openManagers(app); assertUnselected(app, ids: [firstID, secondID]); openBackup(app)
        let before = careers("managerBackupCurrent", in: app)
        tap(app.buttons["managerBackupExport"], in: app, content: true)
        require(app.buttons["DOCPicker.actionButton"], in: app, timeout: 12)
        evidence(app.debugDescription, "manager-recovery-export-picker-hierarchy")
        cancelPicker(app)
        let status = app.staticTexts["managerBackupStatus"]
        let cancelled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND label CONTAINS %@", "취소"), object: status)
        XCTAssertEqual(XCTWaiter.wait(for: [cancelled], timeout: 10), .completed)
        XCTAssertFalse(app.staticTexts["managerBackupFileProof"].exists)
        XCTAssertEqual(careers("managerBackupCurrent", in: app), before)
        tap(app.buttons["managerBackupImport"], in: app, content: true)
        require(app.tabBars["DOC.browsingModeTabBar"], in: app, timeout: 12)
        evidence(app.debugDescription, "manager-recovery-import-picker-hierarchy")
        cancelPicker(app)
        let importCancelled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND label CONTAINS %@", "파일 선택을 취소"), object: status)
        XCTAssertEqual(XCTWaiter.wait(for: [importCancelled], timeout: 10), .completed)
        XCTAssertFalse(app.staticTexts["managerBackupFileProof"].exists)
        XCTAssertFalse(app.staticTexts["managerBackupPreview"].exists)
        XCTAssertEqual(careers("managerBackupCurrent", in: app), before)
        let inventory = openRecovery(app)
        let source = selectSource(app, kind: "legacy", count: "2")
        let preview = prepareRecovery(app, sourceID: source["sourceID"] ?? "missing")
        let reviewButton = app.buttons["managerBackupReviewRecovery"]
        reveal(reviewButton, in: app); assertTouchBounds(reviewButton, app: app)
        review(app, kind: "Recovery")
        let confirmButton = app.buttons["managerBackupConfirmRecovery"], cancel = app.buttons["managerBackupCancelConfirmation"]
        reveal(confirmButton, in: app); assertTouchBounds(confirmButton, app: app)
        reveal(cancel, in: app); assertTouchBounds(cancel, app: app)
        shot(app, "manager-recovery-largest-explicit-confirm-and-cancel")
        tap(cancel, in: app); waitGone(confirmButton)
        XCTAssertEqual(values(app.staticTexts["managerBackupPreview"]), preview)
        XCTAssertEqual(careers("managerBackupCurrent", in: app), before)
        tap(app.buttons["managerBackupCancelPreview"], in: app, content: true)
        waitGone(app.staticTexts["managerBackupPreview"])
        XCTAssertTrue(app.buttons["managerRecoverySource-" + (source["sourceID"] ?? "missing")].isSelected)
        tap(app.buttons["managerRecoveryCloseList"], in: app, content: true)
        waitGone(app.staticTexts["managerRecoveryInventory"])
        closeBackup(app); assertUnselected(app, ids: [firstID, secondID])
        shot(app, "manager-recovery-largest-cancelled-unselected-roster")
        evidence("session=\(session)\nscenario=recovery-files/AXXXL\ncurrent=\(before)\nexportCancelled=true\nimportCancelled=true\ninventory=\(inventory)\nsource=\(source)\npreview=\(preview)", "manager-recovery-system-picker-and-preview-cancellations")
    }

    @MainActor func testSystemSelectedBackupRecoversBlockedPointerPreservingSourceBytes() {
        let session = UUID(), initial = launch("recovery-files", session: session, players: true, allowance: 600)
        defer { initial.terminate() }
        let players = playerIdentities(initial)
        openManagers(initial); assertUnselected(initial, ids: [firstID, secondID]); openBackup(initial)
        let before = careers("managerBackupCurrent", in: initial)
        XCTAssertEqual(before.map { $0["id"] ?? "" }, [firstID, secondID])
        let filename = "BM-QA-Manager-Recovery-" + UUID().uuidString
        exportFile(initial, filename: filename)
        let exported = fileProof(initial, operation: "export", outcome: "export-complete")
        XCTAssertEqual(exported["hashSource"], "exported-file")
        XCTAssertTrue((exported["filename"] ?? "").hasPrefix(filename))
        XCTAssertTrue((exported["filename"] ?? "").hasSuffix(".json"))
        XCTAssertEqual(careers("managerBackupCurrent", in: initial), before)
        evidence("session=\(session)\nscenario=recovery-files\nfile=\(filename)\nexport=\(exported)\ncurrent=\(before)", "manager-recovery-blocked-file-export-proof")
        initial.terminate()

        let app = launch("recovery-files-pointer", session: session, players: true, allowance: 600)
        defer { app.terminate() }
        openManagers(app); openBackup(app)
        XCTAssertTrue(app.staticTexts["managerBackupCurrentUnknown"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["managerBackupCurrentSummary"].exists)
        let inventory = openRecovery(app)
        XCTAssertEqual(inventory["blocked"], "true")
        importFile(app, filename: filename)
        let imported = fileProof(app, operation: "import", outcome: "file-read-complete")
        XCTAssertEqual(imported["hashSource"], "selected-file")
        XCTAssertEqual(imported["filename"], exported["filename"])
        XCTAssertEqual(imported["sha256"], exported["sha256"])
        let preview = values(app.staticTexts["managerBackupPreview"])
        XCTAssertEqual(preview["recovery"], "true"); XCTAssertEqual(preview["undo"], "false")
        XCTAssertEqual(preview["count"], "2")
        XCTAssertNotNil(UUID(uuidString: preview["operationID"] ?? ""))
        XCTAssertEqual(careers("managerBackupPreview", in: app), before)
        shot(app, "manager-recovery-system-selected-file-blocked-preview")
        review(app, kind: "Recovery"); confirm(app, kind: "Recovery")
        waitGone(app.scrollViews["managerBackupScroll"])
        assertUnselected(app, ids: [firstID, secondID])
        openBackup(app); XCTAssertEqual(careers("managerBackupCurrent", in: app), before); closeBackup(app)
        app.terminate(); app.launch(); openManagers(app)
        assertUnselected(app, ids: [firstID, secondID])
        openBackup(app); XCTAssertEqual(careers("managerBackupCurrent", in: app), before); closeBackup(app)
        assertPlayers(app, equalTo: players)
        evidence("session=\(session)\nscenario=recovery-files→recovery-files-pointer\nfile=\(filename)\nexport=\(exported)\nblockedInventory=\(inventory)\nimport=\(imported)\npreview=\(preview)\nrestored=\(before)\nplayers=\(players)\nundoNotInvoked=true", "manager-recovery-system-selected-bytes-blocked-pointer")
    }

    @MainActor func testPreparedBackupWithoutPointerOffersSourcesAndRecoversSelectedGeneration() {
        let session = UUID(), app = launch("recovery-prepared", session: session)
        defer { app.terminate() }
        openManagers(app); openBackup(app)
        let inventory = openRecovery(app)
        XCTAssertEqual(inventory["blocked"], "true")
        let source = selectSource(app, kind: "generation", count: "1"), sourceID = source["sourceID"] ?? "missing"
        let expected = sourceCareers(source)
        XCTAssertEqual(expected.count, 1); XCTAssertEqual(expected[0]["id"], firstID)
        let preview = prepareRecovery(app, sourceID: sourceID)
        XCTAssertEqual(careers("managerBackupPreview", in: app), expected)
        review(app, kind: "Recovery"); confirm(app, kind: "Recovery")
        waitGone(app.scrollViews["managerBackupScroll"])
        assertUnselected(app, ids: [firstID])
        openBackup(app); XCTAssertEqual(careers("managerBackupCurrent", in: app), expected); closeBackup(app)
        let actualGame = openGame(app, career: expected[0])
        XCTAssertEqual(actualGame["half"], "1")
        returnFromGame(app)
        app.terminate(); app.launch(); openManagers(app); assertUnselected(app, ids: [firstID])
        openBackup(app); XCTAssertEqual(careers("managerBackupCurrent", in: app), expected)
        let reopened = openRecovery(app)
        XCTAssertTrue(recoverySources(app).allSatisfy { $0["selected"] == "false" })
        evidence("session=\(session)\nscenario=recovery-prepared\nfixture=prepared-seal-and-nil-pointer-without-old-candidate-not-process-kill\ninventory=\(inventory)\nsource=\(source)\npreview=\(preview)\nexpected=\(expected)\nactualGame=\(actualGame)\nreopenedInventory=\(reopened)", "manager-recovery-prepared-nil-pointer-explicit-generation")
    }

    @MainActor private func assertTouchBounds(_ button: XCUIElement, app: XCUIApplication) {
        XCTAssertGreaterThanOrEqual(button.frame.height, 43.999)
        XCTAssertGreaterThanOrEqual(button.frame.minX, app.frame.minX - 1)
        XCTAssertLessThanOrEqual(button.frame.maxX, app.frame.maxX + 1)
        XCTAssertTrue(button.isHittable)
    }

    @MainActor private func selectLocalExportLocation(_ app: XCUIApplication) {
        let local = app.otherElements.matching(NSPredicate(format: "identifier BEGINSWITH %@", "DOC.browsingRoot Source: com.apple.FileProvider.LocalStorage")).firstMatch
        if !local.exists {
            let back = app.navigationBars.buttons["BackButton"]
            XCTAssertTrue(back.waitForExistence(timeout: 5)); back.tap()
            let onDevice = app.descendants(matching: .any).matching(NSPredicate(format: "label IN %@", ["On My iPhone", "나의 iPhone"])).firstMatch
            XCTAssertTrue(onDevice.waitForExistence(timeout: 5)); onDevice.tap()
        }
    }

    @MainActor private func exportFile(_ app: XCUIApplication, filename: String) {
        tap(app.buttons["managerBackupExport"], in: app, content: true)
        let save = app.buttons["DOCPicker.actionButton"]
        require(save, in: app, timeout: 12)
        selectLocalExportLocation(app)
        let name = app.textFields["DOCPicker.filenameTextField"]
        XCTAssertTrue(name.exists); name.tap()
        name.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 100)); name.typeText(filename)
        XCTAssertTrue((name.value as? String ?? "").hasPrefix(filename))
        shot(app, "manager-recovery-system-export-filename")
        tap(save, in: app)
        XCTAssertTrue(app.staticTexts["managerBackupFileProof"].waitForExistence(timeout: 15))
    }

    @MainActor private func importFile(_ app: XCUIApplication, filename: String) {
        tap(app.buttons["managerBackupImport"], in: app, content: true)
        let browse = app.tabBars["DOC.browsingModeTabBar"].buttons.matching(NSPredicate(format: "label IN %@", ["Browse", "둘러보기"])).firstMatch
        require(browse, in: app, timeout: 8); browse.tap()
        let local = app.descendants(matching: .any).matching(NSPredicate(format: "label IN %@", ["나의 iPhone", "On My iPhone"])).firstMatch
        require(local, in: app, timeout: 8); local.tap()
        let search = app.searchFields.matching(NSPredicate(format: "label IN %@", ["검색", "Search"])).firstMatch
        require(search, in: app, timeout: 8); search.tap(); search.typeText(filename)
        let files = app.cells.matching(NSPredicate(format: "label BEGINSWITH %@", filename))
        require(files.firstMatch, in: app, timeout: 10)
        let keyboard = app.keyboards.firstMatch
        if keyboard.exists {
            let commit = keyboard.buttons.matching(NSPredicate(format: "label IN %@", ["검색", "Search", "Return", "return", "Go", "이동"])).firstMatch
            if commit.exists, commit.isHittable { commit.tap() }
            else { search.typeText(XCUIKeyboardKey.return.rawValue) }
            let dismissed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: keyboard)
            let result = XCTWaiter.wait(for: [dismissed], timeout: 5)
            if result != .completed { navigationEvidence(app, target: files.firstMatch, scroll: nil) }
            XCTAssertEqual(result, .completed)
        }
        var selectedFile: XCUIElement?
        for _ in 0..<10 {
            selectedFile = files.allElementsBoundByIndex.first {
                $0.exists && $0.isEnabled && $0.isHittable
            }
            if selectedFile != nil { break }
        }
        guard let file = selectedFile else {
            navigationEvidence(app, target: files.firstMatch, scroll: nil)
            XCTFail("현재 가져오기 창에서 같은 UUID 파일을 누를 수 없습니다."); return
        }
        file.tap()
        XCTAssertTrue(app.staticTexts["managerBackupPreview"].waitForExistence(timeout: 15))
    }

    @MainActor private func cancelPicker(_ app: XCUIApplication) {
        let cancel = app.buttons.matching(NSPredicate(format: "label IN %@", ["Cancel", "취소"])).firstMatch
        if !cancel.exists {
            let back = app.navigationBars.buttons["BackButton"]
            XCTAssertTrue(back.waitForExistence(timeout: 5)); back.tap()
        }
        require(cancel, in: app, timeout: 5); cancel.tap()
    }

    @MainActor private func require(_ element: XCUIElement, in app: XCUIApplication, timeout: TimeInterval) {
        let exists = element.waitForExistence(timeout: timeout)
        if !exists { navigationEvidence(app, target: element, scroll: nil) }
        XCTAssertTrue(exists, "필요한 실제 조작점: " + element.identifier)
    }

    @MainActor private func navigationEvidence(_ app: XCUIApplication, target: XCUIElement, scroll: XCUIElement?, trace: [String] = []) {
        let heading = app.staticTexts["managerBackupHeading"]
        if heading.exists { evidence(heading.value as? String ?? "", "manager-recovery-action-timeline") }
        evidence("target=\(target.identifier) label=\(target.label) frame=\(target.frame)\nscroll=\(scroll?.identifier ?? "missing") frame=\(String(describing: scroll?.frame))\n\(trace.joined(separator: "\n"))\n\(app.debugDescription)", "manager-recovery-navigation-failure")
        shot(app, "manager-recovery-navigation-failure")
    }

    @MainActor private func shot(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot()); attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }

    private func evidence(_ text: String, _ name: String) {
        let attachment = XCTAttachment(string: text); attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }
}
