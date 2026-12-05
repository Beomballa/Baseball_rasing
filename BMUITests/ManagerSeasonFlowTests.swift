import XCTest

final class ManagerSeasonFlowTests: XCTestCase {
    @MainActor private func launch(_ scenario: String = "season-records", session: UUID, large: Bool = false) -> XCUIApplication {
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
        guard let scroll = actual ?? scrolls.first else { XCTFail("목표 스크롤 없음"); return }
        func area() -> CGRect { scroll.frame.intersection(app.frame).insetBy(dx: 4, dy: 4) }
        func visible(_ frame: CGRect, _ viewport: CGRect) -> Bool {
            if frame.height <= viewport.height { return frame.minY >= viewport.minY && frame.maxY <= viewport.maxY }
            let exposed = frame.intersection(viewport)
            return exposed.width >= 44 && exposed.height >= 44 && frame.midY >= viewport.minY + 22 && frame.midY <= viewport.maxY - 22
        }
        let first = area()
        guard first.height > 44 else { XCTFail("유효 스크롤 영역 없음"); return }
        let step = min(220, first.height * 0.4)
        let limit = min(100, max(12, Int((abs(target.frame.midY - first.midY) / step).rounded(.up)) + 12))
        var unchanged = 0
        for _ in 0..<limit {
            let viewport = area(), before = target.frame
            if visible(before, viewport) { break }
            let maximum = min(220, viewport.height * 0.4), distance = viewport.midY - before.midY
            let origin = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0))
            let start = origin.withOffset(CGVector(dx: viewport.midX - scroll.frame.minX, dy: viewport.midY - scroll.frame.minY))
            start.press(forDuration: 0.08, thenDragTo: start.withOffset(CGVector(dx: 0, dy: max(-maximum, min(maximum, distance)))), withVelocity: .slow, thenHoldForDuration: 0.15)
            unchanged = abs(target.frame.minY - before.minY) < 0.5 ? unchanged + 1 : 0
            if unchanged >= 2 { break }
        }
        if !visible(target.frame, area()) || !target.isHittable {
            evidence("target=\(target.identifier) \(target.frame)\nscroll=\(scroll.identifier) \(scroll.frame)\n\(app.debugDescription)", "season-navigation-failure")
            shot(app, "season-navigation-failure")
        }
        XCTAssertTrue(visible(target.frame, area())); XCTAssertTrue(target.isHittable)
    }

    @MainActor private func tap(_ target: XCUIElement, in app: XCUIApplication, content: Bool = false) {
        XCTAssertTrue(target.waitForExistence(timeout: 10))
        if content { reveal(target, in: app) }
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true AND hittable == true"), object: target)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 5), .completed)
        XCTAssertTrue(target.isEnabled); XCTAssertTrue(target.isHittable); target.tap()
    }

    @MainActor private func tapTab(_ tab: String, in app: XCUIApplication) {
        let identifier = "managerSeasonTab-" + tab, target = app.buttons["managerSeasonTab-" + tab]
        if !target.exists {
            let scroll = app.scrollViews["managerSeasonScroll"]
            XCTAssertTrue(scroll.waitForExistence(timeout: 10))
            let viewport = scroll.frame.intersection(app.frame).insetBy(dx: 4, dy: 4)
            guard viewport.height > 44 else { XCTFail("시즌 탭 탐색 영역 없음"); return }
            let coverage = app.staticTexts["managerSeasonCount"]
            let detail = app.staticTexts["managerSeasonPlayerDetail"]
            let above = detail.exists || (coverage.exists && coverage.frame.maxY < viewport.minY)
            let step = min(220, viewport.height * 0.4)
            let distance = coverage.exists ? abs(coverage.frame.midY - viewport.midY) : viewport.height * 8
            let limit = min(100, max(12, Int((distance / step).rounded(.up)) + 12))
            var unchanged = 0, trace: [String] = []
            for index in 0..<limit {
                if target.exists { break }
                let before = coverage.exists ? coverage.frame : nil
                let origin = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0))
                let start = origin.withOffset(CGVector(dx: viewport.midX - scroll.frame.minX, dy: viewport.midY - scroll.frame.minY))
                start.press(forDuration: 0.08, thenDragTo: start.withOffset(CGVector(dx: 0, dy: above ? step : -step)), withVelocity: .slow, thenHoldForDuration: 0.15)
                let after = coverage.exists ? coverage.frame : nil
                trace.append("\(index): coverage=\(String(describing: before)) after=\(String(describing: after)) direction=\(above ? "up-content" : "down-content")")
                if let before, let after { unchanged = abs(after.minY - before.minY) < 0.5 ? unchanged + 1 : 0 }
                if unchanged >= 2 { break }
            }
            if !target.exists {
                evidence("target=\(identifier)\nscroll=\(scroll.frame)\n\(trace.joined(separator: "\n"))\n\(app.debugDescription)", "season-tab-search-failure")
                shot(app, "season-tab-search-failure")
            }
        }
        tap(target, in: app, content: true)
    }

    @MainActor @discardableResult private func openHome(_ app: XCUIApplication, managerID: String? = nil) -> String {
        tap(app.buttons["entryManagerMode"], in: app)
        let row = managerID.map { app.buttons[$0] } ?? app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'managerCareer-'" )).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10)); let id = row.identifier
        tap(row, in: app, content: true); tap(app.buttons["managerContinue"], in: app, content: true)
        XCTAssertTrue(app.staticTexts["managerWorldSummary"].waitForExistence(timeout: 10)); return id
    }
    @MainActor private func openSeason(_ app: XCUIApplication) {
        tap(app.buttons["managerWorld-season"], in: app, content: true)
        XCTAssertTrue(app.staticTexts["managerSeasonIdentity"].waitForExistence(timeout: 10))
    }
    @MainActor private func values(_ element: XCUIElement) -> [String: String] {
        XCTAssertTrue(element.waitForExistence(timeout: 10))
        guard let text = element.value as? String, let data = text.data(using: .utf8),
              let result = try? JSONSerialization.jsonObject(with: data) as? [String: String] else { XCTFail("시즌 QA 값 없음"); return [:] }
        return result
    }
    @MainActor private func state(_ app: XCUIApplication) -> [String: String] { values(app.staticTexts["managerSeasonIdentity"]) }
    private func number(_ key: String, _ value: [String: String]) -> Int { Int(value[key] ?? "") ?? -1 }
    private func sameWorld(_ before: [String: String], _ after: [String: String]) {
        for key in ["worldID", "revision", "gameDate", "worldFingerprint", "rngFingerprint", "completed", "missing"] { XCTAssertEqual(before[key], after[key], key) }
    }
    @MainActor private func rows(_ app: XCUIApplication) -> XCUIElementQuery {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'managerSeasonPlayer-'"))
    }
    @MainActor private func closeSeason(_ app: XCUIApplication) {
        tap(app.buttons["managerSeasonReturn"], in: app)
        let closed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: app.scrollViews["managerSeasonScroll"])
        XCTAssertEqual(XCTWaiter.wait(for: [closed], timeout: 10), .completed)
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND hittable == true"), object: app.buttons["managerReturnToRoster"])
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 10), .completed)
    }
    @MainActor private func shot(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot()); attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }
    private func evidence(_ text: String, _ name: String) {
        let attachment = XCTAttachment(string: text); attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }

    @MainActor func testCollectedStandingsPlayerFiltersEvidenceReturnAndReadOnlyReopen() {
        let session = UUID(), app = launch(session: session)
        defer { app.terminate() }
        let manager = openHome(app)
        let homeIdentity = app.staticTexts["managerWorldSummary"].value as? String
        let homeDate = app.staticTexts["managerOpenedDate"].label
        openSeason(app)
        let baseline = state(app), ownTeam = baseline["teamID"] ?? ""
        XCTAssertEqual(baseline["completed"], "10"); XCTAssertEqual(baseline["missing"], "0"); XCTAssertEqual(baseline["partial"], "false")
        XCTAssertEqual(baseline["worldFingerprint"]?.count, 64)
        let standings = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'managerSeasonStanding-'"))
        XCTAssertEqual(standings.count, 10)
        let table = standings.allElementsBoundByIndex.map(values)
        XCTAssertTrue(table.allSatisfy { ($0["asset"] ?? "").hasPrefix("Club-") && $0["league"] == "kbo" })
        XCTAssertEqual(Set(table.compactMap { $0["asset"] }).count, 10)
        let assetsByTeam = Dictionary(uniqueKeysWithValues: table.map { ($0["teamID"] ?? "", $0["asset"] ?? "") })
        XCTAssertEqual(table.filter { $0["own"] == "true" }.map { $0["teamID"] ?? "" }, [ownTeam])
        XCTAssertEqual(table.reduce(0) { $0 + number("G", $1) }, 20)
        XCTAssertEqual(table.reduce(0) { $0 + number("W", $1) }, table.reduce(0) { $0 + number("L", $1) })
        XCTAssertEqual(table.reduce(0) { $0 + number("RF", $1) }, table.reduce(0) { $0 + number("RA", $1) })
        reveal(standings.firstMatch, in: app)
        shot(app, "season-collected-standings")
        tapTab("batters", in: app)
        let selectedClub = values(app.descendants(matching: .any)["managerSeasonSelectedClub"])
        XCTAssertEqual(selectedClub["teamID"], ownTeam); XCTAssertEqual(selectedClub["asset"], assetsByTeam[ownTeam])
        XCTAssertEqual(app.buttons["managerSeasonTeamFilter"].value as? String, ownTeam)
        XCTAssertEqual(rows(app).count, 14)
        let actual = rows(app).allElementsBoundByIndex.first { number("G", values($0)) > 0 }
        XCTAssertNotNil(actual)
        guard let actual else { return }
        let batter = values(actual), playerID = batter["playerID"] ?? ""
        XCTAssertNotNil(UUID(uuidString: playerID)); XCTAssertEqual(batter["teamID"], ownTeam); XCTAssertEqual(batter["G"], "2")
        XCTAssertGreaterThanOrEqual(number("AB", batter), number("H", batter))
        if number("AB", batter) > 0 {
            XCTAssertEqual(Double(batter["AVG"] ?? "") ?? -1, Double(number("H", batter)) / Double(number("AB", batter)), accuracy: 0.0000001)
        }
        tap(actual, in: app, content: true)
        XCTAssertEqual(values(app.staticTexts["managerSeasonPlayerDetail"]), batter)
        let fixtureIDs = (batter["fixtureIDs"] ?? "").split(separator: ",").map(String.init)
        XCTAssertEqual(fixtureIDs.count, 2)
        guard let fixtureID = fixtureIDs.first else { return }
        let matchup = values(app.staticTexts["managerSeasonMatchup-" + fixtureID])
        XCTAssertEqual(matchup["state"], "complete")
        XCTAssertEqual(matchup["awayAsset"], assetsByTeam[matchup["awayID"] ?? ""])
        XCTAssertEqual(matchup["homeAsset"], assetsByTeam[matchup["homeID"] ?? ""])
        reveal(app.buttons["managerSeasonFixture-" + fixtureID], in: app)
        shot(app, "season-badged-fixture-evidence")
        tap(app.buttons["managerSeasonFixture-" + fixtureID], in: app, content: true)
        let result = values(app.staticTexts["managerGameIdentity"])
        XCTAssertEqual(result["fixtureID"], fixtureID); XCTAssertEqual(result["complete"], "true")
        XCTAssertEqual(result["awayScore"], matchup["awayScore"]); XCTAssertEqual(result["homeScore"], matchup["homeScore"])
        XCTAssertFalse(app.buttons["managerGameNextHalf"].exists)
        tap(app.buttons["managerGameReturn"], in: app)
        XCTAssertTrue(app.staticTexts["managerSeasonIdentity"].waitForExistence(timeout: 10))
        let restored = state(app)
        sameWorld(baseline, restored); XCTAssertEqual(restored["tab"], "batters"); XCTAssertEqual(restored["playerID"], playerID)
        XCTAssertEqual(values(app.staticTexts["managerSeasonPlayerDetail"]), batter)
        tap(app.buttons["managerSeasonRefresh"], in: app)
        sameWorld(baseline, state(app))
        shot(app, "season-player-evidence-return")

        tap(app.buttons["managerSeasonTeamFilter"], in: app, content: true)
        let choices = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'managerSeasonTeam-'"))
        XCTAssertEqual(choices.count, 10)
        let clubChoices = choices.allElementsBoundByIndex.map(values)
        XCTAssertTrue(clubChoices.allSatisfy { $0["asset"] == assetsByTeam[$0["teamID"] ?? ""] })
        XCTAssertEqual(choices.allElementsBoundByIndex.filter(\.isSelected).count, 1)
        shot(app, "season-badged-club-filter")
        guard let other = choices.allElementsBoundByIndex.first(where: { $0.identifier != "managerSeasonTeam-" + ownTeam }) else { XCTFail("다른 구단 없음"); return }
        let otherID = String(other.identifier.dropFirst("managerSeasonTeam-".count))
        tap(other, in: app, content: true)
        XCTAssertEqual(state(app)["teamID"], otherID)
        XCTAssertEqual(values(app.descendants(matching: .any)["managerSeasonSelectedClub"])["asset"], assetsByTeam[otherID])
        let filtered = rows(app).allElementsBoundByIndex.map(values)
        XCTAssertEqual(filtered.count, 14); XCTAssertTrue(filtered.allSatisfy { $0["teamID"] == otherID })
        let numbers = filtered.map { number("number", $0) }; XCTAssertEqual(numbers, numbers.sorted())
        tap(app.buttons["managerSeasonTeamFilter"], in: app, content: true)
        tap(app.buttons["managerSeasonTeam-" + ownTeam], in: app, content: true)
        tapTab("pitchers", in: app)
        guard let participant = rows(app).allElementsBoundByIndex.first(where: { number("G", values($0)) > 0 }) else { XCTFail("실제 등판 선수 없음"); return }
        let pitching = values(participant)
        XCTAssertEqual(pitching["IP"], "\(number("outs", pitching) / 3).\(number("outs", pitching) % 3)")
        for key in ["ER", "ERA", "W", "L", "SV"] { XCTAssertEqual(pitching[key], "") }
        tap(participant, in: app, content: true)
        XCTAssertTrue(app.staticTexts["ER·ERA·W·L·SV 미집계"].exists)
        tapTab("schedule", in: app)
        let games = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'managerSeasonFixture-'"))
        XCTAssertEqual(games.count, 3)
        XCTAssertEqual(games.allElementsBoundByIndex.filter { ($0.value as? String) == "active" }.count, 1)
        if let active = games.allElementsBoundByIndex.first(where: { ($0.value as? String) == "active" }) {
            let id = String(active.identifier.dropFirst("managerSeasonFixture-".count))
            let ongoing = values(app.staticTexts["managerSeasonMatchup-" + id])
            XCTAssertEqual(ongoing["state"], "active"); XCTAssertEqual(ongoing["awayScore"], ""); XCTAssertEqual(ongoing["homeScore"], "")
        }
        sameWorld(baseline, state(app))
        closeSeason(app)
        XCTAssertEqual(app.staticTexts["managerWorldSummary"].value as? String, homeIdentity)
        XCTAssertEqual(app.staticTexts["managerOpenedDate"].label, homeDate)
        app.terminate(); app.launch()
        XCTAssertEqual(openHome(app, managerID: manager), manager)
        openSeason(app); sameWorld(baseline, state(app))
        evidence("session=\(session)\nmanager=\(manager)\nbefore=\(baseline)\ntable=\(table)\nbatter=\(batter)\npitcher=\(pitching)\nresult=\(result)\nafter=\(state(app))", "season-read-only-model-and-identities")
    }

    @MainActor func testEmptyLegacyMissingAndCollectedPartialRemainDistinct() {
        for (scenario, completed, missing) in [("season-empty", "0", "0"), ("season-legacy", "0", "5"), ("season-partial", "5", "5")] {
            let app = launch(scenario, session: UUID())
            openHome(app); openSeason(app)
            let before = state(app)
            XCTAssertEqual(before["completed"], completed); XCTAssertEqual(before["missing"], missing)
            let unknown = completed == "0" && missing != "0"
            if scenario == "season-empty" { XCTAssertTrue(app.staticTexts["managerSeasonCoverageState"].label.contains("정상 0출전")) }
            if unknown {
                XCTAssertTrue(app.staticTexts["managerSeasonCoverageState"].label.contains("확인 없음"))
                let row = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'managerSeasonStanding-'" )).firstMatch
                XCTAssertTrue(row.label.contains("결과 없음")); XCTAssertFalse(row.label.contains("W 0"))
            }
            if scenario == "season-partial" { XCTAssertTrue(app.staticTexts["managerSeasonCoverageState"].label.contains("잠정")) }
            tapTab("batters", in: app)
            let first = rows(app).firstMatch
            let counts = values(first)
            if completed == "0" { XCTAssertEqual(counts["G"], "0"); XCTAssertEqual(counts["AVG"], "") }
            XCTAssertTrue(first.label.contains(unknown ? "출전 확인 없음" : (scenario == "season-empty" ? "출전 0경기" : "수집분")))
            tap(first, in: app, content: true)
            if unknown { XCTAssertTrue(app.staticTexts["확인된 완료 경기 결과가 없어 시즌 누적 수치를 확인할 수 없습니다."].exists) }
            tap(app.buttons["managerSeasonRefresh"], in: app); sameWorld(before, state(app))
            shot(app, "season-coverage-" + scenario)
            evidence("scenario=\(scenario)\nstate=\(state(app))\nfirst=\(counts)", "season-coverage-" + scenario)
            app.terminate()
        }
    }

    @MainActor func testLargestSeasonFixedHeaderRegisteredRecordAndDirectReturn() {
        let app = launch(session: UUID(), large: true)
        defer { app.terminate() }
        openHome(app); openSeason(app)
        let baseline = state(app), back = app.buttons["managerSeasonReturn"], refresh = app.buttons["managerSeasonRefresh"]
        let headerY = back.frame.minY
        for button in [back, refresh] {
            XCTAssertGreaterThanOrEqual(button.frame.height, 43.999)
            XCTAssertGreaterThanOrEqual(button.frame.minX, app.frame.minX - 1)
            XCTAssertLessThanOrEqual(button.frame.maxX, app.frame.maxX + 1)
            XCTAssertTrue(button.isHittable)
        }
        shot(app, "season-largest-top-coverage")
        tapTab("pitchers", in: app)
        let selectedClub = values(app.descendants(matching: .any)["managerSeasonSelectedClub"])
        XCTAssertEqual(selectedClub["teamID"], baseline["teamID"])
        XCTAssertTrue((selectedClub["asset"] ?? "").hasPrefix("Club-"))
        shot(app, "season-largest-club-header")
        let first = rows(app).firstMatch, counts = values(first)
        tap(first, in: app, content: true)
        let detail = app.staticTexts["managerSeasonPlayerDetail"]
        XCTAssertEqual(values(detail), counts)
        for key in ["ER", "ERA", "W", "L", "SV"] { XCTAssertEqual(counts[key], "") }
        XCTAssertEqual(back.frame.minY, headerY, accuracy: 1)
        XCTAssertTrue(back.isHittable); XCTAssertTrue(refresh.isHittable)
        shot(app, "season-largest-registered-pitcher")
        sameWorld(baseline, state(app))
        closeSeason(app)
        XCTAssertTrue(app.buttons["managerMatchResume"].exists)
        shot(app, "season-largest-stable-home")
    }
}
