import XCTest

final class ManagerTrainingFlowTests: XCTestCase {
    @MainActor private func launch(_ scenario: String, session: UUID, large: Bool = false) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-app-entry-verification", "-entry-session", session.uuidString,
            "-entry-scenario", "empty", "-entry-manager-scenario", scenario,
            "-bm-music-enabled", "NO", "-bm-sound-enabled", "NO", "-bm-haptics-enabled", "NO", "-bm-umpire-voice-enabled", "NO"]
        if large { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] }
        app.launch(); return app
    }

    @MainActor private func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    @MainActor private func reveal(_ target: XCUIElement, in app: XCUIApplication) {
        XCTAssertTrue(target.waitForExistence(timeout: 10))
        let targetID = target.identifier
        func visible(_ rect: CGRect, in area: CGRect) -> Bool {
            if rect.height <= area.height { return rect.minY >= area.minY && rect.maxY <= area.maxY }
            return rect.intersection(area).height >= 44 && area.contains(CGPoint(x: rect.midX, y: rect.midY))
        }
        if target.isHittable && visible(target.frame, in: app.frame.insetBy(dx: 4, dy: 4)) { return }
        let candidates = app.scrollViews.allElementsBoundByIndex.filter {
            $0.frame.intersection(app.frame).height > 44
                && $0.descendants(matching: .any).matching(identifier: targetID).firstMatch.exists
        }
        guard let ancestor = candidates.min(by: { $0.frame.intersection(app.frame).width * $0.frame.intersection(app.frame).height
            < $1.frame.intersection(app.frame).width * $1.frame.intersection(app.frame).height }) else {
            evidence(app.debugDescription, "training-no-ancestor-scroll"); XCTFail("훈련 조작의 실제 상위 스크롤 없음: " + targetID); return
        }
        let scrollID = ancestor.identifier
        let scroll = scrollID.isEmpty
            ? app.scrollViews.containing(.any, identifier: targetID).firstMatch
            : app.scrollViews.matching(identifier: scrollID).firstMatch
        var unchanged = 0, trace: [String] = []
        for index in 0..<60 {
            guard scroll.exists, target.exists else {
                evidence("target=\(targetID) scroll=\(scrollID)\n\(trace.joined(separator: "\n"))\n\(app.debugDescription)", "training-scroll-disappeared")
                XCTFail("훈련 스크롤 탐색 중 대상 또는 상위 화면이 닫혔습니다: " + targetID); return
            }
            let viewport = scroll.frame.intersection(app.frame).insetBy(dx: 5, dy: 5), before = target.frame
            if target.isHittable && visible(before, in: viewport) { return }
            let required: CGFloat
            if before.height <= viewport.height && before.maxY > viewport.maxY {
                required = viewport.maxY - before.maxY - 12
            } else if before.height <= viewport.height && before.minY < viewport.minY {
                required = viewport.minY - before.minY + 12
            } else {
                required = viewport.midY - before.midY
            }
            let maximum = min(CGFloat(180), viewport.height * 0.3)
            var distance = max(-maximum, min(maximum, required))
            let minimumPan = min(CGFloat(32), maximum)
            if distance != 0 && abs(distance) < minimumPan { distance = distance < 0 ? -minimumPan : minimumPan }
            let origin = app.coordinate(withNormalizedOffset: .zero)
            // Both training scrolls have 16pt content padding; pan outside the option buttons and right indicator.
            let start = origin.withOffset(CGVector(dx: viewport.minX + 3 - app.frame.minX, dy: viewport.midY - app.frame.minY))
            start.press(forDuration: 0, thenDragTo: start.withOffset(CGVector(dx: 0, dy: distance)), withVelocity: .slow, thenHoldForDuration: 0.15)
            guard scroll.exists, target.exists else {
                evidence("target=\(targetID) scroll=\(scrollID) before=\(before) area=\(viewport) dy=\(distance)\n\(trace.joined(separator: "\n"))\n\(app.debugDescription)", "training-scroll-disappeared")
                XCTFail("훈련 드래그 뒤 대상 또는 상위 화면이 닫혔습니다: " + targetID); return
            }
            trace.append("\(index) scroll=\(scrollID) \(before) area=\(viewport) required=\(required) dy=\(distance) after=\(target.frame)")
            unchanged = abs(target.frame.minY - before.minY) < 0.5 ? unchanged + 1 : 0
            if unchanged >= 3 { break }
        }
        evidence("target=\(targetID) frame=\(target.frame)\n\(trace.joined(separator: "\n"))\n\(app.debugDescription)", "training-reveal-failure")
        shot(app, "training-reveal-failure")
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

    @MainActor private func values(_ element: XCUIElement) -> [String: String] {
        XCTAssertTrue(element.waitForExistence(timeout: 10))
        guard let raw = element.value as? String, let data = raw.data(using: .utf8),
              let result = try? JSONSerialization.jsonObject(with: data) as? [String: String] else {
            XCTFail("훈련 QA 값 없음: " + element.identifier); return [:]
        }
        return result
    }

    private func number(_ key: String, in value: [String: String]) -> Int { Int(value[key] ?? "") ?? -1 }
    private func decimal(_ key: String, in value: [String: String]) -> Double { Double(value[key] ?? "") ?? .nan }
    @MainActor private func state(_ app: XCUIApplication) -> [String: String] { values(app.staticTexts["managerTrainingHeading"]) }
    @MainActor private func row(_ id: String, in app: XCUIApplication) -> XCUIElement { app.buttons["managerTrainingPlayer-" + id] }
    @MainActor private func rows(_ app: XCUIApplication) -> XCUIElementQuery {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'managerTrainingPlayer-'"))
    }

    @MainActor @discardableResult private func openHome(_ app: XCUIApplication, id: String? = nil) -> String {
        tap(app.buttons["entryManagerMode"].staticTexts["감독 모드"], in: app, content: false)
        let target = id.map { app.buttons[$0] } ?? app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'managerCareer-'" )).firstMatch
        XCTAssertTrue(target.waitForExistence(timeout: 10)); let selected = target.identifier
        tap(target, in: app); tap(app.buttons["managerContinue"], in: app)
        XCTAssertTrue(app.staticTexts["managerWorldSummary"].waitForExistence(timeout: 10)); return selected
    }

    @MainActor func testCoachCardUpgradeFailureRelaunchProtectionAndFinanceMatch() {
        executionTimeAllowance = 600
        let session = UUID(), app = launch("coach-upgrade", session: session)
        defer { app.terminate() }
        let manager = openHome(app)
        let open = app.buttons["managerCoachOpen"], library = app.buttons["managerCoachLibraryTab"]
        let card = app.buttons["managerCoachCard-pitching-S"], confirm = app.buttons["managerCoachUpgradeConfirm"]
        let close = app.buttons["managerCoachCardClose"], title = app.staticTexts["managerCoachUpgradeLevel"]
        func goToGrowth() {
            _ = openTraining(app)
            tap(open, in: app); tap(library, in: app, content: false)
            tap(card, in: app); tap(app.buttons["managerCoachGrowth"], in: app)
        }
        goToGrowth()
        XCTAssertEqual(title.label, "Lv.1 → Lv.2")
        shot(app, "coach-upgrade-confirmation")
        tap(confirm, in: app)
        XCTAssertTrue(app.staticTexts["Lv.2 달성"].waitForExistence(timeout: 10))
        shot(app, "coach-upgrade-success")
        let charge = element("managerCoachUpgradeCharged", in: app)
        XCTAssertTrue(charge.exists)
        XCTAssertEqual(charge.value as? String, "−200만 원")
        XCTAssertTrue(element("managerCoachUpgradeEffects", in: app).exists)
        tap(close, in: app, content: false)
        tap(card, in: app); tap(app.buttons["managerCoachGrowth"], in: app)
        tap(confirm, in: app)
        XCTAssertTrue(app.staticTexts["Lv.3 달성"].waitForExistence(timeout: 10))
        tap(close, in: app, content: false)
        tap(card, in: app); tap(app.buttons["managerCoachGrowth"], in: app)
        XCTAssertEqual(title.label, "Lv.3 → Lv.4")
        tap(confirm, in: app)
        XCTAssertTrue(app.staticTexts["Lv.3 유지"].waitForExistence(timeout: 10))
        shot(app, "coach-upgrade-failure-card")
        XCTAssertEqual(charge.value as? String, "−500만 원")
        let protection = element("managerCoachUpgradeProtection", in: app)
        XCTAssertTrue(protection.exists)
        XCTAssertTrue(protection.label.contains("100%"))
        let history = app.buttons["managerCoachUpgradeHistory"]
        XCTAssertEqual(history.value as? String, "3건, 접힘")
        tap(history, in: app)
        XCTAssertEqual(history.value as? String, "3건, 펼쳐짐")
        let failedRecord = app.descendants(matching: .any).matching(identifier: "managerCoachUpgradeHistoryRow")
            .matching(NSPredicate(format: "label BEGINSWITH %@", "실패")).firstMatch
        reveal(failedRecord, in: app)
        XCTAssertTrue(failedRecord.label.contains("Lv.3 유지"))
        XCTAssertTrue(failedRecord.label.contains("−500만 원"))
        shot(app, "coach-upgrade-expanded-history")
        tap(history, in: app)
        let review = app.buttons["managerCoachUpgradeRetryReview"]
        reveal(review, in: app); shot(app, "coach-upgrade-failed-and-protected")
        tap(review, in: app)
        XCTAssertEqual(title.label, "Lv.3 → Lv.4")
        // The confirm label and later real protected receipt are stable; a top-edge swipe can dismiss this iOS sheet.
        XCTAssertTrue(confirm.waitForExistence(timeout: 10))
        XCTAssertTrue(confirm.label.contains("보호 시도 확정"))
        shot(app, "coach-upgrade-protected-rate")
        app.terminate(); app.launch()
        _ = openHome(app, id: manager)
        goToGrowth()
        XCTAssertEqual(title.label, "Lv.3 → Lv.4")
        XCTAssertTrue(confirm.label.contains("보호 시도 확정"))
        shot(app, "coach-upgrade-protection-reopened")
        tap(confirm, in: app)
        XCTAssertTrue(app.staticTexts["Lv.4 달성"].waitForExistence(timeout: 10))
        reveal(app.buttons["managerCoachUpgradeHistory"], in: app)
        shot(app, "coach-upgrade-result-summary")
        tap(close, in: app, content: false)
        tap(app.buttons["managerCoachClose"], in: app, content: false)
        closeTraining(app)
        tap(app.buttons["managerFinanceOpen"], in: app)
        let expense = app.staticTexts.matching(identifier: "managerFinanceBalances")
            .matching(NSPredicate(format: "label BEGINSWITH %@", "누적 코치 강화 지출")).firstMatch
        XCTAssertTrue(expense.waitForExistence(timeout: 10))
        XCTAssertEqual(expense.label, "누적 코치 강화 지출, 15,000,000원")
        shot(app, "coach-upgrade-expense-ledger")
    }

    @MainActor func testLargestCoachUpgradeResultCanReadChargeAndOpenHistory() {
        let app = launch("coach-upgrade", session: UUID(), large: true)
        defer { app.terminate() }
        _ = openHome(app)
        _ = openTraining(app)
        tap(app.buttons["managerCoachOpen"], in: app)
        tap(app.buttons["managerCoachLibraryTab"], in: app, content: false)
        tap(app.buttons["managerCoachCard-pitching-S"], in: app)
        tap(app.buttons["managerCoachGrowth"], in: app)
        tap(app.buttons["managerCoachUpgradeConfirm"], in: app)
        XCTAssertTrue(app.staticTexts["Lv.2 달성"].waitForExistence(timeout: 10))
        let charge = element("managerCoachUpgradeCharged", in: app)
        reveal(charge, in: app)
        XCTAssertEqual(charge.value as? String, "−200만 원")
        XCTAssertLessThanOrEqual(charge.frame.maxX, app.frame.maxX)
        shot(app, "coach-upgrade-largest-charge")
        let history = app.buttons["managerCoachUpgradeHistory"]
        tap(history, in: app)
        XCTAssertEqual(history.value as? String, "1건, 펼쳐짐")
        let newest = element("managerCoachUpgradeHistoryRow", in: app)
        reveal(newest, in: app)
        XCTAssertTrue(newest.label.contains("Lv.1 → Lv.2"))
        XCTAssertTrue(newest.label.contains("−200만 원"))
        XCTAssertLessThanOrEqual(newest.frame.maxX, app.frame.maxX)
        shot(app, "coach-upgrade-largest-history")
    }

    @MainActor func testCoachEffectsAndClubFinanceInExistingManagerNavigation() {
        let session = UUID(), app = launch("training-ready", session: session)
        defer { app.terminate() }
        let manager = openHome(app)
        tap(app.buttons["managerFinanceOpen"], in: app)
        XCTAssertTrue(element("managerFinancePending", in: app).exists)
        shot(app, "club-finance-before-first-date")
        tap(app.buttons["managerWorldReturn"], in: app, content: false)
        tap(app.buttons["managerAdvanceNextGameDate"], in: app)
        tap(app.buttons["managerConfirmDateAdvance"], in: app)
        tap(app.buttons["managerFinanceOpen"], in: app)
        XCTAssertTrue(element("managerFinanceAvailable", in: app).exists)
        XCTAssertTrue(element("managerFinanceNextPay", in: app).exists)
        shot(app, "club-finance-readonly-dashboard")
        tap(app.buttons["managerWorldReturn"], in: app, content: false)
        _ = openTraining(app)
        XCTAssertTrue(app.staticTexts["managerTrainingActiveCoaches"].exists)
        shot(app, "training-assigned-coaches")
        closeTraining(app)
        app.terminate()
        let reopened = launch("training-ready", session: session)
        _ = openHome(reopened, id: manager)
        tap(reopened.buttons["managerFinanceOpen"], in: reopened)
        XCTAssertTrue(element("managerFinanceAvailable", in: reopened).exists)
    }

    @MainActor func testCoachPresetSavesAppliesReopensAndConfirmsDismissal() {
        let app = launch("training-ready", session: UUID()); defer { app.terminate() }
        let manager = openHome(app), original = openTraining(app)
        tap(app.buttons["managerCoachOpen"], in: app)
        let heading = app.staticTexts["managerCoachHeading"], close = app.buttons["managerCoachClose"]
        XCTAssertTrue(heading.waitForExistence(timeout: 10))
        let one = app.buttons["managerCoachPreset-1"], two = app.buttons["managerCoachPreset-2"]
        XCTAssertTrue(one.label.contains("적용 중"))
        let count = app.staticTexts["managerCoachDraftCount"]
        XCTAssertEqual(count.label, "2 / 3 배치")
        shot(app, "manager-coach-preset-board-opening")
        tap(two, in: app)
        XCTAssertEqual(count.label, "0 / 3 배치")
        let library = app.buttons["managerCoachLibraryTab"], card = app.buttons["managerCoachCard-hitting-C"]
        tap(library, in: app, content: false)
        XCTAssertTrue(app.staticTexts["managerCoachLibraryCount"].label.contains("2명"))
        shot(app, "manager-coach-library")
        tap(card, in: app)
        tap(app.buttons["managerCoachGrowth"], in: app)
        XCTAssertTrue(app.staticTexts["managerCoachGrowthNotice"].waitForExistence(timeout: 10))
        tap(app.buttons["managerCoachCardClose"], in: app)
        tap(card, in: app)
        let placement = app.buttons["managerCoachPlace"]
        XCTAssertTrue(placement.waitForExistence(timeout: 10))
        XCTAssertEqual(placement.label, "등록")
        shot(app, "manager-coach-card-actions")
        tap(placement, in: app)
        XCTAssertEqual(count.label, "1 / 3 배치")
        let save = app.buttons["managerCoachSave"], apply = app.buttons["managerCoachApply"]
        XCTAssertFalse(apply.isEnabled)
        tap(save, in: app, content: false)
        XCTAssertTrue(one.label.contains("적용 중"))
        XCTAssertFalse(two.label.contains("적용 중"))
        tap(apply, in: app, content: false)
        XCTAssertTrue(two.label.contains("적용 중"))
        shot(app, "manager-coach-preset-board-applied")
        tap(close, in: app, content: false)
        let saved = state(app)
        XCTAssertEqual(number("revision", in: saved), number("revision", in: original) + 2)
        app.terminate(); app.launch()
        _ = openHome(app, id: manager); _ = openTraining(app)
        tap(app.buttons["managerCoachOpen"], in: app)
        XCTAssertTrue(two.waitForExistence(timeout: 10))
        XCTAssertTrue(two.label.contains("적용 중")); XCTAssertEqual(count.label, "1 / 3 배치")
        tap(library, in: app, content: false)
        tap(card, in: app)
        tap(app.buttons["managerCoachDismiss"], in: app)
        let impact = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "프리셋 1, 프리셋 2")).firstMatch
        XCTAssertTrue(impact.waitForExistence(timeout: 10))
        shot(app, "manager-coach-dismiss-confirmation")
        tap(app.buttons["managerCoachCardClose"], in: app)
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        tap(card, in: app); tap(app.buttons["managerCoachDismiss"], in: app)
        tap(app.buttons["managerCoachConfirmDismiss"], in: app)
        XCTAssertTrue(app.staticTexts["managerCoachLibraryCount"].label.contains("1명"))
        XCTAssertFalse(card.exists)
        tap(app.buttons["managerCoachBoardTab"], in: app, content: false)
        XCTAssertEqual(count.label, "0 / 3 배치")
        tap(one, in: app)
        XCTAssertEqual(count.label, "1 / 3 배치")
        tap(close, in: app, content: false)
        let dismissed = state(app)
        XCTAssertEqual(number("revision", in: dismissed), number("revision", in: original) + 3)
        for key in ["gameDate", "dayCount", "focus", "planReceiptCount", "recordsFingerprint", "draftFingerprint"] {
            XCTAssertNotNil(original[key], key)
            XCTAssertEqual(dismissed[key], original[key], key)
        }
        attach(["before": original, "afterPresets": saved, "afterDismissal": dismissed], "manager-coach-official-boundaries")
    }

    @MainActor func testLargestCoachStaffCanReachLastSlotAndCardActions() {
        let app = launch("training-ready", session: UUID(), large: true); defer { app.terminate() }
        _ = openHome(app); _ = openTraining(app)
        tap(app.buttons["managerCoachOpen"], in: app)
        let heading = app.staticTexts["managerCoachHeading"], close = app.buttons["managerCoachClose"]
        XCTAssertTrue(heading.waitForExistence(timeout: 10))
        XCTAssertGreaterThanOrEqual(close.frame.height, 44)
        XCTAssertTrue(app.frame.contains(close.frame))
        let scroll = app.scrollViews["managerCoachScroll"], last = app.buttons["managerCoachField-baserunning"]
        for _ in 0..<8 where !last.isHittable { scroll.swipeUp(velocity: .slow) }
        XCTAssertTrue(last.label.contains("공석"))
        XCTAssertTrue(last.frame.intersects(scroll.frame.intersection(app.frame)))
        XCTAssertTrue(close.isHittable)
        shot(app, "manager-coach-largest-last-slot")
        tap(app.buttons["managerCoachLibraryTab"], in: app, content: false)
        let card = app.buttons["managerCoachCard-hitting-C"]
        tap(card, in: app)
        let sheetClose = app.buttons["managerCoachCardClose"]
        XCTAssertTrue(sheetClose.waitForExistence(timeout: 10))
        XCTAssertGreaterThanOrEqual(sheetClose.frame.height, 44)
        XCTAssertTrue(app.frame.contains(sheetClose.frame))
        tap(app.buttons["managerCoachGrowth"], in: app)
        XCTAssertTrue(app.staticTexts["managerCoachGrowthNotice"].waitForExistence(timeout: 10))
        shot(app, "manager-coach-largest-growth")
        tap(sheetClose, in: app)
        tap(close, in: app, content: false)
        XCTAssertTrue(app.staticTexts["managerTrainingHeading"].waitForExistence(timeout: 10))
    }

    @MainActor func testCoachAttendanceDrawAndPresetShareOneSavedInventory() {
        let app = launch("training-ready", session: UUID()); defer { app.terminate() }
        let manager = openHome(app), before = openTraining(app)
        let coach = app.buttons["managerCoachOpen"], recruit = app.buttons["managerCoachRecruitTab"]
        let three = app.buttons["managerCoachPreset-3"], one = app.buttons["managerCoachPreset-1"]
        let balance = app.staticTexts["managerCoachTicketBalance"]
        let attendance = app.buttons["managerCoachAttendanceOpen"], claim = app.buttons["managerCoachAttendanceClaim"]
        let attendanceClose = app.buttons["managerCoachAttendanceClose"]
        tap(coach, in: app); tap(three, in: app); tap(recruit, in: app, content: false)
        // The training-ready scenario already completes our first fixture. Other fixtures do not add tickets.
        XCTAssertEqual(balance.label, "영입권 11장")
        tap(attendance, in: app)
        XCTAssertEqual(app.staticTexts["managerCoachAttendanceCount"].label, "누적 0 / 30일")
        XCTAssertEqual(app.staticTexts["managerCoachAttendanceToday"].label, "영입권 1장")
        shot(app, "manager-coach-attendance-day-one")
        tap(claim, in: app)
        XCTAssertEqual(app.staticTexts["managerCoachAttendanceCount"].label, "누적 1 / 30일")
        XCTAssertFalse(claim.isEnabled)
        tap(attendanceClose, in: app, content: false)
        let attendanceDismissed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: attendanceClose)
        XCTAssertEqual(XCTWaiter.wait(for: [attendanceDismissed], timeout: 5), .completed)
        XCTAssertEqual(balance.label, "영입권 12장")
        shot(app, "manager-coach-envelope-desk")
        tap(app.buttons["managerCoachDraw-1"], in: app)
        XCTAssertTrue(app.staticTexts["managerCoachRecruitResults"].waitForExistence(timeout: 10))
        let featured = app.buttons["managerCoachDrawFeatured"]
        XCTAssertTrue(featured.exists)
        XCTAssertFalse(app.staticTexts["managerCoachDrawProgress"].exists)
        shot(app, "manager-coach-scout-result")
        tap(app.buttons["managerCoachDrawPlace"], in: app, content: false)
        tap(app.buttons["managerCoachDrawPlace-3"], in: app, content: false)
        XCTAssertEqual(app.staticTexts["managerCoachDraftCount"].label, "1 / 3 배치")
        tap(app.buttons["managerCoachSave"], in: app, content: false)
        XCTAssertTrue(one.label.contains("적용 중"))
        tap(app.buttons["managerCoachClose"], in: app, content: false)
        let after = state(app)
        XCTAssertEqual(number("revision", in: after), number("revision", in: before) + 3)
        for key in ["gameDate", "dayCount", "focus", "planReceiptCount", "recordsFingerprint"] {
            XCTAssertEqual(before[key], after[key], key)
        }
        app.terminate(); app.launch()
        _ = openHome(app, id: manager); _ = openTraining(app)
        tap(coach, in: app); tap(three, in: app)
        XCTAssertEqual(app.staticTexts["managerCoachDraftCount"].label, "1 / 3 배치")
        XCTAssertTrue(one.label.contains("적용 중"))
        tap(recruit, in: app, content: false)
        XCTAssertEqual(balance.label, "영입권 11장")
        tap(app.buttons["managerCoachDrawReview"], in: app)
        XCTAssertTrue(featured.waitForExistence(timeout: 10))
        tap(app.buttons["managerCoachDrawBack"], in: app, content: false)
        tap(attendance, in: app)
        XCTAssertFalse(claim.isEnabled)
        XCTAssertEqual(app.staticTexts["managerCoachAttendanceCount"].label, "누적 1 / 30일")
        attach(["before": before, "after": after], "manager-coach-attendance-recruit-official-boundary")
    }

    @MainActor func testTenCoachRevealUsesSavedBatchAndKeepsHighestCenteredDuringSelection() {
        let app = launch("training-ready", session: UUID()); defer { app.terminate() }
        let manager = openHome(app), initial = openTraining(app)
        let coach = app.buttons["managerCoachOpen"], recruit = app.buttons["managerCoachRecruitTab"]
        let draw = app.buttons["managerCoachDraw-10"], review = app.buttons["managerCoachDrawReview"]
        let progress = app.staticTexts["managerCoachDrawProgress"], back = app.buttons["managerCoachDrawBack"]
        let balance = app.staticTexts["managerCoachTicketBalance"]
        tap(coach, in: app); tap(recruit, in: app, content: false)
        XCTAssertEqual(balance.label, "영입권 11장")
        tap(draw, in: app)
        XCTAssertTrue(progress.waitForExistence(timeout: 10))
        XCTAssertEqual(progress.label, "0 / 10장 공개")
        tap(app.buttons["managerCoachDrawNext"], in: app, content: false)
        XCTAssertEqual(progress.label, "1 / 10장 공개")
        XCTAssertTrue(element("managerCoachDrawRevealed-0", in: app).exists)
        shot(app, "manager-coach-ten-reveal-in-progress")
        tap(back, in: app, content: false)
        XCTAssertEqual(balance.label, "영입권 1장"); XCTAssertFalse(draw.isEnabled)
        tap(review, in: app); XCTAssertEqual(progress.label, "1 / 10장 공개")
        tap(app.buttons["managerCoachDrawRevealAll"], in: app, content: false)
        let featured = app.buttons["managerCoachDrawFeatured"]
        XCTAssertTrue(featured.waitForExistence(timeout: 10))
        let winner = featured.label
        let thumbnails = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'managerCoachRecruitResult-'"))
        XCTAssertEqual(thumbnails.count, 9)
        let order = ["D", "C", "B", "A", "S", "SS", "SSS"]
        func rank(_ label: String) -> Int? {
            let grade = label.components(separatedBy: ", ").first { $0.hasSuffix(" 등급") }
            return grade.flatMap { order.firstIndex(of: String($0.dropLast(3))) }
        }
        let cardRanks = thumbnails.allElementsBoundByIndex.compactMap { rank($0.label) }
        let featuredRank = rank(winner)
        XCTAssertEqual(cardRanks.count, 9); XCTAssertNotNil(featuredRank)
        XCTAssertEqual(([featuredRank ?? -1] + cardRanks).max(), featuredRank)
        shot(app, "manager-coach-ten-final")
        tap(thumbnails.firstMatch, in: app)
        XCTAssertEqual(featured.label, winner)
        XCTAssertTrue(app.staticTexts["managerCoachDrawSelection"].label.hasPrefix("선택 · "))
        tap(app.buttons["managerCoachDrawLibrary"], in: app, content: false)
        XCTAssertTrue(app.staticTexts["managerCoachLibraryCount"].waitForExistence(timeout: 10))
        tap(app.buttons["managerCoachClose"], in: app, content: false)
        let saved = state(app)
        XCTAssertEqual(number("revision", in: saved), number("revision", in: initial) + 1)
        for key in ["gameDate", "dayCount", "focus", "planReceiptCount", "recordsFingerprint"] {
            XCTAssertEqual(saved[key], initial[key], key)
        }
        app.terminate(); app.launch()
        _ = openHome(app, id: manager); _ = openTraining(app)
        tap(coach, in: app); tap(recruit, in: app, content: false)
        XCTAssertEqual(balance.label, "영입권 1장")
        tap(review, in: app)
        XCTAssertTrue(featured.waitForExistence(timeout: 10)); XCTAssertEqual(featured.label, winner)
        XCTAssertEqual(thumbnails.count, 9)
        attach(["before": initial, "after": saved, "featured": winner], "manager-coach-ten-readonly-boundary")
    }

    @MainActor private func openTraining(_ app: XCUIApplication) -> [String: String] {
        tap(app.buttons["managerWorld-training"], in: app)
        let result = state(app)
        XCTAssertEqual(result["page"], "training"); XCTAssertEqual(result["canvas"], "102e42"); XCTAssertEqual(result["backdrop"], "solid")
        return result
    }

    @MainActor private func closeTraining(_ app: XCUIApplication) {
        tap(app.buttons["managerTrainingClose"], in: app, content: false)
        waitForTrainingDismissal(app)
    }

    @MainActor private func waitForTrainingDismissal(_ app: XCUIApplication) {
        let closed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: app.scrollViews["managerTrainingScroll"])
        XCTAssertEqual(XCTWaiter.wait(for: [closed], timeout: 10), .completed)
        XCTAssertTrue(app.staticTexts["managerWorldSummary"].waitForExistence(timeout: 10))
    }

    @MainActor private func chooseTeam(_ focus: String, in app: XCUIApplication) {
        tap(app.buttons["managerTrainingTeamPlan"], in: app)
        tap(app.buttons["managerTrainingTeamFocus-" + focus], in: app)
        XCTAssertFalse(app.scrollViews["managerTrainingEditorScroll"].exists)
    }

    @MainActor private func choose(_ playerID: String, ability: String?, in app: XCUIApplication) {
        tap(row(playerID, in: app), in: app)
        XCTAssertEqual(values(app.staticTexts["managerTrainingPlayerDetail"])["playerID"], playerID)
        tap(app.buttons[ability.map { "managerTrainingFocus-" + $0 } ?? "managerTrainingRest"], in: app)
        XCTAssertFalse(app.scrollViews["managerTrainingEditorScroll"].exists)
    }

    @MainActor private func changeRole(_ role: String, in app: XCUIApplication) {
        tap(app.buttons["managerTrainingRole-" + role], in: app)
        XCTAssertEqual(rows(app).count, role == "batter" ? 14 : 12)
    }

    @MainActor private func actualParticipant(_ role: String, in app: XCUIApplication) -> [String: String] {
        changeRole(role, in: app)
        let metric = role == "batter" ? "todayPA" : "todayPitches"
        guard let participant = rows(app).allElementsBoundByIndex.map(values).first(where: { number(metric, in: $0) > 0 }) else {
            XCTFail("현재 완료 경기의 실제 참가 선수 없음"); return [:]
        }
        XCTAssertNotNil(UUID(uuidString: participant["playerID"] ?? "")); return participant
    }

    private func samePlayer(_ before: [String: String], _ after: [String: String]) {
        for key in ["playerID", "teamID", "name", "number", "position", "role"] { XCTAssertEqual(before[key], after[key], key) }
    }

    @MainActor private func shot(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot()); attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }
    private func evidence(_ text: String, _ name: String) {
        let attachment = XCTAttachment(string: text); attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }
    private func attach(_ value: [String: Any], _ name: String) {
        guard let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]), let text = String(data: data, encoding: .utf8) else {
            XCTFail("훈련 증거 직렬화 실패"); return
        }
        evidence(text, name)
    }

    @MainActor private func visualDetailsReadOnly(_ app: XCUIApplication) {
        let before = state(app)
        XCTAssertTrue(element("managerTrainingPlanOverview", in: app).exists)
        let rules = element("managerTrainingRulesToggle", in: app)
        let ai = element("managerClubAIDetailsToggle", in: app)
        XCTAssertFalse(app.staticTexts["managerClubAIPolicy"].exists)
        shot(app, "training-compact-plan-and-fatigue-summary")
        tap(rules, in: app)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "하루 성장 총량")).firstMatch.exists)
        XCTAssertEqual(state(app), before)
        shot(app, "training-rules-expanded-readonly")
        tap(rules, in: app)
        tap(ai, in: app)
        XCTAssertTrue(app.staticTexts["managerClubAIPolicy"].exists)
        XCTAssertEqual(state(app), before)
        tap(ai, in: app)
        XCTAssertFalse(app.staticTexts["managerClubAIPolicy"].exists)
        let first = values(rows(app).firstMatch), id = first["playerID"] ?? ""
        XCTAssertNotNil(UUID(uuidString: id))
        let details = element("managerTrainingPlayerDetails-" + id, in: app)
        tap(details, in: app)
        XCTAssertTrue(app.staticTexts["컨디션 \(100 - number("fatigue", in: first)) · 현재 피로 기준"].exists)
        XCTAssertEqual(values(row(id, in: app)), first)
        XCTAssertEqual(state(app), before)
        shot(app, "training-player-visual-details-expanded-readonly")
        tap(details, in: app)
        XCTAssertEqual(state(app), before)
        attach(["before": before, "after": state(app), "player": first], "training-disclosure-projections-do-not-save")
    }

    @MainActor func testTrainingDateConfirmationShowsChosenDateAndCancelLeavesPlan() {
        let app = launch("training-ready", session: UUID())
        defer { app.terminate() }
        _ = openHome(app)
        _ = openTraining(app)
        chooseTeam("skills", in: app)
        tap(app.buttons["managerTrainingSave"], in: app)
        let saved = state(app)
        let origin = saved["gameDate"] ?? ""
        let next = app.buttons["managerTrainingNextAction"]
        XCTAssertTrue(next.waitForExistence(timeout: 10))
        let target = next.value as? String ?? ""
        XCTAssertFalse(target.isEmpty); XCTAssertNotEqual(target, origin)
        let day = app.buttons["managerTrainingNextActionOneDay"]
        XCTAssertTrue(day.waitForExistence(timeout: 10))
        let tomorrow = day.value as? String ?? ""
        XCTAssertFalse(tomorrow.isEmpty); XCTAssertNotEqual(tomorrow, target)
        tap(day, in: app)
        let dayRange = app.staticTexts["managerTrainingNextActionOneDayDateRange"]
        XCTAssertTrue(dayRange.waitForExistence(timeout: 10))
        XCTAssertEqual(dayRange.label, origin + " → " + tomorrow)
        shot(app, "training-one-day-correct-confirm-date")
        tap(app.buttons["managerTrainingNextActionOneDayCancel"], in: app, content: false)
        XCTAssertEqual(state(app), saved)
        tap(next, in: app)
        let range = app.staticTexts["managerTrainingNextActionDateRange"]
        XCTAssertTrue(range.waitForExistence(timeout: 10))
        XCTAssertEqual(range.label, origin + " → " + target)
        shot(app, "training-next-fixture-correct-confirm-date")
        tap(app.buttons["managerTrainingNextActionConfirm"], in: app, content: false)
        waitForTrainingDismissal(app)
        XCTAssertTrue(app.staticTexts["managerOpenedDate"].label.contains(target))
        XCTAssertFalse(app.staticTexts["managerGameIdentity"].exists)
    }

    @MainActor func testExplicitPlanSixClosingDatesActualPlayersAndReadOnlyReopen() {
        executionTimeAllowance = 600
        let session = UUID(), app = launch("training-ready", session: session)
        defer { app.terminate() }
        let manager = openHome(app), original = openTraining(app)
        XCTAssertEqual(original["adopted"], "false"); XCTAssertEqual(number("dayCount", in: original), 0)
        visualDetailsReadOnly(app)
        let batter = actualParticipant("batter", in: app), pitcher = actualParticipant("pitcher", in: app)
        let batterID = batter["playerID"] ?? "", pitcherID = pitcher["playerID"] ?? ""
        chooseTeam("skills", in: app)
        changeRole("batter", in: app); choose(batterID, ability: "contact", in: app)
        changeRole("pitcher", in: app); choose(pitcherID, ability: nil, in: app)
        XCTAssertEqual(state(app)["worldFingerprint"], original["worldFingerprint"])
        tap(app.buttons["managerTrainingSave"], in: app)
        let saved = state(app)
        XCTAssertEqual(saved["adopted"], "true"); XCTAssertEqual(saved["adoptedAt"], original["gameDate"])
        XCTAssertEqual(number("revision", in: saved), number("revision", in: original) + 1)
        XCTAssertEqual(number("dayCount", in: saved), 0); XCTAssertEqual(saved["recordsFingerprint"], original["recordsFingerprint"])
        XCTAssertFalse(app.buttons["managerTrainingSave"].isEnabled)
        let savedPitcher = values(row(pitcherID, in: app)); samePlayer(pitcher, savedPitcher)
        XCTAssertEqual(savedPitcher["fatigue"], pitcher["fatigue"])
        let pitches = decimal("todayPitches", in: pitcher), stamina = decimal("ability-stamina", in: pitcher)
        XCTAssertEqual(number("pendingGameCost", in: savedPitcher), Int((pitches * (0.3 + 0.002 * (100 - stamina))).rounded()))
        changeRole("batter", in: app)
        let savedBatter = values(row(batterID, in: app)); samePlayer(batter, savedBatter)
        XCTAssertEqual(savedBatter["ability-contact"], batter["ability-contact"])
        XCTAssertEqual(number("pendingGameCost", in: savedBatter), number("todayPA", in: batter))
        shot(app, "training-saved-plan-no-player-change")
        attach(["session": session.uuidString, "original": original, "saved": saved, "batter": savedBatter, "pitcher": savedPitcher], "training-before-date-source-values")
        let nextAction = app.buttons["managerTrainingNextAction"]
        XCTAssertTrue(nextAction.waitForExistence(timeout: 10))
        let next = nextAction.value as? String ?? ""
        XCTAssertFalse(next.isEmpty)
        tap(nextAction, in: app)
        tap(app.buttons["managerTrainingNextActionCancel"], in: app, content: false)
        XCTAssertEqual(state(app), saved)
        tap(nextAction, in: app)
        shot(app, "training-direct-next-date-confirm")
        tap(app.buttons["managerTrainingNextActionConfirm"], in: app, content: false)
        waitForTrainingDismissal(app)
        let after = openTraining(app)
        XCTAssertEqual(after["gameDate"], next); XCTAssertEqual(number("dayCount", in: after), 6)
        XCTAssertEqual(after["recordsFingerprint"], saved["recordsFingerprint"])
        XCTAssertEqual(number("revision", in: after), number("revision", in: saved) + 1)
        let finalBatter = values(row(batterID, in: app)); samePlayer(batter, finalBatter)
        XCTAssertGreaterThan(decimal("ability-contact", in: finalBatter), decimal("ability-contact", in: batter))
        // 영입이나 보유가 아닌 적용 중인 C 타격 코치의 7%만 난이도 기준에 더합니다.
        var expectedContact = decimal("ability-contact", in: batter)
        var preDayFatigue = number("fatigue", in: batter)
        for index in 0..<6 {
            let load = index == 0 ? number("todayPA", in: batter) : 0
            let afterGame = min(100, preDayFatigue + load)
            expectedContact = min(100, expectedContact + 0.03 * max(0.7, 1 - max(0, Double(afterGame - 40)) * 0.005) * 1.07)
            preDayFatigue = max(0, min(100, afterGame + 4) - 4)
        }
        XCTAssertEqual(decimal("ability-contact", in: finalBatter), expectedContact, accuracy: 1e-10)
        XCTAssertEqual(finalBatter["lastCoachGrowthPercent"], "7")
        for ability in ["power", "discipline", "speed", "defense", "arm"] { XCTAssertEqual(finalBatter["ability-" + ability], batter["ability-" + ability]) }
        var expectedFatigue = number("fatigue", in: batter)
        for index in 0..<6 {
            let actualDayCost = index == 0 ? number("todayPA", in: batter) : 0
            expectedFatigue = max(0, min(100, expectedFatigue + actualDayCost + 4) - 4)
        }
        XCTAssertEqual(number("fatigue", in: finalBatter), expectedFatigue)
        changeRole("pitcher", in: app)
        let finalPitcher = values(row(pitcherID, in: app)); samePlayer(pitcher, finalPitcher)
        XCTAssertEqual(number("fatigue", in: finalPitcher), 0)
        for ability in ["velocity", "control", "stuff", "stamina"] { XCTAssertEqual(finalPitcher["ability-" + ability], pitcher["ability-" + ability]) }
        let lastDay = values(app.staticTexts["managerTrainingLastDay"])
        XCTAssertEqual(lastDay["players"], "260")
        XCTAssertEqual(number("revision", in: lastDay), number("revision", in: after))
        tap(element("managerTrainingSettlementToggle", in: app), in: app)
        XCTAssertEqual(state(app), after)
        shot(app, "training-six-dates-settled-pitcher-rest")
        tap(element("managerTrainingSettlementToggle", in: app), in: app)
        XCTAssertEqual(state(app), after)
        attach(["session": session.uuidString, "after": after, "batter": finalBatter, "pitcher": finalPitcher], "training-six-dates-source-results")
        closeTraining(app)
        tap(app.buttons["managerWorld-season"], in: app)
        let season = values(app.staticTexts["managerSeasonIdentity"])
        XCTAssertEqual(season["worldID"], after["worldID"]); XCTAssertEqual(season["gameDate"], after["gameDate"])
        XCTAssertEqual(season["worldFingerprint"], after["worldFingerprint"])
        XCTAssertEqual(season["completed"], "5"); XCTAssertEqual(season["missing"], "0")
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'managerSeasonStanding-'" )).count, 10)
        shot(app, "training-grown-world-season-records")
        attach(["session": session.uuidString, "training": after, "season": season], "training-version2-season-read-only")
        tap(app.buttons["managerSeasonReturn"], in: app, content: false)
        app.terminate(); app.launch(); XCTAssertEqual(openHome(app, id: manager), manager)
        let reopened = openTraining(app)
        XCTAssertEqual(reopened["worldFingerprint"], after["worldFingerprint"])
        XCTAssertEqual(reopened["dayCount"], after["dayCount"]); XCTAssertEqual(reopened["recordsFingerprint"], after["recordsFingerprint"])
        tap(app.buttons["managerTrainingReload"], in: app)
        XCTAssertEqual(state(app)["worldFingerprint"], after["worldFingerprint"])
        XCTAssertEqual(nextAction.label, "경기 준비")
        tap(nextAction, in: app)
        XCTAssertTrue(app.staticTexts["managerPreparedFixture"].waitForExistence(timeout: 10))
    }

    @MainActor func testFailedPlanSameIntentRetryDraftDiscardAndActiveMatchLock() {
        let session = UUID(), app = launch("training-write-failure", session: session)
        defer { app.terminate() }
        _ = openHome(app); let original = openTraining(app)
        chooseTeam("skills", in: app)
        let draft = state(app)
        tap(app.buttons["managerTrainingSave"], in: app)
        XCTAssertTrue(app.staticTexts["managerTrainingError"].waitForExistence(timeout: 10))
        let failed = state(app), command = failed["lastCommandID"] ?? ""
        XCTAssertNotNil(UUID(uuidString: command)); XCTAssertEqual(failed["worldFingerprint"], original["worldFingerprint"])
        XCTAssertEqual(failed["draftFingerprint"], draft["draftFingerprint"]); XCTAssertEqual(failed["adopted"], "false")
        shot(app, "training-plan-write-failure-draft")
        tap(app.buttons["managerTrainingClose"], in: app, content: false)
        tap(app.buttons["managerTrainingKeepEditing"], in: app)
        XCTAssertEqual(state(app)["lastCommandID"], command)
        tap(app.buttons["managerTrainingSave"], in: app)
        let saved = state(app)
        XCTAssertEqual(saved["lastCommandID"], command); XCTAssertEqual(number("planReceiptCount", in: saved), 1)
        XCTAssertEqual(number("revision", in: saved), number("revision", in: original) + 1)
        XCTAssertEqual(saved["dayCount"], "0"); XCTAssertEqual(saved["recordsFingerprint"], original["recordsFingerprint"])
        XCTAssertFalse(app.buttons["managerTrainingSave"].isEnabled)
        chooseTeam("conditioning", in: app)
        tap(app.buttons["managerTrainingClose"], in: app, content: false)
        tap(app.buttons["managerTrainingDiscard"], in: app)
        waitForTrainingDismissal(app)
        shot(app, "training-discard-stable-home")
        let reopened = openTraining(app)
        XCTAssertEqual(reopened["focus"], "skills"); XCTAssertEqual(reopened["worldFingerprint"], saved["worldFingerprint"])
        attach(["session": session.uuidString, "failed": failed, "saved": saved, "reopened": reopened], "training-failure-same-intent-and-discard")
        app.terminate()
        let activeSession = UUID(), active = launch("training-active", session: activeSession)
        defer { active.terminate() }
        _ = openHome(active); let activeBefore = openTraining(active)
        XCTAssertFalse((activeBefore["activeFixtureID"] ?? "").isEmpty)
        XCTAssertTrue(active.staticTexts["managerTrainingLocked"].exists)
        XCTAssertFalse(active.buttons["managerTrainingSave"].isEnabled)
        XCTAssertFalse(active.buttons["managerTrainingTeamPlan"].isEnabled)
        tap(active.buttons["managerTrainingReload"], in: active)
        XCTAssertEqual(state(active)["worldFingerprint"], activeBefore["worldFingerprint"])
        shot(active, "training-active-match-lock")
        attach(["session": activeSession.uuidString, "before": activeBefore, "after": state(active)], "training-active-snapshot-readonly")
    }

    @MainActor func testLargestTrainingPlayerChoicesTouchBoundsAndUnsavedCancel() {
        let session = UUID(), app = launch("training-ready", session: session, large: true)
        defer { app.terminate() }
        _ = openHome(app); let original = openTraining(app)
        let close = app.buttons["managerTrainingClose"]
        XCTAssertGreaterThanOrEqual(close.frame.height, 43.5); XCTAssertGreaterThanOrEqual(close.frame.width, 43.5)
        XCTAssertGreaterThanOrEqual(close.frame.minX, app.frame.minX - 0.5); XCTAssertLessThanOrEqual(close.frame.maxX, app.frame.maxX + 0.5)
        XCTAssertTrue(element("managerTrainingPlanOverview", in: app).exists)
        XCTAssertTrue(element("managerTrainingRulesToggle", in: app).exists)
        XCTAssertFalse(app.staticTexts["managerClubAIPolicy"].exists)
        shot(app, "training-largest-plan-heading")
        chooseTeam("conditioning", in: app)
        changeRole("pitcher", in: app)
        let player = values(rows(app).firstMatch), id = player["playerID"] ?? ""
        tap(row(id, in: app), in: app)
        XCTAssertEqual(values(app.staticTexts["managerTrainingPlayerDetail"])["playerID"], id)
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'managerTrainingFocus-'" )).count, 4)
        let stamina = app.buttons["managerTrainingFocus-stamina"]
        reveal(stamina, in: app)
        XCTAssertGreaterThanOrEqual(stamina.frame.height, 43.5)
        XCTAssertGreaterThanOrEqual(stamina.frame.minX, app.frame.minX - 0.5); XCTAssertLessThanOrEqual(stamina.frame.maxX, app.frame.maxX + 0.5)
        shot(app, "training-largest-pitcher-focus-and-value")
        tap(stamina, in: app)
        XCTAssertEqual(state(app)["worldFingerprint"], original["worldFingerprint"])
        tap(app.buttons["managerTrainingClose"], in: app, content: false)
        tap(app.buttons["managerTrainingKeepEditing"], in: app)
        XCTAssertEqual(state(app)["dirty"], "true")
        tap(app.buttons["managerTrainingClose"], in: app, content: false)
        tap(app.buttons["managerTrainingDiscard"], in: app)
        waitForTrainingDismissal(app)
        shot(app, "training-discard-stable-home")
        let reopened = openTraining(app)
        XCTAssertEqual(reopened["worldFingerprint"], original["worldFingerprint"]); XCTAssertEqual(reopened["adopted"], "false")
        attach(["session": session.uuidString, "original": original, "reopened": reopened, "player": player,
                "closeFrame": String(describing: close.frame), "appFrame": String(describing: app.frame)], "training-largest-touch-and-draft-only")
    }
}
