import XCTest

final class ManagerLineupFlowTests: XCTestCase {
    @MainActor private func launch(_ scenario: String = "list", session: UUID, large: Bool = false) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-app-entry-verification", "-entry-session", session.uuidString, "-entry-scenario", "list",
            "-entry-manager-scenario", scenario, "-bm-music-enabled", "NO", "-bm-sound-enabled", "NO",
            "-bm-haptics-enabled", "NO", "-bm-umpire-voice-enabled", "NO"]
        if large { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] }
        app.launch()
        return app
    }

    @MainActor private func tap(_ target: XCUIElement, in app: XCUIApplication, content: Bool = false) {
        XCTAssertTrue(target.waitForExistence(timeout: 10))
        if content { reveal(target, in: app) }
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true AND hittable == true"), object: target)
        if XCTWaiter.wait(for: [ready], timeout: 5) != .completed {
            navigationFailure(target, scroll: nil, trace: "tap: enabled=\(target.isEnabled), hittable=\(target.isHittable)", in: app)
        }
        XCTAssertTrue(target.isEnabled)
        XCTAssertTrue(target.isHittable)
        target.tap()
    }

    @MainActor private func reveal(_ target: XCUIElement, in app: XCUIApplication) {
        let scrolls = app.scrollViews.allElementsBoundByIndex
        let containing = scrolls.filter {
            $0.descendants(matching: .any).matching(NSPredicate(format: "identifier == %@", target.identifier)).firstMatch.exists
        }.min { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
        let known = ["managerSetupScroll", "managerLineupCandidateScroll", "managerPreparationScroll", "managerWorldScroll"]
            .map { app.scrollViews[$0] }.first { $0.exists }
        guard let scroll = containing ?? known ?? scrolls.first else {
            navigationFailure(target, scroll: nil, trace: "No containing or fallback scroll", in: app)
            XCTFail("목표가 속한 스크롤을 찾지 못했습니다."); return
        }
        func viewport() -> CGRect { scroll.frame.intersection(app.frame).insetBy(dx: 4, dy: 4) }
        func visible(_ frame: CGRect, within area: CGRect) -> Bool {
            if frame.height <= area.height {
                return frame.minY >= area.minY && frame.maxY <= area.maxY
            }
            // A large-text row can be taller than the viewport. Reveal its center and a real hit area.
            let exposed = frame.intersection(area)
            return exposed.width >= 44 && exposed.height >= 44 && frame.midY >= area.minY + 22 && frame.midY <= area.maxY - 22
        }
        let initialArea = viewport()
        guard initialArea.width > 44, initialArea.height > 44 else {
            navigationFailure(target, scroll: scroll, trace: "Invalid viewport \(initialArea)", in: app)
            XCTFail("유효한 스크롤 영역이 없습니다."); return
        }
        let step = min(220, initialArea.height * 0.4)
        let limit = min(100, max(12, Int(ceil(abs(target.frame.midY - initialArea.midY) / step)) + 12))
        var trace: [String] = [], unmoved = 0
        for index in 0..<limit {
            let area = viewport(), before = target.frame
            if visible(before, within: area) { break }
            let distance = max(-min(220, area.height * 0.4), min(min(220, area.height * 0.4), area.midY - before.midY))
            let origin = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0))
            let start = origin.withOffset(CGVector(dx: area.midX - scroll.frame.minX, dy: area.midY - scroll.frame.minY))
            let end = start.withOffset(CGVector(dx: 0, dy: distance))
            start.press(forDuration: 0.08, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.15)
            let after = target.frame
            trace.append("\(index): viewport=\(area) target=\(before) drag=\(distance) after=\(after)")
            unmoved = abs(after.minY - before.minY) < 0.5 ? unmoved + 1 : 0
            if unmoved >= 2 { break }
        }
        let area = viewport(), frame = target.frame
        if !visible(frame, within: area) || !target.isHittable {
            navigationFailure(target, scroll: scroll, trace: trace.joined(separator: "\n"), in: app)
        }
        if frame.height <= area.height {
            XCTAssertGreaterThanOrEqual(frame.minY, area.minY - 1)
            XCTAssertLessThanOrEqual(frame.maxY, area.maxY + 1)
        } else {
            let exposed = frame.intersection(area)
            XCTAssertGreaterThanOrEqual(exposed.width, 44)
            XCTAssertGreaterThanOrEqual(exposed.height, 44)
            XCTAssertGreaterThanOrEqual(frame.midY, area.minY + 22)
            XCTAssertLessThanOrEqual(frame.midY, area.maxY - 22)
        }
        XCTAssertTrue(target.isHittable)
    }

    @MainActor private func navigationFailure(_ target: XCUIElement, scroll: XCUIElement?, trace: String, in app: XCUIApplication) {
        evidence("target=\(target.identifier) frame=\(target.frame) enabled=\(target.isEnabled) hittable=\(target.isHittable)\nscroll=\(scroll?.identifier ?? "none") frame=\(String(describing: scroll?.frame))\napp=\(app.frame)\n\(trace)\n\(app.debugDescription)",
                 "manager-lineup-navigation-failure")
        shot(app, "manager-lineup-navigation-failure")
    }

    @MainActor private func firstManager(_ app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'managerCareer-'" )).firstMatch
    }

    @MainActor @discardableResult private func openWorld(_ app: XCUIApplication, managerID: String? = nil) -> String {
        let mode = app.buttons["entryManagerMode"]
        XCTAssertTrue(mode.waitForExistence(timeout: 10))
        tap(mode.staticTexts["감독 모드"], in: app)
        let row = managerID.map { app.buttons[$0] } ?? firstManager(app)
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        let id = row.identifier
        tap(row, in: app, content: true)
        tap(app.buttons["managerContinue"], in: app, content: true)
        XCTAssertTrue(app.staticTexts["managerWorldSummary"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.buttons["managerReturnToRoster"].value as? String, String(id.dropFirst("managerCareer-".count)))
        return id
    }

    @MainActor private func openPreparation(_ app: XCUIApplication) {
        tap(app.buttons["managerWorldPrepare"], in: app, content: true)
        XCTAssertTrue(app.staticTexts["managerPreparedFixture"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["managerLineupSaveDefaults"].exists)
    }

    @MainActor private func qaValue(_ element: XCUIElement) -> String { element.value as? String ?? "" }

    @MainActor private func revision(_ app: XCUIApplication) -> Int {
        let value = qaValue(app.staticTexts["managerPreparationIdentity"])
        let result = value.split(separator: "/").last.flatMap { Int($0) }
        XCTAssertNotNil(result)
        return result ?? -1
    }

    @MainActor private func lineup(_ app: XCUIApplication) -> [String: String] {
        let slots = (0..<9).map { "managerBatting-\($0)" }
            + ["C", "1B", "2B", "3B", "SS", "LF", "CF", "RF"].map { "managerDefense-" + $0 }
            + (0..<5).map { "managerRotation-\($0)" }
        return Dictionary(uniqueKeysWithValues: slots.map { ($0, qaValue(app.buttons[$0])) })
    }

    @MainActor private func choose(_ slot: String, playerID: String, in app: XCUIApplication) {
        tap(app.buttons[slot], in: app, content: true)
        let candidate = app.buttons["managerLineupCandidate-" + playerID]
        XCTAssertTrue(candidate.waitForExistence(timeout: 5))
        XCTAssertTrue(candidate.label.contains("#"))
        XCTAssertTrue(candidate.label.contains("현재 타순") || candidate.label.contains("현재 선발진"))
        tap(candidate, in: app, content: true)
        XCTAssertEqual(qaValue(app.buttons[slot]), playerID)
    }

    @MainActor private func suggest(_ app: XCUIApplication, replacing: Bool = false) {
        tap(app.buttons["managerLineupSuggest"], in: app, content: true)
        if replacing { tap(app.buttons["managerLineupReplace"], in: app) }
        XCTAssertTrue(app.buttons["managerLineupSaveDefaults"].isEnabled)
        XCTAssertEqual(qaValue(app.buttons["managerLineupStarter"]), "")
    }

    @MainActor private func shot(_ app: XCUIApplication, _ name: String) {
        let evidence = XCTAttachment(screenshot: app.screenshot())
        evidence.name = name; evidence.lifetime = .keepAlways; add(evidence)
    }

    private func evidence(_ text: String, _ name: String) {
        let attachment = XCTAttachment(string: text)
        attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }

    @MainActor func testConditionUsesOfficialComparisonAndSurvivesReopenWithoutSaving() {
        let app = launch("training-ready", session: UUID())
        defer { app.terminate() }
        let managerID = openWorld(app)
        tap(app.buttons["managerAdvanceNextGameDate"], in: app, content: true)
        tap(app.buttons["managerConfirmDateAdvance"], in: app)
        openPreparation(app)
        let initialRevision = revision(app)
        let batter = app.buttons["managerBatting-0"]
        XCTAssertTrue(batter.label.contains("컨디션"))
        XCTAssertTrue(batter.label.contains("지난 경기와 동일"))
        let label = batter.label
        let id = qaValue(batter)
        XCTAssertFalse(id.isEmpty)
        reveal(batter, in: app)
        shot(app, "manager-lineup-condition-actual-row")
        tap(batter, in: app)
        let candidate = app.buttons["managerLineupCandidate-" + id]
        XCTAssertTrue(candidate.waitForExistence(timeout: 10))
        XCTAssertTrue(candidate.label.contains("지난 경기와 동일"))
        tap(app.buttons["managerLineupCloseCandidates"], in: app)
        XCTAssertEqual(revision(app), initialRevision)
        tap(app.buttons["managerWorldReturn"], in: app)
        app.terminate(); app.launch()
        openWorld(app, managerID: managerID)
        openPreparation(app)
        XCTAssertEqual(revision(app), initialRevision)
        XCTAssertEqual(qaValue(batter), id)
        XCTAssertEqual(batter.label, label)
    }

    @MainActor func testLargestConditionShowsCurrentStatusWithoutInventingFirstGameArrow() {
        let app = launch(session: UUID(), large: true)
        defer { app.terminate() }
        openWorld(app)
        openPreparation(app)
        suggest(app)
        let batter = app.buttons["managerBatting-0"]
        reveal(batter, in: app)
        assertWithinWidth(batter, app: app)
        XCTAssertTrue(batter.label.contains("컨디션 100"))
        XCTAssertTrue(batter.label.contains("여유"))
        XCTAssertTrue(batter.label.contains("지난 경기 비교 기록 없음"))
        shot(app, "manager-lineup-condition-largest-row")
        tap(batter, in: app)
        let candidate = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'managerLineupCandidate-'")).firstMatch
        XCTAssertTrue(candidate.waitForExistence(timeout: 10))
        assertWithinWidth(candidate, app: app)
        XCTAssertTrue(candidate.label.contains("지난 경기 비교 기록 없음"))
        shot(app, "manager-lineup-condition-largest-candidates")
        tap(app.buttons["managerLineupCloseCandidates"], in: app)
        XCTAssertEqual(revision(app), 0)
    }

    @MainActor func testRequestedProposalManualAssignmentsExplicitSaveConfirmAndDiskIdentities() {
        let session = UUID(), app = launch(session: session)
        defer { app.terminate() }
        let managerID = openWorld(app)
        let initialWorld = qaValue(app.staticTexts["managerWorldSummary"])
        let date = app.staticTexts["managerOpenedDate"].label
        let fixture = qaValue(app.staticTexts["managerNextFixture"])
        XCTAssertFalse(fixture.isEmpty)
        openPreparation(app)
        XCTAssertEqual(qaValue(app.staticTexts["managerPreparedFixture"]), fixture)
        XCTAssertTrue(lineup(app).values.allSatisfy(\.isEmpty))
        XCTAssertFalse(app.buttons["managerLineupSaveDefaults"].isEnabled)
        XCTAssertFalse(app.buttons["managerLineupConfirm"].isEnabled)
        let initialRevision = revision(app)
        XCTAssertTrue(app.staticTexts["managerLineupSource"].label.contains("빈 초안"))
        tap(app.buttons["managerBatting-0"], in: app, content: true)
        let single = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'managerLineupCandidate-'" )).firstMatch
        XCTAssertTrue(single.waitForExistence(timeout: 5))
        let singleID = String(single.identifier.dropFirst("managerLineupCandidate-".count))
        tap(single, in: app, content: true)
        XCTAssertEqual(qaValue(app.buttons["managerBatting-0"]), singleID)
        XCTAssertTrue(app.staticTexts["managerLineupDH"].label.contains("미정"))
        XCTAssertEqual(qaValue(app.staticTexts["managerLineupDH"]), "")
        XCTAssertTrue(app.staticTexts["managerLineupSource"].label.contains("수정 초안"))
        XCTAssertFalse(app.buttons["managerLineupSaveDefaults"].isEnabled)
        suggest(app, replacing: true)
        XCTAssertEqual(revision(app), initialRevision)
        XCTAssertEqual(qaValue(app.staticTexts["managerPreparationIdentity"]), initialWorld)
        XCTAssertFalse(app.staticTexts["managerLineupConfirmed"].exists)
        let proposal = lineup(app)
        let dhID = qaValue(app.staticTexts["managerLineupDH"])
        XCTAssertNotNil(UUID(uuidString: dhID))
        XCTAssertEqual(Set((0..<9).compactMap { proposal["managerBatting-\($0)"] }).count, 9)
        XCTAssertEqual(app.staticTexts["managerLineupReserves"].label, "벤치 5명 · 불펜 7명")
        XCTAssertTrue(app.staticTexts["managerLineupBench"].label.contains("#"))
        XCTAssertTrue(app.staticTexts["managerLineupBullpen"].label.contains("#"))
        tap(app.buttons["managerBattingDown-0"], in: app, content: true)
        let reordered = lineup(app)
        XCTAssertEqual(reordered["managerBatting-0"], proposal["managerBatting-1"])
        XCTAssertEqual(reordered["managerBatting-1"], proposal["managerBatting-0"])
        XCTAssertEqual(reordered.filter { $0.key.hasPrefix("managerDefense-") }, proposal.filter { $0.key.hasPrefix("managerDefense-") })
        XCTAssertEqual(qaValue(app.staticTexts["managerLineupDH"]), dhID)
        XCTAssertTrue(app.buttons["managerLineupSaveDefaults"].isEnabled)
        tap(app.buttons["managerBattingUp-1"], in: app, content: true)
        XCTAssertEqual(lineup(app), proposal)

        // A manual duplicate remains visible. Choosing it must not silently move another player.
        let secondBatter = proposal["managerBatting-1"]!
        tap(app.buttons["managerBatting-0"], in: app, content: true)
        let assignedCandidate = app.buttons["managerLineupCandidate-" + secondBatter]
        XCTAssertTrue(assignedCandidate.waitForExistence(timeout: 5))
        XCTAssertTrue(assignedCandidate.label.contains("현재 타순")); XCTAssertTrue(assignedCandidate.label.contains("2번"))
        XCTAssertTrue(assignedCandidate.label.contains("#"))
        tap(assignedCandidate, in: app, content: true)
        XCTAssertEqual(qaValue(app.buttons["managerBatting-0"]), secondBatter)
        XCTAssertEqual(qaValue(app.buttons["managerBatting-1"]), secondBatter)
        XCTAssertFalse(app.buttons["managerLineupSaveDefaults"].isEnabled)
        XCTAssertEqual(revision(app), initialRevision)
        suggest(app, replacing: true)

        let beforeRotation = lineup(app)
        let rotationIDs = Set((0..<5).compactMap { beforeRotation["managerRotation-\($0)"] })
        tap(app.buttons["managerRotation-0"], in: app, content: true)
        let candidates = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'managerLineupCandidate-'"))
        let replacement = candidates.allElementsBoundByIndex.first {
            !rotationIDs.contains(String($0.identifier.dropFirst("managerLineupCandidate-".count)))
        }
        XCTAssertNotNil(replacement)
        let starterID = String((replacement?.identifier ?? "").dropFirst("managerLineupCandidate-".count))
        XCTAssertNotNil(UUID(uuidString: starterID))
        if let replacement { tap(replacement, in: app, content: true) }
        XCTAssertEqual(qaValue(app.buttons["managerRotation-0"]), starterID)
        for index in 1..<5 { XCTAssertEqual(qaValue(app.buttons["managerRotation-\(index)"]), beforeRotation["managerRotation-\(index)"]) }
        choose("managerLineupStarter", playerID: starterID, in: app)
        let finalLineup = lineup(app)
        XCTAssertTrue(app.buttons["managerLineupConfirm"].isEnabled)
        shot(app, "manager-lineup-explicit-starter-draft")
        tap(app.buttons["managerLineupSaveDefaults"], in: app)
        XCTAssertTrue(app.staticTexts["managerLineupStatus"].waitForExistence(timeout: 5))
        XCTAssertEqual(revision(app), initialRevision + 1)
        XCTAssertFalse(app.buttons["managerLineupSaveDefaults"].isEnabled)
        XCTAssertFalse(app.staticTexts["managerLineupConfirmed"].exists)
        tap(app.buttons["managerLineupConfirm"], in: app)
        XCTAssertTrue(app.staticTexts["managerLineupConfirmed"].waitForExistence(timeout: 5))
        XCTAssertEqual(revision(app), initialRevision + 2)
        XCTAssertFalse(app.buttons["managerLineupConfirm"].isEnabled)
        XCTAssertEqual(qaValue(app.staticTexts["managerLineupConfirmed"]), starterID)
        XCTAssertTrue(app.staticTexts["managerLineupSource"].label.contains("현재 경기 확정본"))

        // A different default is independent of this fixture's already-confirmed snapshot.
        tap(app.buttons["managerBattingDown-0"], in: app, content: true)
        let differentDefaults = lineup(app)
        XCTAssertNotEqual(differentDefaults, finalLineup)
        tap(app.buttons["managerLineupSaveDefaults"], in: app)
        XCTAssertEqual(revision(app), initialRevision + 3)
        XCTAssertEqual(qaValue(app.staticTexts["managerLineupConfirmed"]), starterID)
        tap(app.buttons["managerLineupReload"], in: app, content: true)
        XCTAssertEqual(lineup(app), finalLineup)
        XCTAssertTrue(app.staticTexts["managerLineupSource"].label.contains("현재 경기 확정본"))
        tap(app.buttons["managerLineupLoadDefaults"], in: app, content: true)
        XCTAssertEqual(lineup(app), differentDefaults)
        XCTAssertEqual(qaValue(app.buttons["managerLineupStarter"]), "")
        XCTAssertTrue(app.staticTexts["managerLineupSource"].label.contains("저장 기본 편성"))
        XCTAssertEqual(qaValue(app.staticTexts["managerLineupConfirmed"]), starterID)
        XCTAssertFalse(app.buttons["managerLineupConfirm"].isEnabled)
        tap(app.buttons["managerBattingDown-0"], in: app, content: true)
        let edited = lineup(app)
        tap(app.buttons["managerLineupLoadDefaults"], in: app, content: true)
        tap(app.buttons["managerLineupKeepEditing"], in: app)
        XCTAssertEqual(lineup(app), edited)
        tap(app.buttons["managerLineupLoadDefaults"], in: app, content: true)
        tap(app.buttons["managerLineupConfirmLoadDefaults"], in: app)
        XCTAssertEqual(lineup(app), differentDefaults)
        XCTAssertEqual(revision(app), initialRevision + 3)
        let savedIdentity = qaValue(app.staticTexts["managerPreparationIdentity"])
        tap(app.buttons["managerWorldReturn"], in: app)
        tap(app.buttons["managerLineupDiscard"], in: app)
        XCTAssertEqual(qaValue(app.staticTexts["managerWorldSummary"]), savedIdentity)
        XCTAssertEqual(qaValue(app.staticTexts["managerConfirmedStarter"]), starterID)
        XCTAssertEqual(app.staticTexts["managerOpenedDate"].label, date)
        XCTAssertEqual(qaValue(app.staticTexts["managerNextFixture"]), fixture)
        shot(app, "manager-home-actual-confirmed-starter")

        app.terminate(); app.launch()
        XCTAssertEqual(openWorld(app, managerID: managerID), managerID)
        XCTAssertEqual(qaValue(app.staticTexts["managerWorldSummary"]), savedIdentity)
        XCTAssertEqual(qaValue(app.staticTexts["managerConfirmedStarter"]), starterID)
        XCTAssertEqual(app.staticTexts["managerOpenedDate"].label, date)
        openPreparation(app)
        XCTAssertEqual(qaValue(app.staticTexts["managerPreparedFixture"]), fixture)
        XCTAssertEqual(lineup(app), finalLineup)
        XCTAssertEqual(qaValue(app.buttons["managerLineupStarter"]), starterID)
        XCTAssertTrue(app.staticTexts["managerLineupSource"].label.contains("현재 경기 확정본"))
        evidence("session=\(session)\nmanager=\(managerID)\nworld=\(savedIdentity)\nfixture=\(fixture)\nstarter=\(starterID)\ndate=\(date)\nconfirmedLineup=\(finalLineup.sorted { $0.key < $1.key })\ndefaultLineup=\(differentDefaults.sorted { $0.key < $1.key })",
                 "manager-lineup-disk-identities")
    }

    @MainActor func testFailedSaveKeepsIntentDraftRetryAndExplicitDiscard() {
        let session = UUID(), app = launch("lineup-write-failure", session: session)
        defer { app.terminate() }
        openWorld(app); openPreparation(app)
        let initialRevision = revision(app)
        suggest(app)
        let before = lineup(app), starter = before["managerRotation-0"]!
        choose("managerLineupStarter", playerID: starter, in: app)
        tap(app.buttons["managerLineupSaveDefaults"], in: app)
        let error = app.staticTexts["managerLineupError"]
        XCTAssertTrue(error.waitForExistence(timeout: 5))
        let failedIntent = qaValue(error)
        XCTAssertNotNil(UUID(uuidString: failedIntent))
        XCTAssertEqual(revision(app), initialRevision)
        XCTAssertEqual(lineup(app), before)
        XCTAssertEqual(qaValue(app.buttons["managerLineupStarter"]), starter)
        shot(app, "manager-lineup-write-failure-kept-draft")
        tap(app.buttons["managerWorldReturn"], in: app)
        tap(app.buttons["managerLineupKeepEditing"], in: app)
        XCTAssertEqual(qaValue(error), failedIntent)
        XCTAssertEqual(lineup(app), before)
        tap(app.buttons["managerLineupSaveDefaults"], in: app)
        XCTAssertTrue(app.staticTexts["managerLineupStatus"].waitForExistence(timeout: 5))
        XCTAssertEqual(qaValue(app.staticTexts["managerLineupStatus"]), failedIntent)
        XCTAssertEqual(revision(app), initialRevision + 1)
        XCTAssertFalse(app.buttons["managerLineupSaveDefaults"].isEnabled)
        XCTAssertFalse(app.staticTexts["managerLineupConfirmed"].exists)

        choose("managerBatting-0", playerID: before["managerBatting-1"]!, in: app)
        XCTAssertFalse(app.buttons["managerLineupSaveDefaults"].isEnabled)
        tap(app.buttons["managerWorldReturn"], in: app)
        tap(app.buttons["managerLineupDiscard"], in: app)
        XCTAssertTrue(app.staticTexts["managerWorldSummary"].waitForExistence(timeout: 5))
        XCTAssertEqual(qaValue(app.staticTexts["managerWorldSummary"]).split(separator: "/").last.map(String.init), String(initialRevision + 1))
        openPreparation(app)
        XCTAssertEqual(lineup(app), before)
        XCTAssertEqual(qaValue(app.buttons["managerLineupStarter"]), "")
        XCTAssertTrue(app.staticTexts["managerLineupSource"].label.contains("저장 기본 편성"))
        XCTAssertFalse(app.buttons["managerLineupConfirm"].isEnabled)
        evidence("session=\(session)\nretriedCommand=\(failedIntent)\nrevision=\(revision(app))\nlineup=\(before.sorted { $0.key < $1.key })",
                 "manager-lineup-same-intent-retry")
    }

    @MainActor func testLargestTextFixedControlsAndScrollableSlotsRemainWithinViewport() {
        let app = launch(session: UUID(), large: true)
        defer { app.terminate() }
        openWorld(app); openPreparation(app)
        let back = app.buttons["managerWorldReturn"]
        let save = app.buttons["managerLineupSaveDefaults"], confirm = app.buttons["managerLineupConfirm"]
        let headerFrame = back.frame, footerFrame = confirm.frame
        for target in [back, save, confirm, app.staticTexts["managerPreparedFixture"]] { assertWithinWidth(target, app: app) }
        for target in [back, save, confirm] { XCTAssertGreaterThanOrEqual(target.frame.height, 43.999) }
        suggest(app)
        let starter = qaValue(app.buttons["managerRotation-0"])
        choose("managerLineupStarter", playerID: starter, in: app)
        XCTAssertTrue(confirm.isEnabled)
        XCTAssertEqual(back.frame.minY, headerFrame.minY, accuracy: 1)
        XCTAssertEqual(confirm.frame.maxY, footerFrame.maxY, accuracy: 1)
        for target in [back, save, confirm] { assertWithinWidth(target, app: app); XCTAssertTrue(target.isHittable) }
        shot(app, "manager-lineup-largest-scrolled-starter")
        tap(app.buttons["managerBatting-0"], in: app, content: true)
        let candidate = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'managerLineupCandidate-'" )).firstMatch
        XCTAssertTrue(candidate.waitForExistence(timeout: 5)); assertWithinWidth(candidate, app: app)
        XCTAssertTrue(candidate.label.contains("#")); XCTAssertTrue(candidate.label.contains("현재 타순"))
        shot(app, "manager-lineup-largest-actual-candidates")
        tap(app.buttons["managerLineupCloseCandidates"], in: app)
        XCTAssertEqual(revision(app), 0)
        tap(back, in: app)
        tap(app.buttons["managerLineupKeepEditing"], in: app)
        XCTAssertTrue(app.buttons["managerLineupConfirm"].isEnabled)
        tap(confirm, in: app)
        XCTAssertTrue(app.staticTexts["managerLineupConfirmed"].waitForExistence(timeout: 5))
        tap(back, in: app)
        let dismissed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"),
                                                 object: app.scrollViews["managerPreparationScroll"])
        XCTAssertEqual(XCTWaiter.wait(for: [dismissed], timeout: 10), .completed)
        let homeButton = app.buttons["managerReturnToRoster"]
        let homeReady = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND hittable == true"), object: homeButton)
        XCTAssertEqual(XCTWaiter.wait(for: [homeReady], timeout: 10), .completed)
        let confirmedStarter = app.staticTexts["managerConfirmedStarter"]
        XCTAssertTrue(confirmedStarter.waitForExistence(timeout: 5))
        reveal(confirmedStarter, in: app)
        XCTAssertEqual(qaValue(confirmedStarter), starter)
        shot(app, "manager-lineup-largest-stable-confirmed-home")
    }

    @MainActor private func assertWithinWidth(_ element: XCUIElement, app: XCUIApplication) {
        XCTAssertTrue(element.exists)
        XCTAssertGreaterThanOrEqual(element.frame.minX, app.frame.minX - 1)
        XCTAssertLessThanOrEqual(element.frame.maxX, app.frame.maxX + 1)
    }

    @MainActor private func setupElement(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    @MainActor private func tapSetupOption(_ id: String, in app: XCUIApplication) {
        let target = app.buttons[id], scroll = app.scrollViews["managerSetupScroll"]
        XCTAssertTrue(scroll.waitForExistence(timeout: 10))
        for _ in 0..<8 where !target.exists { scroll.swipeUp(velocity: .slow) }
        tap(target, in: app, content: true)
    }

    @MainActor private func assertSavedTeamDefense(_ defense: String, in app: XCUIApplication) {
        let summary = setupElement(app, "managerTeamTacticsSummary")
        let updated = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value CONTAINS %@", "수비 " + defense),
                                               object: summary)
        XCTAssertEqual(XCTWaiter.wait(for: [updated], timeout: 10), .completed)
    }

    @MainActor func testLockerDefaultsAndSingleGameOverrideReachActualMatchAndPersistIndependently() {
        let app = launch("match-ready", session: UUID()); defer { app.terminate() }
        _ = openWorld(app)
        let dock = setupElement(app, "managerLockerDock")
        XCTAssertTrue(setupElement(app, "managerTeamTacticsSummary").label.contains("팀 기본"))
        XCTAssertTrue(dock.exists)
        for id in ["roster", "training", "schedule", "season"] {
            let button = dock.buttons["managerWorld-" + id]
            XCTAssertTrue(button.isHittable)
            XCTAssertGreaterThanOrEqual(button.frame.height, 44)
        }
        shot(app, "manager-locker-tactics-home")
        tap(app.buttons["managerTeamTacticsOpen"], in: app, content: true)
        tapSetupOption("managerSetupDefense-left", in: app)
        tap(app.buttons["managerTacticsSetupSave"], in: app)
        XCTAssertTrue(setupElement(app, "managerSetupNotice").waitForExistence(timeout: 10))
        tap(app.buttons["managerTacticsSetupClose"], in: app)
        assertSavedTeamDefense("좌측 시프트", in: app)
        openPreparation(app)
        tap(app.buttons["managerPreparationTactics"], in: app, content: true)
        tap(app.buttons["managerSetupOverride"], in: app)
        XCTAssertTrue(setupElement(app, "managerSetupSavedFixtureScope").label.contains("팀 기본 사용"))
        XCTAssertEqual(setupElement(app, "managerSetupEditingScope").label, "편집 중 · 이번 경기만")
        shot(app, "manager-fixture-tactics-saved-vs-editing")
        tapSetupOption("managerSetupAttack-aggressive", in: app)
        tapSetupOption("managerSetupDefense-deep", in: app)
        shot(app, "manager-single-game-alignment")
        tap(app.buttons["managerTacticsSetupSave"], in: app)
        let scope = app.staticTexts["managerPreparationTacticsScope"]
        XCTAssertTrue(scope.waitForExistence(timeout: 10))
        XCTAssertEqual(scope.label, "전술 · 이번 경기만")
        let visibleRevision = revision(app)
        let start = app.buttons["managerLineupStartMatch"]
        XCTAssertTrue(start.waitForExistence(timeout: 10))
        XCTAssertEqual(revision(app), visibleRevision)
        shot(app, "manager-prepared-direct-start")
        tap(start, in: app)
        let game = setupElement(app, "managerGameIdentity")
        XCTAssertTrue(game.waitForExistence(timeout: 15))
        let text = game.value as? String ?? ""
        XCTAssertTrue(text.contains("\"nextDefensiveAlignment\":\"deep\""))
        XCTAssertTrue(text.contains("\"recommendedAttack\":\"aggressive\""))
        XCTAssertTrue(text.contains("\"queuedAttack\":\"\""))
    }

    @MainActor func testManualCenterFieldVerticalDragMovesMarkerNotScrollView() {
        let app = launch("match-ready", session: UUID()); defer { app.terminate() }
        _ = openWorld(app)
        tap(app.buttons["managerTeamTacticsOpen"], in: app, content: true)
        tapSetupOption("managerSetupFieldPositionPicker", in: app)
        tap(app.buttons["managerSetupFieldPosition-CF"], in: app)
        let marker = setupElement(app, "managerFieldDragMarker")
        reveal(marker, in: app)
        XCTAssertEqual(qaValue(marker), "좌우 0, 깊이 73")
        let diagram = setupElement(app, "managerAlignmentDiagram"), before = diagram.frame
        let origin = marker.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        origin.press(forDuration: 0.12, thenDragTo: origin.withOffset(CGVector(dx: 0, dy: -53)),
                     withVelocity: .slow, thenHoldForDuration: 0.15)
        XCTAssertEqual(qaValue(marker), "좌우 0, 깊이 90")
        XCTAssertEqual(diagram.frame.minY, before.minY, accuracy: 3)
        shot(app, "manager-center-field-vertical-drag-depth-limit")
    }

    @MainActor func testManualFieldingDragStaysInPositionAndPersistsInPreset() {
        let app = launch("match-ready", session: UUID()); defer { app.terminate() }
        _ = openWorld(app)
        tap(app.buttons["managerTeamTacticsOpen"], in: app, content: true)
        tapSetupOption("managerTacticsPreset-2", in: app)
        tapSetupOption("managerSetupFieldPositionPicker", in: app)
        tap(app.buttons["managerSetupFieldPosition-SS"], in: app)
        let marker = setupElement(app, "managerFieldDragMarker")
        reveal(marker, in: app)
        XCTAssertEqual(qaValue(marker), "좌우 -10, 깊이 35")
        let origin = marker.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        origin.press(forDuration: 0.12, thenDragTo: origin.withOffset(CGVector(dx: 62, dy: 44)),
                     withVelocity: .slow, thenHoldForDuration: 0.15)
        XCTAssertEqual(qaValue(marker), "좌우 -2, 깊이 35")
        XCTAssertFalse(app.buttons["managerFieldNudge-right"].isEnabled)
        XCTAssertFalse(app.buttons["managerFieldNudge-in"].exists)
        shot(app, "manager-preset-manual-fielding-clamped")
        tap(app.buttons["managerTacticsSetupSave"], in: app)
        XCTAssertTrue(setupElement(app, "managerSetupNotice").waitForExistence(timeout: 10))
        tap(app.buttons["managerTacticsSetupClose"], in: app)
        tap(app.buttons["managerTeamTacticsOpen"], in: app, content: true)
        tapSetupOption("managerTacticsPreset-2", in: app)
        tapSetupOption("managerSetupFieldPositionPicker", in: app)
        tap(app.buttons["managerSetupFieldPosition-SS"], in: app)
        XCTAssertEqual(qaValue(setupElement(app, "managerFieldDragMarker")), "좌우 -2, 깊이 35")
    }

    @MainActor func testSavedPresetBecomesTheDefaultOnlyAfterDesignationAndStartsWithIt() {
        let app = launch("match-ready", session: UUID()); defer { app.terminate() }
        _ = openWorld(app)
        tap(app.buttons["managerTeamTacticsOpen"], in: app, content: true)
        tapSetupOption("managerTacticsPreset-2", in: app)
        tapSetupOption("managerSetupDefense-deep", in: app)
        XCTAssertEqual(setupElement(app, "managerSetupEditingScope").label, "편집 중 · 프리셋 2")
        XCTAssertTrue(setupElement(app, "managerSetupDraftStatus").label.contains("미저장"))
        tapSetupOption("managerSetupFieldPositionPicker", in: app)
        tap(app.buttons["managerSetupFieldPosition-SS"], in: app)
        tapSetupOption("managerFieldNudge-left", in: app)
        tap(app.buttons["managerTacticsSetupSave"], in: app)
        let summary = setupElement(app, "managerSetupTeamSummary")
        XCTAssertFalse(summary.label.contains("프리셋 2"))
        XCTAssertTrue(setupElement(app, "managerSetupDraftStatus").label.contains("저장됨"))
        tap(app.buttons["managerTacticsPresetSetDefault"], in: app)
        XCTAssertTrue(summary.label.contains("프리셋 2"))
        app.scrollViews["managerSetupScroll"].swipeDown(velocity: .fast)
        tap(app.buttons["managerTacticsSetupClose"], in: app)
        assertSavedTeamDefense("외야 후퇴", in: app)
        tap(app.buttons["managerTeamTacticsOpen"], in: app, content: true)
        XCTAssertEqual(setupElement(app, "managerSetupEditingScope").label, "편집 중 · 프리셋 2")
        XCTAssertFalse(app.buttons["managerTacticsSetupSave"].isEnabled)
        shot(app, "manager-team-preset-2-selected")
        tap(app.buttons["managerTacticsSetupClose"], in: app)
        openPreparation(app)
        XCTAssertEqual(app.staticTexts["managerPreparationTacticsScope"].label, "전술 · 팀 기본 프리셋 2")
        tap(setupElement(app, "managerPreparationFieldPreview"), in: app, content: true)
        XCTAssertTrue(app.staticTexts["팀 시작 위치 · 직접 조정 1자리"].waitForExistence(timeout: 10))
        shot(app, "manager-preparation-starting-field-preview")
        tap(app.buttons["managerWorldReturn"], in: app)
        tap(app.buttons["managerMatchStart"], in: app, content: true)
        let game = setupElement(app, "managerGameIdentity")
        XCTAssertTrue(game.waitForExistence(timeout: 15))
        XCTAssertTrue((game.value as? String ?? "").contains("\"nextDefensiveAlignment\":\"deep\""))
    }

    @MainActor func testLargestLockerKeepsDockAndTacticsSetupControlsReachable() {
        let app = launch("match-ready", session: UUID(), large: true); defer { app.terminate() }
        _ = openWorld(app)
        for id in ["roster", "training", "schedule", "season"] {
            let button = app.buttons["managerWorld-" + id]
            XCTAssertTrue(button.isHittable)
            XCTAssertGreaterThanOrEqual(button.frame.height, 44)
            XCTAssertTrue(app.frame.contains(button.frame))
        }
        tap(app.buttons["managerTeamTacticsOpen"], in: app, content: true)
        tapSetupOption("managerTacticsPreset-3", in: app)
        tapSetupOption("managerSetupDefense-right", in: app)
        let save = app.buttons["managerTacticsSetupSave"]
        XCTAssertTrue(save.isHittable)
        XCTAssertTrue(app.frame.contains(save.frame))
        tap(save, in: app)
        let designate = app.buttons["managerTacticsPresetSetDefault"]
        XCTAssertTrue(designate.waitForExistence(timeout: 10))
        for action in [save, designate] {
            XCTAssertGreaterThanOrEqual(action.frame.height, 44)
            XCTAssertTrue(app.frame.contains(action.frame))
        }
        XCTAssertFalse(save.frame.intersects(designate.frame))
        shot(app, "manager-largest-tactics-setup")
        tap(designate, in: app)
        tap(app.buttons["managerTacticsSetupClose"], in: app)
        assertSavedTeamDefense("우측 시프트", in: app)
    }
}

extension ManagerLineupFlowTests {
    @MainActor func testSeasonOpeningPreservesArchivedSeasonAndColdReopen() throws {
        try checkSeasonOpening(large: false)
    }

    @MainActor func testLargestSeasonOpeningConfirmationAndBudgetAreReachable() throws {
        try checkSeasonOpening(large: true)
    }

    @MainActor private func checkSeasonOpening(large: Bool) throws {
        let seedKey = large ? "BM_ROLLOVER_UI_LARGEST_SESSION" : "BM_ROLLOVER_UI_STANDARD_SESSION"
        guard let session = ProcessInfo.processInfo.environment[seedKey].flatMap(UUID.init(uuidString:)) else {
            throw XCTSkip("검증된 종료 시즌을 복제한 전용 QA UUID가 필요합니다.")
        }
        let app = launch(session: session, large: large)
        defer { app.terminate() }
        let manager = openWorld(app)
        let summary = app.staticTexts["managerWorldSummary"]
        let identity = qaValue(summary)
        let parts = identity.split(separator: "/")
        XCTAssertEqual(parts.count, 2)
        let revision = try XCTUnwrap(parts.last.flatMap { Int($0) })
        let newIdentity = String(try XCTUnwrap(parts.first)) + "/" + String(revision + 1)
        let date = app.staticTexts["managerOpenedDate"]
        XCTAssertTrue(date.label.contains("2026-"))
        let opening = app.buttons["managerSeasonOpening"]
        let confirm = app.buttons["managerSeasonOpeningConfirm"]
        let cancel = app.buttons["managerSeasonOpeningCancel"]
        tap(opening, in: app, content: true)
        XCTAssertTrue(confirm.waitForExistence(timeout: 10))
        shot(app, large ? "rollover-largest-confirmation" : "rollover-standard-confirmation")
        for button in [confirm, cancel] {
            let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true AND hittable == true"), object: button)
            XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 5), .completed, app.debugDescription)
            XCTAssertGreaterThanOrEqual(button.frame.height, 44)
            XCTAssertTrue(app.frame.contains(button.frame))
        }
        XCTAssertFalse(confirm.frame.intersects(cancel.frame))
        tap(cancel, in: app)
        XCTAssertEqual(qaValue(summary), identity)
        XCTAssertTrue(date.label.contains("2026-"))
        tap(opening, in: app, content: true)
        tap(confirm, in: app)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "identifier == %@ AND label CONTAINS %@",
            "managerOpenedDate", "2027-04-01")).firstMatch.waitForExistence(timeout: 25), app.debugDescription)
        XCTAssertFalse(opening.exists)
        XCTAssertEqual(qaValue(summary), newIdentity)

        let budget = app.staticTexts["managerOpeningBudget"]
        XCTAssertTrue(budget.waitForExistence(timeout: 10))
        reveal(budget, in: app)
        XCTAssertEqual(budget.label, "2027년 개막 예산 확정")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "이월 현금 ")).firstMatch.exists)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "개막 보전금 ")).firstMatch.exists)
        shot(app, large ? "rollover-largest-budget" : "rollover-standard-budget")
        evidence("session=\(session.uuidString)\nmanager=\(manager)\nbefore=\(identity)\nafter=\(newIdentity)\n" + app.debugDescription,
                 large ? "rollover-largest-opening" : "rollover-standard-opening")
        if large { return }

        func checkRecords() {
            tap(app.buttons["managerWorld-season"], in: app)
            let heading = app.staticTexts["managerSeasonHeading"]
            XCTAssertEqual(heading.label, "2027 시즌 기록")
            let coverage = app.descendants(matching: .any).matching(identifier: "managerSeasonCoverage").firstMatch
            XCTAssertTrue(coverage.waitForExistence(timeout: 10))
            XCTAssertTrue(coverage.label.contains("수집 0경기"))
            let switchSeason = app.buttons["managerSeasonSwitchArchived"]
            tap(switchSeason, in: app)
            XCTAssertEqual(heading.label, "2026 시즌 기록")
            XCTAssertTrue(coverage.label.contains("수집 150경기"))
            XCTAssertTrue(coverage.label.contains("과거 미수집 0경기"))
            shot(app, "rollover-2026-archive")
            tap(app.buttons["managerSeasonRefresh"], in: app)
            XCTAssertEqual(heading.label, "2026 시즌 기록")
            XCTAssertTrue(coverage.label.contains("수집 150경기"))
            tap(switchSeason, in: app)
            XCTAssertEqual(heading.label, "2027 시즌 기록")
            XCTAssertTrue(coverage.label.contains("수집 0경기"))
            tap(app.buttons["managerSeasonReturn"], in: app)
            XCTAssertEqual(qaValue(summary), newIdentity)
        }
        checkRecords()
        openPreparation(app)
        XCTAssertTrue(app.staticTexts["managerPreparedFixture"].label.contains("2027-04-01"))
        shot(app, "rollover-2027-first-fixture")

        app.terminate()
        app.launch()
        _ = openWorld(app, managerID: manager)
        XCTAssertTrue(date.label.contains("2027-04-01"))
        XCTAssertEqual(qaValue(summary), newIdentity)
        XCTAssertFalse(opening.exists)
        checkRecords()

        tap(app.buttons["managerWorld-market"].firstMatch, in: app, content: true)
        XCTAssertTrue(app.staticTexts["managerTransferStatus"].label.contains("조회 전용"))
        let candidate = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "managerTransferCandidate-")).firstMatch
        tap(candidate, in: app, content: true)
        tap(app.buttons["managerTransferQuote"], in: app)
        tap(app.buttons["managerTransferTerm-2"], in: app, content: true)
        XCTAssertTrue(app.staticTexts["managerTransferAnnualCommitment-2027"].exists)
        XCTAssertFalse(app.staticTexts["managerTransferAnnualBudget-2027"].label.contains("예산 미확정"))
        XCTAssertTrue(app.staticTexts["managerTransferAnnualBudget-2028"].label.contains("예산 미확정"))
        XCTAssertFalse(app.buttons["managerTransferCommit"].isEnabled)
        XCTAssertFalse(app.buttons["managerTransferConfirmSend"].exists)
    }

    @MainActor func testMarketOfferConfirmationPreservesDraftAndOnlySendsOnce() {
        checkMarketOfferConfirmation(large: false)
    }

    @MainActor func testYearEndPayrollFromLockerRoomPreservesCancelAndColdReopen() throws {
        try checkYearEndPayroll(large: false)
    }

    @MainActor func testLargestYearEndPayrollKeepsAmountAndConfirmReachable() throws {
        try checkYearEndPayroll(large: true)
    }

    @MainActor private func checkYearEndPayroll(large: Bool) throws {
        let key = large ? "BM_YEAR_END_LARGEST_SESSION" : "BM_YEAR_END_STANDARD_SESSION"
        let session = try XCTUnwrap(ProcessInfo.processInfo.environment[key].flatMap(UUID.init(uuidString:)))
        let app = launch(session: session, large: large)
        defer { app.terminate() }
        let managerID = openWorld(app)
        let summary = app.staticTexts["managerWorldSummary"]
        let before = qaValue(summary)
        let parts = before.split(separator: "/")
        let closedRevision = try XCTUnwrap(parts.last.flatMap { Int($0) })
        let after = String(try XCTUnwrap(parts.first)) + "/" + String(closedRevision + 1)
        let date = app.staticTexts["managerOpenedDate"]
        XCTAssertTrue(date.label.contains("2028-09-23"))
        XCTAssertFalse(app.buttons["managerSeasonOpening"].exists)
        let review = app.buttons["managerYearEndOpen"]
        let statement = app.staticTexts["managerYearEndStatementStatus"]
        let cardStatus = app.staticTexts["managerYearEndStatus"]
        XCTAssertEqual(cardStatus.label, "12월 31일 마감 전")
        reveal(review, in: app)
        shot(app, large ? "year-end-largest-locker" : "year-end-locker")
        tap(review, in: app)
        XCTAssertTrue(statement.waitForExistence(timeout: 10))
        XCTAssertEqual(statement.label, "12월 31일 마감 전")
        XCTAssertTrue(app.staticTexts["managerYearEndDocumentTitle"].exists)
        XCTAssertTrue(app.staticTexts["managerYearEndDocumentClub"].label.contains("서울 스타즈"))
        let december = app.descendants(matching: .any).matching(identifier: "managerYearEndMonth-2028-12-31").firstMatch
        let total = app.descendants(matching: .any).matching(identifier: "managerYearEndDocumentTotal").firstMatch
        let balanceAfter = app.descendants(matching: .any).matching(identifier: "managerYearEndDocumentAfter").firstMatch
        XCTAssertTrue(december.waitForExistence(timeout: 8))
        XCTAssertEqual(december.label, "2028-12-31 · 지급 예정 981,693,221원")
        XCTAssertEqual(total.label, "총 지급 예정액 3,863,437,772원")
        XCTAssertEqual(balanceAfter.label, "정산 후 예상 잔액 2,810,042,871원")
        shot(app, large ? "year-end-largest-paper-before" : "year-end-paper-before")
        let ask = app.buttons["managerYearEndReviewConfirm"]
        XCTAssertTrue(app.frame.contains(ask.frame))
        XCTAssertGreaterThanOrEqual(ask.frame.height, 44)
        tap(ask, in: app)
        let confirm = app.buttons["managerYearEndConfirm"], cancel = app.buttons["managerYearEndCancel"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 10))
        for button in [confirm, cancel] {
            let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true AND hittable == true"), object: button)
            if XCTWaiter.wait(for: [ready], timeout: 5) != .completed {
                navigationFailure(button, scroll: nil, trace: "연말 확인창 버튼", in: app)
            }
            XCTAssertTrue(button.isHittable)
            XCTAssertTrue(app.frame.contains(button.frame))
            XCTAssertGreaterThanOrEqual(button.frame.height, 44)
        }
        XCTAssertFalse(confirm.frame.intersects(cancel.frame))
        shot(app, large ? "year-end-largest-confirm" : "year-end-confirm")
        tap(cancel, in: app)
        tap(app.buttons["managerYearEndClose"], in: app)
        XCTAssertEqual(qaValue(summary), before)
        XCTAssertEqual(cardStatus.label, "12월 31일 마감 전")
        tap(review, in: app, content: true)
        tap(ask, in: app)
        tap(confirm, in: app)
        let finished = NSPredicate(format: "exists == true AND label == %@", "12월 31일 연말 마감 완료")
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: finished, object: statement)],
            timeout: 20), .completed)
        XCTAssertFalse(ask.exists)
        XCTAssertEqual(december.label, "2028-12-31 · 지급 완료 981,693,221원")
        XCTAssertEqual(total.label, "총 지급액 3,863,437,772원")
        XCTAssertEqual(balanceAfter.label, "정산 후 잔액 2,810,042,871원")
        shot(app, large ? "year-end-largest-complete" : "year-end-complete")
        if large {
            let scroll = app.scrollViews["managerYearEndScroll"]
            XCTAssertTrue(scroll.exists)
            let viewport = scroll.frame.intersection(app.frame).insetBy(dx: 4, dy: 70)
            for _ in 0..<6 {
                if viewport.contains(CGPoint(x: december.frame.midX, y: december.frame.midY)) { break }
                scroll.swipeUp()
            }
            XCTAssertTrue(viewport.contains(CGPoint(x: december.frame.midX, y: december.frame.midY)))
            shot(app, "year-end-largest-paid-table")
        } else {
            let disclosure = app.buttons["managerYearEndContractsDisclosure"]
            XCTAssertTrue(disclosure.waitForExistence(timeout: 8))
            if !disclosure.isHittable { app.scrollViews["managerYearEndScroll"].swipeUp() }
            XCTAssertGreaterThanOrEqual(disclosure.frame.height, 44)
            tap(disclosure, in: app)
            XCTAssertEqual(disclosure.value as? String, "펼침")
            XCTAssertTrue(app.staticTexts["12월 31일 만료"].waitForExistence(timeout: 8))
            shot(app, "year-end-paper-contracts")
            tap(disclosure, in: app)
            XCTAssertEqual(disclosure.value as? String, "접힘")
            XCTAssertFalse(app.staticTexts["12월 31일 만료"].exists)
        }
        tap(app.buttons["managerYearEndClose"], in: app)
        XCTAssertEqual(qaValue(summary), after)
        XCTAssertTrue(date.label.contains("2028-09-23"))
        XCTAssertEqual(review.label, "연말 명세 보기")
        if !large {
            app.terminate()
            app.launch()
            _ = openWorld(app, managerID: managerID)
            XCTAssertEqual(qaValue(summary), after)
            XCTAssertEqual(cardStatus.label, "12월 31일 연말 마감 완료")
            XCTAssertFalse(app.buttons["managerSeasonOpening"].exists)
            tap(review, in: app, content: true)
            XCTAssertEqual(statement.label, "12월 31일 연말 마감 완료")
            XCTAssertFalse(ask.exists)
        }
    }

    @MainActor func testApproved2028UsesExistingContractCalculatorAndConfirmation() throws {
        let session = try XCTUnwrap(ProcessInfo.processInfo.environment["BM_MULTIYEAR_MARKET_SESSION"].flatMap(UUID.init(uuidString:)))
        let app = launch(session: session)
        defer { app.terminate() }
        _ = openWorld(app)
        tap(app.buttons["managerWorld-market"].firstMatch, in: app, content: true)
        XCTAssertEqual(app.staticTexts["managerTransferStatus"].label, "이적시장 열림")
        let candidate = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "managerTransferCandidate-")).firstMatch
        tap(candidate, in: app, content: true)
        for label in ["이적료 · 만 원", "주급 · 만 원"] {
            let field = app.textFields[label]
            tap(field, in: app, content: true)
            let original = field.value as? String ?? ""
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: original.count) + "1")
            XCTAssertEqual(field.value as? String, "1")
        }
        tap(app.buttons["managerTransferQuote"], in: app)
        tap(app.buttons["managerTransferTerm-2"], in: app, content: true)
        let budget = app.staticTexts["managerTransferAnnualBudget-2028"]
        XCTAssertTrue(budget.exists)
        XCTAssertTrue(budget.label.contains("급여 한도 여유"))
        XCTAssertFalse(budget.label.contains("미확정"))
        XCTAssertTrue(app.staticTexts["managerTransferPayrollSchedule"].label.contains("1~3월분 개막 지급"))
        reveal(budget, in: app)
        shot(app, "multiyear-approved-calculator")
        let review = app.buttons["managerTransferCommit"]
        XCTAssertTrue(review.isEnabled)
        tap(review, in: app, content: true)
        XCTAssertTrue(app.staticTexts["managerTransferConfirmTerms"].label.contains("2028년 12월 31일까지"))
        shot(app, "multiyear-approved-confirmation")
        tap(app.buttons["managerTransferConfirmBack"], in: app)
        tap(app.buttons["managerTransferTerm-3"], in: app, content: true)
        XCTAssertTrue(app.staticTexts["managerTransferAnnualBudget-2029"].label.contains("예산 미확정"))
        XCTAssertFalse(review.isEnabled)
    }

    @MainActor func test2028OpeningShowsPreseasonPayAndBothArchivedSeasons() throws {
        let session = try XCTUnwrap(ProcessInfo.processInfo.environment["BM_MULTIYEAR_CLOSED_SESSION"].flatMap(UUID.init(uuidString:)))
        let app = launch(session: session)
        defer { app.terminate() }
        let managerID = openWorld(app)
        let date = app.staticTexts["managerOpenedDate"]
        XCTAssertTrue(date.label.contains("2027-"))
        let opening = app.buttons["managerSeasonOpening"]
        tap(opening, in: app, content: true)
        let confirm = app.buttons["managerSeasonOpeningConfirm"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 10))
        XCTAssertEqual(confirm.label, "2028년 개막 확정")
        tap(app.buttons["managerSeasonOpeningCancel"], in: app)
        XCTAssertTrue(date.label.contains("2027-"))
        tap(opening, in: app, content: true)
        tap(confirm, in: app)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "identifier == %@ AND label CONTAINS %@",
            "managerOpenedDate", "2028-04-01")).firstMatch.waitForExistence(timeout: 30))
        let pay = app.staticTexts["managerOpeningPreseasonPayroll"]
        XCTAssertTrue(pay.waitForExistence(timeout: 10))
        XCTAssertEqual(app.staticTexts["managerOpeningBudget"].label, "2028년 개막 예산 확정")
        reveal(pay, in: app)
        XCTAssertTrue(pay.label.contains("91,000,000원"))
        shot(app, "multiyear-2028-opening")
        app.terminate()
        app.launch()
        _ = openWorld(app, managerID: managerID)
        XCTAssertTrue(pay.label.contains("91,000,000원"))
        tap(app.buttons["managerWorld-season"], in: app)
        let title = app.staticTexts["managerSeasonHeading"]
        XCTAssertEqual(title.label, "2028 시즌 기록")
        tap(app.buttons["managerSeasonSwitchArchived"], in: app)
        XCTAssertEqual(title.label, "2027 시즌 기록")
        tap(app.buttons["managerSeasonArchive2026"], in: app)
        XCTAssertEqual(title.label, "2026 시즌 기록")
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "managerSeasonCoverage").firstMatch.label.contains("수집 150경기"))
        shot(app, "multiyear-2026-archive")
    }

    @MainActor func testLargestMarketOfferConfirmationKeepsBothActionsReachable() {
        checkMarketOfferConfirmation(large: true)
    }

    @MainActor private func checkMarketOfferConfirmation(large: Bool) {
        let session = UUID()
        let app = launch("market-ready", session: session, large: large)
        defer { app.terminate() }
        XCTAssertTrue(app.buttons["entryManagerMode"].waitForExistence(timeout: 180), app.debugDescription)
        let managerID = openWorld(app)
        let summary = app.staticTexts["managerWorldSummary"]
        let before = qaValue(summary)
        guard let revision = before.split(separator: "/").last.flatMap({ Int($0) }) else {
            XCTFail("이적시장 시작 revision이 없습니다."); return
        }
        tap(app.buttons["managerWorld-market"].firstMatch, in: app, content: true)
        XCTAssertEqual(app.staticTexts["managerTransferStatus"].label, "이적시장 열림")
        let firstCandidate = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "managerTransferCandidate-")).firstMatch
        XCTAssertTrue(firstCandidate.waitForExistence(timeout: 10))
        let candidate = app.buttons[firstCandidate.identifier]
        if large {
            let scroll = app.scrollViews["managerWorldScroll"]
            func candidateCenterIsReachable() -> Bool {
                let area = scroll.frame.intersection(app.frame).insetBy(dx: 22, dy: 22)
                let frame = candidate.frame
                return candidate.isHittable && area.contains(CGPoint(x: frame.midX, y: frame.midY))
            }
            for _ in 0..<12 where !candidateCenterIsReachable() {
                let viewport = scroll.frame.intersection(app.frame)
                let delta = max(-220, min(220, viewport.midY - candidate.frame.midY))
                let start = app.coordinate(withNormalizedOffset: .zero)
                    .withOffset(CGVector(dx: viewport.midX, dy: viewport.midY))
                start.press(forDuration: 0.08, thenDragTo: start.withOffset(CGVector(dx: 0, dy: delta)),
                            withVelocity: .slow, thenHoldForDuration: 0.15)
            }
            XCTAssertTrue(candidateCenterIsReachable(), app.debugDescription)
            tap(candidate, in: app)
        } else {
            tap(candidate, in: app, content: true)
        }

        func enterOne(_ field: XCUIElement) {
            tap(field, in: app, content: true)
            let original = field.value as? String ?? ""
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: original.count) + "1")
            XCTAssertEqual(field.value as? String, "1")
        }
        enterOne(app.textFields["이적료 · 만 원"])
        enterOne(app.textFields["주급 · 만 원"])
        tap(app.buttons["managerTransferQuote"], in: app)

        let review = app.buttons["managerTransferCommit"]
        let title = app.staticTexts["managerTransferConfirmTitle"]
        let back = app.buttons["managerTransferConfirmBack"]
        let send = app.buttons["managerTransferConfirmSend"]
        XCTAssertEqual(review.label, "제안 확인")
        XCTAssertFalse(title.exists)
        XCTAssertFalse(send.exists)
        if !large {
            tap(app.buttons["managerTransferTerm-2"], in: app, content: true)
            XCTAssertFalse(review.isEnabled)
            XCTAssertTrue(app.staticTexts["managerTransferContractAvailability"].label.contains("견적 전용"))
            XCTAssertFalse(send.exists)
            tap(app.buttons["managerTransferTerm-1"], in: app, content: true)
        }
        let selectedFee = app.staticTexts["managerTransferFeeTile"].label
        let reviewPoint = CGPoint(x: review.frame.midX, y: review.frame.midY)
        tap(review, in: app)
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        XCTAssertEqual(title.label, "제안 전 확인")
        XCTAssertTrue(!review.exists || !review.isEnabled)
        if !large {
            XCTAssertFalse(send.frame.contains(reviewPoint))
            app.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: reviewPoint.x, dy: reviewPoint.y)).tap()
            XCTAssertTrue(title.exists)
        }
        let terms = app.staticTexts["managerTransferConfirmTerms"]
        XCTAssertTrue(terms.label.contains("2026년 12월 31일까지"))
        XCTAssertTrue(terms.label.contains("주급 10,000원"))
        XCTAssertTrue(app.staticTexts["제안할 때"].exists)
        for button in [back, send] {
            XCTAssertTrue(button.isHittable)
            XCTAssertGreaterThanOrEqual(button.frame.height, 44)
            XCTAssertTrue(app.frame.contains(button.frame))
        }
        XCTAssertFalse(back.frame.intersects(send.frame))
        evidence("session=\(session)\nmanager=\(managerID)\nbefore=\(before)\nfee=\(selectedFee)\n\(app.debugDescription)",
                 large ? "transfer-confirm-largest" : "transfer-confirm-standard")
        shot(app, large ? "transfer-confirm-largest" : "transfer-confirm-standard")
        tap(back, in: app)
        XCTAssertFalse(title.exists)
        XCTAssertFalse(send.exists)
        XCTAssertEqual(app.staticTexts["managerTransferFeeTile"].label, selectedFee)
        XCTAssertTrue(review.isEnabled)

        if large {
            tap(app.buttons["닫기"].firstMatch, in: app)
            tap(app.buttons["managerWorldReturn"], in: app)
            XCTAssertEqual(qaValue(summary), before)
            return
        }
        tap(review, in: app)
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        XCTAssertTrue(terms.label.contains("주급 10,000원"))
        tap(send, in: app)
        let pending = app.staticTexts.matching(NSPredicate(format: "label == %@", "다음 날짜 심사 대기"))
        XCTAssertTrue(pending.firstMatch.waitForExistence(timeout: 10))
        XCTAssertEqual(pending.count, 1)
        XCTAssertFalse(send.exists)
        tap(app.buttons["managerWorldReturn"], in: app)
        let after = String(before.split(separator: "/")[0]) + "/" + String(revision + 1)
        XCTAssertEqual(qaValue(summary), after)
        evidence("session=\(session)\nmanager=\(managerID)\nbefore=\(before)\nafter=\(after)\n", "transfer-confirm-committed-revision")

        app.terminate()
        app.launch()
        _ = openWorld(app, managerID: managerID)
        XCTAssertEqual(qaValue(summary), after)
        tap(app.buttons["managerWorld-market"].firstMatch, in: app, content: true)
        tap(app.buttons["managerTransferInbox"], in: app, content: true)
        XCTAssertTrue(pending.firstMatch.waitForExistence(timeout: 10))
        XCTAssertEqual(pending.count, 1)
    }

    @MainActor func testDomesticMarketClosedStillShowsScoutContractAndInboxWithoutWriting() {
        checkContractSheet(large: false)
    }

    @MainActor func testDomesticMarketContractLargestKeepsActionsAboveTheScroll() {
        checkContractSheet(large: true)
    }

    @MainActor private func checkContractSheet(large: Bool) {
        let app = launch(large ? "list" : "training-ready", session: UUID(), large: large)
        defer { app.terminate() }
        _ = openWorld(app)
        let worldSummary = app.staticTexts["managerWorldSummary"]
        if !large {
            let beforeDate = qaValue(worldSummary)
            tap(app.buttons["managerAdvanceNextGameDate"], in: app, content: true)
            tap(app.buttons["managerConfirmDateAdvance"], in: app)
            let advanced = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value != %@", beforeDate), object: worldSummary)
            XCTAssertEqual(XCTWaiter.wait(for: [advanced], timeout: 10), .completed)
        }
        let summary = qaValue(worldSummary)
        XCTAssertFalse(summary.isEmpty)
        tap(app.buttons["managerWorld-market"].firstMatch, in: app, content: true)
        let status = app.staticTexts["managerTransferStatus"]
        XCTAssertTrue(status.waitForExistence(timeout: 10))
        XCTAssertTrue(status.label.contains("조회 전용"))
        let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "managerTransferCandidate-")).firstMatch
        let marketScroll = app.scrollViews["managerWorldScroll"]
        for _ in 0..<6 where !row.exists { marketScroll.swipeUp() }
        tap(row, in: app, content: true)
        tap(app.buttons["managerTransferQuote"], in: app)

        let commit = app.buttons["managerTransferCommit"]
        XCTAssertTrue(commit.waitForExistence(timeout: 10))
        XCTAssertFalse(commit.isEnabled)
        XCTAssertTrue(app.staticTexts["managerTransferContractPlayer"].exists)
        XCTAssertTrue(app.staticTexts["managerTransferContractAvailability"].label.contains("열람"))
        let dock = commit.frame
        let scroll = app.scrollViews["managerTransferContractScroll"]
        XCTAssertTrue(scroll.exists)
        XCTAssertGreaterThanOrEqual(dock.minY, scroll.frame.maxY)
        shot(app, large ? "contract-largest-player-card" : "contract-standard-budget-card")

        let budget = app.staticTexts[large ? "managerTransferBudgetUnavailable" : "managerTransferProjectedBudget"]
        XCTAssertTrue(budget.exists)
        reveal(budget, in: app)
        XCTAssertTrue(large ? budget.label.contains("원장이 아직 없습니다") : budget.label.hasSuffix("원"))
        let fee = app.staticTexts["managerTransferFeeTile"]
        XCTAssertTrue(fee.exists)
        reveal(fee, in: app)
        XCTAssertTrue(fee.label.hasPrefix("−"))
        XCTAssertTrue(app.staticTexts["managerTransferWageTile"].label.hasPrefix("−"))
        XCTAssertEqual(commit.frame, dock)
        shot(app, large ? "contract-largest-fee-and-footer" : "contract-standard-amounts")

        XCTAssertFalse(app.staticTexts["managerTransferAnnualCommitment-2027"].exists)
        let beforeSeasonCash = large ? "" : budget.label
        func dragContractMargin(up: Bool) {
            let top = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.03, dy: 0.26))
            let bottom = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.03, dy: 0.78))
            let start = up ? bottom : top
            let end = up ? top : bottom
            start.press(forDuration: 0.08, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.15)
        }
        let thirdTerm = app.buttons["managerTransferTerm-3"]
        XCTAssertEqual(thirdTerm.label, "2028년 말")
        tap(thirdTerm, in: app, content: true)
        if large { XCTAssertTrue(thirdTerm.isSelected) }
        XCTAssertTrue(app.staticTexts["managerTransferContractAvailability"].label.contains("견적 전용"))
        if !large { shot(app, "multiyear-standard-overview") }
        XCTAssertFalse(commit.isEnabled)
        if !large { XCTAssertEqual(budget.label, beforeSeasonCash) }
        func showAnnualLabel(_ label: XCUIElement) {
            if !large { reveal(label, in: app); return }
            for _ in 0..<7 {
                let viewport = scroll.frame.intersection(app.frame).insetBy(dx: 4, dy: 4)
                if label.exists && viewport.contains(label.frame) { return }
                dragContractMargin(up: true)
            }
            evidence(app.debugDescription, "annual-contract-scroll")
            shot(app, "annual-contract-scroll")
            XCTFail("연도별 급여 항목이 화면에 들어오지 않았습니다.")
        }
        let ceiling = app.staticTexts["managerTransferAnnualBudget-2026"]
        showAnnualLabel(ceiling)
        XCTAssertEqual(ceiling.label.contains("예산 미확정"), large)
        let next = app.staticTexts["managerTransferAnnualBudget-2027"]
        if large { showAnnualLabel(next) }
        XCTAssertTrue(next.label.contains("예산 미확정"))
        let leap = app.staticTexts["managerTransferAnnualCommitment-2028"]
        let lastCeiling = app.staticTexts["managerTransferAnnualBudget-2028"]
        if large {
            showAnnualLabel(lastCeiling)
            XCTAssertTrue(leap.exists)
            let safe = scroll.frame.intersection(app.frame).insetBy(dx: 4, dy: 4)
            XCTAssertTrue(safe.contains(lastCeiling.frame) && safe.contains(leap.frame))
        } else {
            // Keep all three year cards in the captured viewport.
            let start = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75))
            let end = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.37))
            start.press(forDuration: 0.08, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.15)
            reveal(lastCeiling, in: app)
        }
        XCTAssertTrue(leap.exists && leap.label.hasSuffix("원"))
        XCTAssertTrue(lastCeiling.label.contains("예산 미확정"))
        XCTAssertEqual(commit.frame, dock)
        shot(app, large ? "multiyear-largest-quote" : "multiyear-standard-quote")
        if !large {
            tap(app.buttons["managerTransferTerm-2"], in: app, content: true)
            XCTAssertTrue(next.exists)
            XCTAssertFalse(leap.exists)
        }
        let firstTerm = app.buttons["managerTransferTerm-1"]
        if large {
            for _ in 0..<8 {
                let safe = scroll.frame.intersection(app.frame).insetBy(dx: 4, dy: 4)
                if firstTerm.exists && safe.contains(firstTerm.frame) { break }
                dragContractMargin(up: false)
            }
        }
        tap(firstTerm, in: app, content: true)
        XCTAssertFalse(next.exists)
        XCTAssertTrue(app.staticTexts["managerTransferContractAvailability"].label.contains("열람"))
        tap(app.buttons["managerTransferEditTerms"], in: app)
        XCTAssertTrue(app.textFields["이적료 · 만 원"].exists)
        tap(app.buttons["닫기"].firstMatch, in: app)
        tap(app.buttons["managerTransferInbox"], in: app, content: true)
        XCTAssertTrue(app.staticTexts["받은 제안"].exists)
        tap(app.buttons["managerWorldReturn"], in: app)
        XCTAssertEqual(qaValue(worldSummary), summary)
    }
}
