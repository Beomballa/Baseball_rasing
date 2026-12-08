import XCTest

final class ManagerInformationFlowTests: XCTestCase {
    @MainActor private func launch(_ session: UUID, large: Bool = false, scenario: String = "season-records") -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-app-entry-verification", "-entry-session", session.uuidString,
            "-entry-scenario", "empty", "-entry-manager-scenario", scenario,
            "-bm-music-enabled", "NO", "-bm-sound-enabled", "NO", "-bm-haptics-enabled", "NO", "-bm-umpire-voice-enabled", "NO"]
        if large { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] }
        app.launch(); return app
    }

    @MainActor private func reveal(_ target: XCUIElement, in app: XCUIApplication) {
        XCTAssertTrue(target.waitForExistence(timeout: 10))
        func visible(_ rect: CGRect, in area: CGRect) -> Bool {
            if rect.height <= area.height { return rect.minY >= area.minY && rect.maxY <= area.maxY }
            return rect.intersection(area).height >= 44 && area.contains(CGPoint(x: rect.midX, y: rect.midY))
        }
        if target.isHittable && visible(target.frame, in: app.frame.insetBy(dx: 4, dy: 4)) { return }
        let candidates = app.scrollViews.allElementsBoundByIndex.filter {
            $0.descendants(matching: .any).matching(identifier: target.identifier).firstMatch.exists && $0.frame.intersection(app.frame).height > 44
        }
        let activeID = target.identifier.hasPrefix("managerSeason") ? "managerSeasonScroll"
            : target.identifier.hasPrefix("managerBatting") ? "managerPreparationScroll" : "managerWorldScroll"
        let active = app.scrollViews[activeID]
        let known = active.exists && active.frame.intersection(app.frame).height > 44 ? active : nil
        guard let scroll = candidates.min(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }) ?? known else {
            evidence(app.debugDescription, "information-no-scroll"); XCTFail("정보화면 탐색 영역 없음: \(target.identifier)"); return
        }
        var unchanged = 0
        for _ in 0..<60 {
            let viewport = scroll.frame.intersection(app.frame).insetBy(dx: 5, dy: 5), before = target.frame
            if visible(before, in: viewport) && target.isHittable { return }
            let distance = max(-220, min(220, viewport.midY - before.midY))
            let origin = app.coordinate(withNormalizedOffset: .zero)
            let x = target.identifier.hasPrefix("managerWorldPlayer-") ? target.frame.midX : viewport.midX
            let dragX = max(viewport.minX + 10, min(viewport.maxX - 10, x))
            let start = origin.withOffset(CGVector(dx: dragX - app.frame.minX, dy: viewport.midY - app.frame.minY))
            start.press(forDuration: 0, thenDragTo: start.withOffset(CGVector(dx: 0, dy: distance)), withVelocity: .slow, thenHoldForDuration: 0.2)
            unchanged = abs(target.frame.minY - before.minY) < 0.5 ? unchanged + 1 : 0
            if unchanged >= 3 { break }
        }
        evidence("target=\(target.identifier) \(target.frame)\n\(app.debugDescription)", "information-reveal-failure")
        shot(app, "information-reveal-failure")
        XCTAssertTrue(target.isHittable)
        XCTAssertTrue(visible(target.frame, in: scroll.frame.intersection(app.frame).insetBy(dx: 5, dy: 5)))
    }

    @MainActor private func tap(_ element: XCUIElement, in app: XCUIApplication, content: Bool = true) {
        XCTAssertTrue(element.waitForExistence(timeout: 10))
        if content { reveal(element, in: app) }
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true AND hittable == true"), object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 5), .completed)
        element.tap()
    }
    @MainActor private func values(_ element: XCUIElement) -> [String: String] {
        XCTAssertTrue(element.waitForExistence(timeout: 10))
        guard let raw = element.value as? String, let data = raw.data(using: .utf8),
              let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: String] else {
            XCTFail("정보화면 QA 값 없음: \(element.identifier)"); return [:]
        }
        return parsed
    }
    @MainActor private func rowQuery(_ app: XCUIApplication) -> XCUIElementQuery {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'managerWorldPlayer-'"))
    }
    @MainActor private func openHome(_ app: XCUIApplication) -> String {
        tap(app.buttons["entryManagerMode"].staticTexts["감독 모드"], in: app, content: false)
        let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'managerCareer-'" )).firstMatch
        tap(row, in: app); tap(app.buttons["managerContinue"], in: app)
        let identity = app.staticTexts["managerWorldSummary"]
        XCTAssertTrue(identity.waitForExistence(timeout: 10)); return identity.value as? String ?? ""
    }
    @MainActor private func openPage(_ key: String, in app: XCUIApplication) {
        tap(app.buttons["managerWorld-" + key], in: app)
        let title = app.staticTexts["managerWorldPageTitle"]
        let theme = values(title)
        XCTAssertEqual(theme["page"], key); XCTAssertEqual(theme["canvas"], "102e42"); XCTAssertEqual(theme["backdrop"], "solid")
        XCTAssertFalse(app.buttons["managerAdvanceOneDay"].exists)
        XCTAssertFalse(app.buttons["managerAdvanceNextGameDate"].exists)
    }
    @MainActor private func openTraining(_ app: XCUIApplication) {
        tap(app.buttons["managerWorld-training"], in: app)
        let title = app.staticTexts["managerTrainingHeading"]
        let theme = values(title)
        XCTAssertEqual(theme["page"], "training"); XCTAssertEqual(theme["canvas"], "102e42")
        XCTAssertEqual(theme["backdrop"], "solid")
        let front = app.scrollViews["managerTrainingScroll"]
        XCTAssertTrue(front.exists)
        var boundary: [[String: String]] = []
        for id in ["managerAdvanceOneDay", "managerAdvanceNextGameDate"] {
            let mainControl = app.buttons[id]
            let exists = mainControl.exists
            let hittable = exists && mainControl.isHittable
            XCTAssertFalse(front.buttons[id].exists)
            XCTAssertFalse(hittable, "훈련 모달 뒤 날짜 명령을 조작할 수 없어야 합니다.")
            boundary.append(["identifier": id, "exists": String(exists), "hittable": String(hittable)])
        }
        evidence(String(data: try! JSONSerialization.data(withJSONObject: boundary, options: [.sortedKeys]), encoding: .utf8)!,
                 "information-training-modal-boundary")
    }
    @MainActor private func checkPlayer(_ app: XCUIApplication, role: String) -> [String: String] {
        tap(app.buttons["managerRosterKind-" + role], in: app)
        XCTAssertEqual(app.staticTexts["managerRosterGroup-" + role].label, role == "batter" ? "야수 14명" : "투수 12명")
        let row = rowQuery(app).firstMatch, before = values(row)
        XCTAssertEqual(before["role"], role); XCTAssertNotNil(UUID(uuidString: before["playerID"] ?? ""))
        tap(row, in: app)
        let detail = app.staticTexts["managerRosterPlayerDetail"], after = values(detail)
        for key in ["playerID", "teamID", "name", "number", "position", "role", "gameDate", "fatigue"] { XCTAssertEqual(before[key], after[key], key) }
        XCTAssertEqual(before["primaryStats"], after["primaryStats"])
        XCTAssertEqual(before["honors"], after["honors"])
        XCTAssertEqual(after["abilityCount"], role == "batter" ? "6" : "4")
        let keys = (after["abilityKeys"] ?? "").split(separator: ",").map(String.init)
        XCTAssertEqual(Set(keys), Set(role == "batter" ? ["contact", "power", "discipline", "speed", "defense", "arm"] : ["velocity", "control", "stuff", "stamina"]))
        var actual = before
        let close = app.buttons["managerRosterPlayerClose"]
        XCTAssertGreaterThanOrEqual(close.frame.width, 43.5)
        XCTAssertGreaterThanOrEqual(close.frame.height, 43.5)
        XCTAssertGreaterThanOrEqual(close.frame.minX, app.frame.minX - 0.5)
        XCTAssertLessThanOrEqual(close.frame.maxX, app.frame.maxX + 0.5)
        actual["closeFrame"] = String(describing: close.frame)
        actual["appFrame"] = String(describing: app.frame)
        for key in keys {
            let metric = app.descendants(matching: .any).matching(identifier: "managerAbility-" + (before["playerID"] ?? "") + "-" + key).firstMatch
            XCTAssertTrue(metric.exists); actual["ability-" + key] = metric.value as? String ?? metric.label
        }
        let estimate = app.staticTexts["managerRosterMarketEstimate"]
        let range = values(estimate)
        XCTAssertEqual(range["unit"], "만원")
        XCTAssertGreaterThan(Int(range["lower"] ?? "") ?? 0, 0)
        XCTAssertGreaterThan(Int(range["upper"] ?? "") ?? 0, Int(range["lower"] ?? "") ?? 0)
        XCTAssertTrue(app.staticTexts["참고용 · 실제 연봉·계약액 아님"].exists)
        actual["marketRange"] = estimate.label
        shot(app, "information-" + role + "-detail")
        let seasonToggle = app.descendants(matching: .any).matching(identifier: "managerRosterFullSeasonRecords").firstMatch
        XCTAssertFalse(app.staticTexts["managerRosterRecordCoverage"].exists)
        tap(seasonToggle, in: app)
        XCTAssertTrue(app.staticTexts["managerRosterRecordCoverage"].waitForExistence(timeout: 10))
        tap(app.buttons["managerRosterPlayerClose"], in: app, content: false)
        XCTAssertTrue(app.textFields["managerRosterSearch"].waitForExistence(timeout: 10))
        return actual
    }
    @MainActor private func shot(_ app: XCUIApplication, _ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot()); a.name = name; a.lifetime = .keepAlways; add(a)
    }
    private func evidence(_ text: String, _ name: String) {
        let a = XCTAttachment(string: text); a.name = name; a.lifetime = .keepAlways; add(a)
    }

    @MainActor func testRosterRolesSearchPlayerDefinitionsClubDetailAndReadOnlyReturn() {
        let session = UUID(), app = launch(session)
        defer { app.terminate() }
        let original = openHome(app); XCTAssertFalse(original.isEmpty)
        openPage("roster", in: app)
        XCTAssertEqual(app.staticTexts["managerRosterCount"].label, "26명 · 투수 12명 · 야수 14명")
        let displayRules = app.descendants(matching: .any).matching(identifier: "managerRosterDisplayRules").firstMatch
        tap(displayRules, in: app)
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "전 구단 일정 완료 후에는 타이틀")).firstMatch.exists)
        tap(displayRules, in: app)
        shot(app, "information-roster-cards")
        let batter = checkPlayer(app, role: "batter"), pitcher = checkPlayer(app, role: "pitcher")
        let search = app.textFields["managerRosterSearch"]
        tap(search, in: app); search.typeText((pitcher["name"] ?? "") + "\n")
        let searchResults = rowQuery(app).allElementsBoundByIndex.map(values)
        XCTAssertFalse(searchResults.isEmpty)
        XCTAssertTrue(searchResults.allSatisfy { $0["name"] == pitcher["name"] })
        XCTAssertTrue(searchResults.contains { $0["playerID"] == pitcher["playerID"] })
        tap(app.buttons["managerWorldReturn"], in: app, content: false)
        XCTAssertEqual(app.staticTexts["managerWorldSummary"].value as? String, original)
        openTraining(app)
        XCTAssertTrue(app.staticTexts["managerTrainingPlanStatus"].exists)
        shot(app, "information-training-solid-background")
        tap(app.buttons["managerTrainingClose"], in: app, content: false)
        tap(app.buttons["managerWorld-season"], in: app)
        let seasonBefore = values(app.staticTexts["managerSeasonIdentity"])
        let clubRow = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'managerSeasonStanding-'" )).firstMatch
        let clubBefore = values(clubRow)
        tap(clubRow, in: app)
        XCTAssertTrue(app.staticTexts["managerSeasonClubDetail"].waitForExistence(timeout: 10))
        shot(app, "information-club-description")
        tap(app.buttons["managerSeasonClubClose"], in: app, content: false)
        XCTAssertEqual(values(app.staticTexts["managerSeasonIdentity"]), seasonBefore)
        tap(app.buttons["managerSeasonReturn"], in: app, content: false)
        XCTAssertEqual(app.staticTexts["managerWorldSummary"].value as? String, original)
        evidence(String(data: try! JSONSerialization.data(withJSONObject: ["session": session.uuidString, "batter": batter, "pitcher": pitcher, "club": clubBefore, "season": seasonBefore], options: [.sortedKeys]), encoding: .utf8)!, "information-readonly-source-identities")
    }

    @MainActor func testLargestRosterAbilityDescriptionAndTrainingKeepControlsReachable() {
        let session = UUID(), app = launch(session, large: true, scenario: "season-empty")
        defer { app.terminate() }
        let original = openHome(app)
        openPage("roster", in: app)
        let button = app.buttons["managerRosterKind-batter"]
        reveal(button, in: app); XCTAssertGreaterThanOrEqual(button.frame.height, 43.5)
        XCTAssertGreaterThanOrEqual(button.frame.minX, -0.5); XCTAssertLessThanOrEqual(button.frame.maxX, app.frame.maxX + 0.5)
        shot(app, "information-largest-roster")
        let player = checkPlayer(app, role: "batter")
        tap(app.buttons["managerWorldReturn"], in: app, content: false)
        openTraining(app)
        let title = app.staticTexts["managerTrainingHeading"]
        reveal(title, in: app); shot(app, "information-largest-training")
        tap(app.buttons["managerTrainingClose"], in: app, content: false)
        tap(app.buttons["managerWorldPrepare"], in: app)
        let preparation = values(app.staticTexts["managerPreparationHeading"])
        XCTAssertEqual(preparation["canvas"], "102e42"); XCTAssertEqual(preparation["backdrop"], "solid")
        tap(app.buttons["managerBatting-0"], in: app)
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'managerLineupCandidate-'" )).count, 14)
        shot(app, "information-largest-preparation-candidates")
        tap(app.buttons["managerLineupCloseCandidates"], in: app, content: false)
        tap(app.buttons["managerWorldReturn"], in: app, content: false)
        XCTAssertEqual(app.staticTexts["managerWorldSummary"].value as? String, original)
        evidence(String(data: try! JSONSerialization.data(withJSONObject: ["session": session.uuidString, "player": player], options: [.sortedKeys]), encoding: .utf8)!, "information-largest-identities")
    }
}
