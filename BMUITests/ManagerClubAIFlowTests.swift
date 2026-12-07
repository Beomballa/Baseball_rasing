import XCTest

final class ManagerClubAIFlowTests: XCTestCase {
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
        func visible(_ rect: CGRect, in area: CGRect) -> Bool {
            if rect.height <= area.height { return rect.minY >= area.minY && rect.maxY <= area.maxY }
            return rect.intersection(area).height >= 44 && area.contains(CGPoint(x: rect.midX, y: rect.midY))
        }
        if target.isHittable && visible(target.frame, in: app.frame.insetBy(dx: 4, dy: 4)) { return }
        let candidates = app.scrollViews.allElementsBoundByIndex.filter {
            $0.frame.intersection(app.frame).height > 44
                && $0.descendants(matching: .any).matching(identifier: target.identifier).firstMatch.exists
        }
        guard let scroll = candidates.min(by: {
            $0.frame.intersection(app.frame).width * $0.frame.intersection(app.frame).height
                < $1.frame.intersection(app.frame).width * $1.frame.intersection(app.frame).height
        }) else {
            evidence(app.debugDescription, "club-ai-no-ancestor-scroll")
            XCTFail("타 구단 AI 조작의 실제 상위 스크롤 없음: " + target.identifier); return
        }
        var unchanged = 0, trace: [String] = []
        for index in 0..<60 {
            let viewport = scroll.frame.intersection(app.frame).insetBy(dx: 5, dy: 5), before = target.frame
            if target.isHittable && visible(before, in: viewport) { return }
            let distance = max(-220, min(220, viewport.midY - before.midY))
            let origin = app.coordinate(withNormalizedOffset: .zero)
            let start = origin.withOffset(CGVector(dx: viewport.midX - app.frame.minX, dy: viewport.midY - app.frame.minY))
            start.press(forDuration: 0, thenDragTo: start.withOffset(CGVector(dx: 0, dy: distance)), withVelocity: .fast, thenHoldForDuration: 0)
            trace.append("\(index) \(before) area=\(viewport) dy=\(distance) after=\(target.frame)")
            unchanged = abs(target.frame.minY - before.minY) < 0.5 ? unchanged + 1 : 0
            if unchanged >= 3 { break }
        }
        evidence("target=\(target.identifier) frame=\(target.frame)\n\(trace.joined(separator: "\n"))\n\(app.debugDescription)", "club-ai-reveal-failure")
        shot(app, "club-ai-reveal-failure")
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

    @MainActor private func values(_ target: XCUIElement) -> [String: String] {
        XCTAssertTrue(target.waitForExistence(timeout: 10))
        guard let text = target.value as? String, let data = text.data(using: .utf8),
              let decoded = try? JSONSerialization.jsonObject(with: data) as? [String: String] else {
            XCTFail("타 구단 AI QA 값 없음: " + target.identifier); return [:]
        }
        return decoded
    }

    @MainActor private func state(_ app: XCUIApplication) -> [String: String] {
        values(app.staticTexts["managerClubAIHeading"])
    }

    private func number(_ key: String, in value: [String: String]) -> Int { Int(value[key] ?? "") ?? -1 }

    @MainActor @discardableResult private func openHome(_ app: XCUIApplication, id: String? = nil) -> String {
        let mode = app.buttons["entryManagerMode"]
        XCTAssertTrue(mode.waitForExistence(timeout: 10))
        XCTAssertGreaterThanOrEqual(mode.frame.width, 44)
        XCTAssertGreaterThanOrEqual(mode.frame.height, 44)
        tap(mode.staticTexts["감독 모드"], in: app, content: false)
        let row = id.map { app.buttons[$0] }
            ?? app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'managerCareer-'" )).firstMatch
        let found = row.waitForExistence(timeout: 10)
        if !found {
            evidence(app.debugDescription, "club-ai-entry-mode-transition-failure")
            shot(app, "club-ai-entry-mode-transition-failure")
        }
        XCTAssertTrue(found); let identity = row.identifier
        tap(row, in: app); tap(app.buttons["managerContinue"], in: app)
        XCTAssertTrue(app.staticTexts["managerWorldSummary"].waitForExistence(timeout: 10)); return identity
    }

    @MainActor private func openTraining(_ app: XCUIApplication) -> [String: String] {
        tap(app.buttons["managerWorld-training"], in: app)
        let result = state(app)
        XCTAssertEqual(result["page"], "training"); XCTAssertEqual(result["canvas"], "102e42")
        XCTAssertEqual(result["backdrop"], "solid"); return result
    }

    @MainActor private func closeTraining(_ app: XCUIApplication, discard: Bool = false) {
        tap(app.buttons["managerTrainingClose"], in: app, content: false)
        if discard { tap(app.buttons["managerTrainingDiscard"], in: app) }
        let closed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: app.scrollViews["managerTrainingScroll"])
        XCTAssertEqual(XCTWaiter.wait(for: [closed], timeout: 10), .completed)
        XCTAssertTrue(app.staticTexts["managerWorldSummary"].waitForExistence(timeout: 10))
    }

    @MainActor private func chooseTeam(_ focus: String, in app: XCUIApplication) {
        tap(app.buttons["managerTrainingTeamPlan"], in: app)
        tap(app.buttons["managerTrainingTeamFocus-" + focus], in: app)
        let closed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: app.scrollViews["managerTrainingEditorScroll"])
        XCTAssertEqual(XCTWaiter.wait(for: [closed], timeout: 10), .completed)
    }

    @MainActor private func touchBounds(_ target: XCUIElement, in app: XCUIApplication) {
        reveal(target, in: app)
        XCTAssertGreaterThanOrEqual(target.frame.width, 43.5); XCTAssertGreaterThanOrEqual(target.frame.height, 43.5)
        XCTAssertGreaterThanOrEqual(target.frame.minX, app.frame.minX - 0.5)
        XCTAssertLessThanOrEqual(target.frame.maxX, app.frame.maxX + 0.5)
    }

    @MainActor private func shot(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot()); attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }

    private func evidence(_ text: String, _ name: String) {
        let attachment = XCTAttachment(string: text); attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }

    private func attach(_ value: [String: Any], _ name: String) {
        guard let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]),
              let text = String(data: data, encoding: .utf8) else { XCTFail("AI 증거 직렬화 실패"); return }
        evidence(text, name)
    }

    @MainActor func testExplicitClubAIAdoptionSixDatesAndReadOnlyReopenPreserveOwnState() {
        let session = UUID(), app = launch("club-ai-ready", session: session)
        defer { app.terminate() }
        let manager = openHome(app), original = openTraining(app)
        XCTAssertEqual(original["clubAIAdopted"], "false")
        XCTAssertEqual(number("clubAIDecisionCount", in: original), 0)
        XCTAssertTrue(element("managerTrainingPlanOverview", in: app).exists)
        let policy = element("managerClubAIDetailsToggle", in: app)
        XCTAssertFalse(app.staticTexts["managerClubAIPolicy"].exists)
        tap(policy, in: app)
        XCTAssertTrue(app.staticTexts["managerClubAIPolicy"].exists)
        XCTAssertEqual(state(app), original)
        shot(app, "club-ai-visual-summary-with-policy-expanded")
        tap(policy, in: app)
        XCTAssertFalse(app.staticTexts["managerClubAIPolicy"].exists)
        XCTAssertEqual(state(app), original)
        touchBounds(app.buttons["managerClubAIEnable"], in: app)
        shot(app, "club-ai-before-explicit-adoption")
        tap(app.buttons["managerClubAIEnable"], in: app)
        let adopted = state(app)
        XCTAssertEqual(adopted["clubAIAdopted"], "true"); XCTAssertEqual(adopted["clubAIAdoptedAt"], original["gameDate"])
        XCTAssertNotNil(UUID(uuidString: adopted["clubAICommandID"] ?? ""))
        XCTAssertEqual(adopted["clubAICommandID"], adopted["lastCommandID"])
        XCTAssertEqual(number("clubAIRotationTeams", in: adopted), 9)
        XCTAssertEqual(number("revision", in: adopted), number("revision", in: original) + 1)
        for key in ["worldID", "managerID", "teamID", "gameDate", "dayCount", "playersFingerprint", "preparationFingerprint", "recordsFingerprint"] {
            XCTAssertEqual(adopted[key], original[key], key)
        }
        XCTAssertEqual(adopted["focus"], original["focus"])
        XCTAssertTrue(app.staticTexts["managerClubAINoLineup"].exists)
        XCTAssertTrue(app.staticTexts["managerClubAINoDay"].exists)
        reveal(app.staticTexts["managerClubAIStatus"], in: app)
        shot(app, "club-ai-explicit-adoption-no-player-change")
        attach(["session": session.uuidString, "original": original, "adopted": adopted], "club-ai-adoption-source-values")
        closeTraining(app)
        let next = app.buttons["managerAdvanceNextGameDate"].value as? String ?? ""
        XCTAssertFalse(next.isEmpty)
        tap(app.buttons["managerAdvanceNextGameDate"], in: app)
        tap(app.buttons["managerConfirmDateAdvance"], in: app)
        let settled = openTraining(app)
        XCTAssertEqual(settled["gameDate"], next)
        XCTAssertEqual(number("dayCount", in: settled), number("dayCount", in: adopted) + 6)
        XCTAssertEqual(number("revision", in: settled), number("revision", in: adopted) + 1)
        XCTAssertEqual(settled["recordsFingerprint"], adopted["recordsFingerprint"])
        XCTAssertEqual(settled["preparationFingerprint"], adopted["preparationFingerprint"])
        XCTAssertEqual(settled["clubAIFingerprint"], adopted["clubAIFingerprint"])
        XCTAssertEqual(settled["planFingerprint"], adopted["planFingerprint"])
        let dayTarget = element("managerClubAILastDay", in: app)
        let day = values(dayTarget)
        XCTAssertEqual(number("players", in: day), 234)
        XCTAssertEqual(number("trained", in: day) + number("resting", in: day), 234)
        XCTAssertEqual(day["date"], settled["latestDate"])
        reveal(dayTarget, in: app); shot(app, "club-ai-actual-other-nine-club-day")
        attach(["session": session.uuidString, "settled": settled, "day": day], "club-ai-six-dates-actual-player-decisions")
        tap(app.buttons["managerTrainingReload"], in: app)
        XCTAssertEqual(state(app)["worldFingerprint"], settled["worldFingerprint"])
        closeTraining(app)
        tap(app.buttons["managerWorld-season"], in: app)
        let season = values(app.staticTexts["managerSeasonIdentity"])
        XCTAssertEqual(season["worldID"], settled["worldID"])
        XCTAssertEqual(season["gameDate"], settled["gameDate"])
        XCTAssertEqual(season["worldFingerprint"], settled["worldFingerprint"])
        XCTAssertEqual(season["completed"], "5")
        XCTAssertEqual(season["missing"], "0")
        shot(app, "club-ai-version3-season-readonly")
        attach(["session": session.uuidString, "training": settled, "season": season], "club-ai-version3-season-source")
        tap(app.buttons["managerSeasonReturn"], in: app, content: false)
        XCTAssertTrue(app.staticTexts["managerWorldSummary"].waitForExistence(timeout: 10))
        app.terminate(); app.launch(); XCTAssertEqual(openHome(app, id: manager), manager)
        let reopened = openTraining(app)
        XCTAssertEqual(reopened["worldFingerprint"], settled["worldFingerprint"])
        XCTAssertEqual(reopened["clubAIFingerprint"], adopted["clubAIFingerprint"])
        XCTAssertEqual(values(element("managerClubAILastDay", in: app)), day)
        attach(["session": session.uuidString, "reopened": reopened, "day": day], "club-ai-readonly-reopen")
    }

    @MainActor func testLargestDirtyPlanBlocksAdoptionAndActiveMatchRemainsReadOnly() {
        let session = UUID(), app = launch("club-ai-ready", session: session, large: true)
        defer { app.terminate() }
        _ = openHome(app); let original = openTraining(app)
        let close = app.buttons["managerTrainingClose"]
        touchBounds(close, in: app)
        touchBounds(app.buttons["managerClubAIEnable"], in: app)
        chooseTeam("skills", in: app)
        XCTAssertEqual(state(app)["dirty"], "true")
        XCTAssertEqual(state(app)["worldFingerprint"], original["worldFingerprint"])
        XCTAssertEqual(state(app)["clubAIAdopted"], "false")
        let enable = app.buttons["managerClubAIEnable"]
        XCTAssertTrue(enable.exists); XCTAssertFalse(enable.isEnabled)
        XCTAssertTrue(app.staticTexts["managerClubAIDirtyNotice"].exists)
        reveal(app.staticTexts["managerClubAIDirtyNotice"], in: app)
        shot(app, "club-ai-largest-unsaved-plan-blocks-adoption")
        closeTraining(app, discard: true)
        let reopened = openTraining(app)
        XCTAssertEqual(reopened["worldFingerprint"], original["worldFingerprint"])
        XCTAssertEqual(reopened["clubAIAdopted"], "false")
        attach(["session": session.uuidString, "original": original, "reopened": reopened,
                "closeFrame": String(describing: close.frame), "appFrame": String(describing: app.frame)], "club-ai-largest-draft-and-touch-bounds")
        closeTraining(app)
        shot(app, "club-ai-largest-discard-stable-home")
        app.terminate()

        let activeSession = UUID(), active = launch("club-ai-active", session: activeSession, large: true)
        defer { active.terminate() }
        _ = openHome(active); let before = openTraining(active)
        XCTAssertFalse((before["activeFixtureID"] ?? "").isEmpty)
        XCTAssertEqual(before["clubAIAdopted"], "false")
        XCTAssertTrue(active.staticTexts["managerTrainingLocked"].exists)
        XCTAssertTrue(active.buttons["managerClubAIEnable"].exists)
        XCTAssertFalse(active.buttons["managerClubAIEnable"].isEnabled)
        XCTAssertFalse(active.buttons["managerTrainingSave"].isEnabled)
        XCTAssertFalse(active.buttons["managerTrainingTeamPlan"].isEnabled)
        tap(active.buttons["managerTrainingReload"], in: active)
        let after = state(active)
        XCTAssertEqual(after["worldFingerprint"], before["worldFingerprint"])
        XCTAssertEqual(after["recordsFingerprint"], before["recordsFingerprint"])
        reveal(active.staticTexts["managerTrainingLocked"], in: active)
        shot(active, "club-ai-largest-active-match-lock")
        attach(["session": activeSession.uuidString, "before": before, "after": after], "club-ai-active-match-readonly")
        closeTraining(active)
    }
}
