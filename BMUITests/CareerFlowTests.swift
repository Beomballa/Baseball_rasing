import XCTest

final class CareerFlowTests: XCTestCase {
    @MainActor func testV147OverseasDivisionTablesAndEarlierSeason() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-career-path-verification", "-career-age20", "-selection-qualified",
                               "-renewal-verification", "-pro-career-verification", "-v147-divisions-verification"]
        app.launch()
        XCTAssertTrue(app.staticTexts["homePlayerName"].waitForExistence(timeout: 100))
        app.buttons["managementTab-game"].tap()
        app.buttons["facility-standings"].tap()
        let format = app.staticTexts["leagueSeasonFormat"]
        XCTAssertTrue(format.waitForExistence(timeout: 10))
        XCTAssertTrue(format.label.contains("15구단"))
        XCTAssertTrue(app.staticTexts["leagueDivision-east"].exists)
        XCTAssertTrue(app.staticTexts["leagueDivision-west"].exists)

        let all = app.buttons["openAnnualLeague"]
        revealFit(all, in: app); all.tap()
        let prior = app.buttons["leaguePreviousYear"]
        XCTAssertTrue(prior.waitForExistence(timeout: 10))
        let current = XCTAttachment(screenshot: app.screenshot())
        current.name = "V147 expanded standings"; current.lifetime = .keepAlways; add(current)
        prior.tap()
        let legacyFormat = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", "6팀"), object: format)
        XCTAssertEqual(XCTWaiter.wait(for: [legacyFormat], timeout: 8), .completed)
        XCTAssertFalse(app.staticTexts["leagueDivision-east"].exists)
        XCTAssertFalse(app.staticTexts["leagueDivision-west"].exists)
    }

    @MainActor func testLiveScoutingBothRolesActualRecordsReadOnlyAndLargeText() throws {
        let app = XCUIApplication(); app.launch()
        for pitcher in [false, true] {
            if pitcher {
                reveal(app.buttons["createOtherRole"],in:app); app.buttons["createOtherRole"].tap()
                app.buttons["hand-left"].tap()
            }
            let name = pitcher ? "ActualPitch" : "ActualBat"
            createDashboardSample(app,name:name,motionStyle:true)
            let date = app.staticTexts["calendarDate"].label
            let fatigue = app.staticTexts["homeFatigue"].label, action = app.staticTexts["calendarAction"].label
            reveal(app.buttons["openScoutingReport"],in:app); app.buttons["openScoutingReport"].tap()
            XCTAssertTrue(app.staticTexts["scoutActualPlayer"].waitForExistence(timeout:5))
            XCTAssertTrue(app.staticTexts["scoutActualPlayer"].label.contains(name))
            XCTAssertTrue(app.staticTexts["scoutActualRole"].label.contains(pitcher ? "좌투" : "타자"))
            XCTAssertTrue(app.staticTexts["실제 선수 자료"].exists)
            XCTAssertFalse(app.buttons["scoutOpenOffers"].exists)
            let identity = XCTAttachment(screenshot:app.screenshot()); identity.name = pitcher ? "Actual pitcher observation identity" : "Actual batter observation identity"; identity.lifetime = .keepAlways; add(identity)
            reveal(app.buttons["scoutAbilityDetails"],in:app); app.buttons["scoutAbilityDetails"].tap()
            let ability = app.descendants(matching:.any).matching(identifier:pitcher ? "homeControl" : "homeContact").firstMatch
            reveal(ability,in:app); XCTAssertTrue(ability.exists)
            revealFit(app.buttons["currentScoutSection-records"], in: app); app.buttons["currentScoutSection-records"].tap()
            reveal(app.staticTexts["scoutSampleWaiting"],in:app); XCTAssertTrue(app.staticTexts["scoutSampleWaiting"].exists)
            reveal(app.buttons["scoutReportRefresh"],in:app); app.buttons["scoutReportRefresh"].tap()
            XCTAssertFalse(app.staticTexts["scoutReportError"].exists)
            app.navigationBars.buttons.element(boundBy:0).tap()
            reveal(app.staticTexts["calendarDate"],in:app)
            XCTAssertEqual(app.staticTexts["calendarDate"].label,date); XCTAssertEqual(app.staticTexts["homeFatigue"].label,fatigue)
            XCTAssertEqual(app.staticTexts["calendarAction"].label,action)
            reveal(app.buttons["restToday"],in:app); app.buttons["restToday"].tap()
            reveal(app.buttons["openCareerGame"],in:app); openCareerGame(in:app)
            XCTAssertTrue(app.buttons["gameAutomatic"].waitForExistence(timeout:5)); app.buttons["gameAutomatic"].tap()
            app.buttons["진행하고 결과 저장"].tap()
            XCTAssertTrue(app.staticTexts["careerGameFinished"].waitForExistence(timeout:8))
            reveal(app.buttons["gameReturnHome"],in:app); app.buttons["gameReturnHome"].tap()
            reveal(app.staticTexts["homeFatigue"],in:app)
            let finalFatigue = app.staticTexts["homeFatigue"].label, finalAction = app.staticTexts["calendarAction"].label
            reveal(app.buttons["openScoutingReport"],in:app); app.buttons["openScoutingReport"].tap()
            revealFit(app.buttons["currentScoutSection-records"], in: app); app.buttons["currentScoutSection-records"].tap()
            let sample = app.staticTexts["scoutSample-1"]
            reveal(sample,in:app); XCTAssertTrue(sample.exists); XCTAssertTrue(sample.label.contains(pitcher ? "1등판" : "1경기"))
            XCTAssertFalse(app.staticTexts["scoutSampleWaiting"].exists)
            let expectedSample = sample.label
            let capture = XCTAttachment(screenshot:app.screenshot()); capture.name = pitcher ? "Actual pitcher completed sample" : "Actual batter completed sample"; capture.lifetime = .keepAlways; add(capture)
            reveal(app.buttons["scoutReportRefresh"],in:app); app.buttons["scoutReportRefresh"].tap()
            reveal(sample,in:app); XCTAssertEqual(sample.label,expectedSample)
            app.terminate(); app.launchArguments = ["-UIPreferredContentSizeCategoryName","UICTContentSizeCategoryAccessibilityXXXL"]; app.launch()
            let role = app.buttons[pitcher ? "homeRole-pitcher" : "homeRole-batter"]
            if role.exists { reveal(role,in:app); role.tap() }
            reveal(app.buttons["openScoutingReport"],in:app); app.buttons["openScoutingReport"].tap()
            revealFit(app.buttons["currentScoutSection-records"], in: app); app.buttons["currentScoutSection-records"].tap()
            reveal(app.staticTexts["scoutSample-1"],in:app); XCTAssertEqual(app.staticTexts["scoutSample-1"].label,expectedSample)
            let large = XCTAttachment(screenshot:app.screenshot()); large.name = pitcher ? "Actual pitcher sample accessibility XXXL" : "Actual batter sample accessibility XXXL"; large.lifetime = .keepAlways; add(large)
            reveal(app.buttons["scoutReportRefresh"],in:app); XCTAssertTrue(app.buttons["scoutReportRefresh"].isHittable)
            app.navigationBars.buttons.element(boundBy:0).tap()
            reveal(app.staticTexts["calendarDate"],in:app)
            XCTAssertEqual(app.staticTexts["calendarDate"].label,date); XCTAssertEqual(app.staticTexts["homeFatigue"].label,finalFatigue)
            XCTAssertEqual(app.staticTexts["calendarAction"].label,finalAction)
            app.terminate(); app.launchArguments = []; app.launch()
        }
    }
    @MainActor func testScoutingPreviewFlowsPreserveCareer() throws {
        let app = XCUIApplication(); app.launch(); createDashboardSample(app,name:"ScoutSafe")
        let fatigue = app.staticTexts["homeFatigue"].label
        let playerName = app.staticTexts["homePlayerName"].label
        let date = app.staticTexts["calendarDate"].label
        let action = app.staticTexts["calendarAction"].label
        reveal(app.buttons["openScoutingPreview"],in:app); app.buttons["openScoutingPreview"].tap()
        XCTAssertTrue(app.staticTexts["scoutPreviewNotice"].waitForExistence(timeout:5))
        XCTAssertFalse(app.buttons["scoutOpenOffers"].exists)
        let capture: (String) -> Void = { name in
            let shot=XCTAttachment(screenshot:app.screenshot());shot.name=name;shot.lifetime = .keepAlways;self.add(shot)
        }
        capture("Scout home high school sample")
        XCTAssertTrue(app.descendants(matching:.any).matching(identifier:"scoutOfficeScene").firstMatch.exists)
        reveal(app.buttons["scoutOpenReport"],in:app);app.buttons["scoutOpenReport"].tap()
        XCTAssertTrue(app.staticTexts["인천 하버스 · 관찰 보고서"].waitForExistence(timeout:5))
        capture("Scout report batter")
        app.navigationBars.buttons.element(boundBy:0).tap()
        reveal(app.buttons["scoutPreviewControls"],in:app);app.buttons["scoutPreviewControls"].tap()
        app.buttons["scoutScenario-제의 도착"].tap()
        reveal(app.buttons["scoutOpenOffers"],in:app);app.buttons["scoutOpenOffers"].tap()
        capture("Scout offers list")
        app.buttons["scoutOffer-0"].tap();capture("Scout offer detail")
        reveal(app.buttons["scoutAccept"],in:app);app.buttons["scoutAccept"].tap()
        XCTAssertTrue(app.buttons["scoutConfirmDecision"].waitForExistence(timeout:5));reveal(app.buttons["scoutConfirmDecision"],in:app);app.buttons["scoutConfirmDecision"].tap()
        XCTAssertTrue(app.staticTexts["scoutDecisionReceipt"].waitForExistence(timeout:5))
        app.navigationBars.buttons.element(boundBy:0).tap()
        reveal(app.buttons["scoutCompare"],in:app);app.buttons["scoutCompare"].tap()
        XCTAssertTrue(app.staticTexts["제의 비교 · 국내 2개 구단"].exists)
        capture("Scout two offer comparison")
        app.navigationBars.buttons.element(boundBy:0).tap();app.navigationBars.buttons.element(boundBy:0).tap()
        app.buttons["scoutScenario-제의 없음"].tap()
        reveal(app.buttons["scoutOpenCareer"],in:app);app.buttons["scoutOpenCareer"].tap()
        capture("Scout no offer and career")
        reveal(app.buttons["scoutCareer-무소속으로 재도전"],in:app);app.buttons["scoutCareer-무소속으로 재도전"].tap()
        XCTAssertTrue(app.staticTexts["scoutCareerReceipt"].exists)
        app.navigationBars.buttons.element(boundBy:0).tap();app.navigationBars.buttons.element(boundBy:0).tap()
        reveal(app.staticTexts["homeFatigue"],in:app);XCTAssertEqual(app.staticTexts["homeFatigue"].label,fatigue)
        app.terminate();app.launch();XCTAssertTrue(app.staticTexts["homePlayerName"].waitForExistence(timeout:5))
        XCTAssertEqual(app.staticTexts["homePlayerName"].label,playerName)
        XCTAssertEqual(app.staticTexts["homeFatigue"].label,fatigue)
        XCTAssertEqual(app.staticTexts["calendarDate"].label,date)
        XCTAssertEqual(app.staticTexts["calendarAction"].label,action)
    }

    @MainActor func testScoutingPreviewLargePitcherWithoutStore() throws {
        let app=XCUIApplication();app.launchArguments=["-scouting-contract-preview","-UIPreferredContentSizeCategoryName","UICTContentSizeCategoryAccessibilityXXXL"];app.launch()
        XCTAssertTrue(app.staticTexts["scoutPreviewNotice"].waitForExistence(timeout:5))
        app.buttons["scoutPreviewControls"].tap()
        app.buttons["scoutRole-pitcher"].tap()
        app.buttons["scoutScenario-제의 도착"].tap()
        reveal(app.buttons["scoutOpenReport"],in:app);app.buttons["scoutOpenReport"].tap()
        let shot=XCTAttachment(screenshot:app.screenshot());shot.name="Scout pitcher report accessibility XXXL";shot.lifetime = .keepAlways;add(shot)
        app.navigationBars.buttons.element(boundBy:0).tap()
        reveal(app.buttons["scoutOpenOffers"],in:app);app.buttons["scoutOpenOffers"].tap()
        reveal(app.buttons["scoutCompare"],in:app);app.buttons["scoutCompare"].tap()
        reveal(app.buttons["scoutCompareDetail-1"],in:app)
        let comparison=XCTAttachment(screenshot:app.screenshot());comparison.name="Scout comparison accessibility XXXL";comparison.lifetime = .keepAlways;add(comparison)
        let button=app.buttons["scoutCompareDetail-1"]
        XCTAssertLessThanOrEqual(button.frame.maxX,app.frame.maxX);XCTAssertGreaterThanOrEqual(button.frame.minX,app.frame.minX)
        button.tap();reveal(app.buttons["scoutDecline"],in:app);app.buttons["scoutDecline"].tap()
        XCTAssertTrue(app.buttons["scoutConfirmDecision"].waitForExistence(timeout:5));reveal(app.buttons["scoutConfirmDecision"],in:app);app.buttons["scoutConfirmDecision"].tap()
        XCTAssertTrue(app.staticTexts["scoutDecisionReceipt"].waitForExistence(timeout:5))
    }

    @MainActor func testPitchCatchJudgmentLocksNextPitchAndResumesSavedCount() throws {
        let app = XCUIApplication(); app.launch()
        app.buttons["role-pitcher"].tap(); app.buttons["hand-left"].tap(); createDashboardSample(app, name: "CatchPitch", motionStyle: true)
        reveal(app.buttons["restToday"], in: app); app.buttons["restToday"].tap()
        reveal(app.buttons["openCareerGame"], in: app); openCareerGame(in:app)
        XCTAssertTrue(app.buttons["gamePitch"].waitForExistence(timeout: 5))
        assertArenaFits(app, button: "gamePitch", ratio: 1219.0 / 1290)
        let initialPitchCount = app.staticTexts["boardPitchCount"].label
        let location = app.descendants(matching:.any).matching(identifier:"pitchCoursePad").firstMatch
        XCTAssertTrue(location.exists); XCTAssertTrue((location.value as? String)?.contains("추천 사용") == true)
        XCTAssertLessThan(location.frame.midX,app.otherElements["careerMatchField"].frame.midX)
        app.buttons["gamePitch"].tap(); app.buttons["gameRelease"].tap()
        let flying=XCTAttachment(screenshot:app.screenshot());flying.name="Pitch ball in flight before receipt";flying.lifetime = .keepAlways;add(flying)
        XCTAssertFalse(app.buttons["gameAutomatic"].isEnabled)
        let toast = app.descendants(matching: .any).matching(identifier: "pitchJudgmentToast").firstMatch
        XCTAssertTrue(toast.waitForExistence(timeout: 3))
        XCTAssertTrue((location.value as? String)?.contains("실제 가로") == true)
        XCTAssertFalse(app.buttons["gamePitch"].isEnabled)
        let field = app.otherElements["careerMatchField"].frame
        XCTAssertLessThan(toast.frame.maxY, field.minY + field.height * 0.35)
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "Pitch judgment above catcher"; shot.lifetime = .keepAlways; add(shot)
        waitForEnabled(app.buttons["gamePitch"], timeout: 15)
        let savedCount = app.otherElements["careerGameCount"].label
        XCTAssertNotEqual(app.staticTexts["boardPitchCount"].label, initialPitchCount)
        let savedPitchCount = app.staticTexts["boardPitchCount"].label
        let savedLocation = location.value as? String
        app.terminate(); app.launch()
        XCTAssertTrue(app.staticTexts["homePlayerName"].waitForExistence(timeout: 5))
        reveal(app.buttons["openCareerGame"], in: app); openCareerGame(in:app)
        XCTAssertTrue(app.buttons["gamePitch"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.otherElements["careerGameCount"].label, savedCount)
        XCTAssertEqual(app.staticTexts["boardPitchCount"].label, savedPitchCount)
        XCTAssertEqual(location.value as? String,savedLocation)
        XCTAssertFalse(toast.exists)
        for _ in 0..<12 where !location.label.contains("좌타 상대") {
            app.buttons["gamePitch"].tap(); app.buttons["gameRelease"].tap()
            waitForEnabled(app.buttons["gamePitch"], timeout: 15)
        }
        XCTAssertTrue(location.label.contains("좌타 상대 · 오른쪽"))
        XCTAssertGreaterThan(location.frame.midX,app.otherElements["careerMatchField"].frame.midX)
        let leftSide = XCTAttachment(screenshot:app.screenshot()); leftSide.name = "Left opponent actual pitch board on right"; leftSide.lifetime = .keepAlways; add(leftSide)
        app.navigationBars.buttons.element(boundBy: 0).tap()
        reveal(app.buttons["openMatch"], in: app); app.buttons["openMatch"].tap()
        let demo = app.buttons["demoPitch"]
        XCTAssertTrue(demo.waitForExistence(timeout: 5)); demo.tap()
        XCTAssertFalse(demo.isEnabled)
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", "수신 완료"), object: app.staticTexts["matchCue"])], timeout: 4), .completed)
        waitForEnabled(demo)
        let preview = XCTAttachment(screenshot: app.screenshot()); preview.name = "Legacy practice receiving lock and board"; preview.lifetime = .keepAlways; add(preview)
        app.navigationBars.buttons.element(boundBy: 0).tap()
        reveal(app.buttons["openTrainingPractice"], in: app); app.buttons["openTrainingPractice"].tap()
        app.buttons["practiceGeneralTraining"].tap(); app.buttons["trainingCategory-2"].tap()
        app.buttons["trainingKind-stamina"].tap(); app.buttons["startTraining"].tap()
        let meter = app.progressIndicators["sprintProgress"]
        let initialProgress = meter.value as? String; XCTAssertNotNil(initialProgress)
        let running = app.buttons["trainingAttempt"]; running.tap()
        app.buttons["sprintLeft"].tap(); app.buttons["sprintRight"].tap()
        waitForEnabled(running, timeout: 8)
        XCTAssertEqual(meter.value as? String, initialProgress, "다음 시도 준비 막대는0으로 복원됩니다")
        let track = XCTAttachment(screenshot: app.screenshot()); track.name = "Stamina next attempt resets visible progress"; track.lifetime = .keepAlways; add(track)
    }

    @MainActor func testAllTrainingKindsCompleteMotionThenFeedbackInOwnPlayerPractice() throws {
        let app = XCUIApplication(); createOwnPracticePlayers(app)
        let roles: [(String, [(String, Int)])] = [
            ("타자", [("contact",0),("power",0),("discipline",0),("speed",1),("defense",1),("arm",1),("mental",2)]),
            ("투수", [("pitch",0),("velocity",2),("control",2),("stuff",2),("stamina",2)])
        ]
        for (role, kinds) in roles {
            app.segmentedControls["practiceRole"].buttons[role].tap()
            app.buttons["practiceGeneralTraining"].tap()
            for (kind, category) in kinds {
                app.buttons["trainingCategory-\(category)"].tap()
                if kind != "pitch" { app.buttons["trainingKind-" + kind].tap() }
                app.buttons["startTraining"].tap()
                let ready = XCTAttachment(screenshot: app.screenshot()); ready.name = "Training audit " + kind; ready.lifetime = .keepAlways; add(ready)
                let action = app.buttons[kind == "mental" ? "mentalChoice-0" : "trainingAttempt"]
                for round in 0..<5 {
                    waitForEnabled(action, timeout: 8); XCTAssertTrue(action.isHittable); action.tap()
                    if ["pitch", "contact"].contains(kind) { action.tap() }
                    if kind == "discipline" { app.buttons["trainingCallBall"].tap() }
                    if ["speed", "stamina"].contains(kind), round == 0 {
                        app.buttons["sprintLeft"].tap(); app.buttons["sprintRight"].tap()
                    }
                    if round == 0 {
                        let next = app.buttons["trainingNext"]
                        XCTAssertTrue(next.waitForExistence(timeout: 8))
                        XCTAssertTrue(app.staticTexts["trainingCoach"].exists)
                        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "trainingMission").firstMatch.exists)
                        Thread.sleep(forTimeInterval: 0.6)
                        XCTAssertTrue(next.exists, "코칭을 읽는 동안 자동으로 다음 회차를 시작하지 않습니다")
                        let review = XCTAttachment(screenshot: app.screenshot()); review.name = "Session coaching " + kind; review.lifetime = .keepAlways; add(review)
                        next.tap()
                    }
                    if round > 0 && round < 4 {
                        let next = app.buttons["trainingNext"]
                        XCTAssertTrue(next.waitForExistence(timeout: 8)); next.tap()
                    }
                    if round == 4 { finishTrainingReviewIfNeeded(app); XCTAssertTrue(app.staticTexts["practiceCompleted"].waitForExistence(timeout: 8)) }
                }
                XCTAssertFalse(app.staticTexts["trainingGrowth"].exists)
                XCTAssertFalse(app.staticTexts["trainingFatigue"].exists)
                let result = XCTAttachment(screenshot: app.screenshot()); result.name = "Training five attempts " + kind; result.lifetime = .keepAlways; add(result)
                app.buttons["practiceChangeTraining"].tap()
            }
            app.navigationBars.buttons.element(boundBy: 0).tap()
            XCTAssertTrue(app.staticTexts["practiceIsolation"].waitForExistence(timeout: 5))
        }
    }

    @MainActor func testFreePracticeFromHomeAfterDailyActionDoesNotChangeCareer() throws {
        let app = XCUIApplication(); app.launchArguments = ["-training-practice"]; app.launch()
        XCTAssertTrue(app.staticTexts["practiceNoPlayer"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["practiceGeneralTraining"].exists)
        app.terminate(); app.launchArguments = []; app.launch()
        createDashboardSample(app, name: "FreeBatter")
        reveal(app.buttons["restToday"], in: app); app.buttons["restToday"].tap()
        let date = app.staticTexts["calendarDate"].label
        let action = app.staticTexts["calendarAction"].label
        let fatigue = app.staticTexts["homeFatigue"].label
        reveal(app.buttons["openTrainingPractice"], in: app); app.buttons["openTrainingPractice"].tap()
        XCTAssertTrue(app.staticTexts["practicePlayerName"].label.contains("FreeBatter"))
        XCTAssertFalse(app.segmentedControls["practiceRole"].buttons["투수"].exists)
        app.buttons["practiceGeneralTraining"].tap()
        app.buttons["trainingKind-power"].tap(); app.buttons["startTraining"].tap()
        for _ in 0..<5 { waitForEnabled(app.buttons["trainingAttempt"]); app.buttons["trainingAttempt"].tap() }
        finishTrainingReviewIfNeeded(app); XCTAssertTrue(app.staticTexts["practiceCompleted"].waitForExistence(timeout: 5))
        app.buttons["trainingReturnHome"].tap()
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertEqual(app.staticTexts["calendarDate"].label, date)
        XCTAssertEqual(app.staticTexts["calendarAction"].label, action)
        XCTAssertEqual(app.staticTexts["homeFatigue"].label, fatigue)
        app.terminate(); app.launch()
        XCTAssertTrue(app.staticTexts["homePlayerName"].waitForExistence(timeout: 8))
        XCTAssertEqual(app.staticTexts["calendarDate"].label, date)
        XCTAssertEqual(app.staticTexts["calendarAction"].label, action)
        XCTAssertEqual(app.staticTexts["homeFatigue"].label, fatigue)
        reveal(app.buttons["restToday"], in: app); XCTAssertFalse(app.buttons["restToday"].isEnabled)
    }

    @MainActor private func createOwnPracticePlayers(_ app: XCUIApplication) {
        app.launch(); createDashboardSample(app, name: "OwnBatter", motionStyle: true)
        reveal(app.buttons["createOtherRole"], in: app); app.buttons["createOtherRole"].tap()
        createDashboardSample(app, name: "OwnPitcher", motionStyle: true)
        app.terminate(); app.launchArguments = ["-training-practice"]; app.launch()
    }

    @MainActor func testFreePracticeTraitAndPositionFiveAttemptsWithoutRewards() throws {
        let app = XCUIApplication(); createOwnPracticePlayers(app)
        XCTAssertTrue(app.staticTexts["practiceIsolation"].waitForExistence(timeout: 8))
        app.buttons["practiceTrait-safe-hands"].tap()
        for index in 0..<5 {
            let submit = app.buttons["traitDrillSubmit"]; reveal(submit, in: app); submit.tap()
            if index < 4 { let next = app.buttons["traitDrillNext"]; XCTAssertTrue(next.waitForExistence(timeout: 5)); next.tap() }
        }
        XCTAssertTrue(app.buttons["practiceTraitRetry"].waitForExistence(timeout: 5))
        app.buttons["practiceTraitRetry"].tap(); XCTAssertTrue(app.buttons["traitDrillSubmit"].exists)
        app.buttons["acquisitionCloseDrill"].tap()
        let position = app.buttons["practicePosition-CF"]; reveal(position, in: app); position.tap()
        for index in 0..<5 {
            let catchButton = app.buttons["positionCatch"]; reveal(catchButton, in: app); catchButton.tap()
            let send = app.buttons["positionThrow"]; reveal(send, in: app); send.tap()
            if index < 4 { let next = app.buttons["positionNextAttempt"]; XCTAssertTrue(next.waitForExistence(timeout: 5)); reveal(next, in: app); next.tap() }
        }
        XCTAssertTrue(app.buttons["practicePositionRetry"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["positionXPGain"].exists); XCTAssertFalse(app.staticTexts["positionFatigue"].exists)
        app.buttons["practicePositionRetry"].tap(); XCTAssertTrue(app.buttons["positionCatch"].exists)
    }

    @MainActor func testNativePitchReleaseTrainingResumeAndRewardOnce() throws {
        let app = XCUIApplication(); app.launch()
        app.buttons["role-pitcher"].tap(); createDashboardSample(app, name: "ReleasePitch", motionStyle: true)
        let fatigue = try XCTUnwrap(Int(app.staticTexts["homeFatigue"].label.split(separator: " ")[1]))
        reveal(app.buttons["openTraining"], in: app); app.buttons["openTraining"].tap()
        app.buttons["startTraining"].tap()
        for index in 0..<5 {
            if index == 2 {
                app.terminate(); app.launch()
                XCTAssertTrue(app.staticTexts["homePlayerName"].waitForExistence(timeout: 5))
                reveal(app.buttons["openTraining"], in: app)
                XCTAssertTrue(app.buttons["openTraining"].label.contains("2/5")); app.buttons["openTraining"].tap()
            }
            let attempt = app.buttons["trainingAttempt"]
            waitForEnabled(attempt); attempt.tap(); attempt.tap()
            if index == 0 {
                let toast = app.descendants(matching: .any).matching(identifier: "trainingCatchToast").firstMatch
                XCTAssertTrue(toast.waitForExistence(timeout: 3)); XCTAssertFalse(attempt.isEnabled)
                let caught = XCTAttachment(screenshot: app.screenshot()); caught.name = "Native pitch training receipt and release coaching"; caught.lifetime = .keepAlways; add(caught)
            }
        }
        finishTrainingReviewIfNeeded(app); XCTAssertTrue(app.staticTexts["trainingCompleted"].waitForExistence(timeout: 5))
        let growth = app.staticTexts["trainingGrowth"].label
        app.buttons["trainingReturnHome"].tap()
        XCTAssertEqual(app.staticTexts["homeFatigue"].label, "피로 \(min(100, fatigue + 6)) / 100")
        app.terminate(); app.launch()
        XCTAssertTrue(app.staticTexts["homePlayerName"].waitForExistence(timeout: 5))
        reveal(app.buttons["openTraining"], in: app); app.buttons["openTraining"].tap()
        finishTrainingReviewIfNeeded(app); XCTAssertTrue(app.staticTexts["trainingCompleted"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["trainingGrowth"].label, growth)
        app.buttons["trainingReturnHome"].tap()
        XCTAssertEqual(app.staticTexts["homeFatigue"].label, "피로 \(min(100, fatigue + 6)) / 100")
    }

    @MainActor func testFreePracticeBothRolesReplayRetryAndRelease() throws {
        let app = XCUIApplication(); createOwnPracticePlayers(app)
        XCTAssertTrue(app.staticTexts["practiceIsolation"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["practicePlayerName"].label.contains("OwnBatter"))
        app.buttons["능력치·보유 구종 확인"].tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "practiceValue-homeContact").firstMatch.label.contains("62.0"))
        app.buttons["능력치·보유 구종 확인"].tap()
        app.buttons["practiceGeneralTraining"].tap()
        app.buttons["startTraining"].tap()
        app.buttons["trainingAttempt"].tap(); app.buttons["trainingAttempt"].tap()
        let swing = XCTAttachment(screenshot: app.screenshot()); swing.name = "Personal practice batter swing saved number"; swing.lifetime = .keepAlways; add(swing)
        app.buttons["practiceChangeTraining"].tap()
        app.buttons["trainingKind-power"].tap(); app.buttons["startTraining"].tap()
        let action = app.buttons["trainingAttempt"]
        for _ in 0..<5 { waitForEnabled(action); action.tap() }
        finishTrainingReviewIfNeeded(app); XCTAssertTrue(app.staticTexts["practiceCompleted"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["trainingGrowth"].exists)
        app.buttons["practiceRetry"].tap(); XCTAssertTrue(action.waitForExistence(timeout: 5))
        app.buttons["practiceChangeTraining"].tap(); app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.staticTexts["practiceIsolation"].waitForExistence(timeout: 5))
        app.segmentedControls["practiceRole"].buttons["투수"].tap()
        XCTAssertTrue(app.staticTexts["practicePlayerName"].label.contains("OwnPitcher"))
        app.buttons["practiceGeneralTraining"].tap()
        XCTAssertTrue(app.buttons["trainingPitch-four-seam"].label.contains("62.0"))
        app.buttons["startTraining"].tap()
        action.tap()
        XCTAssertTrue(app.staticTexts["팔 준비 중 · 노란 구간에 릴리스"].waitForExistence(timeout: 2))
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "Practice held ball before release"; shot.lifetime = .keepAlways; add(shot)
        action.tap()
        XCTAssertTrue(app.staticTexts["릴리스 확정 · 공 비행 중"].waitForExistence(timeout: 2))
        XCTAssertFalse(action.isEnabled)
        let catchToast = app.descendants(matching: .any).matching(identifier: "trainingCatchToast").firstMatch
        XCTAssertTrue(catchToast.waitForExistence(timeout: 3))
        XCTAssertFalse(action.isEnabled, "포구 후 결과 확인 시간에도 다음 시도는 잠겨야 합니다")
        let caught = XCTAttachment(screenshot: app.screenshot()); caught.name = "Pitch training catch and readable score"; caught.lifetime = .keepAlways; add(caught)
        for _ in 1..<5 { waitForEnabled(action); action.tap(); action.tap() }
        finishTrainingReviewIfNeeded(app); XCTAssertTrue(app.staticTexts["practiceCompleted"].waitForExistence(timeout: 6))
        XCTAssertFalse(app.staticTexts["trainingFatigue"].exists)
        app.buttons["practiceRetry"].tap(); XCTAssertTrue(action.waitForExistence(timeout: 5))
        app.terminate(); app.launch()
        XCTAssertTrue(app.staticTexts["practiceIsolation"].waitForExistence(timeout: 8))
    }

    @MainActor private func reveal(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<8 {
            if element.isHittable { return }
            if element.exists {
                let frame = element.frame
                if !frame.isEmpty && frame.maxY < app.windows.firstMatch.frame.midY {
                    app.swipeDown(); continue
                }
            }
            app.swipeUp()
        }
        // Lazy result grids can remove earlier rows from the accessibility tree while scrolled down.
        for _ in 0..<10 {
            if element.isHittable { return }
            app.swipeDown()
        }
        XCTAssertTrue(element.isHittable)
    }

    @MainActor private func assertArenaFits(_ app: XCUIApplication, button: String, ratio: CGFloat) {
        let field = app.otherElements["careerMatchField"]
        let board = app.otherElements["matchScoreboard"]
        let control = app.buttons[button]
        XCTAssertTrue(control.isHittable)
        let window = app.windows.firstMatch.frame
        for element in [field, board, control] {
            XCTAssertTrue(element.exists)
            XCTAssertGreaterThanOrEqual(element.frame.minX, window.minX)
            XCTAssertLessThanOrEqual(element.frame.maxX, window.maxX)
            XCTAssertGreaterThanOrEqual(element.frame.minY, window.minY)
            XCTAssertLessThanOrEqual(element.frame.maxY, window.maxY)
        }
        XCTAssertEqual(board.frame.minX, control.frame.minX, accuracy: 1)
        XCTAssertEqual(board.frame.width, control.frame.width, accuracy: 1)
        XCTAssertEqual(field.frame.width / field.frame.height, ratio, accuracy: 0.02)
    }
    @MainActor private func waitForEnabled(_ button: XCUIElement, timeout:TimeInterval = 5) {
        let next = XCUIApplication().buttons["trainingNext"]
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if next.exists { next.tap() }
            if button.exists, let state = try? button.snapshot(), state.isEnabled { return }
            Thread.sleep(forTimeInterval: 0.1)
        } while Date() < deadline
        XCTFail("조작 또는 회차 코칭 확인 후 버튼이 열리지 않았습니다")
    }
    @MainActor private func finishTrainingReviewIfNeeded(_ app: XCUIApplication) {
        if app.staticTexts["trainingCompleted"].exists || app.staticTexts["practiceCompleted"].exists { return }
        let next = app.buttons["trainingNext"]
        XCTAssertTrue(next.waitForExistence(timeout: 8)); next.tap()
    }

    @MainActor private func checkLargeTraining(_ app: XCUIApplication, name: String, pitcher: Bool = false, actionID: String = "trainingAttempt") {
        app.terminate(); app.launchArguments = ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]; app.launch()
        XCTAssertTrue(app.staticTexts["homePlayerName"].waitForExistence(timeout: 5))
        let role = app.buttons[pitcher ? "homeRole-pitcher" : "homeRole-batter"]
        if role.exists { reveal(role, in: app); role.tap() }
        XCTAssertTrue(app.staticTexts["homeAge"].label.contains(pitcher ? "투수" : "타자"))
        reveal(app.buttons["openTraining"], in: app); app.buttons["openTraining"].tap()
        let action = app.buttons[actionID]
        XCTAssertTrue(action.waitForExistence(timeout: 3))
        let jump = app.buttons["trainingJumpControls"]
        XCTAssertTrue(jump.waitForExistence(timeout: 3)); reveal(jump, in: app); jump.tap()
        XCTAssertTrue(action.isHittable)
        let window = app.windows.firstMatch.frame
        XCTAssertGreaterThanOrEqual(action.frame.minX, window.minX); XCTAssertLessThanOrEqual(action.frame.maxX, window.maxX)
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "Training large text " + name; shot.lifetime = .keepAlways; add(shot)
        app.terminate(); app.launchArguments = []; app.launch()
        XCTAssertTrue(app.staticTexts["homePlayerName"].waitForExistence(timeout: 5))
        let restoredRole = app.buttons[pitcher ? "homeRole-pitcher" : "homeRole-batter"]
        if restoredRole.exists { reveal(restoredRole, in: app); restoredRole.tap() }
        XCTAssertTrue(app.staticTexts["homeAge"].label.contains(pitcher ? "투수" : "타자"))
        reveal(app.buttons["openTraining"], in: app); app.buttons["openTraining"].tap()
        XCTAssertTrue(app.staticTexts["0 / 5"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["startTraining"].exists)
    }

    @MainActor private func train(_ app: XCUIApplication, pitcher: Bool) {
        reveal(app.buttons["openTraining"], in: app); app.buttons["openTraining"].tap()
        XCTAssertTrue(app.buttons["startTraining"].waitForExistence(timeout: 5))
        if pitcher {
            let slider = app.buttons["trainingPitch-slider"]
            XCTAssertTrue(slider.waitForExistence(timeout: 3)); slider.tap()
        }
        app.buttons["startTraining"].tap()
        checkLargeTraining(app, name: pitcher ? "pitch" : "contact", pitcher: pitcher)
        let field = app.otherElements["trainingField"].firstMatch
        let button = app.buttons["trainingAttempt"]
        XCTAssertTrue(button.waitForExistence(timeout: 3))
        XCTAssertTrue(button.isHittable)
        let window = app.windows.firstMatch.frame
        XCTAssertTrue(field.exists)
        XCTAssertLessThanOrEqual(field.frame.maxX, window.maxX)
        XCTAssertLessThanOrEqual(button.frame.maxY, window.maxY)
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = pitcher ? "Pitch training" : "Contact training"; shot.lifetime = .keepAlways; add(shot)
        var previousBreakdown = ""
        for index in 0..<5 {
            if index == 2 && !pitcher {
                app.terminate(); app.launch()
                XCTAssertTrue(app.staticTexts["homePlayerName"].waitForExistence(timeout: 5))
                reveal(app.buttons["restToday"], in: app); XCTAssertFalse(app.buttons["restToday"].isEnabled)
                XCTAssertFalse(app.buttons["advanceDay"].isEnabled)
                reveal(app.staticTexts["traitLocked"], in: app)
                XCTAssertTrue(app.staticTexts["traitLocked"].exists)
                expandHomeDetails("traitDetails", in: app)
                XCTAssertFalse(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "traitToggle-")).firstMatch.isEnabled)
                app.navigationBars.buttons.element(boundBy: 0).tap()
                reveal(app.staticTexts["homePlayerName"], in: app)
                reveal(app.buttons["openTraining"], in: app)
                XCTAssertTrue(app.buttons["openTraining"].label.contains("2/5")); app.buttons["openTraining"].tap()
                XCTAssertEqual(app.staticTexts["contactScoreBreakdown"].label, previousBreakdown)
            }
            let startAttempt = app.buttons.containing(NSPredicate(format: "identifier == %@ AND label == %@", "trainingAttempt", "\(index + 1)번째 시도 시작")).firstMatch
            XCTAssertTrue(startAttempt.waitForExistence(timeout: 3)); waitForEnabled(startAttempt); startAttempt.tap()
            let hit = app.buttons.containing(NSPredicate(format: "identifier == %@ AND label == %@", "trainingAttempt", pitcher ? "던지기!" : "타격!")).firstMatch
            XCTAssertTrue(hit.waitForExistence(timeout: 2)); hit.tap()
            if !pitcher {
                XCTAssertTrue(app.staticTexts["contactScoreBreakdown"].waitForExistence(timeout:3))
                previousBreakdown = app.staticTexts["contactScoreBreakdown"].label
                XCTAssertTrue(previousBreakdown.contains("조준")); XCTAssertTrue(previousBreakdown.contains("타이밍"))
                XCTAssertTrue(app.staticTexts["contactTotalScore"].exists)
                if index < 4 { waitForEnabled(app.buttons["trainingAttempt"]); XCTAssertTrue(app.buttons["trainingAttempt"].isHittable) }
                if index == 0 {
                    let feedback = XCTAttachment(screenshot: app.screenshot()); feedback.name = "Contact score breakdown"; feedback.lifetime = .keepAlways; add(feedback)
                }
            }
        }
        finishTrainingReviewIfNeeded(app); XCTAssertTrue(app.staticTexts["trainingCompleted"].waitForExistence(timeout: 5))
        let result = app.staticTexts["trainingGrowth"].label
        let resultShot = XCTAttachment(screenshot: app.screenshot()); resultShot.name = pitcher ? "Pitch growth saved" : "Contact growth saved"; resultShot.lifetime = .keepAlways; add(resultShot)
        app.navigationBars.buttons.element(boundBy: 0).tap()
        reveal(app.staticTexts["homeTrainingGrowth"], in: app)
        XCTAssertTrue(app.staticTexts["homeTrainingGrowth"].exists)
        reveal(app.staticTexts["homePlayerName"], in: app)
        reveal(app.buttons["openTraining"], in: app); app.buttons["openTraining"].tap()
        finishTrainingReviewIfNeeded(app); XCTAssertTrue(app.staticTexts["trainingCompleted"].waitForExistence(timeout: 3))
        XCTAssertEqual(app.staticTexts["trainingGrowth"].label, result)
        app.navigationBars.buttons.element(boundBy: 0).tap()
        reveal(app.staticTexts["homePlayerName"], in: app)
    }

    @MainActor private func trainAbility(_ app: XCUIApplication, power: Bool) {
        reveal(app.staticTexts["homePlayerName"], in: app)
        reveal(app.buttons["openTraining"], in: app); app.buttons["openTraining"].tap()
        let choice = app.buttons[power ? "trainingKind-power" : "trainingKind-discipline"]
        XCTAssertTrue(choice.waitForExistence(timeout: 3)); choice.tap()
        app.buttons["startTraining"].tap()
        if power { checkLargeTraining(app, name: "power") }
        let field = app.otherElements["trainingField"].firstMatch
        let action = app.buttons["trainingAttempt"]
        XCTAssertTrue(action.waitForExistence(timeout: 3)); XCTAssertTrue(action.isHittable)
        XCTAssertGreaterThanOrEqual(field.frame.minX, app.windows.firstMatch.frame.minX)
        XCTAssertLessThanOrEqual(field.frame.maxX, app.windows.firstMatch.frame.maxX)
        XCTAssertLessThanOrEqual(action.frame.maxY, app.windows.firstMatch.frame.maxY)
        if power {
            app.buttons["powerForceUp"].tap(); app.buttons["powerAngleUp"].tap()
        } else {
            action.tap()
            XCTAssertTrue(app.buttons["trainingCallStrike"].waitForExistence(timeout: 3))
        }
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = power ? "Power training" : "Discipline training"; shot.lifetime = .keepAlways; add(shot)
        for index in 0..<5 {
            if power && index == 2 {
                app.terminate(); app.launch()
                XCTAssertTrue(app.staticTexts["homePlayerName"].waitForExistence(timeout: 5))
                reveal(app.buttons["openTraining"], in: app)
                XCTAssertTrue(app.buttons["openTraining"].label.contains("2/5")); app.buttons["openTraining"].tap()
                XCTAssertFalse(app.buttons["trainingKind-power"].exists)
            }
            if power {
                waitForEnabled(app.buttons["trainingAttempt"]); app.buttons["trainingAttempt"].tap()
                if index == 0 {
                    XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "trainingGrade").firstMatch.waitForExistence(timeout: 3))
                    let replay = XCTAttachment(screenshot: app.screenshot()); replay.name = "Power confirmed playback"; replay.lifetime = .keepAlways; add(replay)
                }
            }
            else {
                if index > 0 { waitForEnabled(app.buttons["trainingAttempt"]); app.buttons["trainingAttempt"].tap() }
                app.buttons["trainingCallStrike"].tap()
            }
        }
        finishTrainingReviewIfNeeded(app); XCTAssertTrue(app.staticTexts["trainingCompleted"].waitForExistence(timeout: 5))
        let saved = app.staticTexts["trainingGrowth"].label
        let result = XCTAttachment(screenshot: app.screenshot()); result.name = power ? "Power growth saved" : "Discipline growth saved"; result.lifetime = .keepAlways; add(result)
        app.navigationBars.buttons.element(boundBy: 0).tap()
        reveal(app.staticTexts["homeTrainingGrowth"], in: app)
        XCTAssertTrue(app.staticTexts["homeTrainingGrowth"].label.contains(power ? "파워" : "선구안"))
        reveal(app.staticTexts["homePlayerName"], in: app)
        reveal(app.buttons["openTraining"], in: app); app.buttons["openTraining"].tap()
        finishTrainingReviewIfNeeded(app); XCTAssertTrue(app.staticTexts["trainingCompleted"].waitForExistence(timeout: 3))
        XCTAssertEqual(app.staticTexts["trainingGrowth"].label, saved)
        app.navigationBars.buttons.element(boundBy: 0).tap()
        reveal(app.buttons["restToday"], in: app); XCTAssertFalse(app.buttons["restToday"].isEnabled)
        XCTAssertTrue(app.buttons["advanceDay"].isEnabled)
        app.buttons["advanceDay"].tap()
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "오늘 행동 미사용"), object: app.staticTexts["calendarAction"])], timeout: 5), .completed)
    }

    @MainActor private func trainField(_ app: XCUIApplication, kind: String, pitcher: Bool = false) {
        reveal(app.staticTexts["homePlayerName"], in: app)
        reveal(app.buttons["openTraining"], in: app); app.buttons["openTraining"].tap()
        let category = app.buttons["trainingCategory-1"]
        XCTAssertTrue(category.waitForExistence(timeout: 3)); category.tap()
        app.buttons["trainingKind-" + ["스피드":"speed", "수비":"defense", "송구":"arm"][kind]!].tap()
        app.buttons["startTraining"].tap()
        if kind == "송구" { checkLargeTraining(app, name: "arm", pitcher: pitcher) }
        let action = app.buttons["trainingAttempt"]
        XCTAssertTrue(action.waitForExistence(timeout: 3)); XCTAssertTrue(action.isHittable)
        let field = app.otherElements["trainingField"].firstMatch
        XCTAssertLessThanOrEqual(field.frame.maxX, app.windows.firstMatch.frame.maxX)
        XCTAssertGreaterThanOrEqual(field.frame.minX, app.windows.firstMatch.frame.minX)
        XCTAssertLessThanOrEqual(action.frame.maxY, app.windows.firstMatch.frame.maxY)
        if kind == "스피드" {
            action.tap(); app.buttons["sprintLeft"].tap()
            app.terminate(); app.launch()
            XCTAssertTrue(app.staticTexts["homePlayerName"].waitForExistence(timeout: 5))
            reveal(app.buttons["openTraining"], in: app)
            XCTAssertTrue(app.buttons["openTraining"].label.contains("0/5")); app.buttons["openTraining"].tap()
        } else if kind == "수비" {
            let board=app.otherElements["trainingField"].firstMatch
            board.coordinate(withNormalizedOffset:CGVector(dx:0.3,dy:0.3)).tap()
        } else {
            app.buttons["throwAngleUp"].tap(); app.buttons["throwForceUp"].tap()
        }
        let shot=XCTAttachment(screenshot:app.screenshot());shot.name=(pitcher ? "Pitcher " : "")+kind+" training";shot.lifetime = .keepAlways;add(shot)
        for round in 0..<5 {
            if kind == "스피드" {
                waitForEnabled(app.buttons["trainingAttempt"]); app.buttons["trainingAttempt"].tap()
                if round==0 { app.buttons["sprintLeft"].tap(); app.buttons["sprintRight"].tap() }
                if round < 4 {
                    waitForEnabled(app.buttons["trainingAttempt"], timeout: 8)
                } else { finishTrainingReviewIfNeeded(app); XCTAssertTrue(app.staticTexts["trainingCompleted"].waitForExistence(timeout:7)) }
            } else {
                if kind == "송구" { waitForEnabled(app.buttons["trainingAttempt"]); app.buttons["throwBase-" + ["1","2","4","3","2"][round]].tap() }
                waitForEnabled(app.buttons["trainingAttempt"]); app.buttons["trainingAttempt"].tap()
            }
        }
        finishTrainingReviewIfNeeded(app); XCTAssertTrue(app.staticTexts["trainingCompleted"].waitForExistence(timeout:5))
        let result=app.staticTexts["trainingGrowth"].label
        let saved=XCTAttachment(screenshot:app.screenshot());saved.name=(pitcher ? "Pitcher " : "")+kind+" growth";saved.lifetime = .keepAlways;add(saved)
        app.navigationBars.buttons.element(boundBy:0).tap()
        reveal(app.staticTexts["homeTrainingGrowth"],in:app)
        XCTAssertTrue(app.staticTexts["homeTrainingGrowth"].label.contains(kind))
        reveal(app.staticTexts["homePlayerName"], in: app)
        reveal(app.buttons["openTraining"],in:app);app.buttons["openTraining"].tap()
        finishTrainingReviewIfNeeded(app); XCTAssertTrue(app.staticTexts["trainingCompleted"].waitForExistence(timeout:3));XCTAssertEqual(app.staticTexts["trainingGrowth"].label,result)
        app.navigationBars.buttons.element(boundBy:0).tap()
        reveal(app.buttons["restToday"],in:app);XCTAssertFalse(app.buttons["restToday"].isEnabled)
        XCTAssertTrue(app.buttons["advanceDay"].isEnabled);app.buttons["advanceDay"].tap()
        XCTAssertEqual(XCTWaiter.wait(for:[XCTNSPredicateExpectation(predicate:NSPredicate(format:"label == %@","오늘 행동 미사용"),object:app.staticTexts["calendarAction"])],timeout:5),.completed)
    }

    @MainActor private func trainRaw(_ app: XCUIApplication, kind: String, pitcher: Bool, nextDay: Bool = true) {
        reveal(app.staticTexts["homePlayerName"], in: app)
        reveal(app.buttons["openTraining"], in: app); app.buttons["openTraining"].tap()
        app.buttons["trainingCategory-2"].tap()
        app.buttons["trainingKind-" + ["구속":"velocity", "제구":"control", "구위":"stuff", "지구력":"stamina", "멘탈":"mental"][kind]!].tap()
        app.buttons["startTraining"].tap()
        if kind == "멘탈" && !pitcher { checkLargeTraining(app, name: "mental", actionID: "mentalChoice-2") }
        let action = app.buttons[kind == "멘탈" ? "mentalChoice-0" : "trainingAttempt"]
        XCTAssertTrue(action.waitForExistence(timeout: 3)); XCTAssertTrue(action.isHittable)
        let field = app.otherElements["trainingField"].firstMatch, window = app.windows.firstMatch.frame
        XCTAssertGreaterThanOrEqual(field.frame.minX, window.minX); XCTAssertLessThanOrEqual(field.frame.maxX, window.maxX)
        XCTAssertLessThanOrEqual(action.frame.maxY, window.maxY)
        if kind == "멘탈" { XCTAssertLessThanOrEqual(app.buttons["mentalChoice-2"].frame.maxY, window.maxY) }
        if kind == "구속" || kind == "구위" { app.buttons["rawForceUp"].tap(); app.buttons["rawAngleUp"].tap() }
        if kind == "제구" { field.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.4)).tap() }
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = (pitcher ? "Pitcher " : "Batter ") + kind + " raw training"; shot.lifetime = .keepAlways; add(shot)
        for round in 0..<5 {
            if !pitcher && round == 2 {
                waitForEnabled(app.buttons["mentalChoice-0"])
                let scenario = app.staticTexts["mentalScenario"].label
                app.terminate(); app.launch()
                XCTAssertTrue(app.staticTexts["homePlayerName"].waitForExistence(timeout: 5))
                reveal(app.buttons["openTraining"], in: app)
                XCTAssertTrue(app.buttons["openTraining"].label.contains("2/5")); app.buttons["openTraining"].tap()
                XCTAssertEqual(app.staticTexts["mentalScenario"].label, scenario)
            }
            if kind == "멘탈" { waitForEnabled(app.buttons["mentalChoice-0"]); app.buttons["mentalChoice-0"].tap() }
            else {
                waitForEnabled(app.buttons["trainingAttempt"]); app.buttons["trainingAttempt"].tap()
                if kind == "지구력" {
                    app.buttons["sprintLeft"].tap(); app.buttons["sprintRight"].tap()
                    if round < 4 {
                        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: app.buttons["trainingAttempt"])], timeout: 7), .completed)
                    } else { finishTrainingReviewIfNeeded(app); XCTAssertTrue(app.staticTexts["trainingCompleted"].waitForExistence(timeout: 7)) }
                }
            }
        }
        finishTrainingReviewIfNeeded(app); XCTAssertTrue(app.staticTexts["trainingCompleted"].waitForExistence(timeout: 5))
        let saved = app.staticTexts["trainingGrowth"].label
        let result = XCTAttachment(screenshot: app.screenshot()); result.name = kind + " raw growth saved"; result.lifetime = .keepAlways; add(result)
        app.navigationBars.buttons.element(boundBy: 0).tap()
        reveal(app.staticTexts["homeTrainingGrowth"], in: app)
        XCTAssertTrue(app.staticTexts["homeTrainingGrowth"].label.contains(kind))
        expandHomeDetails("homeAbilityDetails", in: app)
        let identifier = ["구속":"homeVelocity", "제구":"homeControl", "구위":"homeStuff", "지구력":"homeStamina", "멘탈":"homeMental"][kind]!
        let row = app.descendants(matching: .any).matching(identifier: identifier).firstMatch
        reveal(row, in: app)
        XCTAssertTrue(row.label.contains(saved.components(separatedBy: "→").last!.trimmingCharacters(in: .whitespaces)))
        reveal(app.staticTexts["homePlayerName"], in: app)
        reveal(app.buttons["openTraining"], in: app); app.buttons["openTraining"].tap()
        finishTrainingReviewIfNeeded(app); XCTAssertTrue(app.staticTexts["trainingCompleted"].waitForExistence(timeout: 3)); XCTAssertEqual(app.staticTexts["trainingGrowth"].label, saved)
        app.navigationBars.buttons.element(boundBy: 0).tap()
        reveal(app.buttons["restToday"], in: app); XCTAssertFalse(app.buttons["restToday"].isEnabled)
        if nextDay {
            XCTAssertTrue(app.buttons["advanceDay"].isEnabled); app.buttons["advanceDay"].tap()
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "오늘 행동 미사용"), object: app.staticTexts["calendarAction"])], timeout: 5), .completed)
        }
    }

    @MainActor private func expandHomeDetails(_ identifier: String, in app: XCUIApplication) {
        let button = app.buttons[identifier]
        reveal(button, in: app)
        if identifier == "traitDetails" || button.value as? String == "접힘" { button.tap() }
    }

    @MainActor private func checkTraitManagement(_ app: XCUIApplication, pitcher: Bool) {
        expandHomeDetails("traitDetails", in: app)
        let count = app.staticTexts["traitActiveCount"]
        reveal(count, in: app); XCTAssertEqual(count.label, "활성 1 / 3")
        let buttons = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "traitToggle-"))
        XCTAssertEqual(buttons.count, 1)
        let id = buttons.firstMatch.identifier
        let button = app.buttons[id]
        reveal(button, in: app); XCTAssertTrue(button.isEnabled); button.tap()
        XCTAssertEqual(count.label, "활성 0 / 3")
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = pitcher ? "Pitcher trait management" : "Batter trait management"; shot.lifetime = .keepAlways; add(shot)
        app.terminate(); app.launch()
        XCTAssertTrue(app.staticTexts["homePlayerName"].waitForExistence(timeout: 5))
        if pitcher {
            reveal(app.buttons["homeRole-pitcher"], in: app)
            app.buttons["homeRole-pitcher"].tap()
        }
        reveal(app.staticTexts["homePlayerName"], in: app)
        expandHomeDetails("traitDetails", in: app)
        reveal(count, in: app); XCTAssertEqual(count.label, "활성 0 / 3")
        reveal(app.buttons[id], in: app); app.buttons[id].tap()
        XCTAssertEqual(count.label, "활성 1 / 3")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        reveal(app.staticTexts["homePlayerName"], in: app)
        reveal(app.staticTexts["calendarAction"], in: app)
        XCTAssertEqual(app.staticTexts["calendarAction"].label, "오늘 행동 미사용")
        reveal(app.staticTexts["homePlayerName"], in: app)
    }

    @MainActor private func chooseArchetype(_ app: XCUIApplication, pitcher: Bool) {
        app.buttons["creationSection-abilities"].tap()
        let options = pitcher ? ["control", "stuff", "endurance"] : ["contact", "onBase", "slugger"]
        let labels = pitcher ? ["제구형", "구위형", "지구력형"] : ["컨택형", "출루형", "장타형"]
        for (code,label) in zip(options,labels) {
            reveal(app.buttons["archetype-" + code],in:app); app.buttons["archetype-" + code].tap()
            XCTAssertTrue(app.staticTexts["archetypePreviewTitle"].label.contains(label))
        }
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = pitcher ? "Pitcher archetype preview" : "Batter archetype preview"; shot.lifetime = .keepAlways; add(shot)
    }
    @MainActor private func checkAbilities(_ app: XCUIApplication, pitcher: Bool) {
        reveal(app.staticTexts["homePlayerName"], in: app)
        XCTAssertTrue(app.staticTexts["homeArchetype"].waitForExistence(timeout:5))
        XCTAssertEqual(app.staticTexts["homeArchetype"].label,pitcher ? "지구력형" : "장타형")
        expandHomeDetails("homeAbilityDetails", in: app)
        let values = pitcher ? [("homeVelocity","52"),("homeControl","54"),("homeStuff","53"),("homeStamina","65"),("homeBreaking","49.8"),("homeMental","55")] : [("homeMental","55")]
        for (identifier,value) in values {
            let row = app.descendants(matching:.any).matching(identifier:identifier).firstMatch
            reveal(row,in:app); XCTAssertTrue(row.exists); XCTAssertTrue(row.label.contains(value),row.label)
        }
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = pitcher ? "Pitcher ability home" : "Batter ability home"; shot.lifetime = .keepAlways; add(shot)
        reveal(app.staticTexts["homePlayerName"], in: app)
    }

    @MainActor func testCreateBothRolesRelaunchAndEnterSpriteKit() throws {
        let app = XCUIApplication()
        app.launch()
        // This test runs on a dedicated simulator with an empty installation.
        let name = app.textFields["playerName"]
        XCTAssertTrue(name.waitForExistence(timeout: 10))
        name.tap(); name.typeText("NativeBatter")
        if app.buttons["입력 완료"].exists { app.buttons["입력 완료"].tap() }
        reveal(app.buttons["schoolPicker"], in: app); app.buttons["schoolPicker"].tap()
        app.buttons["hs-ref-001"].tap()
        let creationShot = XCTAttachment(screenshot: app.screenshot()); creationShot.name = "Player creation"; creationShot.lifetime = .keepAlways; add(creationShot)
        chooseArchetype(app,pitcher:false)
        app.buttons["creationSection-review"].tap()
        let start = app.buttons["createPlayer"]
        reveal(start,in:app)
        XCTAssertTrue(start.waitForExistence(timeout: 3)); start.tap()
        XCTAssertTrue(app.staticTexts["homePlayerName"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["homeSchool"].label.contains("경기고"))
        XCTAssertEqual(app.staticTexts["calendarDate"].label, "2026-04-01")
        XCTAssertTrue(app.staticTexts["homeAge"].label.contains("16세 / 고1"))
        checkAbilities(app,pitcher:false)
        checkTraitManagement(app,pitcher:false)
        reveal(app.buttons["restToday"], in: app)
        train(app, pitcher: false)
        reveal(app.buttons["restToday"], in: app)
        XCTAssertFalse(app.buttons["restToday"].isEnabled)
        XCTAssertFalse(app.buttons["advanceDay"].isEnabled)
        XCTAssertFalse(app.buttons["advanceOffDays"].isEnabled)
        app.buttons["showSeasonSchedule"].tap()
        let lastGame = app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH %@", "30차전 · 2026-09-22")).firstMatch
        reveal(lastGame, in: app)
        XCTAssertTrue(lastGame.exists)
        let scheduleShot = XCTAttachment(screenshot: app.screenshot()); scheduleShot.name = "Thirty-game schedule"; scheduleShot.lifetime = .keepAlways; add(scheduleShot)
        app.buttons["닫기"].tap()
        app.terminate(); app.launch()
        XCTAssertTrue(app.staticTexts["homePlayerName"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["homePlayerName"].label.contains("NativeBatter"))
        XCTAssertEqual(app.staticTexts["homeFatigue"].label, "피로 30 / 100")
        XCTAssertEqual(app.staticTexts["calendarAction"].label, "오늘 행동 완료 · 훈련")
        XCTAssertTrue(app.staticTexts["fixtureGate"].exists)
        let calendarShot = XCTAttachment(screenshot: app.screenshot()); calendarShot.name = "Calendar and persisted rest"; calendarShot.lifetime = .keepAlways; add(calendarShot)
        reveal(app.buttons["openMatch"], in: app)
        app.buttons["openMatch"].tap()
        XCTAssertTrue(app.buttons["demoPitch"].waitForExistence(timeout: 5))
        app.buttons["demoPitch"].tap()
        XCTAssertTrue(app.staticTexts["matchCue"].label.contains("포수 수신"))
        let matchShot = XCTAttachment(screenshot: app.screenshot()); matchShot.name = "SpriteKit practice"; matchShot.lifetime = .keepAlways; add(matchShot)
        app.navigationBars.buttons.element(boundBy: 0).tap()
        reveal(app.staticTexts["homePlayerName"], in: app)
        reveal(app.buttons["openCareerGame"], in: app)
        openCareerGame(in:app)
        XCTAssertTrue(app.buttons["gameInput-watch"].waitForExistence(timeout: 5))
        assertArenaFits(app, button: "requestGamePitch", ratio: 1)
        let gameShot = XCTAttachment(screenshot: app.screenshot()); gameShot.name = "Native batter game"; gameShot.lifetime = .keepAlways; add(gameShot)
        let aim = app.otherElements["battingAimZone"]
        XCTAssertTrue(aim.exists)
        aim.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.25)).tap()
        XCTAssertNotNil(aim.value as? String)
        XCTAssertNotEqual(aim.value as? String, "가로 50, 세로 50")
        app.buttons["gameInput-swing"].tap()
        app.buttons["requestGamePitch"].tap()
        let take = NSPredicate(format: "label CONTAINS %@", "지켜보기")
        expectation(for: take, evaluatedWith: app.staticTexts["careerGameMessage"])
        waitForExpectations(timeout: 5)
        waitForEnabled(app.buttons["requestGamePitch"])
        app.buttons["requestGamePitch"].tap()
        XCTAssertTrue(app.buttons["gameHit"].waitForExistence(timeout: 2))
        app.buttons["gameHit"].tap()
        XCTAssertTrue(app.buttons["requestGamePitch"].waitForExistence(timeout: 3))
        app.terminate(); app.launch()
        XCTAssertTrue(app.staticTexts["homePlayerName"].waitForExistence(timeout: 5))
        reveal(app.buttons["openCareerGame"], in: app)
        XCTAssertEqual(app.buttons["openCareerGame"].label, "오늘 경기 이어하기")
        openCareerGame(in:app)
        reveal(app.buttons["gameAutomatic"], in: app)
        app.buttons["gameAutomatic"].tap()
        app.buttons["진행하고 결과 저장"].tap()
        XCTAssertTrue(app.staticTexts["careerGameFinished"].waitForExistence(timeout: 5))
        reveal(app.buttons["gameReturnHome"], in: app)
        app.buttons["gameReturnHome"].tap()
        reveal(app.staticTexts["homePlayerName"], in: app)
        reveal(app.buttons["advanceDay"], in: app)
        XCTAssertTrue(app.buttons["advanceDay"].isEnabled)
        app.buttons["advanceDay"].tap()
        let newDate = app.staticTexts["calendarDate"]
        let predicate = NSPredicate(format: "label == %@", "2026-04-02")
        expectation(for: predicate, evaluatedWith: newDate)
        waitForExpectations(timeout: 5)
        XCTAssertEqual(app.staticTexts["calendarAction"].label, "오늘 행동 미사용")
        trainAbility(app, power: true)
        trainAbility(app, power: false)
        trainField(app,kind:"스피드")
        trainField(app,kind:"수비")
        trainField(app,kind:"송구")
        trainRaw(app, kind:"멘탈", pitcher:false, nextDay:false)
        reveal(app.buttons["createOtherRole"], in: app)
        app.buttons["createOtherRole"].tap()
        let pitcherName = app.textFields["playerName"]
        XCTAssertTrue(pitcherName.waitForExistence(timeout: 5)); pitcherName.tap(); pitcherName.typeText("LeftPitcher")
        if app.buttons["입력 완료"].exists { app.buttons["입력 완료"].tap() }
        app.buttons["hand-left"].tap()
        reveal(app.buttons["randomSchool"], in: app); app.buttons["randomSchool"].tap()
        chooseArchetype(app,pitcher:true)
        app.buttons["creationSection-review"].tap()
        reveal(app.buttons["createPlayer"],in:app); app.buttons["createPlayer"].tap()
        XCTAssertTrue(app.staticTexts["homePlayerName"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["homePlayerName"].label.contains("LeftPitcher"))
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "좌투")).firstMatch.exists)
        checkAbilities(app,pitcher:true)
        checkTraitManagement(app,pitcher:true)
        let homeShot = XCTAttachment(screenshot: app.screenshot()); homeShot.name = "Pitcher saved home"; homeShot.lifetime = .keepAlways; add(homeShot)
        app.terminate(); app.launch()
        XCTAssertTrue(app.staticTexts["homePlayerName"].waitForExistence(timeout: 5))
        reveal(app.buttons["homeRole-pitcher"], in: app)
        XCTAssertTrue(app.buttons["homeRole-pitcher"].exists)
        app.buttons["homeRole-pitcher"].tap()
        XCTAssertTrue(app.staticTexts["homePlayerName"].label.contains("LeftPitcher"))
        checkAbilities(app,pitcher:true)
        reveal(app.staticTexts["homePlayerName"], in: app)
        train(app, pitcher: true)
        reveal(app.buttons["openCareerGame"], in: app); openCareerGame(in:app)
        XCTAssertTrue(app.buttons["gamePitch"].waitForExistence(timeout: 5))
        assertArenaFits(app, button: "gamePitch", ratio: 1219.0 / 1290)
        XCTAssertTrue(app.descendants(matching:.any).matching(identifier:"pitchCoursePad").firstMatch.exists)
        let pitchShot = XCTAttachment(screenshot: app.screenshot()); pitchShot.name = "Native pitcher game"; pitchShot.lifetime = .keepAlways; add(pitchShot)
        app.buttons["gamePitch"].tap()
        XCTAssertTrue(app.buttons["gameRelease"].waitForExistence(timeout: 2))
        XCTAssertFalse(app.buttons["gameAutomatic"].isEnabled)
        app.buttons["gameRelease"].tap()
        XCTAssertTrue(app.buttons["gamePitch"].waitForExistence(timeout: 3))
        waitForEnabled(app.buttons["gameAutomatic"], timeout: 15)
        reveal(app.buttons["gameAutomatic"], in: app); app.buttons["gameAutomatic"].tap()
        app.buttons["진행하고 결과 저장"].tap()
        XCTAssertTrue(app.staticTexts["careerGameFinished"].waitForExistence(timeout: 5))
        reveal(app.buttons["gameReturnHome"], in: app); app.buttons["gameReturnHome"].tap()
        reveal(app.staticTexts["homePlayerName"], in: app)
        reveal(app.buttons["advanceDay"], in: app); XCTAssertTrue(app.buttons["advanceDay"].isEnabled)
        app.buttons["advanceDay"].tap()
        XCTAssertEqual(XCTWaiter.wait(for:[XCTNSPredicateExpectation(predicate:NSPredicate(format:"label == %@","오늘 행동 미사용"),object:app.staticTexts["calendarAction"])],timeout:5),.completed)
        trainField(app,kind:"송구",pitcher:true)
        for kind in ["구속", "제구", "구위", "지구력", "멘탈"] {
            trainRaw(app,kind:kind,pitcher:true,nextDay:kind != "멘탈")
        }
    }
}

extension CareerFlowTests {
    @MainActor private func checkResultBoard(_ app: XCUIApplication, pitcher: Bool) {
        XCTAssertTrue(app.staticTexts["gameResultSaved"].exists)
        XCTAssertFalse(app.otherElements["careerMatchField"].exists)
        XCTAssertFalse(app.otherElements["matchScoreboard"].exists)
        let metricIDs = pitcher ? ["innings", "pitches", "hitsAllowed", "runsAllowed", "pitchingWalks", "pitchingStrikeouts"]
            : ["plateAppearances", "atBats", "hits", "homeRuns", "rbi", "walks", "strikeouts"]
        var values: [String] = []
        for id in metricIDs {
            let metric = app.descendants(matching: .any).matching(identifier: "gameResult-" + id).firstMatch
            reveal(metric, in: app); XCTAssertTrue(metric.exists); values.append(metric.label)
        }
        reveal(app.staticTexts["gameResultFatigue"], in: app)
        let fatigue = app.staticTexts["gameResultFatigue"].label
        reveal(app.staticTexts["gameResultTraitStatus"], in: app); let traitStatus = app.staticTexts["gameResultTraitStatus"].label
        let detail = XCTAttachment(screenshot: app.screenshot()); detail.name = pitcher ? "Result pitcher details" : "Result batter details"; detail.lifetime = .keepAlways; add(detail)
        reveal(app.staticTexts["careerGameFinished"], in: app)
        let normal = XCTAttachment(screenshot: app.screenshot()); normal.name = pitcher ? "Result pitcher board" : "Result batter board"; normal.lifetime = .keepAlways; add(normal)
        app.terminate(); app.launchArguments = ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]; app.launch()
        XCTAssertTrue(app.staticTexts["homePlayerName"].waitForExistence(timeout: 5))
        let role = app.buttons[pitcher ? "homeRole-pitcher" : "homeRole-batter"]
        if role.exists { reveal(role, in: app); role.tap() }
        reveal(app.buttons["openCareerGame"], in: app); openCareerGame(in:app)
        XCTAssertTrue(app.staticTexts["careerGameFinished"].waitForExistence(timeout: 5))
        for (index, id) in metricIDs.enumerated() {
            let metric = app.descendants(matching: .any).matching(identifier: "gameResult-" + id).firstMatch
            reveal(metric, in: app); XCTAssertEqual(metric.label, values[index])
            XCTAssertGreaterThanOrEqual(metric.frame.minX, app.windows.firstMatch.frame.minX)
            XCTAssertLessThanOrEqual(metric.frame.maxX, app.windows.firstMatch.frame.maxX)
        }
        reveal(app.staticTexts["gameResultFatigue"], in: app); XCTAssertEqual(app.staticTexts["gameResultFatigue"].label, fatigue)
        reveal(app.staticTexts["gameResultTraitStatus"], in: app); XCTAssertEqual(app.staticTexts["gameResultTraitStatus"].label, traitStatus)
        reveal(app.buttons["gameReturnHome"], in: app); XCTAssertTrue(app.buttons["gameReturnHome"].isHittable)
        let large = XCTAttachment(screenshot: app.screenshot()); large.name = pitcher ? "Result pitcher large text" : "Result batter large text"; large.lifetime = .keepAlways; add(large)
        app.terminate(); app.launchArguments = []; app.launch()
        XCTAssertTrue(app.staticTexts["homePlayerName"].waitForExistence(timeout: 5))
        let restoredRole = app.buttons[pitcher ? "homeRole-pitcher" : "homeRole-batter"]
        if restoredRole.exists { reveal(restoredRole, in: app); restoredRole.tap() }
        reveal(app.buttons["openCareerGame"], in: app); openCareerGame(in:app)
        XCTAssertTrue(app.staticTexts["careerGameFinished"].waitForExistence(timeout: 5))
        reveal(app.staticTexts["gameResultFatigue"], in: app); XCTAssertEqual(app.staticTexts["gameResultFatigue"].label, fatigue)
    }

    @MainActor func testNPCFieldersPanelBothRolesPersistsAcrossRelaunchWithoutAdvancingGame() throws {
        let app=XCUIApplication();app.launch()
        for pitcher in [false,true] {
            if pitcher {
                reveal(app.buttons["createOtherRole"],in:app);app.buttons["createOtherRole"].tap()
                app.buttons["role-pitcher"].tap()
            }
            createDashboardSample(app,name:pitcher ? "RosterPitch":"RosterBat")
            reveal(app.buttons["restToday"],in:app);app.buttons["restToday"].tap()
            reveal(app.buttons["openCareerGame"],in:app);openCareerGame(in:app)
            let count=app.otherElements["careerGameCount"].label
            let panel=app.descendants(matching:.any).matching(identifier:"gameNPCFielders").firstMatch
            reveal(panel,in:app);panel.tap()
            var values=[String:String]()
            for side in ["home","away"] {for position in ["P","C","1B","2B","3B","SS","LF","CF","RF"] {
                let key="gameNPC-"+side+"-"+position
                XCTAssertTrue(app.staticTexts[key].exists,key);values[key]=app.staticTexts[key].label
            }}
            reveal(app.staticTexts["gameNPC-away-RF"],in:app)
            let shot=XCTAttachment(screenshot:app.screenshot());shot.name=pitcher ? "NPC pitcher stored fielders":"NPC batter stored fielders";shot.lifetime = .keepAlways;add(shot)
            XCTAssertEqual(app.otherElements["careerGameCount"].label,count)
            app.terminate();app.launch()
            let roleButton=app.buttons[pitcher ? "homeRole-pitcher":"homeRole-batter"]
            if roleButton.exists {reveal(roleButton,in:app);roleButton.tap()}
            reveal(app.buttons["openCareerGame"],in:app);openCareerGame(in:app)
            XCTAssertEqual(app.otherElements["careerGameCount"].label,count)
            let resumed=app.descendants(matching:.any).matching(identifier:"gameNPCFielders").firstMatch
            reveal(resumed,in:app);resumed.tap()
            for (key,value) in values {XCTAssertEqual(app.staticTexts[key].label,value,key)}
            app.navigationBars.buttons.element(boundBy:0).tap()
        }
        app.terminate();app.launchArguments=["-UIPreferredContentSizeCategoryName","UICTContentSizeCategoryAccessibilityXXXL"];app.launch()
        reveal(app.buttons["homeRole-pitcher"],in:app);app.buttons["homeRole-pitcher"].tap()
        reveal(app.buttons["openCareerGame"],in:app);openCareerGame(in:app)
        let panel=app.buttons["gameNPCFielders"];reveal(panel,in:app);panel.tap()
        let row=app.staticTexts["gameNPC-home-P"];reveal(row,in:app)
        XCTAssertLessThanOrEqual(row.frame.maxX,app.windows.firstMatch.frame.maxX)
        let large=XCTAttachment(screenshot:app.screenshot());large.name="NPC large text inspector";large.lifetime = .keepAlways;add(large)
    }

    @MainActor func testCatcherRunRelayTransferNativePhasesWithoutCareerStore() throws {
        let app=XCUIApplication();app.launchArguments=["-field-replay-verification"];app.launch()
        XCTAssertTrue(app.staticTexts["fieldVerificationNotice"].waitForExistence(timeout:5))
        app.buttons["fieldVerificationScenario"].tap();app.buttons["중계"].tap()
        for expected in ["공 빼기","발 디딤"] {
            var found=false
            for _ in 0..<36 {
                if app.staticTexts["fieldReplayPhase"].label.contains(expected) {found=true;break}
                reveal(app.buttons["fieldVerificationNext"],in:app);app.buttons["fieldVerificationNext"].tap()
            }
            XCTAssertTrue(found,"Saved relay phase must be reachable: \(expected)")
            XCTAssertFalse(app.staticTexts["fieldVerificationError"].exists)
            let canvas=app.otherElements["fieldReplayCanvas"],window=app.windows.firstMatch.frame
            reveal(canvas,in:app)
            for _ in 0..<4 {if canvas.frame.maxY<=window.maxY-30 {break};app.swipeUp()}
            XCTAssertLessThanOrEqual(canvas.frame.maxY,window.maxY)
            let shot=XCTAttachment(screenshot:app.screenshot());shot.name="Native relay \(expected) full field";shot.lifetime = .keepAlways;add(shot)
        }
        XCTAssertFalse(app.staticTexts["homePlayerName"].exists)
    }

    @MainActor func testDedicatedErrorRecoveryScenesUseNativeBoardWithoutCareerStore() throws {
        let app=XCUIApplication();app.launchArguments=["-field-replay-verification"];app.launch()
        XCTAssertTrue(app.staticTexts["fieldVerificationNotice"].waitForExistence(timeout:5))
        XCTAssertFalse(app.staticTexts["homePlayerName"].exists)
        for scenario in ["포구 실책","악송구"] {
            reveal(app.buttons["fieldVerificationScenario"],in:app);app.buttons["fieldVerificationScenario"].tap();app.buttons[scenario].tap()
            XCTAssertTrue(app.staticTexts["fieldVerificationForcedError"].exists)
            var found=false
            for _ in 0..<36 {
                if app.staticTexts["fieldReplayPhase"].label.contains("몸을 낮춰 회수") {found=true;break}
                reveal(app.buttons["fieldVerificationNext"],in:app);app.buttons["fieldVerificationNext"].tap()
            }
            XCTAssertTrue(found,"Saved recovery phase must be reachable: \(scenario)")
            XCTAssertFalse(app.staticTexts["fieldVerificationError"].exists)
            let canvas=app.otherElements["fieldReplayCanvas"],window=app.windows.firstMatch.frame
            reveal(canvas,in:app)
            for _ in 0..<4 {
                if canvas.frame.maxY<=window.maxY-30 {break}
                app.swipeUp()
            }
            XCTAssertLessThanOrEqual(canvas.frame.maxY,window.maxY)
            let shot=XCTAttachment(screenshot:app.screenshot());shot.name="Native dedicated \(scenario) scoop";shot.lifetime = .keepAlways;add(shot)
        }
        app.terminate();app.launchArguments=["-field-replay-verification","-UIPreferredContentSizeCategoryName","UICTContentSizeCategoryAccessibilityXXXL"];app.launch()
        XCTAssertTrue(app.staticTexts["fieldVerificationNotice"].waitForExistence(timeout:5))
        reveal(app.buttons["fieldVerificationNext"],in:app)
        XCTAssertLessThanOrEqual(app.buttons["fieldVerificationNext"].frame.maxX,app.windows.firstMatch.frame.maxX)
        XCTAssertFalse(app.staticTexts["fieldVerificationError"].exists)
    }

    @MainActor func testFieldVerificationControlsScenariosAndCareerStoreIsolation() throws {
        let app=XCUIApplication();app.launch()
        if app.textFields["playerName"].waitForExistence(timeout:2) {createDashboardSample(app,name:"ReplayKeeper")}
        let name=app.staticTexts["homePlayerName"].label
        reveal(app.staticTexts["calendarDate"],in:app)
        let date=app.staticTexts["calendarDate"].label,fatigue=app.staticTexts["homeFatigue"].label,action=app.staticTexts["calendarAction"].label
        app.terminate();app.launchArguments=["-field-replay-verification"];app.launch()
        XCTAssertTrue(app.staticTexts["fieldVerificationNotice"].waitForExistence(timeout:5))
        XCTAssertTrue(app.staticTexts["fieldVerificationAbilities"].label.contains("60"))
        let timer=app.staticTexts["fieldVerificationTime"]
        let initial=timer.label
        app.buttons["fieldVerificationNext"].tap();XCTAssertNotEqual(timer.label,initial)
        app.buttons["fieldVerificationReset"].tap();XCTAssertEqual(timer.label,initial)
        app.buttons["fieldVerificationSpeed"].tap();app.buttons["fieldVerificationSpeed-0.25"].tap()
        app.buttons["fieldVerificationPlay"].tap();Thread.sleep(forTimeInterval:0.6)
        app.buttons["fieldVerificationPlay"].tap();let paused=timer.label
        Thread.sleep(forTimeInterval:0.3);XCTAssertEqual(timer.label,paused)
        for scenario in ["땅볼 아웃","2루 슬라이딩","병살","태그업","중계","포구 실책","악송구","번트"] {
            reveal(app.buttons["fieldVerificationScenario"],in:app);app.buttons["fieldVerificationScenario"].tap()
            app.buttons[scenario].tap()
            XCTAssertFalse(app.staticTexts["fieldVerificationError"].exists,scenario)
            if ["포구 실책","악송구"].contains(scenario) {XCTAssertTrue(app.staticTexts["fieldVerificationForcedError"].exists)}
            reveal(app.buttons["fieldVerificationNext"],in:app);app.buttons["fieldVerificationNext"].tap()
        }
        reveal(app.buttons["fieldVerificationScenario"],in:app);app.buttons["fieldVerificationScenario"].tap();app.buttons["중계"].tap()
        app.segmentedControls["fieldVerificationPreset"].buttons["높음 85"].tap()
        XCTAssertTrue(app.staticTexts["fieldVerificationAbilities"].label.contains("85"))
        reveal(app.otherElements["fieldReplayCanvas"],in:app)
        let shot=XCTAttachment(screenshot:app.screenshot());shot.name="Replay lab relay field";shot.lifetime = .keepAlways;add(shot)
        app.terminate();app.launchArguments=["-field-replay-verification","-UIPreferredContentSizeCategoryName","UICTContentSizeCategoryAccessibilityXXXL"];app.launch()
        reveal(app.buttons["fieldVerificationNext"],in:app)
        XCTAssertLessThanOrEqual(app.buttons["fieldVerificationNext"].frame.maxX,app.windows.firstMatch.frame.maxX)
        app.buttons["fieldVerificationNext"].tap()
        let large=XCTAttachment(screenshot:app.screenshot());large.name="Replay lab large controls";large.lifetime = .keepAlways;add(large)
        app.terminate();app.launchArguments=[];app.launch()
        XCTAssertTrue(app.staticTexts["homePlayerName"].waitForExistence(timeout:5));XCTAssertEqual(app.staticTexts["homePlayerName"].label,name)
        reveal(app.staticTexts["calendarDate"],in:app)
        XCTAssertEqual(app.staticTexts["calendarDate"].label,date);XCTAssertEqual(app.staticTexts["homeFatigue"].label,fatigue);XCTAssertEqual(app.staticTexts["calendarAction"].label,action)
    }

    @MainActor func testImmersiveInplayFieldLivePitcherBatterReplayAndLargeText() throws {
        let app=XCUIApplication();app.launchArguments=["-match-render-performance"];app.launch()
        app.buttons["role-pitcher"].tap();app.buttons["hand-left"].tap()
        createDashboardSample(app,name:"FieldPitcher",motionStyle:true)
        reveal(app.buttons["restToday"],in:app);app.buttons["restToday"].tap()
        reveal(app.buttons["openCareerGame"],in:app);openCareerGame(in:app)
        assertArenaFits(app,button:"gamePitch",ratio:1219.0/1290)
        XCTAssertTrue(app.otherElements["releaseGauge"].exists)
        app.buttons["gamePlaybackMenu"].tap();app.buttons["기본 재생"].tap()
        XCTAssertEqual(app.buttons["gamePlaybackMenu"].value as? String,"기본 재생")
        let pitcherScreen=XCTAttachment(screenshot:app.screenshot());pitcherScreen.name="Arcade pitcher gameplay";pitcherScreen.lifetime = .keepAlways;add(pitcherScreen)
        let stage=app.descendants(matching:.any).matching(identifier:"inplayFieldStage").firstMatch
        var found=false
        for _ in 0..<24 {
            waitForEnabled(app.buttons["gamePitch"],timeout:40)
            app.buttons["gamePitch"].tap()
            Thread.sleep(forTimeInterval:0.7)
            app.buttons["gameRelease"].tap()
            if stage.waitForExistence(timeout:5) {found=true;break}
            // A fair home run has its own full base circuit, not the field stage.
            let home=app.descendants(matching:.any).matching(identifier:"homeRunStage").firstMatch
            if home.exists {
                let ended=XCTNSPredicateExpectation(predicate:NSPredicate(format:"exists == false"),object:home)
                XCTAssertEqual(XCTWaiter.wait(for:[ended],timeout:45),.completed)
            }
        }
        XCTAssertTrue(found,"A live fair ball must enter the dedicated field stage")
        let field=app.descendants(matching:.any).matching(identifier:"fieldReplayCanvas").firstMatch
        let firstProgress=field.value as? String
        let firstFieldImage=field.screenshot().pngRepresentation
        XCTAssertNotEqual(firstProgress,"플레이 완료","A new fair ball must start before the final result")
        Thread.sleep(forTimeInterval:1)
        XCTAssertTrue(stage.exists,"The fair ball must not immediately jump to the result")
        // Text now updates at phase boundaries; verify the moving field pixels instead.
        XCTAssertNotEqual(field.screenshot().pngRepresentation,firstFieldImage,"The rendered field must advance while the phase text can remain stable")
        verifyImmersiveField(app,name:"Live field motion and opaque runner")
        let ended=XCTNSPredicateExpectation(predicate:NSPredicate(format:"exists == false"),object:stage)
        XCTAssertEqual(XCTWaiter.wait(for:[ended],timeout:30),.completed)
        let count=app.otherElements["careerGameCount"].label
        app.terminate();app.launch()
        reveal(app.buttons["openCareerGame"],in:app);openCareerGame(in:app)
        XCTAssertEqual(app.otherElements["careerGameCount"].label,count)
        XCTAssertEqual(app.buttons["gamePlaybackMenu"].value as? String,"기본 재생")
        // Same saved field play in the real screen; neither rendering path rewards a replay.
        for canvas in [true,false] {
            app.terminate();app.launchArguments=["-match-render-performance"]+(canvas ? ["-field-canvas-comparison"]:[]);app.launch()
            reveal(app.buttons["openCareerGame"],in:app);openCareerGame(in:app)
            reveal(app.buttons["replayLastFieldPlay"],in:app);app.buttons["replayLastFieldPlay"].tap()
            XCTAssertTrue(stage.waitForExistence(timeout:5))
            XCTAssertTrue(app.staticTexts["fieldRendererName"].label.hasSuffix(canvas ? "Canvas":"SpriteKit"))
            let replayEnded=XCTNSPredicateExpectation(predicate:NSPredicate(format:"exists == false"),object:stage)
            XCTAssertEqual(XCTWaiter.wait(for:[replayEnded],timeout:35),.completed)
            XCTAssertEqual(app.otherElements["careerGameCount"].label,count)
            waitForEnabled(app.buttons["gamePitch"],timeout:5)
        }
        app.navigationBars.buttons.element(boundBy:0).tap()
        reveal(app.buttons["createOtherRole"],in:app);app.buttons["createOtherRole"].tap()
        createDashboardSample(app,name:"FieldBatter",motionStyle:true)
        reveal(app.buttons["restToday"],in:app);app.buttons["restToday"].tap()
        reveal(app.buttons["openCareerGame"],in:app);openCareerGame(in:app)
        assertArenaFits(app,button:"requestGamePitch",ratio:1)
        XCTAssertTrue(app.otherElements["battingTimingGauge"].exists)
        let aim=app.otherElements["battingAimZone"],aimBefore=aim.value as? String
        let countBeforeAim=app.otherElements["careerGameCount"].label
        let start=aim.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.5))
        start.press(forDuration:0.05,thenDragTo:aim.coordinate(withNormalizedOffset:CGVector(dx:0.75,dy:0.25)))
        XCTAssertNotEqual(aim.value as? String,aimBefore)
        XCTAssertEqual(app.otherElements["careerGameCount"].label,countBeforeAim)
        let batterScreen=XCTAttachment(screenshot:app.screenshot());batterScreen.name="Arcade batter gameplay and aim";batterScreen.lifetime = .keepAlways;add(batterScreen)
        for _ in 0..<12 {
            if app.buttons["replayLastFieldPlay"].exists {break}
            app.buttons["gameInput-watch"].tap();app.buttons["requestGamePitch"].tap()
            waitForEnabled(app.buttons["requestGamePitch"],timeout:15)
        }
        let before=app.otherElements["careerGameCount"].label
        reveal(app.buttons["replayLastFieldPlay"],in:app);app.buttons["replayLastFieldPlay"].tap()
        XCTAssertTrue(stage.waitForExistence(timeout:3))
        verifyImmersiveField(app,name:"Immersive batter field replay")
        let replayEnded=XCTNSPredicateExpectation(predicate:NSPredicate(format:"exists == false"),object:stage)
        XCTAssertEqual(XCTWaiter.wait(for:[replayEnded],timeout:30),.completed)
        XCTAssertEqual(app.otherElements["careerGameCount"].label,before)
        for canvas in [true,false] {
            app.terminate();app.launchArguments=["-match-render-performance"]+(canvas ? ["-field-canvas-comparison"]:[]);app.launch()
            let role=app.buttons["homeRole-batter"];reveal(role,in:app);role.tap()
            reveal(app.buttons["openCareerGame"],in:app);openCareerGame(in:app)
            reveal(app.buttons["replayLastFieldPlay"],in:app);app.buttons["replayLastFieldPlay"].tap()
            XCTAssertTrue(stage.waitForExistence(timeout:5))
            XCTAssertTrue(app.staticTexts["fieldRendererName"].label.hasSuffix(canvas ? "Canvas":"SpriteKit"))
            verifyImmersiveField(app,name:canvas ? "Batter ground Canvas comparison":"Batter ground SpriteKit comparison")
            let ended=XCTNSPredicateExpectation(predicate:NSPredicate(format:"exists == false"),object:stage)
            XCTAssertEqual(XCTWaiter.wait(for:[ended],timeout:35),.completed)
            XCTAssertEqual(app.otherElements["careerGameCount"].label,before)
            waitForEnabled(app.buttons["requestGamePitch"],timeout:5)
        }
        app.terminate();app.launchArguments=["-match-render-performance","-UIPreferredContentSizeCategoryName","UICTContentSizeCategoryAccessibilityXXXL"];app.launch()
        let role=app.buttons["homeRole-batter"];reveal(role,in:app);role.tap()
        reveal(app.buttons["openCareerGame"],in:app);openCareerGame(in:app)
        reveal(app.buttons["replayLastFieldPlay"],in:app);app.buttons["replayLastFieldPlay"].tap()
        XCTAssertTrue(stage.waitForExistence(timeout:3))
        XCTAssertTrue(app.buttons["inplayJumpField"].exists)
        app.buttons["inplayJumpField"].tap()
        verifyImmersiveField(app,name:"Immersive field accessibility size")
    }

    @MainActor private func verifyImmersiveField(_ app:XCUIApplication,name:String) {
        let field=app.otherElements["fieldReplayCanvas"],window=app.windows.firstMatch.frame
        XCTAssertTrue(field.exists)
        let phase=app.staticTexts["fieldReplayPhase"].label
        XCTAssertFalse(phase.contains("세이프"));XCTAssertFalse(phase.contains("아웃"))
        XCTAssertGreaterThan(field.frame.width,window.width*0.9)
        XCTAssertGreaterThan(field.frame.height,window.width*0.85)
        XCTAssertLessThanOrEqual(field.frame.maxX,window.maxX+1)
        let shot=XCTAttachment(screenshot:app.screenshot());shot.name=name;shot.lifetime = .keepAlways;add(shot)
        XCTAssertFalse(app.otherElements["pitchJudgmentToast"].exists)
        XCTAssertFalse(app.buttons["gamePitch"].isHittable)
    }

    @MainActor func testMatchBoardBothRolesResumeAndLargeText() throws {
        let app = XCUIApplication(); app.launch()
        for pitcher in [false, true] {
            if pitcher {
                reveal(app.buttons["createOtherRole"], in: app); app.buttons["createOtherRole"].tap()
            }
            let name = app.textFields["playerName"]
            XCTAssertTrue(name.waitForExistence(timeout: 10)); name.tap(); name.typeText(pitcher ? "BoardPitcher" : "BoardBatter")
            if app.buttons["입력 완료"].exists { app.buttons["입력 완료"].tap() }
            if pitcher { app.buttons["hand-left"].tap() }
            reveal(app.buttons["randomSchool"], in: app); app.buttons["randomSchool"].tap()
            configureMotionStyle(app)
            app.buttons["creationSection-review"].tap()
            reveal(app.buttons["createPlayer"], in: app); app.buttons["createPlayer"].tap()
            XCTAssertTrue(app.staticTexts["homePlayerName"].waitForExistence(timeout: 5))
            let saved = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", pitcher ? "BoardPitcher" : "BoardBatter"), object: app.staticTexts["homePlayerName"])
            XCTAssertEqual(XCTWaiter.wait(for: [saved], timeout: 5), .completed)
            reveal(app.buttons["restToday"], in: app); app.buttons["restToday"].tap()
            reveal(app.buttons["openCareerGame"], in: app); openCareerGame(in:app)
            let primary = pitcher ? "gamePitch" : "requestGamePitch"
            XCTAssertTrue(app.buttons[primary].waitForExistence(timeout: 5))
            assertArenaFits(app, button: primary, ratio: pitcher ? 1219.0 / 1290 : 1)
            let gauge = app.otherElements[pitcher ? "releaseGauge" : "battingTimingGauge"]
            XCTAssertTrue(gauge.exists)
            XCTAssertLessThanOrEqual(gauge.frame.maxY, app.windows.firstMatch.frame.maxY)
            let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = pitcher ? "Match pitcher board" : "Match batter board"; shot.lifetime = .keepAlways; add(shot)
            if pitcher {
                app.buttons["gamePitchPicker"].tap()
                let slider = app.buttons.containing(NSPredicate(format: "label CONTAINS %@", "슬라이더")).firstMatch
                XCTAssertTrue(slider.waitForExistence(timeout: 3)); slider.tap()
            }
            // Cancelling an uncommitted attempt must not consume a pitch or change the persisted count.
            let count = app.otherElements["careerGameCount"].label
            app.buttons[primary].tap(); XCTAssertFalse(app.buttons["gameAutomatic"].isEnabled)
            app.terminate(); app.launchArguments = ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]; app.launch()
            XCTAssertTrue(app.staticTexts["homePlayerName"].waitForExistence(timeout: 5))
            let role = app.buttons[pitcher ? "homeRole-pitcher" : "homeRole-batter"]
            if role.exists { reveal(role, in: app); role.tap() }
            reveal(app.buttons["openCareerGame"], in: app); XCTAssertEqual(app.buttons["openCareerGame"].label, "오늘 경기 이어하기"); openCareerGame(in:app)
            XCTAssertTrue(app.buttons["gameJumpControls"].waitForExistence(timeout: 5))
            XCTAssertEqual(app.otherElements["careerGameCount"].label, count)
            app.buttons["gameJumpControls"].tap()
            XCTAssertTrue(app.buttons[primary].isHittable)
            let large = XCTAttachment(screenshot: app.screenshot()); large.name = pitcher ? "Match pitcher large text" : "Match batter large text"; large.lifetime = .keepAlways; add(large)
            app.terminate(); app.launchArguments = []; app.launch()
            XCTAssertTrue(app.staticTexts["homePlayerName"].waitForExistence(timeout: 5))
            let restoredRole = app.buttons[pitcher ? "homeRole-pitcher" : "homeRole-batter"]
            if restoredRole.exists { reveal(restoredRole, in: app); restoredRole.tap() }
            reveal(app.buttons["openCareerGame"], in: app); openCareerGame(in:app)
            XCTAssertTrue(app.buttons[primary].waitForExistence(timeout: 5))
            if pitcher {
                app.buttons["gamePitch"].tap(); app.buttons["gameRelease"].tap()
            } else {
                app.buttons["gameInput-swing"].tap(); app.buttons["requestGamePitch"].tap()
                let watched = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", "지켜보기"), object: app.staticTexts["careerGameMessage"])
                XCTAssertEqual(XCTWaiter.wait(for: [watched], timeout: 5), .completed)
                app.buttons["gameInput-bunt"].tap()
                waitForEnabled(app.buttons[primary],timeout:15); app.buttons[primary].tap(); app.buttons["gameHit"].tap()
                let bunt = XCTAttachment(screenshot: app.screenshot()); bunt.name = "Personal batter bunt saved number"; bunt.lifetime = .keepAlways; add(bunt)
                waitForEnabled(app.buttons[primary],timeout:15); app.buttons["gameInput-swing"].tap(); app.buttons[primary].tap(); app.buttons["gameHit"].tap()
            }
            waitForEnabled(app.buttons["gameAutomatic"],timeout:15)
            let speed = app.descendants(matching: .any).matching(identifier: "boardPitchSpeed").firstMatch
            XCTAssertTrue(speed.exists); XCTAssertFalse(speed.label.contains("–––"))
            app.buttons["gameAutomatic"].tap(); app.buttons["진행하고 결과 저장"].tap()
            XCTAssertTrue(app.staticTexts["careerGameFinished"].waitForExistence(timeout: 5))
            checkResultBoard(app, pitcher: pitcher)
            if pitcher {
                let reason=app.staticTexts["pitcherChangeReason"]
                reveal(reason,in:app);XCTAssertTrue(reason.exists)
                let responsibility=app.staticTexts["pitcherResponsibilityResult"]
                reveal(responsibility,in:app);XCTAssertTrue(responsibility.exists)
                let change=XCTAttachment(screenshot:app.screenshot());change.name="Pitcher change final responsibility";change.lifetime = .keepAlways;add(change)
            }
            reveal(app.buttons["replayResultFieldPlay"], in:app)
            let fieldSummary=app.staticTexts["gameDetailedFieldSummary"].label
            XCTAssertFalse(fieldSummary.isEmpty)
            app.buttons["replayResultFieldPlay"].tap()
            XCTAssertTrue(app.otherElements["fieldReplayCanvas"].exists)
            XCTAssertEqual(app.staticTexts["gameDetailedFieldSummary"].label,"인플레이 · 수비 재생 중")
            XCTAssertFalse(app.otherElements["fieldReplayCanvas"].label.contains(fieldSummary))
            let movingField=XCTAttachment(screenshot:app.screenshot());movingField.name=pitcher ? "Detailed pitcher field moving" : "Detailed batter field moving";movingField.lifetime = .keepAlways;add(movingField)
            waitForEnabled(app.buttons["replayResultFieldPlay"],timeout:12)
            XCTAssertEqual(app.staticTexts["gameDetailedFieldSummary"].label,fieldSummary)
            let settledField=XCTAttachment(screenshot:app.screenshot());settledField.name=pitcher ? "Detailed pitcher field settled" : "Detailed batter field settled";settledField.lifetime = .keepAlways;add(settledField)
            let dpMetric=app.descendants(matching:.any).matching(identifier:"gameResult-doublePlays").firstMatch
            reveal(dpMetric,in:app);XCTAssertTrue(dpMetric.exists)
            let dpValue=dpMetric.label
            if app.buttons["replayDoublePlay"].exists {
                reveal(app.buttons["replayDoublePlay"],in:app);app.buttons["replayDoublePlay"].tap()
                XCTAssertFalse(app.staticTexts["fieldReplaySecondTimes"].exists)
                reveal(app.staticTexts["fieldReplayPhase"],in:app)
                let moving=XCTAttachment(screenshot:app.screenshot());moving.name=pitcher ? "Double play pitcher moving" : "Double play batter moving";moving.lifetime = .keepAlways;add(moving)
                waitForEnabled(app.buttons["replayDoublePlay"],timeout:12)
                XCTAssertTrue(app.staticTexts["gameDetailedFieldSummary"].label.contains("2루 아웃 → 1루"))
                let ended=XCTAttachment(screenshot:app.screenshot());ended.name=pitcher ? "Double play pitcher settled" : "Double play batter settled";ended.lifetime = .keepAlways;add(ended)
                reveal(dpMetric,in:app);XCTAssertEqual(dpMetric.label,dpValue)
            }
            let flyButton=app.buttons["replayFlyPlay"]
            reveal(flyButton,in:app);XCTAssertTrue(flyButton.exists)
            flyButton.tap()
            XCTAssertFalse(app.staticTexts["fieldReplayCatchTimes"].exists)
            reveal(app.staticTexts["fieldReplayPhase"],in:app)
            let flyMoving=XCTAttachment(screenshot:app.screenshot());flyMoving.name=pitcher ? "Fly pitcher moving" : "Fly batter moving";flyMoving.lifetime = .keepAlways;add(flyMoving)
            waitForEnabled(flyButton,timeout:12)
            let flySummary=app.staticTexts["gameDetailedFieldSummary"].label
            XCTAssertTrue(flySummary.contains("뜬공") || flySummary.contains("태그업"))
            let flySettled=XCTAttachment(screenshot:app.screenshot());flySettled.name=pitcher ? "Fly pitcher settled" : "Fly batter settled";flySettled.lifetime = .keepAlways;add(flySettled)
            reveal(dpMetric,in:app);XCTAssertEqual(dpMetric.label,dpValue)
            let relayButton=app.buttons["replayRelayPlay"]
            reveal(relayButton,in:app);XCTAssertTrue(relayButton.exists)
            relayButton.tap()
            XCTAssertFalse(app.staticTexts["fieldReplayRelayTimes"].exists)
            XCTAssertFalse(app.staticTexts["fieldReplayRouteComparison"].exists)
            reveal(app.staticTexts["fieldReplayPhase"],in:app)
            let relayMoving=XCTAttachment(screenshot:app.screenshot());relayMoving.name=pitcher ? "Relay pitcher moving":"Relay batter moving";relayMoving.lifetime = .keepAlways;add(relayMoving)
            waitForEnabled(relayButton,timeout:12)
            XCTAssertTrue(app.staticTexts["gameDetailedFieldSummary"].label.contains("중계"))
            let relaySettled=XCTAttachment(screenshot:app.screenshot());relaySettled.name=pitcher ? "Relay pitcher settled":"Relay batter settled";relaySettled.lifetime = .keepAlways;add(relaySettled)
            reveal(dpMetric,in:app);XCTAssertEqual(dpMetric.label,dpValue)
            let errorMetric=app.descendants(matching:.any).matching(identifier:"gameResult-teamErrors").firstMatch
            reveal(errorMetric,in:app);XCTAssertTrue(errorMetric.exists);let errorValue=errorMetric.label
            let errorButton=app.buttons["replayMisplay"]
            reveal(errorButton,in:app);XCTAssertTrue(errorButton.exists);errorButton.tap()
            XCTAssertFalse(app.staticTexts["fieldReplayMisplayTimes"].exists)
            XCTAssertFalse(app.staticTexts["fieldReplayMisplayScoring"].exists)
            reveal(app.staticTexts["fieldReplayPhase"],in:app)
            let errorMoving=XCTAttachment(screenshot:app.screenshot());errorMoving.name=pitcher ? "Misplay pitcher moving":"Misplay batter moving";errorMoving.lifetime = .keepAlways;add(errorMoving)
            waitForEnabled(errorButton,timeout:12)
            let errorSummary=app.staticTexts["gameDetailedFieldSummary"].label
            XCTAssertTrue(errorSummary.contains("실책") || errorSummary.contains("악송구"))
            let errorSettled=XCTAttachment(screenshot:app.screenshot());errorSettled.name=pitcher ? "Misplay pitcher settled":"Misplay batter settled";errorSettled.lifetime = .keepAlways;add(errorSettled)
            reveal(errorMetric,in:app);XCTAssertEqual(errorMetric.label,errorValue)
            var positionGrowth = ""
            if !pitcher {
                reveal(app.staticTexts["gamePositionGrowth"], in: app)
                XCTAssertTrue(app.staticTexts["gamePositionParticipation"].exists)
                positionGrowth = app.staticTexts["gamePositionGrowth"].label
                let xpShot = XCTAttachment(screenshot: app.screenshot()); xpShot.name = "Game position XP result"; xpShot.lifetime = .keepAlways; add(xpShot)
            }
            reveal(app.buttons["gameReturnHome"], in: app); app.buttons["gameReturnHome"].tap()
            if !pitcher {
                reveal(app.staticTexts["homeGamePositionGrowth"], in: app)
                XCTAssertEqual(app.staticTexts["homeGamePositionGrowth"].label, positionGrowth)
                let xpHome = XCTAttachment(screenshot: app.screenshot()); xpHome.name = "Home actual game position XP"; xpHome.lifetime = .keepAlways; add(xpHome)
            }
            reveal(app.staticTexts["homeFatigue"], in: app); let fatigue = app.staticTexts["homeFatigue"].label
            reveal(app.buttons["openCareerGame"], in: app); XCTAssertEqual(app.buttons["openCareerGame"].label, "오늘 경기 결과"); openCareerGame(in:app)
            XCTAssertTrue(app.staticTexts["careerGameFinished"].waitForExistence(timeout: 5)); XCTAssertFalse(app.buttons[primary].exists)
            let savedDP=app.descendants(matching:.any).matching(identifier:"gameResult-doublePlays").firstMatch
            reveal(savedDP,in:app);XCTAssertEqual(savedDP.label,dpValue)
            let savedErrors=app.descendants(matching:.any).matching(identifier:"gameResult-teamErrors").firstMatch
            reveal(savedErrors,in:app);XCTAssertEqual(savedErrors.label,errorValue)
            reveal(app.buttons["gameReturnHome"], in: app); app.buttons["gameReturnHome"].tap()
            reveal(app.staticTexts["homeFatigue"], in: app); XCTAssertEqual(app.staticTexts["homeFatigue"].label, fatigue)
            reveal(app.buttons["advanceDay"], in: app); XCTAssertTrue(app.buttons["advanceDay"].isEnabled)
            reveal(app.staticTexts["homePlayerName"], in: app)
        }
    }

    @MainActor func testNativeTraitTrainingBothRolesResumeAndRewardOnce() throws {
        let app = XCUIApplication(); app.launch()
        for pitcher in [false, true] {
            if pitcher { reveal(app.buttons["createOtherRole"], in: app); app.buttons["createOtherRole"].tap() }
            createDashboardSample(app, name: pitcher ? "NativeTraitP" : "NativeTraitB")
            let date = app.staticTexts["calendarDate"].label
            let fatigue = try XCTUnwrap(Int(app.staticTexts["homeFatigue"].label.split(separator: " ")[1]))
            expandHomeDetails("traitDetails", in: app)
            var chosen = ""
            for id in ["strong-arm", "cheetah", "safe-hands"] {
                let button = app.buttons["traitTraining-" + id]
                if button.exists { reveal(button, in: app); if button.isEnabled { chosen = id; button.tap(); break } }
            }
            XCTAssertFalse(chosen.isEmpty)
            XCTAssertTrue(app.buttons["startTraitTraining"].waitForExistence(timeout: 5))
            app.buttons["startTraitTraining"].tap()
            func attempt() {
                if chosen == "cheetah" { app.buttons["traitDrillLeft"].tap(); app.buttons["traitDrillRight"].tap() }
                else { app.buttons["traitDrillSubmit"].tap() }
                XCTAssertTrue(app.staticTexts["traitDrillFeedback"].waitForExistence(timeout: 7))
            }
            XCTAssertTrue(app.staticTexts["traitAttemptCount"].waitForExistence(timeout: 5))
            attempt(); app.buttons["traitDrillNext"].tap(); attempt()
            XCTAssertEqual(app.staticTexts["traitAttemptCount"].label, "2 / 5")
            app.terminate(); app.launch()
            XCTAssertTrue(app.staticTexts["homePlayerName"].waitForExistence(timeout: 5))
            if pitcher { app.buttons["homeRole-pitcher"].tap() }
            reveal(app.buttons["openTraining"], in: app); XCTAssertTrue(app.buttons["openTraining"].label.contains("2/5")); app.buttons["openTraining"].tap()
            XCTAssertTrue(app.staticTexts["traitAttemptCount"].waitForExistence(timeout: 5))
            XCTAssertEqual(app.staticTexts["traitAttemptCount"].label, "2 / 5")
            for index in 0..<3 { attempt(); if index < 2 { app.buttons["traitDrillNext"].tap() } }
            XCTAssertTrue(app.staticTexts["traitTrainingGrowth"].exists)
            let growth = app.staticTexts["traitTrainingGrowth"].label
            XCTAssertFalse(growth.contains("+0.0"))
            let screenshot = XCTAttachment(screenshot: app.screenshot()); screenshot.name = pitcher ? "Native trait pitcher result" : "Native trait batter result"; screenshot.lifetime = .keepAlways; add(screenshot)
            app.terminate(); app.launch()
            XCTAssertTrue(app.staticTexts["homePlayerName"].waitForExistence(timeout: 5))
            if pitcher { app.buttons["homeRole-pitcher"].tap() }
            XCTAssertEqual(app.staticTexts["calendarDate"].label, date)
            XCTAssertEqual(app.staticTexts["homeFatigue"].label, "피로 \(min(100, fatigue + 6)) / 100")
            XCTAssertEqual(app.staticTexts["calendarAction"].label, "오늘 행동 완료 · 훈련")
            reveal(app.buttons["openTraining"], in: app); app.buttons["openTraining"].tap()
            XCTAssertTrue(app.staticTexts["traitTrainingGrowth"].waitForExistence(timeout: 5)); XCTAssertEqual(app.staticTexts["traitTrainingGrowth"].label, growth)
            app.terminate(); app.launch()
            XCTAssertTrue(app.staticTexts["homePlayerName"].waitForExistence(timeout: 5))
            if pitcher { app.buttons["homeRole-pitcher"].tap() }
            XCTAssertEqual(app.staticTexts["homeFatigue"].label, "피로 \(min(100, fatigue + 6)) / 100")
        }
    }

    @MainActor func testTrainingSpinBoardPortraitAndFiveSavedAttempts() throws {
        let app = XCUIApplication(); app.launch()
        app.buttons["role-pitcher"].tap()
        createDashboardSample(app, name: "SpinPitcher")
        reveal(app.buttons["openTraining"], in: app); app.buttons["openTraining"].tap()
        app.buttons["trainingCategory-2"].tap(); app.buttons["trainingKind-stuff"].tap(); app.buttons["startTraining"].tap()
        let action = app.buttons["trainingAttempt"]
        XCTAssertTrue(action.waitForExistence(timeout: 5)); XCTAssertTrue(action.isHittable)
        let field = app.otherElements["trainingField"].firstMatch
        XCTAssertLessThanOrEqual(field.frame.maxX, app.windows.firstMatch.frame.maxX)
        XCTAssertLessThanOrEqual(action.frame.maxY, app.windows.firstMatch.frame.maxY)
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "Round pixel spin portrait"; shot.lifetime = .keepAlways; add(shot)
        for _ in 0..<5 { waitForEnabled(action); action.tap() }
        finishTrainingReviewIfNeeded(app); XCTAssertTrue(app.staticTexts["trainingCompleted"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["trainingGrowth"].label.contains("→"))
    }

    @MainActor func testTrainingPixelRailDirectInputAndSavedReplay() throws {
        let app = XCUIApplication(); app.launch()
        createDashboardSample(app, name: "RailBatter")
        let fatigue = app.staticTexts["homeFatigue"].label
        reveal(app.buttons["openTraining"], in: app); app.buttons["openTraining"].tap()
        app.buttons["trainingKind-power"].tap(); app.buttons["startTraining"].tap()
        let rail = app.descendants(matching: .any).matching(identifier: "powerForceSlider").firstMatch
        XCTAssertTrue(rail.waitForExistence(timeout: 5)); XCTAssertTrue(rail.isHittable)
        let original = rail.value as? String
        rail.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 0.1,
            thenDragTo: rail.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5)))
        XCTAssertNotEqual(rail.value as? String, original)
        let input = Int((rail.value as? String ?? "").filter(\.isNumber)) ?? -1
        XCTAssertTrue((0...100).contains(input)); XCTAssertEqual(input % 5, 0)
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "Pixel rail power practice"; shot.lifetime = .keepAlways; add(shot)
        app.buttons["trainingAttempt"].tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "trainingGrade").firstMatch.waitForExistence(timeout: 4))
        app.terminate(); app.launch()
        XCTAssertTrue(app.staticTexts["homePlayerName"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["homeFatigue"].label, fatigue)
        reveal(app.buttons["openTraining"], in: app); XCTAssertTrue(app.buttons["openTraining"].label.contains("1/5")); app.buttons["openTraining"].tap()
        for _ in 0..<4 { waitForEnabled(app.buttons["trainingAttempt"]); app.buttons["trainingAttempt"].tap() }
        finishTrainingReviewIfNeeded(app); XCTAssertTrue(app.staticTexts["trainingCompleted"].waitForExistence(timeout: 5))
        let result = app.staticTexts["trainingGrowth"].label
        app.terminate(); app.launch()
        XCTAssertTrue(app.staticTexts["homePlayerName"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["calendarAction"].label, "오늘 행동 완료 · 훈련")
        reveal(app.buttons["openTraining"], in: app); app.buttons["openTraining"].tap()
        finishTrainingReviewIfNeeded(app); XCTAssertTrue(app.staticTexts["trainingCompleted"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["trainingGrowth"].label, result)
    }

    @MainActor func testNativePositionTrainingResumeXPAndRewardOnce() throws {
        let app = XCUIApplication(); app.launch()
        createDashboardSample(app, name: "PositionB")
        let date = app.staticTexts["calendarDate"].label
        let fatigue = try XCTUnwrap(Int(app.staticTexts["homeFatigue"].label.split(separator: " ")[1]))
        let entry = app.buttons["openPositionTraining"]; reveal(entry, in: app); entry.tap()
        XCTAssertTrue(app.buttons["startPositionTraining"].waitForExistence(timeout: 5))
        for code in ["C", "1B", "2B", "3B", "SS", "LF", "RF", "CF"] { app.buttons["livePosition-" + code].tap() }
        XCTAssertTrue(app.staticTexts["livePositionMastery"].label.contains("60.0"))
        let ready = XCTAttachment(screenshot: app.screenshot()); ready.name = "Native position ready"; ready.lifetime = .keepAlways; add(ready)
        app.buttons["startPositionTraining"].tap()
        func attempt() {
            let catchButton = app.buttons["positionCatch"]; reveal(catchButton, in: app); catchButton.tap()
            let base = app.buttons["positionBase-2"]; reveal(base, in: app); base.tap()
            let throwing = app.buttons["positionThrow"]; reveal(throwing, in: app); throwing.tap()
            XCTAssertTrue(app.staticTexts["positionFeedback"].waitForExistence(timeout: 5))
        }
        attempt(); app.buttons["positionNextAttempt"].tap(); attempt()
        XCTAssertEqual(app.staticTexts["positionAttemptCount"].label, "2 / 5")
        app.terminate(); app.launch()
        XCTAssertTrue(app.staticTexts["homePlayerName"].waitForExistence(timeout: 5))
        reveal(app.buttons["restToday"], in: app); XCTAssertFalse(app.buttons["restToday"].isEnabled)
        XCTAssertFalse(app.buttons["advanceDay"].isEnabled)
        reveal(app.buttons["openTraining"], in: app); XCTAssertTrue(app.buttons["openTraining"].label.contains("2/5")); app.buttons["openTraining"].tap()
        XCTAssertTrue(app.buttons["positionCatch"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["positionAttemptCount"].label, "2 / 5")
        for index in 0..<3 { attempt(); if index < 2 { app.buttons["positionNextAttempt"].tap() } }
        let gain = app.staticTexts["positionXPGain"].label, result = app.staticTexts["positionGrowth"].label
        XCTAssertTrue(gain.contains("XP +")); XCTAssertFalse(gain.contains("XP +0.0"))
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "Native position result"; shot.lifetime = .keepAlways; add(shot)
        app.terminate(); app.launch()
        XCTAssertTrue(app.staticTexts["homePlayerName"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["calendarDate"].label, date)
        XCTAssertEqual(app.staticTexts["homeFatigue"].label, "피로 \(min(100, fatigue + 6)) / 100")
        XCTAssertEqual(app.staticTexts["calendarAction"].label, "오늘 행동 완료 · 훈련")
        reveal(app.staticTexts["homePositionTrainingGrowth"], in: app)
        XCTAssertTrue(app.staticTexts["homePositionTrainingGrowth"].label.contains("XP +"))
        reveal(app.buttons["openTraining"], in: app); app.buttons["openTraining"].tap()
        XCTAssertTrue(app.staticTexts["positionXPGain"].waitForExistence(timeout: 5)); XCTAssertEqual(app.staticTexts["positionGrowth"].label, result)
        app.terminate(); app.launchArguments = ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]; app.launch()
        XCTAssertTrue(app.staticTexts["homePlayerName"].waitForExistence(timeout: 5))
        reveal(app.buttons["openTraining"], in: app); app.buttons["openTraining"].tap()
        let growth = app.staticTexts["positionGrowth"]; reveal(growth, in: app); XCTAssertEqual(growth.label, result)
        let close = app.buttons["closePositionTraining"]; reveal(close, in: app); XCTAssertTrue(close.isHittable)
        let large = XCTAttachment(screenshot: app.screenshot()); large.name = "Native position result large"; large.lifetime = .keepAlways; add(large)
        app.terminate(); app.launchArguments = []; app.launch()
        XCTAssertTrue(app.staticTexts["homePlayerName"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["homeFatigue"].label, "피로 \(min(100, fatigue + 6)) / 100")
        reveal(app.buttons["openCareerGame"], in: app); openCareerGame(in:app)
        let automatic = app.buttons["gameAutomatic"]; reveal(automatic, in: app); automatic.tap(); app.buttons["진행하고 결과 저장"].tap()
        XCTAssertTrue(app.staticTexts["careerGameFinished"].waitForExistence(timeout: 6))
        reveal(app.buttons["gameReturnHome"], in: app); app.buttons["gameReturnHome"].tap()
        reveal(app.buttons["advanceDay"], in: app); XCTAssertTrue(app.buttons["advanceDay"].isEnabled)
    }

    @MainActor func testPositionTrainingPreviewHomeNavigationKeepsDailyAction() throws {
        let app = XCUIApplication(); app.launch()
        if !app.staticTexts["homePlayerName"].waitForExistence(timeout: 4) { createDashboardSample(app, name: "Position QA") }
        let action = app.staticTexts["calendarAction"]; reveal(action, in: app)
        let before = action.label
        let link = app.buttons["openPositionPreview"]; reveal(link, in: app); link.tap()
        XCTAssertTrue(app.staticTexts["positionPreviewNotice"].waitForExistence(timeout: 3))
        app.buttons["positionSelect-C"].tap()
        app.navigationBars.buttons.element(boundBy: 0).tap()
        reveal(action, in: app); XCTAssertEqual(action.label, before)
        XCTAssertTrue(app.staticTexts["homePlayerName"].exists)
    }

    @MainActor func testPositionTrainingPreviewSelectionStatesAndScenes() throws {
        let app = XCUIApplication(); app.launchArguments = ["-position-training-preview"]; app.launch()
        XCTAssertTrue(app.staticTexts["positionPreviewNotice"].waitForExistence(timeout: 5))
        let progress = app.staticTexts["positionProgress"]
        let window = app.windows.firstMatch.frame
        for (code, task) in [("C", "블로킹"), ("1B", "베이스 커버"), ("2B", "병살 연결"), ("3B", "강습 타구"),
                             ("SS", "백핸드"), ("LF", "낙하지점"), ("CF", "타구 추적"), ("RF", "3루 송구")] {
            let selection = app.buttons["positionSelect-" + code]
            XCTAssertTrue(selection.isHittable); selection.tap()
            XCTAssertTrue(selection.isSelected)
            XCTAssertTrue(app.staticTexts["positionTask"].label.contains(task))
            XCTAssertEqual(progress.label, "잔여 XP 36.0 / 100.0")
            let action = app.buttons["positionStartPreview"]
            XCTAssertTrue(action.isHittable)
            XCTAssertGreaterThanOrEqual(selection.frame.minX, window.minX)
            XCTAssertLessThanOrEqual(selection.frame.maxX, window.maxX)
            XCTAssertLessThanOrEqual(action.frame.maxY, window.maxY)
        }
        let main = XCTAttachment(screenshot: app.screenshot()); main.name = "Position overview RF"; main.lifetime = .keepAlways; add(main)
        app.buttons["positionStartPreview"].tap()
        XCTAssertTrue(app.otherElements["positionDrillField"].waitForExistence(timeout: 3))
        app.buttons["positionPhase-1"].tap()
        XCTAssertTrue(app.staticTexts["positionDrillFeedback"].label.contains("포구"))
        app.buttons["positionPhase-2"].tap()
        XCTAssertTrue(app.staticTexts["positionDrillFeedback"].label.contains("3루"))
        let scene = XCTAttachment(screenshot: app.screenshot()); scene.name = "Position RF throw scene"; scene.lifetime = .keepAlways; add(scene)
        let close = app.buttons["positionCloseDrill"]; reveal(close, in: app); close.tap()
        XCTAssertEqual(progress.label, "잔여 XP 36.0 / 100.0")
        for (state, enabled) in [("오늘 행동 완료", false), ("이어하기", true), ("최대 숙련", false)] {
            app.buttons["positionSampleState"].tap(); app.buttons[state].tap()
            XCTAssertEqual(app.buttons["positionStartPreview"].isEnabled, enabled)
            if state == "이어하기" {
                XCTAssertFalse(app.buttons["positionSelect-SS"].isEnabled)
                XCTAssertTrue(app.staticTexts["positionState"].label.contains("2 / 5"))
            }
            if state == "최대 숙련" { XCTAssertTrue(app.staticTexts["positionMastery"].label.contains("100.0")) }
        }
        app.buttons["positionSampleState"].tap(); app.buttons["조회 오류"].tap()
        XCTAssertFalse(progress.exists); XCTAssertTrue(app.buttons["positionRetry"].isHittable)
        app.buttons["positionRetry"].tap(); XCTAssertEqual(progress.label, "잔여 XP 36.0 / 100.0")
        app.terminate(); app.launch()
        XCTAssertTrue(app.staticTexts["positionPreviewNotice"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["positionSelect-SS"].isSelected)
        XCTAssertEqual(progress.label, "잔여 XP 36.0 / 100.0")
    }

    @MainActor func testPositionTrainingPreviewLargeTextAccess() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-position-training-preview", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        XCTAssertTrue(app.staticTexts["positionPreviewNotice"].waitForExistence(timeout: 5))
        let position = app.buttons["positionSelect-CF"]; reveal(position, in: app); position.tap()
        let progress = app.staticTexts["positionProgress"]; reveal(progress, in: app)
        XCTAssertEqual(progress.label, "잔여 XP 36.0 / 100.0")
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "Position large progress"; shot.lifetime = .keepAlways; add(shot)
        let action = app.buttons["positionStartPreview"]; reveal(action, in: app)
        XCTAssertGreaterThanOrEqual(action.frame.minX, app.windows.firstMatch.frame.minX)
        XCTAssertLessThanOrEqual(action.frame.maxX, app.windows.firstMatch.frame.maxX)
        action.tap()
        let phase = app.buttons["positionPhase-2"]; reveal(phase, in: app); phase.tap()
        let feedback = app.staticTexts["positionDrillFeedback"]; reveal(feedback, in: app)
        XCTAssertTrue(feedback.label.contains("중계수"))
        let close = app.buttons["positionCloseDrill"]; reveal(close, in: app)
        let drillShot = XCTAttachment(screenshot: app.screenshot()); drillShot.name = "Position large scene"; drillShot.lifetime = .keepAlways; add(drillShot)
        close.tap()
        reveal(progress, in: app); XCTAssertEqual(progress.label, "잔여 XP 36.0 / 100.0")
    }

    @MainActor func testTraitAcquisitionPreviewStatesAndLayout() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-trait-acquisition-preview"]
        app.launch()
        XCTAssertTrue(app.staticTexts["acquisitionPreviewNotice"].waitForExistence(timeout: 5))
        for (id, label) in [("strong-arm", "송구 60"), ("cheetah", "스피드 60"), ("safe-hands", "수비 50")] {
            app.buttons["acquisitionTrait-" + id].tap()
            XCTAssertTrue(app.staticTexts["acquisitionCondition"].label.contains(label))
            XCTAssertEqual(app.staticTexts["acquisitionProgress"].label, "36.8 / 100.0")
            let button = app.buttons["acquisitionStartPreview"]
            XCTAssertTrue(button.isHittable)
            XCTAssertLessThanOrEqual(button.frame.maxY, app.windows.firstMatch.frame.maxY)
            let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "Acquisition " + id; shot.lifetime = .keepAlways; add(shot)
        }
        app.buttons["acquisitionStartPreview"].tap()
        XCTAssertTrue(app.buttons["acquisitionCloseDrill"].waitForExistence(timeout: 3))
        app.buttons["acquisitionCloseDrill"].tap()
        for (state, progress, enabled) in [("조건 미달", "36.8 / 100.0", false), ("습득 직전", "99.4 / 100.0", true), ("보유", "100.0 / 100.0", false), ("오늘 행동 완료", "36.8 / 100.0", false)] {
            app.buttons["acquisitionSampleState"].tap()
            app.buttons[state].tap()
            XCTAssertEqual(app.staticTexts["acquisitionProgress"].label, progress)
            XCTAssertEqual(app.buttons["acquisitionStartPreview"].isEnabled, enabled)
        }
        let locked = XCTAttachment(screenshot: app.screenshot()); locked.name = "Acquisition locked"; locked.lifetime = .keepAlways; add(locked)
        app.terminate()
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        reveal(app.staticTexts["acquisitionProgress"], in: app)
        XCTAssertEqual(app.staticTexts["acquisitionProgress"].label, "36.8 / 100.0")
        let progressShot = XCTAttachment(screenshot: app.screenshot()); progressShot.name = "Acquisition large progress"; progressShot.lifetime = .keepAlways; add(progressShot)
        let action = app.buttons["acquisitionStartPreview"]
        reveal(action, in: app)
        XCTAssertGreaterThanOrEqual(action.frame.minX, app.windows.firstMatch.frame.minX)
        XCTAssertLessThanOrEqual(action.frame.maxX, app.windows.firstMatch.frame.maxX)
        let large = XCTAttachment(screenshot: app.screenshot()); large.name = "Acquisition large"; large.lifetime = .keepAlways; add(large)
        action.tap()
        let submit = app.buttons["traitDrillSubmit"]
        XCTAssertTrue(submit.waitForExistence(timeout: 5)); reveal(submit, in: app)
        XCTAssertGreaterThanOrEqual(submit.frame.minX, app.windows.firstMatch.frame.minX)
        XCTAssertLessThanOrEqual(submit.frame.maxX, app.windows.firstMatch.frame.maxX)
        let largeDrill = XCTAttachment(screenshot: app.screenshot()); largeDrill.name = "Detailed drill large"; largeDrill.lifetime = .keepAlways; add(largeDrill)
        submit.tap(); XCTAssertTrue(app.staticTexts["traitDrillFeedback"].waitForExistence(timeout: 5))
    }

    @MainActor func testTraitDrillExperienceInputsAndFiveAttempts() throws {
        let app = XCUIApplication(); app.launchArguments = ["-trait-acquisition-preview"]; app.launch()
        XCTAssertTrue(app.buttons["acquisitionStartPreview"].waitForExistence(timeout: 5))
        for id in ["strong-arm", "cheetah", "safe-hands"] {
            app.buttons["acquisitionTrait-" + id].tap(); app.buttons["acquisitionStartPreview"].tap()
            let arena = app.otherElements["traitDrillArena"]
            XCTAssertTrue(arena.waitForExistence(timeout: 5))
            let initial = XCTAttachment(screenshot: app.screenshot()); initial.name = "Detailed drill " + id; initial.lifetime = .keepAlways; add(initial)
            if id == "cheetah" {
                app.buttons["traitDrillLeft"].tap()
                XCUIDevice.shared.press(.home); app.activate()
                XCTAssertFalse(app.staticTexts["traitDrillFeedback"].exists)
                XCTAssertTrue(app.staticTexts["traitDrillSteps"].label.contains("0걸음"))
                app.buttons["traitDrillLeft"].tap(); app.buttons["traitDrillLeft"].tap()
                XCTAssertTrue(app.staticTexts["traitDrillSteps"].label.contains("1걸음"))
                app.buttons["traitDrillRight"].tap()
            } else if id == "safe-hands" {
                arena.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.66)).press(forDuration: 0.1, thenDragTo: arena.coordinate(withNormalizedOffset: CGVector(dx: 0.68, dy: 0.48)))
                app.buttons["traitDrillSubmit"].tap()
            } else {
                app.buttons["traitDrillSubmit"].tap()
            }
            XCTAssertTrue(app.staticTexts["traitDrillFeedback"].waitForExistence(timeout: 7))
            if id != "cheetah" { XCTAssertTrue(app.staticTexts["traitDrillFeedback"].label.contains("GREAT")) }
            let feedback = XCTAttachment(screenshot: app.screenshot()); feedback.name = "Detailed feedback " + id; feedback.lifetime = .keepAlways; add(feedback)
            if id == "strong-arm" {
                for base in [2, 3, 2, 1] {
                    app.buttons["traitDrillNext"].tap()
                    app.buttons["traitDrillBase-\(base)"].tap()
                    let target = base == 2 ? CGVector(dx: 0.5, dy: 0.34) : base == 3 ? CGVector(dx: 0.22, dy: 0.63) : CGVector(dx: 0.78, dy: 0.63)
                    arena.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.63)).press(forDuration: 0.1, thenDragTo: arena.coordinate(withNormalizedOffset: target))
                    app.buttons["traitDrillSubmit"].tap()
                    XCTAssertTrue(app.staticTexts["traitDrillFeedback"].waitForExistence(timeout: 4))
                    XCTAssertTrue(app.staticTexts["traitDrillFeedback"].label.contains("GREAT"))
                }
                XCTAssertTrue(app.staticTexts["traitDrillResult"].exists)
                XCTAssertTrue(app.staticTexts["traitDrillResult"].label.contains("100점"))
                XCTAssertFalse(app.buttons["traitDrillNext"].exists)
            }
            app.buttons["acquisitionCloseDrill"].tap()
            XCTAssertEqual(app.staticTexts["acquisitionProgress"].label, "36.8 / 100.0")
        }
    }

    @MainActor func testTraitDetailBothRolesPersistenceAndLocks() throws {
        let app = XCUIApplication(); app.launch()
        for pitcher in [false, true] {
            if pitcher { reveal(app.buttons["createOtherRole"], in: app); app.buttons["createOtherRole"].tap() }
            createDashboardSample(app, name: pitcher ? "TraitPitch" : "TraitBat")
            let date = app.staticTexts["calendarDate"].label, fatigue = app.staticTexts["homeFatigue"].label
            expandHomeDetails("traitDetails", in: app)
            XCTAssertTrue(app.staticTexts["traitPlayerName"].waitForExistence(timeout: 5))
            XCTAssertEqual(app.staticTexts["traitActiveCount"].label, "활성 1 / 3")
            for id in ["strong-arm", "cheetah", "safe-hands"] {
                let condition = app.staticTexts["traitCondition-" + id]
                reveal(condition, in: app); XCTAssertTrue(condition.exists)
                XCTAssertTrue(app.staticTexts["traitEffect-" + id].exists)
            }
            let toggles = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "traitToggle-"))
            XCTAssertEqual(toggles.count, 1); let id = toggles.firstMatch.identifier
            reveal(app.buttons[id], in: app); app.buttons[id].tap()
            reveal(app.staticTexts["traitActiveCount"], in: app); XCTAssertEqual(app.staticTexts["traitActiveCount"].label, "활성 0 / 3")
            let normal = XCTAttachment(screenshot: app.screenshot()); normal.name = pitcher ? "Trait pitcher board" : "Trait batter board"; normal.lifetime = .keepAlways; add(normal)
            app.terminate(); app.launchArguments = ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]; app.launch()
            XCTAssertTrue(app.staticTexts["homePlayerName"].waitForExistence(timeout: 5))
            let role = app.buttons[pitcher ? "homeRole-pitcher" : "homeRole-batter"]
            if role.exists { reveal(role, in: app); role.tap() }
            expandHomeDetails("traitDetails", in: app)
            XCTAssertTrue(app.staticTexts["traitPlayerName"].waitForExistence(timeout: 5))
            reveal(app.staticTexts["traitActiveCount"], in: app); XCTAssertEqual(app.staticTexts["traitActiveCount"].label, "활성 0 / 3")
            reveal(app.buttons[id], in: app); XCTAssertTrue(app.buttons[id].isHittable)
            XCTAssertGreaterThanOrEqual(app.buttons[id].frame.minX, app.windows.firstMatch.frame.minX)
            XCTAssertLessThanOrEqual(app.buttons[id].frame.maxX, app.windows.firstMatch.frame.maxX)
            app.buttons[id].tap()
            let large = XCTAttachment(screenshot: app.screenshot()); large.name = pitcher ? "Trait pitcher large text" : "Trait batter large text"; large.lifetime = .keepAlways; add(large)
            app.terminate(); app.launchArguments = []; app.launch()
            XCTAssertTrue(app.staticTexts["homePlayerName"].waitForExistence(timeout: 5))
            let restored = app.buttons[pitcher ? "homeRole-pitcher" : "homeRole-batter"]
            if restored.exists { reveal(restored, in: app); restored.tap() }
            XCTAssertEqual(app.staticTexts["calendarDate"].label, date); XCTAssertEqual(app.staticTexts["homeFatigue"].label, fatigue)
            if pitcher {
                reveal(app.buttons["openTraining"], in: app); app.buttons["openTraining"].tap()
                XCTAssertTrue(app.buttons["startTraining"].waitForExistence(timeout: 5)); app.buttons["startTraining"].tap()
                app.navigationBars.buttons.element(boundBy: 0).tap()
            } else { reveal(app.buttons["restToday"], in: app); app.buttons["restToday"].tap() }
            expandHomeDetails("traitDetails", in: app)
            XCTAssertTrue(app.staticTexts["traitLocked"].waitForExistence(timeout: 5))
            reveal(app.buttons[id], in: app); XCTAssertFalse(app.buttons[id].isEnabled)
            reveal(app.staticTexts["traitActiveCount"], in: app); XCTAssertEqual(app.staticTexts["traitActiveCount"].label, "활성 1 / 3")
            let locked = XCTAttachment(screenshot: app.screenshot()); locked.name = pitcher ? "Trait training locked" : "Trait rest locked"; locked.lifetime = .keepAlways; add(locked)
            app.navigationBars.buttons.element(boundBy: 0).tap()
            reveal(app.staticTexts["homePlayerName"], in: app)
        }
    }

    @MainActor func testCustomCreationBothRolesAndRegistration() throws {
        let app = XCUIApplication(); app.launch()
        for pitcher in [false, true] {
            if pitcher {
                app.terminate(); app.launchArguments = ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]; app.launch()
                XCTAssertTrue(app.staticTexts["homePlayerName"].waitForExistence(timeout: 5))
                reveal(app.buttons["createOtherRole"], in: app); app.buttons["createOtherRole"].tap()
            }
            let name = app.textFields["playerName"]; XCTAssertTrue(name.waitForExistence(timeout: 5)); name.tap(); name.typeText(pitcher ? "CustomPitch" : "CustomBat")
            if app.buttons["입력 완료"].exists { app.buttons["입력 완료"].tap() }
            reveal(app.buttons["randomSchool"], in: app); app.buttons["randomSchool"].tap()
            app.buttons["creationSection-abilities"].tap()
            reveal(app.buttons["archetype-custom"], in: app); app.buttons["archetype-custom"].tap()
            XCTAssertTrue(app.buttons["archetype-custom"].isSelected)
            let kind = pitcher ? "velocity" : "contact"
            let minus = app.buttons["allocation-" + kind + "-minus"]
            reveal(minus, in: app); minus.tap()
            reveal(app.staticTexts["allocationRemaining"], in: app)
            XCTAssertEqual(app.staticTexts["allocationRemaining"].label, pitcher ? "남은 1 / 459점" : "남은 1 / 388점")
            app.buttons["creationSection-review"].tap()
            XCTAssertTrue(app.staticTexts["creationError"].waitForExistence(timeout: 5))
            XCTAssertFalse(app.buttons["createPlayer"].exists)
            let mental = app.buttons["allocation-mental-plus"]; reveal(mental, in: app); mental.tap()
            XCTAssertFalse(mental.isEnabled)
            reveal(app.staticTexts["allocationRemaining"], in: app)
            XCTAssertEqual(app.staticTexts["allocationRemaining"].label, pitcher ? "남은 0 / 459점" : "남은 0 / 388점")
            let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = pitcher ? "Custom pitcher allocation large" : "Custom batter allocation"; shot.lifetime = .keepAlways; add(shot)
            app.buttons["creationSection-review"].tap()
            reveal(app.buttons["createPlayer"], in: app); XCTAssertTrue(app.buttons["createPlayer"].isEnabled); app.buttons["createPlayer"].tap()
            // Successful persistence is followed by a short presentation-only registration state.
            let registered = app.descendants(matching: .any).matching(identifier: "creationRegistered").firstMatch
            XCTAssertTrue(registered.exists)
            let registration = XCTAttachment(screenshot: app.screenshot()); registration.name = pitcher ? "Pitcher registration" : "Batter registration"; registration.lifetime = .keepAlways; add(registration)
            XCTAssertTrue(app.staticTexts["homePlayerName"].waitForExistence(timeout: 5))
            reveal(app.staticTexts["homeArchetype"], in: app); XCTAssertEqual(app.staticTexts["homeArchetype"].label, "사용자 지정")
            app.terminate(); app.launchArguments = []; app.launch()
            XCTAssertTrue(app.staticTexts["homePlayerName"].waitForExistence(timeout: 5))
            let role = app.buttons[pitcher ? "homeRole-pitcher" : "homeRole-batter"]
            if role.exists { reveal(role, in: app); role.tap() }
            reveal(app.staticTexts["homeArchetype"], in: app); XCTAssertEqual(app.staticTexts["homeArchetype"].label, "사용자 지정")
            reveal(app.staticTexts["homePlayerName"], in: app)
        }
    }

    @MainActor func testCreationBoardSelectionsAndPersistence() throws {
        let app = XCUIApplication(); app.launch()
        XCTAssertTrue(app.textFields["playerName"].waitForExistence(timeout: 10))
        let top = XCTAttachment(screenshot: app.screenshot()); top.name = "Creation batter board"; top.lifetime = .keepAlways; add(top)
        app.buttons["role-pitcher"].tap()
        XCTAssertTrue(app.buttons["hand-right"].isSelected)
        XCTAssertFalse(app.buttons["position-SS"].exists)
        app.buttons["role-batter"].tap()
        XCTAssertTrue(app.buttons["position-CF"].isSelected)
        reveal(app.buttons["schoolPicker"], in: app); app.buttons["schoolPicker"].tap()
        XCTAssertTrue(app.textFields["schoolSearch"].waitForExistence(timeout: 3))
        app.buttons["닫기"].tap()
        XCTAssertTrue(app.buttons["schoolPicker"].waitForExistence(timeout: 3))
        app.buttons["creationNext-information"].tap()
        reveal(app.staticTexts["creationError"], in: app)
        XCTAssertTrue(app.staticTexts["creationError"].exists)
        reveal(app.textFields["playerName"], in: app)
        app.textFields["playerName"].tap(); app.textFields["playerName"].typeText("BoardBatter")
        XCTAssertFalse(app.staticTexts["creationError"].exists)
        app.buttons["입력 완료"].tap()
        let number = app.textFields["jerseyNumber"]; number.doubleTap(); number.typeText("27"); XCTAssertEqual(number.value as? String, "27")
        app.buttons["입력 완료"].tap()
        reveal(app.buttons["position-SS"], in: app); app.buttons["position-SS"].tap()
        XCTAssertTrue(app.buttons["position-SS"].isSelected)
        reveal(app.buttons["schoolPicker"], in: app); app.buttons["schoolPicker"].tap()
        let search = app.textFields["schoolSearch"]
        XCTAssertTrue(search.waitForExistence(timeout: 3)); search.tap(); search.typeText("zzzz")
        XCTAssertTrue(app.staticTexts["schoolSearchEmpty"].waitForExistence(timeout: 3))
        app.buttons["검색 지우기"].tap(); app.buttons["검색 완료"].tap()
        let schools = XCTAttachment(screenshot: app.screenshot()); schools.name = "Creation school board"; schools.lifetime = .keepAlways; add(schools)
        XCTAssertTrue(app.buttons["hs-ref-001"].waitForExistence(timeout: 3)); app.buttons["hs-ref-001"].tap()
        app.buttons["creationSection-abilities"].tap()
        reveal(app.buttons["archetype-slugger"], in: app); app.buttons["archetype-slugger"].tap()
        XCTAssertTrue(app.staticTexts["archetypePreviewTitle"].label.contains("장타형"))
        configureMotionStyle(app)
        for (tab, id) in [("hair", "hairStyle-2"), ("expression", "expression-2")] {
            let section = app.buttons["appearanceTab-" + tab]
            reveal(section, in: app); section.tap()
            let option = app.buttons[id]
            reveal(option, in: app); option.tap(); XCTAssertTrue(option.isSelected)
        }
        let appearance = XCTAttachment(screenshot: app.screenshot()); appearance.name = "Creation appearance board"; appearance.lifetime = .keepAlways; add(appearance)
        app.buttons["creationSection-review"].tap()
        reveal(app.buttons["createPlayer"], in: app); app.buttons["createPlayer"].tap()
        XCTAssertTrue(app.staticTexts["homePlayerName"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["homePlayerName"].label, "BoardBatter  #27")
        XCTAssertTrue(app.staticTexts["homeSchool"].label.contains("경기고"))
        XCTAssertTrue(app.staticTexts["homeAge"].label.contains("유격수"))
        XCTAssertTrue(app.staticTexts["homeArchetype"].label.contains("장타형"))
        let day = app.staticTexts["calendarDate"].label, fatigue = app.staticTexts["homeFatigue"].label
        reveal(app.buttons["createOtherRole"], in: app); app.buttons["createOtherRole"].tap()
        XCTAssertTrue(app.textFields["playerName"].waitForExistence(timeout: 3))
        XCTAssertFalse(app.buttons["role-batter"].exists)
        app.buttons["닫기"].tap()
        XCTAssertEqual(app.staticTexts["calendarDate"].label, day)
        XCTAssertEqual(app.staticTexts["homeFatigue"].label, fatigue)
        app.terminate(); app.launchArguments = ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]; app.launch()
        XCTAssertTrue(app.staticTexts["homePlayerName"].waitForExistence(timeout: 5))
        reveal(app.buttons["createOtherRole"], in: app); app.buttons["createOtherRole"].tap()
        let pitcherName = app.textFields["playerName"]
        XCTAssertTrue(pitcherName.waitForExistence(timeout: 3)); pitcherName.tap(); pitcherName.typeText("BoardPitcher"); app.buttons["입력 완료"].tap()
        reveal(app.buttons["hand-left"], in: app); app.buttons["hand-left"].tap()
        XCTAssertTrue(app.buttons["hand-left"].isSelected)
        let window = app.windows.firstMatch.frame
        XCTAssertGreaterThanOrEqual(app.buttons["hand-left"].frame.minX, window.minX)
        XCTAssertLessThanOrEqual(app.buttons["hand-left"].frame.maxX, window.maxX)
        let large = XCTAttachment(screenshot: app.screenshot()); large.name = "Creation pitcher large text"; large.lifetime = .keepAlways; add(large)
        reveal(app.buttons["randomSchool"], in: app); app.buttons["randomSchool"].tap()
        app.buttons["creationSection-abilities"].tap()
        reveal(app.buttons["archetype-endurance"], in: app); app.buttons["archetype-endurance"].tap()
        XCTAssertTrue(app.buttons["archetype-endurance"].isSelected)
        app.buttons["creationSection-review"].tap()
        reveal(app.buttons["createPlayer"], in: app); app.buttons["createPlayer"].tap()
        XCTAssertTrue(app.staticTexts["homePlayerName"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["homePlayerName"].label.contains("BoardPitcher"))
        XCTAssertTrue(app.staticTexts["homeArchetype"].label.contains("지구력형"))
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "좌투")).firstMatch.exists)
        app.terminate(); app.launchArguments = []; app.launch()
        XCTAssertTrue(app.staticTexts["homePlayerName"].waitForExistence(timeout: 5))
        reveal(app.buttons["homeRole-batter"], in: app); app.buttons["homeRole-batter"].tap()
        XCTAssertEqual(app.staticTexts["homePlayerName"].label, "BoardBatter  #27")
        XCTAssertEqual(app.staticTexts["calendarDate"].label, day)
        XCTAssertEqual(app.staticTexts["homeFatigue"].label, fatigue)
        XCTAssertFalse(app.buttons["createOtherRole"].exists)
    }

    @MainActor func testTrainingLargeTextNavigation() throws {
        let app = XCUIApplication(); app.launch()
        createDashboardSample(app, name: "ScrollBatter")
        reveal(app.buttons["createOtherRole"], in: app); app.buttons["createOtherRole"].tap()
        createDashboardSample(app, name: "ScrollPitch")
        reveal(app.buttons["openTraining"], in: app); app.buttons["openTraining"].tap()
        app.buttons["startTraining"].tap()
        checkLargeTraining(app, name: "pitch role restore", pitcher: true)
    }

    @MainActor func testTrainingSessionCoachingLargeTextAndResume() throws {
        let app = XCUIApplication(); app.launch()
        app.buttons["role-pitcher"].tap(); createDashboardSample(app, name: "SessionPitch")
        let day = app.staticTexts["calendarDate"].label
        let fatigue = app.staticTexts["homeFatigue"].label
        reveal(app.buttons["openTraining"], in: app); app.buttons["openTraining"].tap()
        app.buttons["startTraining"].tap()
        app.terminate()
        app.launchArguments = ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        reveal(app.buttons["openTraining"], in: app); app.buttons["openTraining"].tap()
        let jump = app.buttons["trainingJumpControls"]; reveal(jump, in: app); jump.tap()
        let attempt = app.buttons["trainingAttempt"]; reveal(attempt, in: app); attempt.tap(); attempt.tap()
        let next = app.buttons["trainingNext"]; XCTAssertTrue(next.waitForExistence(timeout: 8))
        reveal(next, in: app)
        XCTAssertTrue(next.isHittable)
        let window = app.windows.firstMatch.frame
        XCTAssertGreaterThanOrEqual(next.frame.minX, window.minX)
        XCTAssertLessThanOrEqual(next.frame.maxX, window.maxX)
        let coach = app.descendants(matching: .any).matching(identifier: "trainingCoach").firstMatch
        reveal(coach, in: app); XCTAssertTrue(coach.exists)
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "Session coaching accessibility XXXL"; shot.lifetime = .keepAlways; add(shot)
        app.terminate(); app.launchArguments = []; app.launch()
        XCTAssertEqual(app.staticTexts["calendarDate"].label, day)
        XCTAssertEqual(app.staticTexts["homeFatigue"].label, fatigue)
        reveal(app.buttons["openTraining"], in: app)
        XCTAssertTrue(app.buttons["openTraining"].label.contains("1/5")); app.buttons["openTraining"].tap()
        XCTAssertTrue(app.staticTexts["1 / 5"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["trainingNext"].exists)
    }

    @MainActor private func createDashboardSample(_ app: XCUIApplication, name: String, motionStyle: Bool = false) {
        let field = app.textFields["playerName"]
        XCTAssertTrue(field.waitForExistence(timeout: 5)); field.tap(); field.typeText(name)
        if app.buttons["입력 완료"].exists { app.buttons["입력 완료"].tap() }
        reveal(app.buttons["randomSchool"], in: app); app.buttons["randomSchool"].tap()
        if motionStyle { configureMotionStyle(app) }
        app.buttons["creationSection-review"].tap()
        reveal(app.buttons["createPlayer"], in: app); app.buttons["createPlayer"].tap()
        XCTAssertTrue(app.staticTexts["homePlayerName"].waitForExistence(timeout: 5))
        let created = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", name), object: app.staticTexts["homePlayerName"])
        XCTAssertEqual(XCTWaiter.wait(for: [created], timeout: 5), .completed)
    }
    @MainActor private func configureMotionStyle(_ app: XCUIApplication) {
        app.buttons["creationSection-appearance"].tap()
        let colors = app.buttons["appearanceTab-colors"]
        reveal(colors, in: app); colors.tap()
        for id in ["appearanceColor-skin-3", "appearanceColor-hair-2"] {
            let color = app.buttons[id]
            reveal(color, in: app); color.tap(); XCTAssertTrue(color.isSelected)
        }
    }
    @MainActor func testHomeDashboardBothRolesAndLargeText() throws {
        let app = XCUIApplication(); app.launch()
        if app.textFields["playerName"].waitForExistence(timeout: 2) { createDashboardSample(app, name: "HomeBatter") }
        if !app.buttons["homeRole-pitcher"].exists {
            reveal(app.buttons["createOtherRole"], in: app); app.buttons["createOtherRole"].tap()
            createDashboardSample(app, name: "HomePitcher")
        }
        var savedDates = [String: String](), savedFatigue = [String: String]()
        for role in ["batter", "pitcher"] {
            reveal(app.buttons["homeRole-" + role], in: app); app.buttons["homeRole-" + role].tap()
            let window = app.windows.firstMatch.frame
            for id in ["openTraining", "restToday", "advanceDay"] {
                let button = app.buttons[id]
                XCTAssertTrue(button.isHittable, id)
                XCTAssertGreaterThanOrEqual(button.frame.minX, window.minX)
                XCTAssertLessThanOrEqual(button.frame.maxX, window.maxX)
                XCTAssertLessThanOrEqual(button.frame.maxY, window.maxY)
            }
            savedDates[role] = app.staticTexts["calendarDate"].label
            savedFatigue[role] = app.staticTexts["homeFatigue"].label
            let first = XCTAttachment(screenshot: app.screenshot()); first.name = "Native home top " + role; first.lifetime = .keepAlways; add(first)
            reveal(app.buttons["homeAbilityDetails"], in: app)
            XCTAssertEqual(app.buttons["homeAbilityDetails"].value as? String, "접힘")
            let graph = XCTAttachment(screenshot: app.screenshot()); graph.name = "Native home graph " + role; graph.lifetime = .keepAlways; add(graph)
            expandHomeDetails("homeAbilityDetails", in: app)
            let value = app.descendants(matching: .any).matching(identifier: role == "batter" ? "homeContact" : "homeVelocity").firstMatch
            reveal(value, in: app); XCTAssertTrue(value.exists)
            reveal(app.buttons["homeAbilityDetails"], in: app); app.buttons["homeAbilityDetails"].tap()
            reveal(app.buttons["traitDetails"], in: app)
            XCTAssertTrue(app.buttons["traitDetails"].isHittable)
            expandHomeDetails("traitDetails", in: app)
            XCTAssertEqual(app.otherElements.matching(NSPredicate(format: "identifier BEGINSWITH %@", "traitCard-")).count, 3)
            app.navigationBars.buttons.element(boundBy: 0).tap()
            XCTAssertEqual(app.staticTexts["calendarDate"].label, savedDates[role])
            XCTAssertEqual(app.staticTexts["homeFatigue"].label, savedFatigue[role])
        }
        app.terminate()
        app.launchArguments = ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        XCTAssertTrue(app.staticTexts["homePlayerName"].waitForExistence(timeout: 5))
        for role in ["batter", "pitcher"] {
            revealFit(app.buttons["homeRole-" + role], in: app); app.buttons["homeRole-" + role].tap()
            let details = app.buttons["homeAbilityDetails"]
            revealFit(details, in: app); XCTAssertTrue(details.isHittable)
            if details.value as? String == "접힘" { details.tap() }
            let value = app.descendants(matching: .any).matching(identifier: role == "batter" ? "homeContact" : "homeVelocity").firstMatch
            revealFit(value, in: app); XCTAssertTrue(value.isHittable)
            let window = app.windows.firstMatch.frame
            XCTAssertGreaterThanOrEqual(value.frame.minX, window.minX)
            XCTAssertLessThanOrEqual(value.frame.maxX, window.maxX)
            let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "Native home large text " + role; shot.lifetime = .keepAlways; add(shot)
            XCTAssertEqual(app.staticTexts["calendarDate"].label, savedDates[role])
            XCTAssertEqual(app.staticTexts["homeFatigue"].label, savedFatigue[role])
        }
        app.terminate(); app.launchArguments = []; app.launch()
    }
}

extension CareerFlowTests {
    @MainActor func testAnnualLeagueBothRolesActualResultsDateAdvanceAndReload() throws {
        let app=XCUIApplication();app.launch()
        for pitcher in [false,true] {
            if pitcher {reveal(app.buttons["createOtherRole"],in:app);app.buttons["createOtherRole"].tap()}
            createDashboardSample(app,name:pitcher ? "LeaguePitch":"LeagueBat")
            reveal(app.buttons["openAnnualLeague"],in:app);app.buttons["openAnnualLeague"].tap()
            XCTAssertTrue(app.staticTexts["leagueProgress"].waitForExistence(timeout:5))
            XCTAssertTrue(app.staticTexts["leagueProgress"].label.contains("완료 0 / 대상 90"))
            let own=app.descendants(matching:.any).matching(identifier:"leagueOwnStanding").firstMatch
            XCTAssertTrue(own.label.contains("0경기"));XCTAssertTrue(app.staticTexts["leagueEmpty"].exists)
            app.navigationBars.buttons.element(boundBy:0).tap()
            reveal(app.buttons["restToday"],in:app);app.buttons["restToday"].tap()
            reveal(app.buttons["openCareerGame"],in:app);openCareerGame(in:app)
            XCTAssertTrue(app.buttons["gameAutomatic"].waitForExistence(timeout:5));app.buttons["gameAutomatic"].tap();app.buttons["진행하고 결과 저장"].tap()
            XCTAssertTrue(app.staticTexts["careerGameFinished"].waitForExistence(timeout:8))
            reveal(app.buttons["gameReturnHome"],in:app);app.buttons["gameReturnHome"].tap()
            reveal(app.staticTexts["homeLeagueRecord"],in:app)
            let home=app.staticTexts["homeLeagueRecord"].label;XCTAssertTrue(home.contains("1경기"))
            let seasonHome = app.descendants(matching: .any).matching(identifier: "homeSeasonTotals").firstMatch
            reveal(seasonHome, in: app); XCTAssertTrue(seasonHome.label.contains("1경기"))
            let homeTotals = seasonHome.label
            app.buttons["openSeasonSummary"].tap()
            XCTAssertTrue(app.staticTexts["seasonProgress"].waitForExistence(timeout: 5))
            XCTAssertTrue(app.staticTexts["seasonProgress"].label.contains("완료 1 / 대상 90"))
            XCTAssertFalse(app.staticTexts["seasonChampion"].exists)
            XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "seasonTotals").firstMatch.label, homeTotals)
            app.navigationBars.buttons.element(boundBy: 0).tap()
            app.buttons["openAnnualLeague"].tap()
            XCTAssertTrue(app.staticTexts["leagueProgress"].waitForExistence(timeout:5));XCTAssertTrue(app.staticTexts["leagueProgress"].label.contains("완료 1 / 대상 90"))
            let actual=app.descendants(matching:.any).matching(identifier:"leagueOwnStanding").firstMatch.label
            let shot=XCTAttachment(screenshot:app.screenshot());shot.name=pitcher ? "League pitcher actual result":"League batter actual result";shot.lifetime = .keepAlways;add(shot)
            app.navigationBars.buttons.element(boundBy:0).tap()
            app.terminate();app.launch()
            selectLeagueRole(app,pitcher:pitcher)
            XCTAssertEqual(app.staticTexts["calendarDate"].label,"2026-04-01")
            reveal(app.staticTexts["homeLeagueRecord"],in:app);XCTAssertEqual(app.staticTexts["homeLeagueRecord"].label,home)
            reveal(app.buttons["advanceDay"],in:app);app.buttons["advanceDay"].tap()
            let changed=XCTNSPredicateExpectation(predicate:NSPredicate(format:"label == %@","2026-04-02"),object:app.staticTexts["calendarDate"])
            XCTAssertEqual(XCTWaiter.wait(for:[changed],timeout:5),.completed)
            let fatigue=app.staticTexts["homeFatigue"].label
            reveal(app.buttons["openAnnualLeague"],in:app);app.buttons["openAnnualLeague"].tap()
            XCTAssertTrue(app.staticTexts["leagueProgress"].waitForExistence(timeout:5));XCTAssertTrue(app.staticTexts["leagueProgress"].label.contains("완료 3 / 대상 90"))
            let afterOwn=app.descendants(matching:.any).matching(identifier:"leagueOwnStanding").firstMatch.label
            XCTAssertEqual(afterOwn.components(separatedBy:" · ").first,actual.components(separatedBy:" · ").first)
            XCTAssertEqual(Array(afterOwn.components(separatedBy:" · ").suffix(2)),Array(actual.components(separatedBy:" · ").suffix(2)))
            let rows=app.descendants(matching:.any).matching(NSPredicate(format:"identifier BEGINSWITH %@","leagueStanding-")).allElementsBoundByIndex
            XCTAssertEqual(rows.count,5)
            for row in rows {XCTAssertGreaterThanOrEqual(row.frame.minX,0);XCTAssertLessThanOrEqual(row.frame.maxX,app.windows.firstMatch.frame.maxX)}
            let after=XCTAttachment(screenshot:app.screenshot());after.name=pitcher ? "League pitcher other teams completed":"League batter other teams completed";after.lifetime = .keepAlways;add(after)
            app.terminate();app.launchArguments=["-UIPreferredContentSizeCategoryName","UICTContentSizeCategoryAccessibilityXXXL"];app.launch()
            selectLeagueRole(app,pitcher:pitcher)
            reveal(app.buttons["openAnnualLeague"],in:app);app.buttons["openAnnualLeague"].tap()
            XCTAssertTrue(app.staticTexts["leagueProgress"].waitForExistence(timeout:5));XCTAssertTrue(app.staticTexts["leagueProgress"].label.contains("완료 3 / 대상 90"))
            let largeOwn=app.descendants(matching:.any).matching(identifier:"leagueOwnStanding").firstMatch
            reveal(largeOwn,in:app);XCTAssertEqual(largeOwn.label,afterOwn)
            let large=XCTAttachment(screenshot:app.screenshot());large.name=pitcher ? "League pitcher accessibility text":"League batter accessibility text";large.lifetime = .keepAlways;add(large)
            app.terminate();app.launchArguments=[];app.launch()
            selectLeagueRole(app,pitcher:pitcher)
            reveal(app.staticTexts["homeFatigue"],in:app);XCTAssertEqual(app.staticTexts["homeFatigue"].label,fatigue)
        }
    }
}

extension CareerFlowTests {
    @MainActor private func selectLeagueRole(_ app:XCUIApplication,pitcher:Bool) {
        XCTAssertTrue(app.staticTexts["homePlayerName"].waitForExistence(timeout:5))
        let button=app.buttons[pitcher ? "homeRole-pitcher":"homeRole-batter"]
        if button.exists {reveal(button,in:app);button.tap()}
        let selected=XCTNSPredicateExpectation(predicate:NSPredicate(format:"label CONTAINS %@",pitcher ? "LeaguePitch":"LeagueBat"),object:app.staticTexts["homePlayerName"])
        XCTAssertEqual(XCTWaiter.wait(for:[selected],timeout:5),.completed)
    }
}

extension CareerFlowTests {
    @MainActor func testSeasonFinalBothRolesAndLargeTextIsolatedRealLedger() throws {
        let app = XCUIApplication(); app.launchArguments = ["-season-summary-verification"]; app.launch()
        XCTAssertTrue(app.staticTexts["homePlayerName"].waitForExistence(timeout: 40))
        for pitcher in [false, true] {
            reveal(app.buttons[pitcher ? "homeRole-pitcher" : "homeRole-batter"], in: app)
            app.buttons[pitcher ? "homeRole-pitcher" : "homeRole-batter"].tap()
            XCTAssertTrue(app.staticTexts["homePlayerName"].label.contains(pitcher ? "SeasonPitch" : "SeasonBat"))
            let date = app.staticTexts["calendarDate"].label, fatigue = app.staticTexts["homeFatigue"].label
            reveal(app.buttons["openSeasonSummary"], in: app); app.buttons["openSeasonSummary"].tap()
            XCTAssertTrue(app.staticTexts["seasonChampion"].waitForExistence(timeout: 5))
            XCTAssertFalse(app.staticTexts["seasonChampion"].label.isEmpty)
            XCTAssertTrue(app.staticTexts["seasonProgress"].label.contains("90경기 확정"))
            let stats = app.descendants(matching: .any).matching(identifier: "seasonTotals").firstMatch
            reveal(stats, in: app); XCTAssertTrue(stats.label.contains(pitcher ? "6경기" : "30경기"))
            XCTAssertFalse(stats.label.contains("ERA"))
            let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = pitcher ? "Season final pitcher" : "Season final batter"; shot.lifetime = .keepAlways; add(shot)
            let rows = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "seasonStanding-")).allElementsBoundByIndex
            XCTAssertEqual(rows.count, 6)
            for row in rows { reveal(row, in: app); XCTAssertTrue(row.label.contains("30경기")); XCTAssertLessThanOrEqual(row.frame.maxX, app.windows.firstMatch.frame.maxX) }
            app.navigationBars.buttons.element(boundBy: 0).tap()
            XCTAssertEqual(app.staticTexts["calendarDate"].label, date); XCTAssertEqual(app.staticTexts["homeFatigue"].label, fatigue)
        }
        app.terminate(); app.launchArguments = ["-season-summary-verification", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]; app.launch()
        XCTAssertTrue(app.staticTexts["homePlayerName"].waitForExistence(timeout: 40))
        for pitcher in [false, true] {
            reveal(app.buttons[pitcher ? "homeRole-pitcher" : "homeRole-batter"], in: app); app.buttons[pitcher ? "homeRole-pitcher" : "homeRole-batter"].tap()
            reveal(app.buttons["openSeasonSummary"], in: app); app.buttons["openSeasonSummary"].tap()
            XCTAssertTrue(app.staticTexts["seasonChampion"].waitForExistence(timeout: 5))
            let stats = app.descendants(matching: .any).matching(identifier: "seasonTotals").firstMatch
            reveal(stats, in: app); XCTAssertTrue(stats.label.contains(pitcher ? "6경기" : "30경기"))
            let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = pitcher ? "Season large pitcher" : "Season large batter"; shot.lifetime = .keepAlways; add(shot)
            XCTAssertLessThanOrEqual(stats.frame.maxX, app.windows.firstMatch.frame.maxX)
            app.navigationBars.buttons.element(boundBy: 0).tap()
        }
    }
}

extension CareerFlowTests {
    @MainActor private func openOffseasonRole(_ app: XCUIApplication, pitcher: Bool) {
        XCTAssertTrue(app.staticTexts["homePlayerName"].waitForExistence(timeout: 40))
        let role = app.buttons[pitcher ? "homeRole-pitcher" : "homeRole-batter"]
        reveal(role, in: app); role.tap()
        XCTAssertTrue(app.staticTexts["homePlayerName"].label.contains(pitcher ? "SeasonPitch" : "SeasonBat"))
        reveal(app.buttons["openSeasonSummary"], in: app); app.buttons["openSeasonSummary"].tap()
        XCTAssertTrue(app.staticTexts["seasonChampion"].waitForExistence(timeout: 5))
    }
    @MainActor func testOffseasonBothRolesOpeningDiskResumeAndPastFinalUnchanged() throws {
        let app = XCUIApplication(); app.launchArguments = ["-offseason-verification"]; app.launch()
        for pitcher in [false, true] {
            openOffseasonRole(app, pitcher: pitcher)
            let champion = app.staticTexts["seasonChampion"].label
            let stats = app.descendants(matching: .any).matching(identifier: "seasonTotals").firstMatch.label
            for (index, date) in ["2026-10-23", "2026-11-22", "2026-12-22", "2027-01-21", "2027-02-20", "2027-03-22", "2027-03-31"].enumerated() {
                let next = app.buttons["advanceOffseason"]; reveal(next, in: app); XCTAssertTrue(next.isEnabled); next.tap()
                let dates = app.staticTexts["offseasonDates"]
                let arrived = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label BEGINSWITH %@", date), object: dates)
                XCTAssertEqual(XCTWaiter.wait(for: [arrived], timeout: 10), .completed)
                let settled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: app.otherElements["careerTransition"])
                XCTAssertEqual(XCTWaiter.wait(for: [settled], timeout: 10), .completed)
                if index == 3 {
                    app.terminate(); app.launch(); openOffseasonRole(app, pitcher: pitcher)
                    reveal(app.staticTexts["offseasonDates"], in: app)
                    XCTAssertTrue(app.staticTexts["offseasonDates"].label.hasPrefix(date))
                    let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = pitcher ? "Offseason pitcher year resume" : "Offseason batter year resume"; shot.lifetime = .keepAlways; add(shot)
                }
            }
            XCTAssertTrue(app.staticTexts["offseasonAge"].label.contains("16세 → 17세"))
            reveal(app.buttons["advanceOffseason"], in: app); app.buttons["advanceOffseason"].tap()
            XCTAssertTrue(app.buttons["확인하고 계속 진행"].waitForExistence(timeout: 5)); app.buttons["확인하고 계속 진행"].tap()
            XCTAssertTrue(app.staticTexts["offseasonUnavailable"].waitForExistence(timeout: 10))
            XCTAssertFalse(app.buttons["advanceOffseason"].exists)
            XCTAssertEqual(app.staticTexts["seasonChampion"].label, champion)
            XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "seasonTotals").firstMatch.label, stats)
            reveal(app.buttons["offseasonReturnHome"], in: app); app.buttons["offseasonReturnHome"].tap()
            XCTAssertTrue(app.staticTexts["calendarDate"].waitForExistence(timeout: 5)); XCTAssertEqual(app.staticTexts["calendarDate"].label, "2027-04-01")
            XCTAssertTrue(app.staticTexts["homeAge"].label.contains("17세 / 고2")); XCTAssertTrue(app.staticTexts["homeFatigue"].label.contains("피로 0 / 100"))
            XCTAssertTrue(app.staticTexts["calendarAction"].label.contains("미사용")); XCTAssertTrue(app.staticTexts["todaySchedule"].label.hasPrefix("1 / 30차전"))
            let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = pitcher ? "Offseason pitcher opening home" : "Offseason batter opening home"; shot.lifetime = .keepAlways; add(shot)
            app.terminate(); app.launch(); openOffseasonRoleAfterOpening(app, pitcher: pitcher)
            let previous = app.buttons["seasonPreviousYear"]; reveal(previous, in: app); previous.tap()
            XCTAssertTrue(app.staticTexts["seasonChampion"].waitForExistence(timeout: 5)); XCTAssertEqual(app.staticTexts["seasonChampion"].label, champion)
            XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "seasonTotals").firstMatch.label, stats)
            XCTAssertFalse(app.buttons["advanceOffseason"].exists)
            app.navigationBars.buttons.element(boundBy: 0).tap()
        }
    }
    @MainActor private func openOffseasonRoleAfterOpening(_ app: XCUIApplication, pitcher: Bool) {
        XCTAssertTrue(app.staticTexts["homePlayerName"].waitForExistence(timeout: 5))
        let role = app.buttons[pitcher ? "homeRole-pitcher" : "homeRole-batter"]; reveal(role, in: app); role.tap()
        XCTAssertEqual(app.staticTexts["calendarDate"].label, "2027-04-01")
        reveal(app.buttons["openSeasonSummary"], in: app); app.buttons["openSeasonSummary"].tap()
        XCTAssertTrue(app.staticTexts["seasonProgress"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["seasonProgress"].label.contains("완료 0 / 대상 90"))
    }
}

extension CareerFlowTests {
    @MainActor func testOffseasonLargeTextBothRolesThirtyDayControlsAndSummary() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-season-summary-verification", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        for pitcher in [false, true] {
            openOffseasonRole(app, pitcher: pitcher)
            let next = app.buttons["advanceOffseason"]; reveal(next, in: app)
            XCTAssertTrue(next.isHittable); XCTAssertGreaterThanOrEqual(next.frame.height, 44)
            XCTAssertGreaterThanOrEqual(next.frame.minX, 0); XCTAssertLessThanOrEqual(next.frame.maxX, app.windows.firstMatch.frame.maxX)
            let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = pitcher ? "Offseason large pitcher controls" : "Offseason large batter controls"; shot.lifetime = .keepAlways; add(shot)
            next.tap()
            let arrived = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label BEGINSWITH %@", "2026-10-23"), object: app.staticTexts["offseasonDates"])
            XCTAssertEqual(XCTWaiter.wait(for: [arrived], timeout: 15), .completed)
            let settled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: app.otherElements["careerTransition"])
            XCTAssertEqual(XCTWaiter.wait(for: [settled], timeout: 10), .completed)
            reveal(app.staticTexts["offseasonSummary"], in: app)
            XCTAssertTrue(app.staticTexts["offseasonSummary"].label.contains("30일 진행"))
            app.navigationBars.buttons.element(boundBy: 0).tap()
            XCTAssertEqual(app.staticTexts["calendarDate"].label, "2026-10-23")
        }
    }
}

extension CareerFlowTests {
    @MainActor func testMatchAbilityGrowthBothRolesResultHomeResumeAndAnnualBudget() throws {
        let app = XCUIApplication(); app.launch()
        for pitcher in [false,true] {
            if pitcher { reveal(app.buttons["createOtherRole"],in:app); app.buttons["createOtherRole"].tap() }
            createDashboardSample(app,name:pitcher ? "GrowthPitch" : "GrowthBat")
            let date = app.staticTexts["calendarDate"].label
            reveal(app.buttons["restToday"],in:app); app.buttons["restToday"].tap()
            reveal(app.buttons["openCareerGame"],in:app); openCareerGame(in:app)
            let primary = app.buttons[pitcher ? "gamePitch" : "requestGamePitch"]
            XCTAssertTrue(primary.waitForExistence(timeout:5)); primary.tap()
            if pitcher { app.buttons["gameRelease"].tap() }
            else { XCTAssertTrue(app.buttons["gameHit"].waitForExistence(timeout:2)); app.buttons["gameHit"].tap() }
            waitForEnabled(app.buttons["gameAutomatic"],timeout:15)
            app.terminate(); app.launch()
            XCTAssertTrue(app.staticTexts["homePlayerName"].waitForExistence(timeout:5))
            let role = app.buttons[pitcher ? "homeRole-pitcher" : "homeRole-batter"]
            if role.exists { reveal(role,in:app); role.tap() }
            reveal(app.buttons["openCareerGame"],in:app)
            XCTAssertTrue(app.buttons["openCareerGame"].label.contains("이어하기")); openCareerGame(in:app)
            app.buttons["gameAutomatic"].tap(); app.buttons["진행하고 결과 저장"].tap()
            XCTAssertTrue(app.staticTexts["careerGameFinished"].waitForExistence(timeout:8))
            let xp = app.staticTexts["gameAbilityXP"]; reveal(xp,in:app)
            let awarded = xp.label
            XCTAssertTrue(awarded.contains("경험 XP +")); XCTAssertNotEqual(awarded,"경험 XP +0.0")
            let rowID = pitcher ? "control" : "discipline"
            let row = app.descendants(matching:.any).matching(identifier:"gameAbilityGrowth-" + rowID).firstMatch
            reveal(row,in:app); XCTAssertTrue(row.exists)
            let rowLabel = row.label
            XCTAssertFalse(app.staticTexts["gameAnnualAbilityXP"].label.contains("2,026"))
            let shot = XCTAttachment(screenshot:app.screenshot()); shot.name = pitcher ? "Pitcher match ability growth" : "Batter match ability growth"; shot.lifetime = .keepAlways; add(shot)
            reveal(app.buttons["gameReturnHome"],in:app); app.buttons["gameReturnHome"].tap()
            reveal(app.staticTexts["homeAbilityXP"],in:app)
            XCTAssertEqual(app.staticTexts["homeAbilityXP"].label,awarded)
            app.buttons["homeMatchGrowthDetails"].tap()
            let homeRow = app.descendants(matching:.any).matching(identifier:"homeRecentAbilityGrowth-" + rowID).firstMatch
            reveal(homeRow,in:app); XCTAssertEqual(homeRow.label,rowLabel)
            reveal(app.buttons["homeMatchGrowthDetails"],in:app); app.buttons["homeMatchGrowthDetails"].tap()
            let budget = app.staticTexts["homeAnnualAbilityBudget"].label
            let homeShot = XCTAttachment(screenshot:app.screenshot()); homeShot.name = pitcher ? "Pitcher home growth summary" : "Batter home growth summary"; homeShot.lifetime = .keepAlways; add(homeShot)
            let fatigue = app.staticTexts["homeFatigue"].label
            XCTAssertEqual(app.staticTexts["calendarDate"].label,date)
            app.terminate(); app.launchArguments = ["-UIPreferredContentSizeCategoryName","UICTContentSizeCategoryAccessibilityXXXL"]; app.launch()
            let restoredRole = app.buttons[pitcher ? "homeRole-pitcher" : "homeRole-batter"]
            if restoredRole.exists { reveal(restoredRole,in:app); restoredRole.tap() }
            reveal(app.staticTexts["homeAbilityXP"],in:app); XCTAssertEqual(app.staticTexts["homeAbilityXP"].label,awarded)
            XCTAssertEqual(app.staticTexts["homeAnnualAbilityBudget"].label,budget)
            reveal(app.buttons["openCareerGame"],in:app); openCareerGame(in:app)
            let reopened = app.descendants(matching:.any).matching(identifier:"gameAbilityGrowth-" + rowID).firstMatch
            reveal(reopened,in:app); XCTAssertEqual(reopened.label,rowLabel)
            let large = XCTAttachment(screenshot:app.screenshot()); large.name = pitcher ? "Pitcher growth accessibility XXXL" : "Batter growth accessibility XXXL"; large.lifetime = .keepAlways; add(large)
            reveal(app.buttons["gameReturnHome"],in:app); app.buttons["gameReturnHome"].tap()
            XCTAssertEqual(app.staticTexts["homeFatigue"].label,fatigue)
            app.terminate(); app.launchArguments = []; app.launch()
            let normalRole = app.buttons[pitcher ? "homeRole-pitcher" : "homeRole-batter"]
            if normalRole.exists { reveal(normalRole,in:app); normalRole.tap() }
            reveal(app.buttons["advanceDay"],in:app); XCTAssertTrue(app.buttons["advanceDay"].isEnabled)
        }
    }
}

extension CareerFlowTests {
    @MainActor func testObservationFrozenBothRolesDiskResumeAndActualGameRemainSeparate() throws {
        let app=XCUIApplication();app.launch()
        for pitcher in [false,true] {
            if pitcher {reveal(app.buttons["createOtherRole"],in:app);app.buttons["createOtherRole"].tap();app.buttons["hand-left"].tap()}
            createDashboardSample(app,name:pitcher ? "ObservePitch":"ObserveBat")
            reveal(app.staticTexts["scoutNextObservation"],in:app)
            XCTAssertTrue(app.staticTexts["scoutNextObservation"].label.contains("2026-04-29"))
            XCTAssertTrue(app.staticTexts["scoutSavedCount"].label.contains("보고서 1건"))
            app.buttons["openSavedScoutingReport"].tap()
            XCTAssertTrue(app.staticTexts["scoutFrozenDate"].waitForExistence(timeout:5))
            revealFit(app.buttons["frozenScoutSection-abilities"], in: app); app.buttons["frozenScoutSection-abilities"].tap()
            let grade=app.staticTexts[pitcher ? "scoutGrade-starter":"scoutGrade-slugger"]
            reveal(grade,in:app);XCTAssertTrue(grade.exists);let score=grade.label
            let image=XCTAttachment(screenshot:app.screenshot());image.name=pitcher ? "Frozen pitcher role grade":"Frozen batter role grade";image.lifetime = .keepAlways;add(image)
            revealFit(app.buttons["frozenScoutSection-records"], in: app); app.buttons["frozenScoutSection-records"].tap()
            reveal(app.staticTexts["scoutFrozenSample"],in:app);XCTAssertTrue(app.staticTexts["scoutFrozenSample"].label.contains("경기 0건"))
            app.navigationBars.buttons.element(boundBy:0).tap()
            reveal(app.buttons["restToday"],in:app);app.buttons["restToday"].tap()
            reveal(app.buttons["openCareerGame"],in:app);openCareerGame(in:app)
            let start=app.buttons[pitcher ? "gamePitch":"requestGamePitch"];XCTAssertTrue(start.waitForExistence(timeout:5));start.tap()
            if pitcher {app.buttons["gameRelease"].tap()} else {XCTAssertTrue(app.buttons["gameHit"].waitForExistence(timeout:2));app.buttons["gameHit"].tap()}
            waitForEnabled(app.buttons["gameAutomatic"],timeout:15)
            app.terminate();app.launch()
            let role=app.buttons[pitcher ? "homeRole-pitcher":"homeRole-batter"]
            if role.exists {reveal(role,in:app);role.tap()}
            reveal(app.buttons["openCareerGame"],in:app);XCTAssertTrue(app.buttons["openCareerGame"].label.contains("이어하기"));openCareerGame(in:app)
            app.buttons["gameAutomatic"].tap();app.buttons["진행하고 결과 저장"].tap()
            XCTAssertTrue(app.staticTexts["careerGameFinished"].waitForExistence(timeout:8))
            reveal(app.buttons["gameReturnHome"],in:app);app.buttons["gameReturnHome"].tap()
            let fatigue=app.staticTexts["homeFatigue"].label,action=app.staticTexts["calendarAction"].label
            reveal(app.buttons["openSavedScoutingReport"],in:app);app.buttons["openSavedScoutingReport"].tap()
            revealFit(app.buttons["frozenScoutSection-abilities"], in: app); app.buttons["frozenScoutSection-abilities"].tap()
            reveal(grade,in:app);XCTAssertEqual(grade.label,score)
            revealFit(app.buttons["frozenScoutSection-records"], in: app); app.buttons["frozenScoutSection-records"].tap()
            reveal(app.staticTexts["scoutFrozenSample"],in:app);XCTAssertTrue(app.staticTexts["scoutFrozenSample"].label.contains("경기 0건"))
            app.navigationBars.buttons.element(boundBy:0).tap()
            reveal(app.buttons["openScoutingReport"],in:app);app.buttons["openScoutingReport"].tap()
            revealFit(app.buttons["currentScoutSection-records"], in: app); app.buttons["currentScoutSection-records"].tap()
            reveal(app.staticTexts["scoutSample-1"],in:app);XCTAssertTrue(app.staticTexts["scoutSample-1"].label.contains(pitcher ? "1등판":"1경기"))
            app.navigationBars.buttons.element(boundBy:0).tap()
            reveal(app.staticTexts["calendarDate"],in:app);XCTAssertEqual(app.staticTexts["calendarDate"].label,"2026-04-01")
            XCTAssertEqual(app.staticTexts["homeFatigue"].label,fatigue);XCTAssertEqual(app.staticTexts["calendarAction"].label,action)
        }
    }
    @MainActor func testObservationSeasonOffseasonBoundaryArchiveAndLargeTextBothRoles() throws {
        let app=XCUIApplication();app.launchArguments=["-season-summary-verification","-UIPreferredContentSizeCategoryName","UICTContentSizeCategoryAccessibilityXXXL"];app.launch()
        XCTAssertTrue(app.staticTexts["homePlayerName"].waitForExistence(timeout:40))
        for pitcher in [false,true] {
            let role=app.buttons[pitcher ? "homeRole-pitcher":"homeRole-batter"];reveal(role,in:app);role.tap()
            reveal(app.staticTexts["scoutSavedPeriod"],in:app)
            XCTAssertTrue(app.staticTexts["scoutSavedPeriod"].label.contains("7차 관찰 · 2026-09-16"))
            XCTAssertTrue(app.staticTexts["scoutSavedCount"].label.contains("보고서 7건"))
            reveal(app.buttons["openSeasonSummary"],in:app);app.buttons["openSeasonSummary"].tap()
            let next=app.buttons["advanceOffseason"];reveal(next,in:app);next.tap()
            let arrived=XCTNSPredicateExpectation(predicate:NSPredicate(format:"label BEGINSWITH %@","2026-10-23"),object:app.staticTexts["offseasonDates"])
            XCTAssertEqual(XCTWaiter.wait(for:[arrived],timeout:20),.completed)
            let settled=XCTNSPredicateExpectation(predicate:NSPredicate(format:"exists == false"),object:app.otherElements["careerTransition"])
            XCTAssertEqual(XCTWaiter.wait(for:[settled],timeout:10),.completed)
            app.navigationBars.buttons.element(boundBy:0).tap()
            reveal(app.staticTexts["scoutSavedPeriod"],in:app)
            XCTAssertTrue(app.staticTexts["scoutSavedPeriod"].label.contains("8차 관찰 · 2026-10-14"))
            XCTAssertTrue(app.staticTexts["scoutSavedCount"].label.contains("보고서 8건"))
            let fatigue=app.staticTexts["homeFatigue"].label
            reveal(app.buttons["openScoutingReport"],in:app);app.buttons["openScoutingReport"].tap()
            revealFit(app.buttons["currentScoutSection-archive"], in: app); app.buttons["currentScoutSection-archive"].tap()
            reveal(app.buttons["scoutHistoryDetails"],in:app);app.buttons["scoutHistoryDetails"].tap()
            reveal(app.buttons["scoutHistory-0"],in:app);app.buttons["scoutHistory-0"].tap()
            XCTAssertTrue(app.staticTexts["scoutFrozenDate"].waitForExistence(timeout:5));XCTAssertTrue(app.staticTexts["scoutFrozenDate"].label.contains("2026-04-01"))
            let old=XCTAttachment(screenshot:app.screenshot());old.name=pitcher ? "Archived pitcher identity accessibility XXXL":"Archived batter identity accessibility XXXL";old.lifetime = .keepAlways;add(old)
            revealFit(app.buttons["frozenScoutSection-records"], in: app); app.buttons["frozenScoutSection-records"].tap()
            reveal(app.staticTexts["scoutFrozenSample"],in:app);XCTAssertTrue(app.staticTexts["scoutFrozenSample"].label.contains("경기 0건"))
            app.navigationBars.buttons.element(boundBy:0).tap();app.navigationBars.buttons.element(boundBy:0).tap()
            reveal(app.staticTexts["calendarDate"],in:app);XCTAssertEqual(app.staticTexts["calendarDate"].label,"2026-10-23");XCTAssertEqual(app.staticTexts["homeFatigue"].label,fatigue)
        }
    }
}

extension CareerFlowTests {
    @MainActor func testDirectMixedComparisonBothRolesFrozenAfterRelaunch() throws {
        let app=XCUIApplication();app.launchArguments=["-offseason-verification","-input-fit-verification"];app.launch()
        XCTAssertTrue(app.staticTexts["homePlayerName"].waitForExistence(timeout:60))
        for pitcher in [false,true] {
            let role=app.buttons[pitcher ? "homeRole-pitcher":"homeRole-batter"];reveal(role,in:app);role.tap()
            let date=app.staticTexts["calendarDate"].label,fatigue=app.staticTexts["homeFatigue"].label
            reveal(app.buttons["openSavedScoutingReport"],in:app);app.buttons["openSavedScoutingReport"].tap()
            revealFit(app.buttons["frozenScoutSection-records"], in: app); app.buttons["frozenScoutSection-records"].tap()
            var comparisons=[String]()
            for index in 0..<2 {
                let label=app.staticTexts["scoutComparison-\(index)"],usage=app.staticTexts["scoutInputUsage-\(index)"]
                revealFit(label,in:app);XCTAssertTrue(label.exists);comparisons.append(label.label)
                revealFit(usage,in:app);XCTAssertTrue(usage.label.contains("직접 "));XCTAssertFalse(usage.label.hasPrefix("직접 0구"))
                XCTAssertTrue(usage.label.contains(index == 0 ? "자동 0구":"자동 "))
            }
            let shot=XCTAttachment(screenshot:app.screenshot());shot.name=pitcher ? "Pitcher direct mixed comparison":"Batter direct mixed comparison";shot.lifetime = .keepAlways;add(shot)
            revealFit(app.buttons["frozenScoutSection-clubs"], in: app); app.buttons["frozenScoutSection-clubs"].tap()
            revealFit(app.buttons["scoutClubDetails"],in:app);app.buttons["scoutClubDetails"].tap()
            let fit=app.staticTexts[pitcher ? "scoutClub-comets/starter":"scoutClub-comets/slugger"]
            revealFit(fit,in:app);let expected=fit.label;XCTAssertTrue(expected.contains("/ P "))
            app.terminate();app.launch()
            XCTAssertTrue(app.staticTexts["homePlayerName"].waitForExistence(timeout:40))
            let restored=app.buttons[pitcher ? "homeRole-pitcher":"homeRole-batter"];reveal(restored,in:app);restored.tap()
            XCTAssertEqual(app.staticTexts["calendarDate"].label,date);XCTAssertEqual(app.staticTexts["homeFatigue"].label,fatigue)
            reveal(app.buttons["openSavedScoutingReport"],in:app);app.buttons["openSavedScoutingReport"].tap()
            revealFit(app.buttons["frozenScoutSection-records"], in: app); app.buttons["frozenScoutSection-records"].tap()
            for index in 0..<2 {let label=app.staticTexts["scoutComparison-\(index)"];revealFit(label,in:app);XCTAssertEqual(label.label,comparisons[index])}
            revealFit(app.buttons["frozenScoutSection-clubs"], in: app); app.buttons["frozenScoutSection-clubs"].tap()
            revealFit(app.buttons["scoutClubDetails"],in:app);app.buttons["scoutClubDetails"].tap()
            revealFit(fit,in:app);XCTAssertEqual(fit.label,expected)
            app.navigationBars.buttons.element(boundBy:0).tap()
        }
    }
    @MainActor func testClubInterestBothRolesHomeArchiveAndDiskRelaunch() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-offseason-verification", "-club-interest-verification", "-qa-session", UUID().uuidString]
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.staticTexts["homePlayerName"].waitForExistence(timeout: 60))
        for role in ["batter", "pitcher"] {
            let expectedName = role == "batter" ? "SeasonBat" : "SeasonPitch"
            v168ScoutSelectRole(role, expectedName: expectedName, app: app)
            let date = app.staticTexts["calendarDate"].label
            let fatigue = app.staticTexts["homeFatigue"].label
            v168ScoutMenu("career", app: app)
            v168ScoutTap("facility-observation", app: app)
            let interestCount = app.staticTexts["scoutInterestCount"]
            XCTAssertTrue(interestCount.waitForExistence(timeout: 8))
            let count = interestCount.label
            let total = try XCTUnwrap(count.split(separator: " ").last.flatMap { Int($0.dropLast()) })
            XCTAssertGreaterThan(total, 2)
            let cards = app.staticTexts.matching(NSPredicate(format: "identifier BEGINSWITH %@", "scoutInterest-"))
            let first = cards.firstMatch
            v168ScoutReveal(first, app: app)
            let firstID = first.identifier, firstLevel = first.label
            let basis = app.staticTexts["scoutInterestBasis-" + firstID.dropFirst("scoutInterest-".count)]
            XCTAssertTrue(basis.exists)
            XCTAssertTrue(basis.label.contains("내 기량"))
            let shot = XCTAttachment(screenshot: app.screenshot())
            shot.name = "V168 \(role) interest at scouting desk"
            shot.lifetime = .keepAlways
            add(shot)
            let more = app.buttons["scoutInterestDetails"]
            XCTAssertTrue(more.exists)
            XCTAssertTrue(more.label.contains("관심 구단 더보기"))
            XCTAssertTrue(more.label.contains("나머지 \(total - 2)곳"))
            XCTAssertEqual(cards.count, 2)
            v168ScoutTap("scoutInterestDetails", app: app)
            let expanded = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                cards.count == total && more.label.contains("관심 구단 접기")
            }, object: app)
            XCTAssertEqual(XCTWaiter.wait(for: [expanded], timeout: 8), .completed)
            v168ScoutTap("openSavedScoutingReport", app: app)
            v168ScoutTap("frozenScoutSection-clubs", app: app)
            XCTAssertEqual(interestCount.label, count)
            XCTAssertEqual(first.identifier, firstID)
            XCTAssertEqual(first.label, firstLevel)

            app.terminate()
            app.launch()
            XCTAssertTrue(app.staticTexts["homePlayerName"].waitForExistence(timeout: 40))
            v168ScoutSelectRole(role, expectedName: expectedName, app: app)
            XCTAssertEqual(app.staticTexts["calendarDate"].label, date)
            XCTAssertEqual(app.staticTexts["homeFatigue"].label, fatigue)
            v168ScoutMenu("career", app: app)
            v168ScoutTap("facility-observation", app: app)
            XCTAssertTrue(interestCount.waitForExistence(timeout: 8))
            XCTAssertEqual(interestCount.label, count)
            XCTAssertEqual(first.identifier, firstID)
            XCTAssertEqual(first.label, firstLevel)
            v168ScoutTap("openScoutingReport", app: app)
            v168ScoutTap("currentScoutSection-archive", app: app)
            XCTAssertTrue(app.staticTexts["scoutEvaluationPending"].label.contains("확정 보고서"))
            v168ScoutTap("scoutHistoryDetails", app: app)
            v168ScoutTap("scoutHistory-0", app: app)
            v168ScoutTap("frozenScoutSection-clubs", app: app)
            XCTAssertTrue(app.staticTexts["scoutInterestEmpty"].waitForExistence(timeout: 8))
            app.navigationBars.buttons.element(boundBy: 0).tap()
            app.navigationBars.buttons.element(boundBy: 0).tap()
            let close = app.buttons["closeRoomDetail"]
            XCTAssertTrue(close.waitForExistence(timeout: 8))
            close.tap()
            v168ScoutMenu("home", app: app)
        }
    }
    @MainActor private func v168ScoutSelectRole(_ role: String, expectedName: String, app: XCUIApplication) {
        v168ScoutTap("roomProfile", app: app)
        v168ScoutTap("homeRole-" + role, app: app)
        let close = app.buttons["closeRoomDetail"]
        if close.exists && close.isHittable { close.tap() }
        let name = app.staticTexts["homePlayerName"]
        let selected = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            !close.exists && name.exists && name.label.contains(expectedName)
        }, object: app)
        XCTAssertEqual(XCTWaiter.wait(for: [selected], timeout: 8), .completed)
    }

    @MainActor private func v168ScoutMenu(_ tab: String, app: XCUIApplication) {
        if app.buttons["managementTab-" + tab].exists {
            v168ScoutTap("managementTab-" + tab, app: app)
        } else {
            v168ScoutTap("managementLargeMenu", app: app)
            v168ScoutTap("managementMenu-" + tab, app: app)
        }
    }

    @MainActor private func v168ScoutTap(_ identifier: String, app: XCUIApplication) {
        let button = app.buttons[identifier]
        XCTAssertTrue(button.waitForExistence(timeout: 8), identifier)
        v168ScoutReveal(button, app: app)
        button.tap()
    }

    @MainActor private func v168ScoutReveal(_ element: XCUIElement, app: XCUIApplication) {
        if element.isHittable { return }
        let scrollIDs = ["scoutFundsScroll", "liveOfferScroll", "overseasContractScroll", "frozenScoutScroll", "currentScoutScroll", "overseasScoutScroll",
                         "roomDetailScroll", "roomFacilityList", "roomPropScroll"]
        let scroll = scrollIDs.lazy.map { app.scrollViews[$0] }.first { $0.exists && $0.isHittable }
        if let scroll {
            for _ in 0..<24 {
                if element.isHittable { return }
                if element.exists && element.frame.midY < scroll.frame.midY { scroll.swipeDown() }
                else { scroll.swipeUp() }
            }
        }
        XCTAssertTrue(element.isHittable, element.identifier)
    }

    @MainActor private func v168ScoutCapture(_ name: String, app: XCUIApplication) {
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = name
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    @MainActor func testV168DomesticOfferCancelAcceptAndWonFundsSurviveRelaunch() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-career-path-verification", "-career-age20", "-selection-qualified",
                               "-v168-finance-qa-session", UUID().uuidString]
        app.launch()
        defer { app.terminate() }
        let playerName = app.staticTexts["homePlayerName"]
        XCTAssertTrue(playerName.waitForExistence(timeout: 60))
        v168ScoutSelectRole("batter", expectedName: "CareerBat", app: app)
        let originalDate = app.staticTexts["calendarDate"].label

        v168ScoutMenu("career", app: app)
        v168ScoutTap("facility-contracts", app: app)
        v168ScoutTap("openDomesticOffers", app: app)
        v168ScoutTap("liveOfferDetail-rookie", app: app)
        let term = app.descendants(matching: .any).matching(identifier: "transferOfferMetric-bonus").firstMatch
        XCTAssertTrue(term.waitForExistence(timeout: 8))
        let amountRange = try XCTUnwrap(term.label.range(of: #"[0-9][0-9,]*\s*원"#, options: .regularExpression))
        let amount = term.label[amountRange].filter { !$0.isWhitespace }
        XCTAssertNotEqual(amount, "0원")

        v168ScoutTap("acceptLiveOffer", app: app)
        let confirm = app.buttons["confirmOfferDecision"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 8))
        v168ScoutCapture("V168 신규 국내 계약 확인", app: app)
        app.buttons["취소"].tap()
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 8))
        XCTAssertFalse(app.staticTexts["liveOfferDecisionReceipt"].exists)
        v168ScoutTap("acceptLiveOffer", app: app)
        XCTAssertTrue(confirm.waitForExistence(timeout: 8))
        confirm.tap()
        XCTAssertTrue(app.staticTexts["liveOfferDecisionReceipt"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["acceptLiveOffer"].exists)
        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.navigationBars.buttons.element(boundBy: 0).tap()
        v168ScoutTap("closeRoomDetail", app: app)
        XCTAssertEqual(app.staticTexts["calendarDate"].label, originalDate)

        func openFunds() {
            v168ScoutMenu("career", app: app)
            v168ScoutTap("facility-observation", app: app)
            v168ScoutTap("scoutDeskSection-funds", app: app)
        }
        openFunds()
        let balance = app.descendants(matching: .any).matching(identifier: "scoutingFundsBalance").firstMatch
        let reserve = app.descendants(matching: .any).matching(identifier: "scoutingFundsReserve").firstMatch
        XCTAssertTrue(balance.waitForExistence(timeout: 8), app.debugDescription)
        v168ScoutCapture("V168 국내 계약금 입금과 잔액", app: app)
        let credited = balance.label.filter { !$0.isWhitespace }
        XCTAssertTrue(credited.contains(amount), balance.label)
        v168ScoutTap("scoutingFundsBudgetToggle", app: app)
        v168ScoutReveal(reserve, app: app)
        let before = reserve.label
        v168ScoutTap("scoutingFundsTrainingIncrease", app: app)
        XCTAssertTrue(app.staticTexts["scoutFundsSaved"].waitForExistence(timeout: 8))
        XCTAssertNotEqual(reserve.label, before)
        let allocated = reserve.label
        XCTAssertEqual(balance.label.filter { !$0.isWhitespace }, credited)
        v168ScoutCapture("V168 원 단위 자금 관리 · 예산 배정", app: app)

        app.terminate()
        app.launch()
        XCTAssertTrue(playerName.waitForExistence(timeout: 60))
        v168ScoutSelectRole("batter", expectedName: "CareerBat", app: app)
        XCTAssertEqual(app.staticTexts["calendarDate"].label, originalDate)
        openFunds()
        XCTAssertTrue(balance.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(balance.label.filter { !$0.isWhitespace }, credited)
        v168ScoutTap("scoutingFundsBudgetToggle", app: app)
        v168ScoutReveal(reserve, app: app)
        XCTAssertEqual(reserve.label, allocated)
        let transactions = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "scoutFundsTransaction-"))
        XCTAssertEqual(transactions.count, 1)
    }

    @MainActor func testV168OverseasOfferShowsWonAndPendingFundsBeforeEffectiveDate() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-career-path-verification", "-career-age20", "-selection-qualified", "-college-pro-verification"]
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.staticTexts["homePlayerName"].waitForExistence(timeout: 60))
        v168ScoutSelectRole("pitcher", expectedName: "CareerPitch", app: app)
        let originalDate = app.staticTexts["calendarDate"].label
        v168ScoutMenu("career", app: app)
        v168ScoutTap("facility-contracts", app: app)
        v168ScoutTap("openOverseasReport", app: app)
        v168ScoutTap("captureOverseasReport", app: app)
        v168ScoutTap("overseasScoutSection-clubs", app: app)
        let quote = app.staticTexts.matching(NSPredicate(format: "identifier BEGINSWITH %@", "overseasInterestQuote-")).firstMatch
        XCTAssertTrue(quote.waitForExistence(timeout: 8))
        XCTAssertTrue(quote.label.contains("원"), quote.label)
        v168ScoutReveal(quote, app: app)
        v168ScoutCapture("V168 해외 구단 관찰과 예상 계약금", app: app)
        app.navigationBars.buttons.element(boundBy: 0).tap()

        v168ScoutTap("openOverseasContracts", app: app)
        v168ScoutTap("registerOverseasApplicant", app: app)
        v168ScoutTap("evaluateOverseasOffers", app: app)
        let accept = app.buttons["acceptOverseasOffer"].firstMatch
        XCTAssertTrue(accept.waitForExistence(timeout: 8))
        v168ScoutReveal(accept, app: app)
        accept.tap()
        let confirmation = app.staticTexts["overseasDecisionTarget"]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 8))
        let amountRange = try XCTUnwrap(confirmation.label.range(of: #"[0-9][0-9,]*\s*원"#, options: .regularExpression))
        let amount = confirmation.label[amountRange].filter { !$0.isWhitespace }
        app.buttons["confirmOverseasDecision"].tap()
        let reserved = app.staticTexts.matching(identifier: "overseasOfferDecision")
            .matching(NSPredicate(format: "label CONTAINS %@", "전환 예약")).firstMatch
        XCTAssertTrue(reserved.waitForExistence(timeout: 8))
        app.navigationBars.buttons.element(boundBy: 0).tap()
        v168ScoutTap("closeRoomDetail", app: app)
        XCTAssertEqual(app.staticTexts["calendarDate"].label, originalDate)
        v168ScoutMenu("career", app: app)
        v168ScoutTap("facility-observation", app: app)
        v168ScoutTap("scoutDeskSection-funds", app: app)
        let balance = app.descendants(matching: .any).matching(identifier: "scoutingFundsBalance").firstMatch
        XCTAssertTrue(balance.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(balance.label.filter { !$0.isWhitespace }.contains("0원"), balance.label)
        let pending = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "scoutFundsPending-")).firstMatch
        XCTAssertTrue(pending.waitForExistence(timeout: 8))
        XCTAssertTrue(pending.label.filter { !$0.isWhitespace }.contains(amount), pending.label)
        v168ScoutCapture("V168 해외 계약금 발효 대기", app: app)
        let budget = app.buttons["scoutingFundsBudgetToggle"]
        XCTAssertTrue(budget.exists)
        XCTAssertFalse(budget.isEnabled)
    }

    @MainActor func testClubInterestLargeTextAndEmptyFirstReportBothRoles() throws {
        let app=XCUIApplication();app.launchArguments=["-season-summary-verification","-club-interest-verification","-UIPreferredContentSizeCategoryName","UICTContentSizeCategoryAccessibilityXXXL"];app.launch()
        XCTAssertTrue(app.staticTexts["homePlayerName"].waitForExistence(timeout:60))
        for pitcher in [false,true] {
            let role=app.buttons[pitcher ? "homeRole-pitcher":"homeRole-batter"];revealFit(role,in:app);role.tap()
            let first=app.staticTexts.matching(NSPredicate(format:"identifier BEGINSWITH %@","scoutInterest-")).firstMatch
            revealFit(first,in:app);XCTAssertTrue(first.isHittable);XCTAssertLessThanOrEqual(first.frame.maxX,app.windows.firstMatch.frame.maxX)
            let shot=XCTAttachment(screenshot:app.screenshot());shot.name=pitcher ? "Pitcher interest accessibility XXXL":"Batter interest accessibility XXXL";shot.lifetime = .keepAlways;add(shot)
            revealFit(app.buttons["openScoutingReport"],in:app);app.buttons["openScoutingReport"].tap()
            revealFit(app.buttons["currentScoutSection-archive"], in: app); app.buttons["currentScoutSection-archive"].tap()
            revealFit(app.buttons["scoutHistoryDetails"],in:app);app.buttons["scoutHistoryDetails"].tap()
            revealFit(app.buttons["scoutHistory-0"],in:app);app.buttons["scoutHistory-0"].tap()
            revealFit(app.buttons["frozenScoutSection-clubs"], in: app); app.buttons["frozenScoutSection-clubs"].tap()
            revealFit(app.staticTexts["scoutInterestEmpty"],in:app);XCTAssertTrue(app.staticTexts["scoutInterestEmpty"].isHittable)
            app.navigationBars.buttons.element(boundBy:0).tap();app.navigationBars.buttons.element(boundBy:0).tap()
        }
    }
    @MainActor private func revealFit(_ element:XCUIElement,in app:XCUIApplication) {
        for _ in 0..<48 {
            if element.isHittable {return}
            if element.exists && element.frame.maxY < app.windows.firstMatch.frame.midY {app.swipeDown()} else {app.swipeUp()}
        }
    }
    @MainActor func testClubFitBothRolesReferenceCriteriaFrozenOnDisk() throws {
        let app=XCUIApplication();app.launchArguments=["-offseason-verification"];app.launch()
        XCTAssertTrue(app.staticTexts["homePlayerName"].waitForExistence(timeout:40))
        for pitcher in [false,true] {
            let role=app.buttons[pitcher ? "homeRole-pitcher":"homeRole-batter"];reveal(role,in:app);role.tap()
            let date=app.staticTexts["calendarDate"].label,fatigue=app.staticTexts["homeFatigue"].label
            reveal(app.buttons["openSavedScoutingReport"],in:app);app.buttons["openSavedScoutingReport"].tap()
            revealFit(app.buttons["frozenScoutSection-records"], in: app); app.buttons["frozenScoutSection-records"].tap()
            revealFit(app.staticTexts["scoutComparison-0"],in:app);XCTAssertTrue(app.staticTexts["scoutComparison-0"].exists)
            XCTAssertTrue(app.staticTexts.matching(NSPredicate(format:"label CONTAINS %@","표준 NPC 입력 기준")).firstMatch.exists)
            let comparison=app.staticTexts["scoutComparison-0"].label
            revealFit(app.buttons["frozenScoutSection-clubs"], in: app); app.buttons["frozenScoutSection-clubs"].tap()
            revealFit(app.buttons["scoutClubDetails"],in:app);app.buttons["scoutClubDetails"].tap()
            let row=app.staticTexts[pitcher ? "scoutClub-comets/starter":"scoutClub-comets/slugger"]
            revealFit(row,in:app);XCTAssertTrue(row.label.contains("H "));XCTAssertTrue(row.label.contains("/ C "));XCTAssertTrue(row.label.contains("/ F "))
            let expected=row.label
            let image=XCTAttachment(screenshot:app.screenshot());image.name=pitcher ? "Pitcher club criteria H C P F":"Batter club criteria H C P F";image.lifetime = .keepAlways;add(image)
            app.navigationBars.buttons.element(boundBy:0).tap()
            reveal(app.staticTexts["calendarDate"],in:app);XCTAssertEqual(app.staticTexts["calendarDate"].label,date);XCTAssertEqual(app.staticTexts["homeFatigue"].label,fatigue)
            app.terminate();app.launch()
            XCTAssertTrue(app.staticTexts["homePlayerName"].waitForExistence(timeout:40))
            let restored=app.buttons[pitcher ? "homeRole-pitcher":"homeRole-batter"];reveal(restored,in:app);restored.tap()
            reveal(app.buttons["openSavedScoutingReport"],in:app);app.buttons["openSavedScoutingReport"].tap()
            revealFit(app.buttons["frozenScoutSection-records"], in: app); app.buttons["frozenScoutSection-records"].tap()
            revealFit(app.staticTexts["scoutComparison-0"],in:app);XCTAssertEqual(app.staticTexts["scoutComparison-0"].label,comparison)
            revealFit(app.buttons["frozenScoutSection-clubs"], in: app); app.buttons["frozenScoutSection-clubs"].tap()
            revealFit(app.buttons["scoutClubDetails"],in:app);app.buttons["scoutClubDetails"].tap()
            revealFit(row,in:app);XCTAssertEqual(row.label,expected)
            app.navigationBars.buttons.element(boundBy:0).tap()
        }
    }
    @MainActor func testClubFitBothRolesLargeTextAndHistoricalPeriod() throws {
        let app=XCUIApplication();app.launchArguments=["-season-summary-verification","-UIPreferredContentSizeCategoryName","UICTContentSizeCategoryAccessibilityXXXL"];app.launch()
        XCTAssertTrue(app.staticTexts["homePlayerName"].waitForExistence(timeout:40))
        for pitcher in [false,true] {
            let role=app.buttons[pitcher ? "homeRole-pitcher":"homeRole-batter"];reveal(role,in:app);role.tap()
            reveal(app.buttons["openSavedScoutingReport"],in:app);app.buttons["openSavedScoutingReport"].tap()
            revealFit(app.buttons["frozenScoutSection-records"], in: app); app.buttons["frozenScoutSection-records"].tap()
            revealFit(app.staticTexts["scoutComparison-0"],in:app);XCTAssertTrue(app.staticTexts["scoutComparison-0"].isHittable)
            let sample=XCTAttachment(screenshot:app.screenshot());sample.name=pitcher ? "Pitcher NPC comparison accessibility XXXL":"Batter NPC comparison accessibility XXXL";sample.lifetime = .keepAlways;add(sample)
            revealFit(app.buttons["frozenScoutSection-clubs"], in: app); app.buttons["frozenScoutSection-clubs"].tap()
            revealFit(app.buttons["scoutClubDetails"],in:app);app.buttons["scoutClubDetails"].tap()
            let row=app.staticTexts[pitcher ? "scoutClub-comets/starter":"scoutClub-comets/slugger"]
            revealFit(row,in:app);XCTAssertTrue(row.isHittable);XCTAssertLessThanOrEqual(row.frame.maxX,app.windows.firstMatch.frame.maxX)
            app.navigationBars.buttons.element(boundBy:0).tap()
            revealFit(app.buttons["openScoutingReport"],in:app);app.buttons["openScoutingReport"].tap()
            revealFit(app.buttons["currentScoutSection-archive"], in: app); app.buttons["currentScoutSection-archive"].tap()
            reveal(app.buttons["scoutHistoryDetails"],in:app);app.buttons["scoutHistoryDetails"].tap()
            revealFit(app.buttons["scoutHistory-0"],in:app);app.buttons["scoutHistory-0"].tap()
            XCTAssertTrue(app.staticTexts["scoutFrozenDate"].waitForExistence(timeout:5));XCTAssertTrue(app.staticTexts["scoutFrozenDate"].label.contains("2026-04-01"))
            revealFit(app.buttons["frozenScoutSection-clubs"], in: app); app.buttons["frozenScoutSection-clubs"].tap()
            revealFit(app.buttons["scoutClubDetails"],in:app);XCTAssertTrue(app.buttons["scoutClubDetails"].isHittable)
            app.navigationBars.buttons.element(boundBy:0).tap();app.navigationBars.buttons.element(boundBy:0).tap()
        }
    }
}


extension CareerFlowTests {
    @MainActor func testCareerPathHomeBothRolesAndAgeStagesWithoutDiskChanges() throws {
        let app = XCUIApplication()
        for age in [16,19,20] {
            app.launchArguments = ["-career-path-verification", "-career-age\(age)"]
            if age == 20 { app.launchArguments += ["-UIPreferredContentSizeCategoryName","UICTContentSizeCategoryAccessibilityXXXL"] }
            app.launch()
            for role in ["batter","pitcher"] {
                let button = app.buttons["homeRole-"+role];reveal(button,in:app);button.tap()
                let stage = app.staticTexts["careerPathStage"];reveal(stage,in:app)
                XCTAssertTrue(stage.waitForExistence(timeout:5))
                XCTAssertTrue(stage.label.contains(age == 16 ? "고교 재학" : age == 19 ? "진로 준비":"성인 진로"))
                let details = app.buttons["careerPathDetails"];reveal(details,in:app);details.tap()
                let route = app.descendants(matching:.any).matching(identifier:"careerRoute-rookie").firstMatch
                reveal(route,in:app);XCTAssertTrue(route.label.contains(age == 20 ? "심사 대기":"20세부터"))
                XCTAssertFalse(app.buttons["scoutAcceptOffer"].exists)
                let shot = XCTAttachment(screenshot:app.screenshot());shot.name = "Career path \(age) \(role)";shot.lifetime = .keepAlways;add(shot)
            }
            app.terminate()
        }
    }
}

extension CareerFlowTests {
    @MainActor func testContractEvaluationHomeBothRolesConfirmAndContinueWithoutReevaluation() throws {
        let app = XCUIApplication();app.launchArguments = ["-career-path-verification","-career-age20"];app.launch()
        for role in ["batter","pitcher"] {
            let selector = app.buttons["homeRole-"+role];revealFit(selector,in:app);selector.tap()
            let date = app.staticTexts["calendarDate"].label,fatigue = app.staticTexts["homeFatigue"].label
            let status = app.staticTexts["contractEvaluationStatus"];revealFit(status,in:app)
            XCTAssertTrue(status.label.contains("2030-04-01"));XCTAssertTrue(status.label.contains("확인 필요"))
            XCTAssertTrue(app.staticTexts["contractEvaluationRoutes"].label.contains("대학 입단"))
            revealFit(app.buttons["contractEvaluationDetails"],in:app);app.buttons["contractEvaluationDetails"].tap()
            let grade = app.staticTexts["contractEvaluationGrade-"+(role == "batter" ? "slugger":"starter")]
            revealFit(grade,in:app);XCTAssertTrue(grade.exists);let fixedGrade = grade.label
            let shot = XCTAttachment(screenshot:app.screenshot());shot.name = "Contract evaluation frozen "+role;shot.lifetime = .keepAlways;add(shot)
            let acknowledge = app.buttons["acknowledgeContractEvaluation"];revealFit(acknowledge,in:app);acknowledge.tap()
            XCTAssertTrue(status.label.contains("확인 완료"))
            XCTAssertEqual(app.staticTexts["calendarDate"].label,date);XCTAssertEqual(app.staticTexts["homeFatigue"].label,fatigue)
            revealFit(app.buttons["restToday"],in:app);app.buttons["restToday"].tap()
            revealFit(app.buttons["advanceDay"],in:app);app.buttons["advanceDay"].tap()
            let advanced = app.staticTexts["calendarDate"]
            let predicate = NSPredicate(format:"label == %@","2030-04-02")
            expectation(for:predicate,evaluatedWith:advanced);waitForExpectations(timeout:6)
            revealFit(status,in:app);XCTAssertTrue(status.label.contains("2030-04-01"));XCTAssertTrue(status.label.contains("확인 완료"))
            revealFit(app.buttons["contractEvaluationDetails"],in:app)
            if app.buttons["contractEvaluationDetails"].value as? String == "접힘" {app.buttons["contractEvaluationDetails"].tap()}
            revealFit(grade,in:app);XCTAssertEqual(grade.label,fixedGrade)
        }
        app.terminate()
    }
}


extension CareerFlowTests {
    @MainActor func testDomesticSelectionHomeBothRolesQualifiedAndMissingSamples() throws {
        let app=XCUIApplication()
        for qualified in [false,true] {
            app.launchArguments=["-career-path-verification","-career-age20"]+(qualified ? ["-selection-qualified"]:[])
            app.launch()
            for role in ["batter","pitcher"] {
                let selector=app.buttons["homeRole-"+role];revealFit(selector,in:app);selector.tap()
                let date=app.staticTexts["calendarDate"].label,fatigue=app.staticTexts["homeFatigue"].label
                let rookie=app.staticTexts["contractSelection-rookie"];revealFit(rookie,in:app)
                XCTAssertTrue(rookie.label.contains(qualified ? "신인 지명":"심사 보류"))
                let college=app.staticTexts["contractSelection-college"];revealFit(college,in:app)
                XCTAssertTrue(college.label.contains(qualified ? "대학 선발 합격":"심사 보류"))
                let shot=XCTAttachment(screenshot:app.screenshot());shot.name="Selection "+role+(qualified ? " qualified":" pending");shot.lifetime = .keepAlways;add(shot)
                let detail=app.buttons["contractSelectionDetails"];revealFit(detail,in:app);detail.tap()
                XCTAssertEqual(detail.value as? String,"펼침")
                detail.tap()
                let ack=app.buttons["acknowledgeContractEvaluation"];revealFit(ack,in:app);ack.tap()
                XCTAssertEqual(app.staticTexts["calendarDate"].label,date);XCTAssertEqual(app.staticTexts["homeFatigue"].label,fatigue)
                let status=app.staticTexts["contractEvaluationStatus"];revealFit(status,in:app);XCTAssertTrue(status.label.contains("확인 완료"))
                revealFit(rookie,in:app);XCTAssertTrue(rookie.label.contains(qualified ? "신인 지명":"심사 보류"))
            }
            app.terminate()
        }
    }
}


extension CareerFlowTests {
    @MainActor func testDomesticLiveOffersDetailsComparisonAndEmptyExpiredBothRoles() throws {
        let app=XCUIApplication()
        for scenario in ["qualified","empty","expired"] {
            app.launchArguments=["-career-path-verification","-career-age20"]
            if scenario != "empty" {app.launchArguments += ["-selection-qualified"]}
            if scenario == "expired" {app.launchArguments += ["-offer-expired"]}
            app.launch()
            for role in ["batter","pitcher"] {
                let selector=app.buttons["homeRole-"+role];revealFit(selector,in:app);selector.tap()
                let date=app.staticTexts["calendarDate"].label,fatigue=app.staticTexts["homeFatigue"].label
                let home=app.staticTexts["contractOffersHomeStatus"];revealFit(home,in:app)
                XCTAssertTrue(home.label.contains(scenario == "empty" ? "실제 제의 0건":"실제 제의 2건"))
                XCTAssertTrue(home.label.contains(scenario == "qualified" ? "유효 2건":"유효 0건"))
                let expectedH=Dictionary(uniqueKeysWithValues:["rookie","college"].map {route in
                    (route,app.staticTexts["contractSelectionFit-"+route].label.components(separatedBy:"/")[0].trimmingCharacters(in:.whitespaces))
                })
                let open=app.buttons["openDomesticOffers"];revealFit(open,in:app);open.tap()
                XCTAssertTrue(app.staticTexts["liveOfferIssued"].waitForExistence(timeout:5))
                if scenario == "empty" {
                    XCTAssertTrue(app.staticTexts["liveOffersEmpty"].exists)
                    XCTAssertFalse(app.buttons["liveOffersCompare"].exists)
                    let shot=XCTAttachment(screenshot:app.screenshot());shot.name="Live offers empty "+role;shot.lifetime = .keepAlways;add(shot)
                } else {
                    let status=app.staticTexts["liveOfferStatus-rookie"];revealFit(status,in:app)
                    XCTAssertTrue(status.label.contains(scenario == "expired" ? "기간 만료":"검토 가능"))
                    for route in ["rookie","college"] {
                        let detail=app.buttons["liveOfferDetail-"+route];revealFit(detail,in:app);detail.tap()
                        let pending=app.staticTexts[scenario == "expired" ? "liveOfferFinalDecision":"liveOfferDecisionGuide"];revealFit(pending,in:app);XCTAssertTrue(pending.exists)
                        let fit=app.staticTexts["liveOfferFit"];revealFit(fit,in:app);XCTAssertTrue(fit.label.hasPrefix(expectedH[route]!))
                        XCTAssertTrue(app.staticTexts["실제 선수 자료"].exists)
                        if scenario == "qualified" {
                            let shot=XCTAttachment(screenshot:app.screenshot());shot.name="Live offer "+route+" "+role;shot.lifetime = .keepAlways;add(shot)
                        }
                        app.navigationBars.buttons.element(boundBy:0).tap()
                    }
                    let compare=app.buttons["liveOffersCompare"];revealFit(compare,in:app);compare.tap()
                    let caution=app.staticTexts["liveOfferCompareCaution"];revealFit(caution,in:app);XCTAssertTrue(caution.exists)
                    if scenario == "qualified" {
                        let shot=XCTAttachment(screenshot:app.screenshot());shot.name="Live offers comparison "+role;shot.lifetime = .keepAlways;add(shot)
                    }
                    app.navigationBars.buttons.element(boundBy:0).tap()
                }
                app.navigationBars.buttons.element(boundBy:0).tap()
                XCTAssertEqual(app.staticTexts["calendarDate"].label,date);XCTAssertEqual(app.staticTexts["homeFatigue"].label,fatigue)
                let evaluation=app.staticTexts["contractEvaluationStatus"];revealFit(evaluation,in:app)
                XCTAssertTrue(evaluation.label.contains("확인 필요"),"조회는 평가 확인/날짜 잠금을 변경하지 않는다")
            }
            app.terminate()
        }
    }
}


extension CareerFlowTests {
    @MainActor func testAcceptRejectRegisterAdultTeamsAndPlayBothRolesWithoutDuplicateResults() throws {
        let app=XCUIApplication();app.launchArguments=["-career-path-verification","-career-age20","-selection-qualified"];app.launch()
        for role in ["batter","pitcher"] {
            let selector=app.buttons["homeRole-"+role];revealFit(selector,in:app);selector.tap()
            let date=app.staticTexts["calendarDate"].label,fatigue=app.staticTexts["homeFatigue"].label
            let open=app.buttons["openDomesticOffers"];revealFit(open,in:app);open.tap()
            if role == "pitcher" {
                let rookie=app.buttons["liveOfferDetail-rookie"];revealFit(rookie,in:app);rookie.tap()
                let reject=app.buttons["rejectLiveOffer"];revealFit(reject,in:app);reject.tap()
                app.buttons["거절 확정"].firstMatch.tap()
                let receipt=app.staticTexts["liveOfferDecisionReceipt"];revealFit(receipt,in:app);XCTAssertTrue(receipt.label.contains("거절 완료"))
                app.navigationBars.buttons.element(boundBy:0).tap()
            }
            let route=role == "batter" ? "rookie":"college",detail=app.buttons["liveOfferDetail-"+route]
            revealFit(detail,in:app);detail.tap()
            let accept=app.buttons["acceptLiveOffer"];revealFit(accept,in:app);accept.tap()
            app.buttons["수락하고 소속 발효"].firstMatch.tap()
            let receipt=app.staticTexts["liveOfferDecisionReceipt"];revealFit(receipt,in:app)
            XCTAssertTrue(receipt.label.contains("수락/소속 발효 완료"));XCTAssertFalse(app.buttons["acceptLiveOffer"].exists)
            let shot=XCTAttachment(screenshot:app.screenshot());shot.name="Registered decision "+role;shot.lifetime = .keepAlways;add(shot)
            app.navigationBars.buttons.element(boundBy:0).tap()
            let other=app.staticTexts["liveOfferStatus-"+(route == "rookie" ? "college":"rookie")];revealFit(other,in:app)
            XCTAssertTrue(other.label.contains(role == "batter" ? "다른 제의 수락으로 종료":"거절 완료"))
            app.navigationBars.buttons.element(boundBy:0).tap()
            XCTAssertEqual(app.staticTexts["calendarDate"].label,date);XCTAssertEqual(app.staticTexts["homeFatigue"].label,fatigue)
            let school=app.staticTexts["homeSchool"];revealFit(school,in:app);XCTAssertTrue(school.label.contains(role == "batter" ? "육성":"대"))
            let stage=app.staticTexts["careerPathStage"];revealFit(stage,in:app);XCTAssertTrue(stage.label.contains(role == "batter" ? "국내 육성팀":"대학 소속"))
            let rest=app.buttons["restToday"];revealFit(rest,in:app);rest.tap()
            let game=app.buttons["openCareerGame"];revealFit(game,in:app);XCTAssertTrue(game.isEnabled);game.tap();confirmPregameIfNeeded(in:app)
            XCTAssertTrue(app.buttons["gameAutomatic"].waitForExistence(timeout:8));app.buttons["gameAutomatic"].tap();app.buttons["진행하고 결과 저장"].tap()
            XCTAssertTrue(app.staticTexts["careerGameFinished"].waitForExistence(timeout:12))
            let home=app.buttons["gameReturnHome"];revealFit(home,in:app);home.tap()
            let after=app.staticTexts["homeFatigue"].label
            revealFit(game,in:app);game.tap();XCTAssertTrue(app.staticTexts["careerGameFinished"].waitForExistence(timeout:8))
            revealFit(home,in:app);home.tap();XCTAssertEqual(app.staticTexts["homeFatigue"].label,after)
            let next=app.buttons["advanceDay"];revealFit(next,in:app);XCTAssertTrue(next.isEnabled);next.tap()
            let advanced=NSPredicate(format:"label == %@","2030-04-02")
            expectation(for:advanced,evaluatedWith:app.staticTexts["calendarDate"]);waitForExpectations(timeout:6)
        }
        app.terminate()
    }
}

extension CareerFlowTests {
    @MainActor func testRenewalEconomicRightsHomeAndFrozenOfferBothRoles() throws {
        let app=XCUIApplication();app.launchArguments=["-career-path-verification","-career-age20","-selection-qualified","-renewal-verification"];app.launch()
        for role in ["batter","pitcher"] {
            let selector=app.buttons["homeRole-"+role];revealFit(selector,in:app);selector.tap()
            let date=app.staticTexts["calendarDate"].label,fatigue=app.staticTexts["homeFatigue"].label
            let team=app.staticTexts["contractCurrentTeam"];revealFit(team,in:app);XCTAssertTrue(team.label.contains("육성"))
            XCTAssertTrue(app.staticTexts["contractEconomicStatus"].exists)
            let rights=app.staticTexts["contractRightsStatus"];revealFit(rights,in:app);XCTAssertTrue(rights.label.contains("자동 FA 아님"))
            let status=app.staticTexts["renewalReviewStatus"];revealFit(status,in:app);XCTAssertTrue(status.label.contains("실제 재계약 제의 1건"))
            let fit=app.staticTexts["renewalReviewFit"].label
            let open=app.buttons["openRenewalOffer"];revealFit(open,in:app);open.tap()
            let accept=app.buttons["acceptRenewalOffer"];revealFit(accept,in:app);XCTAssertTrue(accept.exists)
            XCTAssertTrue(app.staticTexts["renewalOfferValidity"].label.contains("검토 가능"))
            XCTAssertTrue(app.staticTexts["renewalOfferEconomics"].exists)
            XCTAssertFalse(app.buttons["acceptLiveOffer"].exists)
            let stats=app.staticTexts["renewalActualStats"];revealFit(stats,in:app);XCTAssertTrue(stats.exists)
            revealFit(accept,in:app);accept.tap()
            app.buttons["confirmRenewalAcceptance"].firstMatch.tap()
            let accepted=app.staticTexts["renewalAccepted"];revealFit(accepted,in:app);XCTAssertTrue(accepted.waitForExistence(timeout:3))
            XCTAssertFalse(app.buttons["acceptRenewalOffer"].exists)
            let shot=XCTAttachment(screenshot:app.screenshot());shot.name="Accepted renewal "+role;shot.lifetime = .keepAlways;add(shot)
            app.navigationBars.buttons.element(boundBy:0).tap()
            let updatedFit=app.staticTexts["renewalReviewFit"];revealFit(updatedFit,in:app);XCTAssertEqual(updatedFit.label,fit)
            let updatedRights=app.staticTexts["contractRightsStatus"];revealFit(updatedRights,in:app);XCTAssertTrue(updatedRights.label.contains("보유권리"))
            let homeDate=app.staticTexts["calendarDate"];revealFit(homeDate,in:app)
            XCTAssertEqual(homeDate.label,date);XCTAssertEqual(app.staticTexts["homeFatigue"].label,fatigue)
        }
        app.terminate()
    }
    @MainActor func testRenewalNoOfferAndExpiryKeepRightsWithoutAcceptanceControls() throws {
        let app=XCUIApplication()
        for scenario in ["-renewal-empty","-renewal-expired"] {
            app.launchArguments=["-career-path-verification","-career-age20","-selection-qualified","-renewal-verification",scenario];app.launch()
            let status=app.staticTexts["renewalReviewStatus"];revealFit(status,in:app)
            XCTAssertTrue(status.label.contains(scenario == "-renewal-empty" ? "제의 없음":"제의 1건"))
            let open=app.buttons["openRenewalOffer"];revealFit(open,in:app);open.tap()
            if scenario == "-renewal-expired" {
                let validity=app.staticTexts["renewalOfferValidity"];revealFit(validity,in:app);XCTAssertTrue(validity.label.contains("만료"))
            } else {XCTAssertTrue(app.staticTexts["제의 없음 · 소속과 보유권리는 유지됩니다."].exists)}
            XCTAssertFalse(app.buttons["acceptLiveOffer"].exists)
            XCTAssertFalse(app.buttons["acceptRenewalOffer"].exists)
            app.navigationBars.buttons.element(boundBy:0).tap()
            let rights=app.staticTexts["contractRightsStatus"];revealFit(rights,in:app);XCTAssertTrue(rights.label.contains("보유권리 유지"))
            app.terminate()
        }
    }
    @MainActor func testV188PublishKBOVenueLiveAndSavedReplay() throws {
        try verifyProVenueLiveAndSavedReplay(league: "KBO", id: "pro-tides", team: "부산 타이즈 1군")
    }

    @MainActor func testV188PublishNPBVenueLiveAndSavedReplay() throws {
        try verifyProVenueLiveAndSavedReplay(league: "NPB", id: "jp-pro-0", team: "동도 스카이스")
    }

    @MainActor func testV188PublishMLBVenueLiveAndSavedReplay() throws {
        try verifyProVenueLiveAndSavedReplay(league: "MLB", id: "us-pro-0", team: "퍼시픽 웨이브스")
    }

    private enum PortlandResume: String {
        case newMatch = "new match"
        case legacySave = "legacy save"
    }

    @MainActor func testPortlandExpandedSchedulePitcherStartsResumesAndReplays() throws {
        try verifyProVenueLiveAndSavedReplay(league: "MLB", id: "us-pro-12", team: "포틀랜드 에버그린스", portland: .newMatch)
    }

    @MainActor func testPortlandLegacySavedPitcherResumesAndReplays() throws {
        try verifyProVenueLiveAndSavedReplay(league: "MLB", id: "us-pro-12", team: "포틀랜드 에버그린스", portland: .legacySave)
    }

    @MainActor private func verifyProVenueLiveAndSavedReplay(league: String, id: String, team: String, portland: PortlandResume? = nil) throws {
        guard ProcessInfo.processInfo.environment["BM_V188_PRO_VENUE_QA"] == "1" else {
            throw XCTSkip("Requires isolated pro career fixtures under the BM-QA app's tmp/v188-publish-venue directory.")
        }
        continueAfterFailure = false
        for pitcher in portland == nil ? [true, false] : [true] {
            let venueArguments = ["-qa-v188-publish-venue", id] + (portland == .legacySave ? ["-qa-portland-legacy-save"] : [])
            let app = try launchIsolatedCareerQA(pitcher: pitcher, arguments: venueArguments)
            defer { app.terminate() }
            let role = pitcher ? "pitcher" : "batter"
            let title = portland.map { "Portland rotation \($0.rawValue)" } ?? "V188 publish \(league) \(role)"
            let scoringSide = pitcher ? "상대 팀" : "우리 팀"

            func element(_ identifier: String) -> XCUIElement {
                app.descendants(matching: .any).matching(identifier: identifier).firstMatch
            }

            func capture(_ phase: String) {
                let attachment = XCTAttachment(screenshot: app.screenshot())
                attachment.name = "\(title) \(phase)"
                attachment.lifetime = .keepAlways
                add(attachment)
            }

            func waitForField(_ phase: String) {
                let canvas = app.otherElements["homeRunCanvas"]
                let label = app.staticTexts["homeRunPhase"]
                XCTAssertTrue(canvas.waitForExistence(timeout: 12), title)
                let runners = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "주자 일주"), object: label)
                XCTAssertEqual(XCTWaiter.wait(for: [runners], timeout: 14), .completed, title)
                XCTAssertGreaterThan(canvas.frame.width, app.windows.firstMatch.frame.width * 0.65, title)
                XCTAssertEqual(app.staticTexts["homeRunScoringTeam"].label, "\(scoringSide) 홈런", title)
                capture(phase)
            }

            func scorePair(_ label: String) throws -> [Int] {
                let pattern = try NSRegularExpression(pattern: #"득점 (\d+), 안타"#)
                let scores = pattern.matches(in: label, range: NSRange(label.startIndex..., in: label)).compactMap { match in
                    Range(match.range(at: 1), in: label).flatMap { Int(label[$0]) }
                }
                XCTAssertEqual(scores.count, 2, label)
                return scores
            }

            let arena = element("careerMatchField")
            XCTAssertTrue(arena.waitForExistence(timeout: 40), app.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: " / "))
            let board = element("matchScoreboard")
            let boardScore = board.descendants(matching: .any).matching(identifier: "careerGameScore").firstMatch.label
            XCTAssertTrue(boardScore.contains(team + " 득점"), boardScore)
            let inning = board.staticTexts["careerGameInning"].label
            let openingHalf = try XCTUnwrap(["1회 초": 0, "1회 말": 1][inning], inning)
            if portland != nil {
                XCTAssertEqual(inning, "1회 말")
                XCTAssertEqual(element("boardPitchCount").label, "내 투구 수 0")
            }
            capture("before")

            if pitcher {
                let pitch = app.buttons["gamePitch"]
                XCTAssertTrue(pitch.waitForExistence(timeout: 8) && pitch.isEnabled, title)
                pitch.tap()
                Thread.sleep(forTimeInterval: 0.80)
                app.buttons["gameRelease"].tap()
            } else {
                app.buttons["gameInput-swing"].tap()
                let touch = app.buttons["battingTouchSurface"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                touch.tap()
                Thread.sleep(forTimeInterval: 0.86)
                touch.tap()
            }
            waitForField("inplay")
            let receipt = app.staticTexts["homeRunCelebration"]
            XCTAssertTrue(receipt.waitForExistence(timeout: 20))
            let liveReceipt = receipt.label
            XCTAssertTrue(liveReceipt.hasPrefix(scoringSide) && liveReceipt.contains("비거리 "), liveReceipt)
            let distance = try XCTUnwrap(liveReceipt.components(separatedBy: "비거리 ").last)
            let runs = try XCTUnwrap(Int(liveReceipt.dropFirst(scoringSide.count + 1).prefix(while: \.isNumber)))
            let headline = runs == 1 ? "SOLO HOME RUN" : runs == 4 ? "GRAND SLAM" : "\(runs)-RUN HOME RUN"

            let stage = element("homeRunStage")
            let liveFinished = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: stage)
            XCTAssertEqual(XCTWaiter.wait(for: [liveFinished], timeout: 15), .completed, title)
            if portland != nil {
                let liveIDs = ["careerGameInning", "careerGameScore", "careerGameCount", "boardPitchName", "boardPitchSpeed", "boardPitchCount"]
                let committed = liveIDs.map { element($0).label }
                let beforeScore = try scorePair(boardScore)
                XCTAssertEqual(try scorePair(committed[1]), [beforeScore[0], beforeScore[1] + runs])
                XCTAssertEqual(element("boardPitchCount").label, "내 투구 수 1")
                app.terminate(); app.launch()
                XCTAssertTrue(arena.waitForExistence(timeout: 40))
                XCTAssertTrue(app.buttons["gamePitch"].isEnabled)
                XCTAssertFalse(stage.exists)
                XCTAssertEqual(liveIDs.map { element($0).label }, committed)
                capture("resumed")
            }
            app.buttons["gameAutomatic"].tap()
            app.buttons["진행하고 결과 저장"].tap()
            XCTAssertTrue(element("gameResultSaved").waitForExistence(timeout: 60))
            let resultIDs = ["gameFinalScore", "gameResultFatigue", pitcher ? "gameResult-runsAllowed" : "gameResult-homeRuns"]
                + (portland == nil ? [] : ["careerGameFinished", "gameResult-pitches"])
            let originalResult = resultIDs.map { element($0).label }

            let highlights = app.buttons["openMatchHighlights"]
            reveal(highlights, in: app); highlights.tap()
            let filter = app.buttons["matchHighlightsFilter-homeRun"]
            XCTAssertTrue(filter.waitForExistence(timeout: 8)); filter.tap()
            // The pro fixture verifies the real pre-input snapshot is the first plate appearance in this half.
            let rows = app.buttons.matching(identifier: "matchHighlight-\(openingHalf):0")
            let row = rows.firstMatch
            reveal(row, in: app)
            XCTAssertEqual(rows.count, 1, liveReceipt)
            let rowLabel = row.label
            XCTAssertTrue(rowLabel.hasPrefix(inning) && rowLabel.contains(headline) && rowLabel.contains(distance), rowLabel)
            XCTAssertEqual(rowLabel.contains("내 타석"), !pitcher, rowLabel)
            row.tap()
            XCTAssertTrue(element("matchHighlightReplay").waitForExistence(timeout: 12))
            waitForField("highlight")
            XCTAssertTrue(receipt.waitForExistence(timeout: 20))
            XCTAssertEqual(receipt.label, liveReceipt)
            XCTAssertTrue(app.staticTexts["matchHighlightReplayFinished"].waitForExistence(timeout: 15))
            app.buttons["closeMatchHighlightReplay"].tap()
            XCTAssertTrue(filter.isSelected && row.exists)
            XCTAssertEqual(row.label, rowLabel)
            app.buttons["closeMatchHighlights"].tap()
            XCTAssertEqual(resultIDs.map { element($0).label }, originalResult)
            if portland != nil {
                app.terminate(); app.launch()
                XCTAssertTrue(element("gameResultSaved").waitForExistence(timeout: 40))
                XCTAssertEqual(resultIDs.map { element($0).label }, originalResult)
                XCTAssertFalse(app.buttons["gameAutomatic"].exists)
                reveal(highlights, in: app); highlights.tap()
                XCTAssertTrue(filter.waitForExistence(timeout: 8)); filter.tap()
                reveal(row, in: app)
                XCTAssertEqual(rows.count, 1, liveReceipt)
                XCTAssertEqual(row.label, rowLabel)
                app.buttons["closeMatchHighlights"].tap()
                capture("reopened result")
            }

            let audit = XCTAttachment(string: "\(team) (\(id))\n\(boardScore)\n\(rowLabel)\n\(liveReceipt)")
            audit.name = "\(title) audit"
            audit.lifetime = .keepAlways
            add(audit)
        }
    }

    @MainActor func testV191SavedFieldHighlightReturnsToUnchangedResult() throws {
        continueAfterFailure = false
        let app = try launchIsolatedCareerQA(pitcher: false)
        defer { app.terminate() }

        let automatic = app.buttons["gameAutomatic"]
        XCTAssertTrue(automatic.waitForExistence(timeout: 30))
        automatic.tap()
        app.buttons["진행하고 결과 저장"].tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "gameResultSaved").firstMatch.waitForExistence(timeout: 60))
        let score = app.staticTexts["gameFinalScore"].label
        let fatigue = app.staticTexts["gameResultFatigue"].label

        let highlights = app.buttons["openMatchHighlights"]
        reveal(highlights, in: app)
        highlights.tap()
        let final = app.staticTexts["highlightFinalScore"]
        XCTAssertTrue(final.waitForExistence(timeout: 8))
        let list = app.scrollViews["matchHighlightsList"]
        XCTAssertTrue(list.waitForExistence(timeout: 5))
        XCTAssertFalse(final.frame.isEmpty)
        XCTAssertTrue(list.frame.contains(final.frame), "최종 점수가 목록 첫 화면에 보여야 합니다")
        let displayed = final.label
        let all = app.buttons["highlightPlayAll"]
        let photo = XCTAttachment(screenshot: app.screenshot())
        photo.name = "career-highlight-gallery"; photo.lifetime = .keepAlways; add(photo)
        XCTAssertTrue(all.waitForExistence(timeout: 5), app.staticTexts["matchHighlightsCount"].label)
        reveal(all, in: app)
        XCTAssertTrue(all.isHittable)
        all.tap()
        let next = app.buttons["highlightAdvance"]
        XCTAssertTrue(next.waitForExistence(timeout: 8))
        XCTAssertTrue(next.label.hasPrefix("1 /"))
        next.tap()
        XCTAssertTrue(app.buttons["closeMatchHighlightReplay"].waitForExistence(timeout: 8))
        XCTAssertTrue(next.label.hasPrefix("2 /"))
        app.buttons["closeMatchHighlightReplay"].tap()
        XCTAssertTrue(final.waitForExistence(timeout: 8))
        XCTAssertEqual(final.label, displayed)
        let field = app.buttons["matchHighlightsFilter-field"]
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        field.tap()
        let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "matchHighlight-")).firstMatch
        reveal(row, in: app)
        let rowLabel = row.label
        let rowID = row.identifier
        row.tap()
        XCTAssertTrue(app.otherElements["fieldReplayCanvas"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["matchHighlightReplayFinished"].waitForExistence(timeout: 35))
        app.buttons["closeMatchHighlightReplay"].tap()
        XCTAssertTrue(field.isSelected)
        XCTAssertEqual(app.buttons[rowID].label, rowLabel)
        XCTAssertTrue(app.buttons[rowID].isHittable)
        app.buttons["closeMatchHighlights"].tap()
        XCTAssertEqual(app.staticTexts["gameFinalScore"].label, score)
        XCTAssertEqual(app.staticTexts["gameResultFatigue"].label, fatigue)
    }

    @MainActor func testV191OpponentWalkOffHomeRunPublishesLossAfterHomeArrival() throws {
        try verifyOpponentHomeRun("walk-off", title: "WALK-OFF HOME RUN", runs: 2)
    }

    @MainActor func testV191OpponentGoAheadHomeRunReplaysSpecialPresentation() throws {
        try verifyOpponentHomeRun("go-ahead", title: "GO-AHEAD HOME RUN", runs: 3)
    }

    @MainActor func testV191OpponentGrandSlamReplaysSpecialPresentation() throws {
        try verifyOpponentHomeRun("grand-slam", title: "GRAND SLAM", runs: 4)
    }

    @MainActor private func launchIsolatedCareerQA(pitcher: Bool, arguments: [String] = []) throws -> XCUIApplication {
        guard Bundle(for: CareerFlowTests.self).bundleIdentifier == "dev.bm.career.performanceqa.bmuitests" else {
            throw XCTSkip("Requires the BM-QA scheme and its isolated app bundle.")
        }
        let app = XCUIApplication()
        let base = ["-live-career-autoplay", "-qa-session", UUID().uuidString, "-bm.fieldPlaybackMode.v1", "system"]
        app.launchArguments = base + (pitcher ? ["-qa-pitcher"] : []) + arguments
        app.launch()
        return app
    }

    @MainActor func testPlayerOrdinaryFoulShowsMovingBallBeforeTheNextPitchAndReopens() throws {
        try checkPlayerFoul(reduced: false)
    }

    @MainActor func testPlayerReducedFoulShowsEndpointBeforeNextInputAndReopens() throws {
        try checkPlayerFoul(reduced: true)
    }

    @MainActor private func checkPlayerFoul(reduced: Bool) throws {
        continueAfterFailure = false
        let app = try launchIsolatedCareerQA(pitcher: true, arguments: [
            "-qa-ordinary-foul", reduced ? "-qa-foul-reduced" : "-qa-foul-full", "-bm-music-enabled", "NO", "-bm-sound-enabled", "NO",
            "-bm-umpire-voice-enabled", "NO", "-bm-haptics-enabled", "NO"])
        defer { app.terminate() }
        let pitch = app.buttons["gamePitch"]
        let trace = app.descendants(matching: .any).matching(identifier: "playerFoulTrace").firstMatch
        let field = app.descendants(matching: .any).matching(identifier: "careerMatchField").firstMatch
        let course = app.descendants(matching: .any).matching(identifier: "pitchCourseControl").firstMatch
        waitForEnabled(pitch, timeout: 90)
        let before = try XCTUnwrap(field.value as? String)
        XCTAssertTrue(course.exists)
        pitch.tap()
        Thread.sleep(forTimeInterval: 0.8)
        app.buttons["gameRelease"].tap()
        let deadline = ProcessInfo.processInfo.systemUptime + 8
        var samples: [String] = []
        var captured = false
        while ProcessInfo.processInfo.systemUptime < deadline {
            if trace.exists, let value = trace.value as? String, !value.isEmpty, value != samples.last {
                samples.append(value)
                if !captured, value.hasSuffix(reduced ? "/false" : "/true") {
                    captured = true
                    let shot = XCTAttachment(screenshot: app.screenshot())
                    shot.name = reduced ? "player-foul-endpoint" : "player-foul-moving-ball"; shot.lifetime = .keepAlways; add(shot)
                    XCTAssertFalse(course.exists, "파울 공이 움직이는 동안 투구 비교판이 구장을 가리지 않아야 합니다.")
                }
            } else if captured, samples.count >= 2 { break }
            RunLoop.current.run(until: Date().addingTimeInterval(0.045))
        }
        waitForEnabled(pitch, timeout: 12)
        let after = try XCTUnwrap(field.value as? String)
        XCTAssertTrue(course.exists)
        app.terminate(); app.launch()
        waitForEnabled(pitch, timeout: 40)
        let reopened = try XCTUnwrap(field.value as? String)
        let proof = XCTAttachment(string: ([before] + samples + [after, reopened]).joined(separator: "\n"))
        proof.name = "player-foul-path-and-next-input"; proof.lifetime = .keepAlways; add(proof)
        XCTAssertTrue(captured)
        if reduced {
            XCTAssertEqual(Set(samples).count, 1)
            XCTAssertTrue(samples.allSatisfy { $0.hasSuffix("/false") })
        } else {
            XCTAssertGreaterThanOrEqual(Set(samples.map { $0.split(separator: "/").prefix(2).joined(separator: "/") }).count, 2)
        }
        XCTAssertTrue(before.contains("0스트라이크"), before)
        XCTAssertTrue(after.contains("1스트라이크"), after)
        XCTAssertEqual(after, reopened)
        XCTAssertEqual(trace.value as? String, "")
        pitch.tap()
        waitForEnabled(app.buttons["gameRelease"], timeout: 10)
        XCTAssertEqual(trace.value as? String, "", "다음 투구 준비에서 이전 공 잔상이 없어야 합니다.")
    }

    @MainActor func testPlayerFlyLiveFieldAndSavedReplayKeepTheNextPitchState() throws {
        continueAfterFailure = false
        let app = try launchIsolatedCareerQA(pitcher: true, arguments: [
            "-qa-fair-fly", "-bm-music-enabled", "NO", "-bm-sound-enabled", "NO",
            "-bm-umpire-voice-enabled", "NO", "-bm-haptics-enabled", "NO"])
        defer { app.terminate() }
        func element(_ id: String) -> XCUIElement {
            app.descendants(matching: .any).matching(identifier: id).firstMatch
        }
        let pitch = app.buttons["gamePitch"]
        let stage = element("inplayFieldStage"), field = element("fieldReplayCanvas")
        let arena = element("careerMatchField")
        func finishField() {
            let limit = ProcessInfo.processInfo.systemUptime + 40
            let next = app.buttons["pitchEventContinue"]
            while ProcessInfo.processInfo.systemUptime < limit {
                if !stage.exists { return }
                if next.exists && next.isEnabled { next.tap(); break }
                RunLoop.current.run(until: Date().addingTimeInterval(0.12))
            }
            waitForEnabled(pitch, timeout: 12)
            XCTAssertFalse(stage.exists)
        }
        func capture(_ name: String) -> Data {
            let image = field.screenshot()
            let item = XCTAttachment(screenshot: image)
            item.name = name; item.lifetime = .keepAlways; add(item)
            return image.pngRepresentation
        }
        waitForEnabled(pitch, timeout: 90)
        pitch.tap()
        Thread.sleep(forTimeInterval: 0.8)
        app.buttons["gameRelease"].tap()
        XCTAssertTrue(field.waitForExistence(timeout: 25))
        XCTAssertTrue(field.label.contains("공중 타구"), field.label)
        let live = capture("player-fly-live-field-early")
        RunLoop.current.run(until: Date().addingTimeInterval(0.55))
        XCTAssertTrue(stage.exists)
        XCTAssertNotEqual(capture("player-fly-live-field-later"), live)
        finishField()
        waitForEnabled(pitch, timeout: 12)
        let after = try XCTUnwrap(arena.value as? String)
        reveal(app.buttons["gameLastPlayReplay"], in: app)
        app.buttons["gameLastPlayReplay"].tap()
        let saved = app.buttons["최근 수비·주루"]
        XCTAssertTrue(saved.waitForExistence(timeout: 5)); saved.tap()
        XCTAssertTrue(field.waitForExistence(timeout: 20))
        _ = capture("player-fly-saved-field")
        finishField()
        XCTAssertEqual(arena.value as? String, after)
        app.terminate(); app.launch()
        waitForEnabled(pitch, timeout: 40)
        XCTAssertEqual(arena.value as? String, after)
        let proof = XCTAttachment(string: after + "\n" + (arena.value as? String ?? ""))
        proof.name = "player-fly-saved-reopen-score-and-count"; proof.lifetime = .keepAlways; add(proof)
    }

    @MainActor func testPlayerStadiumBoardExpandsOnLiveHomeRunAndClosesAfterTheLastTouch() throws {
        continueAfterFailure = false
        // The go-ahead fixture loads first and second. Its first home approach leaves time
        // to observe the compact board before the runner rounds third.
        let expectedRuns = 3
        let app = try launchIsolatedCareerQA(pitcher: true, arguments: [
            "-qa-v191-opponent-homer", "go-ahead", "-qa-inplay-scoreboard-timing",
            "-bm-music-enabled", "NO", "-bm-sound-enabled", "NO",
            "-bm-umpire-voice-enabled", "NO", "-bm-haptics-enabled", "NO"])
        defer { app.terminate() }
        let clock = app.descendants(matching: .any).matching(identifier: "playerInplayScoreboardClock").firstMatch
        let stadium = app.descendants(matching: .any).matching(identifier: "playerInplayStadiumScoreboard").firstMatch
        let field = app.descendants(matching: .any).matching(identifier: "homeRunCanvas").firstMatch
        let pitch = app.buttons["gamePitch"]
        waitForEnabled(pitch, timeout: 90)
        pitch.tap()
        Thread.sleep(forTimeInterval: 0.8)
        app.buttons["gameRelease"].tap()
        var snapshots: [[String]] = []
        var compact: CGRect?, expanded: CGRect?
        func capture(_ name: String) {
            let shot = XCTAttachment(screenshot: app.screenshot())
            shot.name = name; shot.lifetime = .keepAlways; add(shot)
        }
        let deadline = ProcessInfo.processInfo.systemUptime + 30
        while ProcessInfo.processInfo.systemUptime < deadline {
            if clock.exists, let raw = clock.value as? String {
                let row = raw.components(separatedBy: "/")
                if row.count == 9, row != snapshots.last {
                    snapshots.append(row)
                    if row[5] == "false", compact == nil {
                        XCTAssertTrue(field.exists)
                        compact = stadium.frame
                        capture("player-inplay-scoreboard-compact")
                    }
                    if row[5] == "true", expanded == nil {
                        expanded = stadium.frame
                        capture("player-inplay-scoreboard-expanded")
                    }
                    if row[4] == "false", let time = Double(row[0]), let end = Double(row[3]), time >= end {
                        capture("player-inplay-scoreboard-collapsed")
                        break
                    }
                }
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.08))
        }
        let proof = XCTAttachment(string: snapshots.map { $0.joined(separator: "/") }.joined(separator: "\n"))
        proof.name = "player-home-approach-touch-collapse"; proof.lifetime = .keepAlways; add(proof)
        let early = try XCTUnwrap(snapshots.first { $0[4] == "false" && (Double($0[0]) ?? .infinity) < (Double($0[1]) ?? -1) })
        let expandedSample = try XCTUnwrap(snapshots.first { $0[4] == "true" })
        let collapsed = try XCTUnwrap(snapshots.first { $0[4] == "false" && (Double($0[0]) ?? -1) >= (Double($0[3]) ?? .infinity) })
        let start = try XCTUnwrap(Double(expandedSample[1])), touch = try XCTUnwrap(Double(expandedSample[2]))
        let end = try XCTUnwrap(Double(expandedSample[3]))
        let base = try XCTUnwrap(Int(early[7]))
        let inning = try XCTUnwrap(Int(early[8]))
        XCTAssertEqual(end - touch, 1.5, accuracy: 0.000001)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(Double(expandedSample[0])), start)
        XCTAssertTrue(snapshots.contains { (Int($0[7]) ?? -1) > base && (Int($0[7]) ?? .max) < base + expectedRuns },
                      "둘 이상의 주자가 있는 실제 홈런에서 홈인 사이에 점수가 순차 증가해야 합니다.")
        XCTAssertEqual(collapsed[5], "false")
        XCTAssertEqual(collapsed[7], String(base + expectedRuns))
        XCTAssertEqual(collapsed[8], String(inning + expectedRuns))
        XCTAssertEqual(collapsed[6], early[6])
        XCTAssertGreaterThan(try XCTUnwrap(expanded).width, try XCTUnwrap(compact).width)
    }

    @MainActor private func verifyOpponentHomeRun(_ scenario: String, title: String, runs: Int) throws {
        continueAfterFailure = false
        let app = try launchIsolatedCareerQA(pitcher: true, arguments: ["-qa-v191-opponent-homer", scenario])
        defer { app.terminate() }

        func element(_ identifier: String) -> XCUIElement {
            app.descendants(matching: .any).matching(identifier: identifier).firstMatch
        }

        func scores(_ board: XCUIElement) throws -> [Int] {
            let items = board.descendants(matching: .any)
            let score = items.matching(identifier: "careerGameScore").firstMatch
            let label = score.exists ? score.label : ["boardTeam-away","boardTeam-home"].map {
                items.matching(identifier: $0).firstMatch.label
            }.joined(separator: " / ")
            let pattern = try NSRegularExpression(pattern: #"득점 (\d+), 안타"#)
            let values = pattern.matches(in: label, range: NSRange(label.startIndex..., in: label)).compactMap { match in
                Range(match.range(at: 1), in: label).flatMap { Int(label[$0]) }
            }
            XCTAssertEqual(values.count, 2, label)
            return values
        }

        func capture(_ label: String) {
            let attachment = XCTAttachment(screenshot: app.screenshot())
            attachment.name = "V191 \(scenario) \(label)"
            attachment.lifetime = .keepAlways
            add(attachment)
        }

        func watchHomeRun(_ label: String, prePitchScores: [Int]? = nil) throws -> String {
            let canvas = element("homeRunCanvas")
            let phase = app.staticTexts["homeRunPhase"]
            let team = app.staticTexts["homeRunScoringTeam"]
            let receipt = app.staticTexts["homeRunCelebration"]
            XCTAssertTrue(canvas.waitForExistence(timeout: 15), label)
            // With the bases loaded, the runner on third can score before the rounding phase begins.
            func watchTouches(_ range: ClosedRange<Int>, from initial: [Int]) throws {
                let scoreboard = element("inplayScoreboard")
                for run in range {
                    let deadline = ProcessInfo.processInfo.systemUptime + 9
                    let expected = [initial[0], initial[1] + run]
                    var observed = try scores(scoreboard)
                    while observed == [initial[0], initial[1] + run - 1], ProcessInfo.processInfo.systemUptime < deadline {
                        RunLoop.current.run(until: Date().addingTimeInterval(0.12))
                        observed = try scores(scoreboard)
                    }
                    XCTAssertEqual(observed, expected, "\(run)번째 홈인")
                    XCTAssertFalse(receipt.exists, "타자 홈인 전 득점 확정 금지")
                    capture("live touch \(run)")
                }
            }
            if scenario == "grand-slam", let prePitchScores {
                XCTAssertEqual(try scores(element("inplayScoreboard")), prePitchScores)
                try watchTouches(1...1, from: prePitchScores)
            }
            let rounding = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "주자 일주"), object: phase)
            XCTAssertEqual(XCTWaiter.wait(for: [rounding], timeout: 14), .completed, label)
            XCTAssertEqual(team.label, "상대 팀 홈런", label)
            XCTAssertFalse(receipt.exists, label)
            XCTAssertFalse(canvas.label.contains(title), "득점 확정 전에 결과 배너를 읽으면 안 됩니다")
            XCTAssertNotEqual(canvas.value as? String, "홈 도착 완료", label)
            if let prePitchScores {
                if scenario != "grand-slam" {
                    XCTAssertEqual(try scores(element("inplayScoreboard")), prePitchScores)
                }
                if scenario == "walk-off" {
                    XCTAssertFalse(element("gameResultSaved").exists)
                    XCTAssertFalse(element("careerGameFinished").exists)
                }
            }
            capture("\(label) rounding")
            if scenario == "grand-slam", let prePitchScores {
                try watchTouches(2...3, from: prePitchScores)
            }
            XCTAssertTrue(receipt.waitForExistence(timeout: 20), label)
            XCTAssertEqual(phase.label, "득점 확정", label)
            XCTAssertTrue(canvas.label.contains(title), canvas.label)
            XCTAssertEqual(canvas.value as? String, "홈 도착 완료", label)
            XCTAssertEqual(team.label, "상대 팀 득점 · \(runs)점", label)
            XCTAssertTrue(receipt.label.hasPrefix("상대 팀 \(runs)점"), receipt.label)
            XCTAssertTrue(receipt.label.contains("비거리"), receipt.label)
            capture("\(label) confirmed")
            return receipt.label
        }

        let field = element("careerMatchField")
        XCTAssertTrue(field.waitForExistence(timeout: 90), app.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: " / "))
        let board = element("matchScoreboard")
        let inning = board.staticTexts["careerGameInning"].label
        if scenario == "walk-off" { XCTAssertEqual(inning, "9회 말") }
        let bases = board.descendants(matching: .any).matching(NSPredicate(format: "label MATCHES %@", "주자 [123]([,·][123])*루( · 주자 정보 보기)?")).firstMatch
        XCTAssertTrue(bases.exists, board.debugDescription)
        XCTAssertEqual(bases.label.filter { "123".contains($0) }.count, runs - 1)
        let before = try scores(board)
        if scenario == "go-ahead" { XCTAssertGreaterThan(before[0], before[1]) }
        let expectedScores = [before[0], before[1] + runs]

        let pitch = app.buttons["gamePitch"]
        waitForEnabled(pitch, timeout: 10)
        pitch.tap()
        Thread.sleep(forTimeInterval: 0.8)
        let release = app.buttons["gameRelease"]
        XCTAssertTrue(release.exists)
        release.tap()
        let live = try watchHomeRun("live", prePitchScores: before)
        XCTAssertEqual(try scores(element("inplayScoreboard")), expectedScores)

        if scenario == "walk-off" {
            let skip = app.buttons["skipInstantReplay"]
            XCTAssertTrue(skip.waitForExistence(timeout: 10))
            XCTAssertTrue(element("instantReplay").exists)
            XCTAssertEqual(element("highlightPlaybackScore").label, "원정 \(expectedScores[0]) : \(expectedScores[1]) 홈")
            let contact = element("instantReplayContact")
            let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "끝내기 · 결승 홈인"), object: contact)
            XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 5), .completed)
            capture("instant-frozen")
            skip.tap()
        }
        let stage = element("homeRunStage")
        let finishedLive = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: stage)
        XCTAssertEqual(XCTWaiter.wait(for: [finishedLive], timeout: 15), .completed)
        if scenario != "walk-off" {
            app.buttons["gameAutomatic"].tap()
            app.buttons["진행하고 결과 저장"].tap()
        }
        XCTAssertTrue(element("gameResultSaved").waitForExistence(timeout: 60))
        if scenario == "walk-off" {
            XCTAssertEqual(element("careerGameFinished").label, "내 팀 패배")
            let score = element("gameFinalScore")
            XCTAssertEqual(score.value as? String, "\(expectedScores[0]):\(expectedScores[1])")
            XCTAssertTrue(score.label.contains(" \(expectedScores[0]) : \(expectedScores[1]) "), score.label)
        }
        let resultIDs = ["gameFinalScore", "careerGameFinished", "gameResultFatigue", "gameResult-pitches", "gameResult-runsAllowed"]
        let result = resultIDs.map { element($0).label }
        capture("result")

        let highlights = app.buttons["openMatchHighlights"]
        reveal(highlights, in: app)
        highlights.tap()
        let filter = app.buttons["matchHighlightsFilter-homeRun"]
        XCTAssertTrue(filter.waitForExistence(timeout: 8))
        filter.tap()
        let distance = try XCTUnwrap(live.components(separatedBy: "비거리 ").last)
        let runTitle = runs == 4 ? "GRAND SLAM" : "\(runs)-RUN HOME RUN"
        let matching = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label BEGINSWITH %@ AND label CONTAINS %@ AND label CONTAINS %@ AND NOT (label CONTAINS %@)",
                                                        "matchHighlight-", inning, distance, runTitle, "내 타석"))
        let row = matching.firstMatch
        reveal(row, in: app)
        XCTAssertTrue(row.exists)
        XCTAssertEqual(matching.count, 1)
        row.tap()
        XCTAssertTrue(element("matchHighlightReplay").waitForExistence(timeout: 10))
        XCTAssertEqual(try watchHomeRun("replay"), live)
        XCTAssertTrue(app.staticTexts["matchHighlightReplayFinished"].waitForExistence(timeout: 15))
        app.buttons["closeMatchHighlightReplay"].tap()
        XCTAssertTrue(row.exists && filter.isSelected)
        app.buttons["closeMatchHighlights"].tap()
        XCTAssertEqual(resultIDs.map { element($0).label }, result)

        if scenario == "walk-off" {
            app.terminate()
            app.launch()
            XCTAssertTrue(element("gameResultSaved").waitForExistence(timeout: 15))
            XCTAssertEqual(resultIDs.map { element($0).label }, result)
            XCTAssertFalse(pitch.exists)
        }
    }

    @MainActor func testHomeRunFlightBasesAndCelebrationBothRolesWithoutCareerStore() throws {
        let app=XCUIApplication();app.launchArguments=["-home-run-verification"];app.launch()
        for pitcher in [false,true] {
            if pitcher {app.buttons["homeRunVerifyRole"].tap()}
            app.buttons["homeRunVerifyFence"].tap()
            let canvas=app.otherElements["homeRunCanvas"]
            XCTAssertTrue(canvas.waitForExistence(timeout:3))
            XCTAssertFalse(app.staticTexts["homeRunCelebration"].exists)
            let flight=XCTAttachment(screenshot:app.screenshot());flight.name=pitcher ? "Pitcher home run fence flight":"Batter home run fence flight";flight.lifetime = .keepAlways;add(flight)
            app.buttons["homeRunVerifyBases"].tap();XCTAssertFalse(app.staticTexts["homeRunCelebration"].exists)
            app.buttons["homeRunVerifyHome"].tap()
            let celebration=app.staticTexts["homeRunCelebration"]
            XCTAssertTrue(celebration.waitForExistence(timeout:3))
            XCTAssertTrue(celebration.label.contains("m"));XCTAssertTrue(celebration.label.contains("4점"))
            let home=XCTAttachment(screenshot:app.screenshot());home.name=pitcher ? "Pitcher home run home arrival banner":"Batter home run home arrival banner";home.lifetime = .keepAlways;add(home)
        }
        app.buttons["homeRunVerifyContact"].tap();app.buttons["homeRunVerifyPlay"].tap()
        XCTAssertFalse(app.staticTexts["homeRunCelebration"].exists)
        let banner=app.staticTexts["homeRunCelebration"]
        XCTAssertTrue(banner.waitForExistence(timeout:24),"Banner appears after the final runner reaches home")
        app.terminate();app.launchArguments=["-home-run-verification","-UIPreferredContentSizeCategoryName","UICTContentSizeCategoryAccessibilityXXXL"];app.launch()
        let home=app.buttons["homeRunVerifyHome"];reveal(home,in:app);home.tap()
        reveal(app.staticTexts["homeRunCelebration"],in:app)
        XCTAssertTrue(app.staticTexts["homeRunCelebration"].exists)
        let large=XCTAttachment(screenshot:app.screenshot());large.name="Home run accessibility banner";large.lifetime = .keepAlways;add(large)
    }

    @MainActor func testIntegratedTenPlayBoundariesBothRolesHandsAndReducedMotion() throws {
        let app=XCUIApplication();app.launchArguments=["-match-presentation-verification"];app.launch()
        let expected=["1루 세이프","땅볼 아웃","2루 슬라이딩","병살","태그업","중계","포구 실책","악송구","번트","홈런"]
        for pitcher in [false,true] {
            if pitcher {app.buttons["integratedRole"].tap();app.buttons["integratedHand"].tap()}
            for (index,name) in expected.enumerated() {
                XCTAssertEqual(app.staticTexts["integratedScenario"].label,name)
                if index==9 {XCTAssertFalse(app.staticTexts["homeRunCelebration"].exists)}
                else {
                    let phase=app.staticTexts["fieldReplayPhase"].label
                    XCTAssertFalse(phase.contains("세이프"));XCTAssertFalse(phase.contains("아웃"))
                }
                if [0,3,5,6,7,9].contains(index) {
                    app.swipeUp()
                    let canvas=app.otherElements[index == 9 ? "homeRunCanvas":"fieldReplayCanvas"]
                    XCTAssertTrue(canvas.exists)
                    XCTAssertLessThanOrEqual(canvas.frame.maxX,app.windows.firstMatch.frame.maxX+1)
                    let shot=XCTAttachment(screenshot:app.screenshot());shot.name="Integrated UI \(pitcher ? "pitcher-left":"batter-right") \(name)";shot.lifetime = .keepAlways;add(shot)
                    for _ in 0..<4 where !app.buttons["integratedEnd"].isHittable {app.swipeDown()}
                }
                app.buttons["integratedEnd"].tap()
                if index==9 {XCTAssertTrue(app.staticTexts["homeRunCelebration"].exists)}
                else {XCTAssertEqual(app.staticTexts["fieldReplayPhase"].label,"플레이 완료")}
                app.buttons["integratedEnd"].tap();app.buttons["integratedNext"].tap()
            }
        }
        app.buttons["integratedReduced"].tap()
        for _ in 0..<10 {
            app.buttons["integratedEnd"].tap();app.buttons["integratedEnd"].tap();app.buttons["integratedNext"].tap()
        }
        app.terminate();app.launchArguments=["-match-presentation-verification","-UIPreferredContentSizeCategoryName","UICTContentSizeCategoryAccessibilityXXXL"];app.launch()
        let next=app.buttons["integratedNext"];reveal(next,in:app)
        XCTAssertTrue(next.isHittable)
        let shot=XCTAttachment(screenshot:app.screenshot());shot.name="Integrated controls accessibility XXXL";shot.lifetime = .keepAlways;add(shot)
        next.tap();XCTAssertTrue(app.staticTexts["integratedScenario"].exists)
    }

    @MainActor func testActualCareerPhysicalPerformanceAndOneTimeResults() throws {
        guard Bundle.main.bundleIdentifier?.contains("performanceqa") == true else {
            throw XCTSkip("별도 performanceqa 타깃에서만 실제 기기 QA를 실행합니다.")
        }
        let app=XCUIApplication()
        for pitcher in [false,true] {
            app.terminate()
            app.launchArguments=["-live-career-performance","-match-render-performance","-qa-session",UUID().uuidString]
            app.launch()
            if pitcher {app.buttons["role-pitcher"].tap();app.buttons["hand-left"].tap()}
            createDashboardSample(app,name:pitcher ? "LivePitch":"LiveBat",motionStyle:true)
            reveal(app.buttons["restToday"],in:app);app.buttons["restToday"].tap()
            reveal(app.buttons["openCareerGame"],in:app);openCareerGame(in:app)
            driveActualCareerToField(app,pitcher:pitcher)
            let count=app.otherElements["careerGameCount"].label
            app.terminate();app.launch()
            reveal(app.buttons["openCareerGame"],in:app);openCareerGame(in:app)
            XCTAssertEqual(app.otherElements["careerGameCount"].label,count)
            app.buttons["gameAutomatic"].tap();app.buttons["진행하고 결과 저장"].tap()
            XCTAssertTrue(app.staticTexts["gameResultSaved"].waitForExistence(timeout:15))
            let result=app.staticTexts["careerGameFinished"].label
            reveal(app.buttons["gameReturnHome"],in:app);app.buttons["gameReturnHome"].tap()
            reveal(app.staticTexts["homeFatigue"],in:app);let fatigue=app.staticTexts["homeFatigue"].label
            app.terminate();app.launch()
            reveal(app.buttons["openCareerGame"],in:app);openCareerGame(in:app)
            XCTAssertTrue(app.staticTexts["gameResultSaved"].waitForExistence(timeout:10))
            XCTAssertEqual(app.staticTexts["careerGameFinished"].label,result)
            reveal(app.buttons["gameReturnHome"],in:app);app.buttons["gameReturnHome"].tap()
            reveal(app.staticTexts["homeFatigue"],in:app);XCTAssertEqual(app.staticTexts["homeFatigue"].label,fatigue)
        }
    }

    @MainActor private func driveActualCareerToField(_ app:XCUIApplication,pitcher:Bool) {
        let stage=app.descendants(matching:.any).matching(identifier:"inplayFieldStage").firstMatch
        let homer=app.descendants(matching:.any).matching(identifier:"homeRunStage").firstMatch
        var liveField=false
        for index in 0..<24 {
            let prepare=app.buttons[pitcher ? "gamePitch":"requestGamePitch"]
            waitForEnabled(prepare,timeout:45)
            if !pitcher {app.buttons[index%3 == 0 ? "gameInput-bunt":"gameInput-swing"].tap()}
            prepare.tap();Thread.sleep(forTimeInterval:pitcher ? 0.8:0.9)
            let release=app.buttons[pitcher ? "gameRelease":"gameHit"]
            if release.exists {release.tap()}
            if stage.waitForExistence(timeout:4) || homer.exists {
                liveField=true
                let shown=stage.exists ? stage:homer
                let shot=XCTAttachment(screenshot:app.screenshot());shot.name=pitcher ? "Actual pitcher live field":"Actual batter live field";shot.lifetime = .keepAlways;add(shot)
                let ended=XCTNSPredicateExpectation(predicate:NSPredicate(format:"exists == false"),object:shown)
                XCTAssertEqual(XCTWaiter.wait(for:[ended],timeout:45),.completed);break
            }
            if app.buttons["finishAfterPitcherChange"].exists {break}
        }
        XCTAssertTrue(liveField,"실제 경기 입력 뒤 인플레이가 발생해야 합니다.")
    }

    @MainActor func testActualCareerSingleProcessProfileBothRoles() throws {
        guard Bundle.main.bundleIdentifier?.contains("performanceqa") == true else {throw XCTSkip("별도 performanceqa 타깃 전용")}
        let app=XCUIApplication();app.activate()
        for pitcher in [false,true] {
            if pitcher {reveal(app.buttons["createOtherRole"],in:app);app.buttons["createOtherRole"].tap();app.buttons["hand-left"].tap()}
            createDashboardSample(app,name:pitcher ? "ProfilePitch":"ProfileBat",motionStyle:true)
            reveal(app.buttons["restToday"],in:app);app.buttons["restToday"].tap()
            reveal(app.buttons["openCareerGame"],in:app);openCareerGame(in:app)
            driveActualCareerToField(app,pitcher:pitcher)
            app.buttons["gameAutomatic"].tap();app.buttons["진행하고 결과 저장"].tap()
            XCTAssertTrue(app.staticTexts["gameResultSaved"].waitForExistence(timeout:15))
            reveal(app.buttons["gameReturnHome"],in:app);app.buttons["gameReturnHome"].tap()
        }
    }

}

extension CareerFlowTests {
    @MainActor func testRenewalRejectionKeepsRightsAndLocksOppositeChoiceBothRoles() throws {
        let app=XCUIApplication();app.launchArguments=["-career-path-verification","-career-age20","-selection-qualified","-renewal-verification"];app.launch()
        for role in ["batter","pitcher"] {
            let selector=app.buttons["homeRole-"+role];revealFit(selector,in:app);selector.tap()
            let open=app.buttons["openRenewalOffer"];revealFit(open,in:app);open.tap()
            let reject=app.buttons["rejectRenewalOffer"];revealFit(reject,in:app);reject.tap()
            app.buttons["confirmRenewalAcceptance"].firstMatch.tap()
            let rejected=app.staticTexts["renewalRejected"];revealFit(rejected,in:app);XCTAssertTrue(rejected.exists)
            XCTAssertFalse(app.buttons["acceptRenewalOffer"].exists);XCTAssertFalse(app.buttons["rejectRenewalOffer"].exists)
            app.navigationBars.buttons.element(boundBy:0).tap()
            let rights=app.staticTexts["contractRightsStatus"];revealFit(rights,in:app);XCTAssertTrue(rights.label.contains("보유권리 유지"))
        }
        app.terminate()
    }
    @MainActor func testClubReleaseBecomesUnsignedWithoutDateOrFatigueChangeBothRoles() throws {
        let app=XCUIApplication();app.launchArguments=["-career-path-verification","-career-age20","-selection-qualified","-renewal-verification","-release-verification"];app.launch()
        for role in ["batter","pitcher"] {
            let selector=app.buttons["homeRole-"+role];revealFit(selector,in:app);selector.tap()
            let date=app.staticTexts["calendarDate"].label,fatigue=app.staticTexts["homeFatigue"].label
            let release=app.buttons["confirmClubRelease"];revealFit(release,in:app);release.tap()
            app.buttons["commitClubRelease"].firstMatch.tap()
            let status=app.staticTexts["releasedUnsignedStatus"];revealFit(status,in:app);XCTAssertTrue(status.label.contains("보유권리 해제"))
            XCTAssertFalse(app.buttons["confirmClubRelease"].exists)
            let calendar=app.staticTexts["calendarDate"];revealFit(calendar,in:app);XCTAssertEqual(calendar.label,date);XCTAssertEqual(app.staticTexts["homeFatigue"].label,fatigue)
        }
        app.terminate()
    }
    @MainActor func testReleasedRetryShowsAdultEvaluationAndNoOfferReason() throws {
        let app=XCUIApplication();app.launchArguments=["-career-path-verification","-career-age20","-selection-qualified","-renewal-verification","-release-verification","-released-retry-verification"];app.launch()
        let status=app.staticTexts["retryReviewStatus"];revealFit(status,in:app);XCTAssertTrue(status.label.contains("재입단"))
        let offers=app.buttons["openDomesticOffers"];revealFit(offers,in:app);offers.tap()
        let empty=app.staticTexts["liveOffersEmpty"];XCTAssertTrue(empty.waitForExistence(timeout:3))
        XCTAssertFalse(app.buttons["acceptLiveOffer"].exists);app.terminate()
    }
}

extension CareerFlowTests {
    @MainActor func testCertifiedAssessmentBothRolesResumeAndCompleteWithoutOfficialResults() throws {
        let app=XCUIApplication();app.launchArguments=["-career-path-verification","-career-age20","-selection-qualified","-renewal-verification","-release-verification"];app.launch()
        for role in ["batter","pitcher"] {
            let selector=app.buttons["homeRole-"+role];revealFit(selector,in:app);selector.tap()
            let date=app.staticTexts["calendarDate"].label
            let release=app.buttons["confirmClubRelease"];revealFit(release,in:app);release.tap();app.buttons["commitClubRelease"].firstMatch.tap()
            let open=app.buttons["openCertification"];revealFit(open,in:app);open.tap()
            app.buttons["startCertification"].tap()
            XCTAssertTrue(app.staticTexts["certificationWindow"].label.contains("2036-04"))
            let next=app.buttons["advanceCertification"];revealFit(next,in:app);next.tap()
            let progress=app.staticTexts["certificationProgress"].label
            app.navigationBars.buttons.element(boundBy:0).tap()
            revealFit(open,in:app);open.tap();app.buttons["startCertification"].tap()
            XCTAssertEqual(app.staticTexts["certificationProgress"].label,progress)
            for _ in 1..<(role == "batter" ? 4:2) {let next=app.buttons["advanceCertification"];revealFit(next,in:app);next.tap()}
            let result=app.staticTexts["certificationResult"];revealFit(result,in:app);XCTAssertTrue(result.exists)
            XCTAssertFalse(app.buttons["advanceCertification"].exists)
            app.navigationBars.buttons.element(boundBy:0).tap()
            let current=app.staticTexts["calendarDate"];revealFit(current,in:app);XCTAssertEqual(current.label,date)
            XCTAssertTrue(app.staticTexts["releasedUnsignedStatus"].exists)
        }
        app.terminate()
    }
}

extension CareerFlowTests {
    @MainActor func testCollegeProOffersAcceptanceAndAcademicPendingBothRoles() throws {
        let app=XCUIApplication();app.launchArguments=["-career-path-verification","-career-age20","-selection-qualified","-college-pro-verification"];app.launch()
        for role in ["batter","pitcher"] {
            let selector=app.buttons["homeRole-"+role];revealFit(selector,in:app);selector.tap()
            let eligibility=app.staticTexts["collegeProEligibility"];revealFit(eligibility,in:app);XCTAssertTrue(eligibility.label.contains("자격 충족"))
            let review=app.staticTexts["collegeProReview"];revealFit(review,in:app);XCTAssertTrue(review.exists)
            let open=app.buttons["openDomesticOffers"];revealFit(open,in:app);open.tap()
            let detail=app.buttons["liveOfferDetail-rookie"];revealFit(detail,in:app);detail.tap()
            let guide=app.staticTexts["liveOfferDecisionGuide"];revealFit(guide,in:app);XCTAssertTrue(guide.label.contains("2033-04-01"))
            let accept=app.buttons["acceptLiveOffer"];revealFit(accept,in:app);accept.tap();app.buttons["confirmOfferDecision"].firstMatch.tap()
            let receipt=app.staticTexts["liveOfferDecisionReceipt"];revealFit(receipt,in:app);XCTAssertTrue(receipt.label.contains("예약"))
            app.navigationBars.buttons.element(boundBy:0).tap();app.navigationBars.buttons.element(boundBy:0).tap()
            let pending=app.staticTexts["collegeProTransitionStatus"];revealFit(pending,in:app);XCTAssertTrue(pending.label.contains("전환 예정"))
            let rights=app.staticTexts["contractRightsStatus"];revealFit(rights,in:app);XCTAssertTrue(rights.label.contains("대학 학적"))
        }
        app.terminate()
    }
}

extension CareerFlowTests {
    @MainActor func testOverseasEligibilityBothRolesShowEvidenceAndCaptureOnce() throws {
        let app=XCUIApplication();app.launchArguments=["-career-path-verification","-career-age20","-selection-qualified","-college-pro-verification"];app.launch()
        for role in ["batter","pitcher"] {
            let selector=app.buttons["homeRole-"+role];revealFit(selector,in:app);selector.tap()
            let status=app.staticTexts["overseasEligibility-mlbDevelopment"];revealFit(status,in:app);XCTAssertTrue(status.label.contains("검토 가능"))
            let detail=app.buttons["overseasEligibilityDetails"];revealFit(detail,in:app);detail.tap()
            let evidence=app.staticTexts["overseasServiceEvidence"];revealFit(evidence,in:app);XCTAssertTrue(evidence.label.contains("자료 미확인"))
            let capture=app.buttons["captureOverseasEligibility"];revealFit(capture,in:app);capture.tap()
            let saved=app.staticTexts["overseasEligibilitySaved"];revealFit(saved,in:app);XCTAssertTrue(saved.label.contains("1건"))
            revealFit(capture,in:app);capture.tap();XCTAssertTrue(saved.label.contains("1건"))
        }
        app.terminate()
    }
}

extension CareerFlowTests {
    @MainActor func testOverseasReportBothRolesShowsFrozenAdultComparisonAndGrowth() throws {
        let app=XCUIApplication();app.launchArguments=["-career-path-verification","-career-age20","-selection-qualified","-college-pro-verification"];app.launch()
        for role in ["batter","pitcher"] {
            let selector=app.buttons["homeRole-"+role];revealFit(selector,in:app);selector.tap()
            let open=app.buttons["openOverseasReport"];revealFit(open,in:app);open.tap()
            let capture=app.buttons["captureOverseasReport"];capture.tap()
            let date=app.staticTexts["overseasReportDate"];XCTAssertTrue(date.waitForExistence(timeout:5));let frozen=date.label
            revealFit(app.buttons["overseasScoutSection-records"], in: app); app.buttons["overseasScoutSection-records"].tap()
            let comparison=app.staticTexts["overseasComparison"].firstMatch;revealFit(comparison,in:app);XCTAssertTrue(comparison.exists)
            revealFit(app.buttons["overseasScoutSection-growth"], in: app); app.buttons["overseasScoutSection-growth"].tap()
            let projection=app.staticTexts["overseasProjection-"+(role == "batter" ? "slugger":"starter")];revealFit(projection,in:app);XCTAssertTrue(projection.label.contains("기준"))
            revealFit(capture,in:app);capture.tap();XCTAssertEqual(date.label,frozen)
            XCTAssertFalse(app.staticTexts["overseasReportError"].exists)
            app.navigationBars.buttons.element(boundBy:0).tap()
        }
        app.terminate()
    }
}

extension CareerFlowTests {
    @MainActor func testOverseasMarketBothRolesShowsInterestAsSeparateFromOffers() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-career-path-verification", "-career-age20", "-selection-qualified", "-college-pro-verification"]
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.staticTexts["homePlayerName"].waitForExistence(timeout: 60))
        for role in ["batter","pitcher"] {
            v168ScoutSelectRole(role, expectedName: role == "batter" ? "CareerBat" : "CareerPitch", app: app)
            v168ScoutMenu("career", app: app)
            v168ScoutTap("facility-contracts", app: app)
            v168ScoutTap("openOverseasReport", app: app)
            v168ScoutTap("captureOverseasReport", app: app)
            v168ScoutTap("overseasScoutSection-clubs", app: app)
            let cards = app.staticTexts.matching(identifier: "overseasClubInterest")
            XCTAssertTrue(cards.firstMatch.waitForExistence(timeout: 8))
            let all = app.buttons["overseasInterestDetails"]
            XCTAssertLessThanOrEqual(cards.count, 2)
            if all.exists {
                XCTAssertEqual(cards.count, 2)
                XCTAssertTrue(all.label.contains("관심 구단 더보기"))
                v168ScoutTap("overseasInterestDetails", app: app)
                let expanded = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                    cards.count > 2 && all.label.contains("관심 구단 접기")
                }, object: app)
                XCTAssertEqual(XCTWaiter.wait(for: [expanded], timeout: 8), .completed)
            }
            XCTAssertFalse(app.buttons["acceptOverseasOffer"].exists)
            app.navigationBars.buttons.element(boundBy: 0).tap()
            let summary = app.staticTexts["homeOverseasInterest"]
            XCTAssertTrue(summary.waitForExistence(timeout: 8))
            XCTAssertTrue(summary.label.contains("정식 제의 별도"))
            let close = app.buttons["closeRoomDetail"]
            XCTAssertTrue(close.waitForExistence(timeout: 8))
            close.tap()
            v168ScoutMenu("home", app: app)
        }
    }
}

extension CareerFlowTests {
    @MainActor func testOverseasDevelopmentActualOffersAcceptAndKeepCollegeUntilActivationBothRoles() throws {
        let app=XCUIApplication();app.launchArguments=["-career-path-verification","-career-age20","-selection-qualified","-college-pro-verification"];app.launch()
        for role in ["batter","pitcher"] {
            let selector=app.buttons["homeRole-"+role];revealFit(selector,in:app);selector.tap()
            let report=app.buttons["openOverseasReport"];revealFit(report,in:app);report.tap();app.buttons["captureOverseasReport"].tap();app.navigationBars.buttons.element(boundBy:0).tap()
            let open=app.buttons["openOverseasContracts"];revealFit(open,in:app);open.tap()
            app.buttons["registerOverseasApplicant"].tap();app.buttons["evaluateOverseasOffers"].tap()
            let accept=app.buttons["acceptOverseasOffer"].firstMatch;revealFit(accept,in:app);accept.tap();app.buttons["confirmOverseasDecision"].firstMatch.tap()
            let status=app.staticTexts["overseasOfferDecision"].firstMatch;revealFit(status,in:app);XCTAssertTrue(status.label.contains("수락 완료"))
            XCTAssertFalse(app.staticTexts["overseasContractError"].exists)
            app.navigationBars.buttons.element(boundBy:0).tap()
            let rights=app.staticTexts["contractRightsStatus"];revealFit(rights,in:app);XCTAssertTrue(rights.label.contains("대학 학적"))
        }
        app.terminate()
    }
}

extension CareerFlowTests {
    @MainActor func testProCareerBothRolesShowsFirstTeamServiceAndConsentWithoutReleasingRights() throws {
        let app=XCUIApplication();app.launchArguments=["-career-path-verification","-career-age20","-selection-qualified","-renewal-verification","-pro-career-verification"];app.launch()
        for role in ["batter","pitcher"] {
            let selector=app.buttons["homeRole-"+role];revealFit(selector,in:app);selector.tap()
            let collect=app.buttons["collectProfessionalService"];revealFit(collect,in:app);collect.tap()
            let service=app.staticTexts["professionalServiceYears"];revealFit(service,in:app);XCTAssertTrue(service.label.contains("공식 개인 경기"))
            let consent=app.buttons["requestInternationalConsent"];revealFit(consent,in:app);consent.tap()
            let result=app.staticTexts["internationalConsentStatus"];revealFit(result,in:app);XCTAssertTrue(result.label.contains("이적 승인"))
            XCTAssertFalse(app.staticTexts["proCareerError"].exists)
            let rights=app.staticTexts["contractRightsStatus"];revealFit(rights,in:app);XCTAssertTrue(rights.label.contains("보유권리 유지"))
        }
        app.terminate()
    }
}

extension CareerFlowTests {
    @MainActor func testNPBProfessionalActualOffersAfterConsentAcceptBothRoles() throws {
        let app=XCUIApplication();app.launchArguments=["-career-path-verification","-career-age20","-selection-qualified","-renewal-verification","-pro-career-verification"];app.launch()
        for role in ["batter","pitcher"] {
            let selector=app.buttons["homeRole-"+role];revealFit(selector,in:app);selector.tap()
            let collect=app.buttons["collectProfessionalService"];revealFit(collect,in:app);collect.tap()
            let consent=app.buttons["requestInternationalConsent"];revealFit(consent,in:app);consent.tap()
            let open=app.buttons["openOverseasContracts"];revealFit(open,in:app);open.tap()
            app.buttons["registerOverseasApplicant"].tap();app.buttons["evaluateOverseasOffers"].tap()
            let accept=app.buttons["acceptOverseasOffer"].firstMatch;revealFit(accept,in:app);XCTAssertTrue(accept.exists);accept.tap();app.buttons["confirmOverseasDecision"].firstMatch.tap()
            let status=app.staticTexts["overseasOfferDecision"].firstMatch;revealFit(status,in:app);XCTAssertTrue(status.label.contains("수락 완료"))
            XCTAssertFalse(app.staticTexts["overseasContractError"].exists)
            app.navigationBars.buttons.element(boundBy:0).tap()
        }
        app.terminate()
    }
}

extension CareerFlowTests {
    @MainActor func testOverseasRenewalBothRolesShowsConditionsAndAcceptsWithoutChangingAffiliation() throws {
        let app=XCUIApplication();app.launchArguments=["-career-path-verification","-career-age20","-selection-qualified","-college-pro-verification","-overseas-renewal-verification"];app.launch()
        for role in ["batter","pitcher"] {
            let selector=app.buttons["homeRole-"+role];revealFit(selector,in:app);selector.tap()
            let open=app.buttons["openOverseasRenewal"];revealFit(open,in:app);XCTAssertTrue(open.exists);open.tap()
            let evaluate=app.buttons["evaluateOverseasRenewal"];revealFit(evaluate,in:app);evaluate.tap()
            let accept=app.buttons["acceptOverseasRenewal"];revealFit(accept,in:app);XCTAssertTrue(accept.exists)
            let before=XCTAttachment(screenshot:app.screenshot());before.name="overseas-renewal-"+role+"-terms";before.lifetime = .keepAlways;add(before)
            accept.tap();app.buttons["confirmOverseasRenewal"].firstMatch.tap()
            let decision=app.staticTexts["overseasRenewalDecision"];revealFit(decision,in:app)
            XCTAssertTrue(decision.label.contains("수락 완료"));XCTAssertFalse(app.staticTexts["overseasRenewalError"].exists)
            app.navigationBars.buttons.element(boundBy:0).tap()
            let pending=app.staticTexts["overseasPendingRenewal"];revealFit(pending,in:app);XCTAssertTrue(pending.label.contains("갱신 예정"))
            let after=XCTAttachment(screenshot:app.screenshot());after.name="overseas-renewal-"+role+"-home";after.lifetime = .keepAlways;add(after)
        }
        app.terminate()
    }
}

extension CareerFlowTests {
    @MainActor func testOverseasReleaseBothRolesConfirmRightsAndOpenResumableCertification() throws {
        let app=XCUIApplication();app.launchArguments=["-career-path-verification","-career-age20","-selection-qualified","-college-pro-verification","-overseas-renewal-verification","-overseas-release-verification"];app.launch()
        for role in ["batter","pitcher"] {
            let selector=app.buttons["homeRole-"+role];revealFit(selector,in:app);selector.tap()
            let release=app.buttons["confirmOverseasRelease"];revealFit(release,in:app);XCTAssertTrue(release.exists)
            let before=XCTAttachment(screenshot:app.screenshot());before.name="overseas-release-"+role+"-notice";before.lifetime = .keepAlways;add(before)
            release.tap();app.buttons["commitOverseasRelease"].firstMatch.tap()
            let status=app.staticTexts["overseasReleasedUnsigned"];revealFit(status,in:app);XCTAssertTrue(status.label.contains("권리 해제"))
            XCTAssertFalse(app.staticTexts["overseasReleaseError"].exists)
            let link=app.buttons["openCertification"];revealFit(link,in:app);link.tap();app.buttons["startCertification"].tap()
            app.buttons["advanceCertification"].tap()
            XCTAssertTrue(app.staticTexts["certificationProgress"].label.hasPrefix("1 /"));XCTAssertFalse(app.staticTexts["certificationError"].exists)
            app.navigationBars.buttons.element(boundBy:0).tap()
            let again=app.buttons["openCertification"];revealFit(again,in:app);again.tap();app.buttons["startCertification"].tap()
            XCTAssertTrue(app.staticTexts["certificationProgress"].label.hasPrefix("1 /"))
            let after=XCTAttachment(screenshot:app.screenshot());after.name="overseas-release-"+role+"-certification-resume";after.lifetime = .keepAlways;add(after)
            app.navigationBars.buttons.element(boundBy:0).tap()
        }
        app.terminate()
    }
}

extension CareerFlowTests {
    @MainActor func testFAManagementShowsSeparateCareerAndDeclaresQualifiedPitcherOnly() throws {
        let app=XCUIApplication();app.launchArguments=["-career-path-verification","-career-age20","-selection-qualified","-renewal-verification","-pro-career-verification","-fa-verification"];app.launch()
        XCTAssertTrue(app.buttons["homeRole-batter"].waitForExistence(timeout:180))
        let batter=app.buttons["homeRole-batter"];revealFit(batter,in:app);batter.tap()
        let progress=app.staticTexts["faServiceProgress"];revealFit(progress,in:app);XCTAssertTrue(progress.label.contains("NPB 1 / 9"))
        let attempt=app.buttons["declareFA"];revealFit(attempt,in:app);attempt.tap();app.buttons["confirmFADeclaration"].firstMatch.tap()
        let error=app.staticTexts["faManagementError"];revealFit(error,in:app);XCTAssertTrue(error.label.contains("정식 FA"));XCTAssertFalse(app.staticTexts["faDeclarationStatus"].exists)
        let before=XCTAttachment(screenshot:app.screenshot());before.name="fa-batter-not-qualified";before.lifetime = .keepAlways;add(before)
        let pitcher=app.buttons["homeRole-pitcher"];revealFit(pitcher,in:app);pitcher.tap()
        let qualified=app.staticTexts["faServiceProgress"];revealFit(qualified,in:app);XCTAssertTrue(qualified.label.contains("NPB 9 / 9"))
        let declare=app.buttons["declareFA"];revealFit(declare,in:app);declare.tap();app.buttons["confirmFADeclaration"].firstMatch.tap()
        let status=app.staticTexts["faDeclarationStatus"];revealFit(status,in:app);XCTAssertTrue(status.label.contains("권리 해제 예정"));XCTAssertFalse(app.staticTexts["faManagementError"].exists)
        let after=XCTAttachment(screenshot:app.screenshot());after.name="fa-pitcher-declaration-pending";after.lifetime = .keepAlways;add(after)
        let report=app.buttons["openOverseasReport"];revealFit(report,in:app);report.tap();app.buttons["captureOverseasReport"].tap();app.navigationBars.buttons.element(boundBy:0).tap()
        let offers=app.buttons["openOverseasContracts"];revealFit(offers,in:app);offers.tap();app.buttons["evaluateOverseasOffers"].tap()
        let basis=app.staticTexts["overseasMobilityBasis"].firstMatch;revealFit(basis,in:app);XCTAssertTrue(basis.label.contains("정식 FA"));XCTAssertFalse(app.staticTexts["overseasContractError"].exists)
        let final=XCTAttachment(screenshot:app.screenshot());final.name="fa-professional-offer-basis";final.lifetime = .keepAlways;add(final)
        app.terminate()
    }
}

extension CareerFlowTests {
    @MainActor func testContractMarketBothRolesShowsComparisonAndRenewalDecision() throws {
        let app=XCUIApplication();app.launchArguments=["-career-path-verification","-career-age20","-selection-qualified","-college-pro-verification","-overseas-renewal-verification"];app.launch()
        XCTAssertTrue(app.buttons["homeRole-batter"].waitForExistence(timeout:180))
        for role in ["batter","pitcher"] {
            let player=app.buttons["homeRole-"+role];revealFit(player,in:app);player.tap()
            let market=app.buttons["openContractMarket"];revealFit(market,in:app);market.tap()
            XCTAssertTrue(app.staticTexts["marketSummary"].waitForExistence(timeout:10))
            XCTAssertFalse(app.staticTexts["marketError"].exists)
            let renewal=app.buttons["marketRenewal"];revealFit(renewal,in:app);renewal.tap()
            let evaluate=app.buttons["evaluateOverseasRenewal"];revealFit(evaluate,in:app);evaluate.tap()
            XCTAssertFalse(app.staticTexts["overseasRenewalError"].exists)
            app.navigationBars.buttons.element(boundBy:0).tap()
            let status=app.staticTexts["marketOfferStatus"].firstMatch;revealFit(status,in:app);XCTAssertEqual(status.label,"검토 가능")
            let capture=XCTAttachment(screenshot:app.screenshot());capture.name="market-"+role+"-comparison";capture.lifetime = .keepAlways;add(capture)
            let decide=app.buttons["marketRenewal"];revealFit(decide,in:app);decide.tap()
            let accept=app.buttons["acceptOverseasRenewal"];revealFit(accept,in:app);accept.tap();app.buttons["confirmOverseasRenewal"].firstMatch.tap()
            app.navigationBars.buttons.element(boundBy:0).tap()
            let accepted=app.staticTexts["marketOfferStatus"].firstMatch;revealFit(accepted,in:app);XCTAssertTrue(accepted.label.contains("수락"))
            app.navigationBars.buttons.element(boundBy:0).tap()
        }
        app.terminate()
    }
}

extension CareerFlowTests {
    @MainActor func testUnifiedMarketTargetsAndProjectBothRoles() throws {
        let app=XCUIApplication();app.launchArguments=["-career-path-verification","-career-age20","-selection-qualified","-college-pro-verification","-career-objectives-verification"];app.launch()
        XCTAssertTrue(app.buttons["homeRole-batter"].waitForExistence(timeout:180))
        for role in ["batter","pitcher"] {
            let player=app.buttons["homeRole-"+role];revealFit(player,in:app);player.tap()
            let market=app.buttons["openContractMarket"];revealFit(market,in:app);market.tap()
            let history=app.buttons["marketHistory"];revealFit(history,in:app);history.tap()
            let domestic=app.staticTexts.matching(identifier:"domesticMarketEconomic").matching(NSPredicate(format:"label CONTAINS %@","지원지수")).firstMatch;revealFit(domestic,in:app);XCTAssertTrue(domestic.exists)
            app.navigationBars.buttons.element(boundBy:0).tap()
            let goals=app.buttons["openCareerObjectives"];revealFit(goals,in:app);goals.tap()
            let picker=app.buttons["targetClub"];XCTAssertTrue(picker.waitForExistence(timeout:15));picker.tap()
            let roleName=role == "batter" ? "수비":"선발 투수"
            app.buttons["인천 하버스 · "+roleName].firstMatch.tap()
            let save=app.buttons["saveCareerTarget"];revealFit(save,in:app);save.tap()
            let summary=app.staticTexts["careerTargetSummary"];revealFit(summary,in:app);XCTAssertTrue(summary.label.contains("국내 프로"))
            XCTAssertFalse(app.staticTexts["objectivesError"].exists)
            let before=XCTAttachment(screenshot:app.screenshot());before.name="objectives-"+role;before.lifetime = .keepAlways;add(before)
            let start=app.buttons["startCareerProject"];revealFit(start,in:app);start.tap()
            let status=app.staticTexts["projectStatus"];revealFit(status,in:app);XCTAssertEqual(status.label,"진행 중")
            XCTAssertFalse(app.staticTexts["projectError"].exists)
            let project=XCTAttachment(screenshot:app.screenshot());project.name="project-"+role;project.lifetime = .keepAlways;add(project)
            app.navigationBars.buttons.element(boundBy:0).tap()
            let again=app.buttons["openCareerObjectives"];revealFit(again,in:app);again.tap()
            let retained=app.staticTexts["projectStatus"];revealFit(retained,in:app);XCTAssertEqual(retained.label,"진행 중")
            app.navigationBars.buttons.element(boundBy:0).tap()
        }
        app.terminate()
    }
}


extension CareerFlowTests {
    @MainActor private func confirmPregameIfNeeded(in app:XCUIApplication) {
        let review=app.buttons["reviewOpponentPlan"]
        if review.waitForExistence(timeout:3) {review.tap()}
        let confirm=app.buttons["confirmGamePlan"]
        if confirm.waitForExistence(timeout:3) {revealFit(confirm,in:app);confirm.tap()}
    }
    @MainActor private func openCareerGame(in app:XCUIApplication) {
        app.buttons["openCareerGame"].tap();confirmPregameIfNeeded(in:app)
    }
    @MainActor func testPregameAnalysisChoiceResumeAndResultsBothRoles() throws {
        let app=XCUIApplication();app.launchArguments=["-career-path-verification"];app.launch()
        XCTAssertTrue(app.buttons["homeRole-batter"].waitForExistence(timeout:90))
        for role in ["batter","pitcher"] {
            let player=app.buttons["homeRole-"+role];revealFit(player,in:app);player.tap()
            let rest=app.buttons["restToday"];revealFit(rest,in:app);rest.tap()
            let game=app.buttons["openCareerGame"];revealFit(game,in:app);game.tap()
            XCTAssertTrue(app.staticTexts["oppositionTeam"].waitForExistence(timeout:10))
            app.buttons["opponentTab-plan"].tap()
            revealFit(app.staticTexts["planReason"],in:app);XCTAssertTrue(app.staticTexts["planReason"].exists)
            let chosen=role == "batter" ? "power":"innings"
            let choice=app.buttons["planChoice-"+chosen];revealFit(choice,in:app);choice.tap()
            let pre=XCTAttachment(screenshot:app.screenshot());pre.name="pregame-"+role;pre.lifetime = .keepAlways;add(pre)
            let confirm=app.buttons["confirmGamePlan"];revealFit(confirm,in:app);confirm.tap()
            let active=app.buttons["openLiveGamePlan"];XCTAssertTrue(active.waitForExistence(timeout:15))
            let expected=role == "batter" ? "장타 공략":"이닝 소화"
            XCTAssertTrue(active.label.contains(expected))
            active.tap();app.buttons["opponentTab-plan"].tap()
            revealFit(app.staticTexts["진행 중 · 최종 평가는 경기 종료 후"],in:app)
            XCTAssertTrue(app.staticTexts["진행 중 · 최종 평가는 경기 종료 후"].waitForExistence(timeout:10))
            let live=XCTAttachment(screenshot:app.screenshot());live.name="game-plan-live-"+role;live.lifetime = .keepAlways;add(live)
            app.navigationBars.buttons.element(boundBy:0).tap()
            app.navigationBars.buttons.element(boundBy:0).tap()
            let resume=app.buttons["openCareerGame"];revealFit(resume,in:app);resume.tap()
            XCTAssertTrue(app.buttons["openLiveGamePlan"].waitForExistence(timeout:15));XCTAssertFalse(app.buttons["confirmGamePlan"].exists)
            let auto=app.buttons["gameAutomatic"];XCTAssertTrue(auto.waitForExistence(timeout:10));auto.tap();app.buttons["진행하고 결과 저장"].tap()
            let result=app.staticTexts["gamePlanOutcome"];XCTAssertTrue(result.waitForExistence(timeout:90));revealFit(result,in:app);XCTAssertTrue(result.label.contains(expected))
            let after=XCTAttachment(screenshot:app.screenshot());after.name="game-plan-result-"+role;after.lifetime = .keepAlways;add(after)
            app.navigationBars.buttons.element(boundBy:0).tap()
        }
        app.terminate()
    }
}

extension CareerFlowTests {
    @MainActor func testGoalSpecialAssessmentBothRolesResumesAndConsumesOneAction() throws {
        let app=XCUIApplication();app.launchArguments=["-career-path-verification","-career-age20","-selection-qualified","-college-pro-verification","-career-objectives-verification","-goal-special-verification"];app.launch()
        XCTAssertTrue(app.buttons["homeRole-batter"].waitForExistence(timeout:120))
        for role in ["batter","pitcher"] {
            let player=app.buttons["homeRole-"+role];revealFit(player,in:app);player.tap()
            let open=app.buttons["openGoalSpecial"];revealFit(open,in:app);open.tap()
            XCTAssertTrue(app.staticTexts["specialTarget"].waitForExistence(timeout:15))
            let recommendation=app.staticTexts["specialTrainingRecommendation"];XCTAssertTrue(recommendation.exists)
            let start=app.buttons["startGoalAssessment"];revealFit(start,in:app);start.tap()
            let progress=app.staticTexts["goalAssessmentProgress"];revealFit(progress,in:app);XCTAssertTrue(progress.label.hasPrefix("0 / 2"))
            let advance=app.buttons["advanceGoalAssessment"];revealFit(advance,in:app);advance.tap()
            XCTAssertTrue(app.staticTexts["goalAssessmentProgress"].label.hasPrefix("1 / 2"))
            let continued=app.buttons["advanceGoalAssessment"];revealFit(continued,in:app)
            XCTAssertGreaterThanOrEqual(continued.frame.minY,app.staticTexts["goalAssessmentRecord"].frame.maxY)
            let partial=XCTAttachment(screenshot:app.screenshot());partial.name="goal-assessment-"+role+"-partial";partial.lifetime = .keepAlways;add(partial)
            app.navigationBars.buttons.element(boundBy:0).tap()
            let again=app.buttons["openGoalSpecial"];revealFit(again,in:app);again.tap()
            let resumed=app.staticTexts["goalAssessmentProgress"];revealFit(resumed,in:app);XCTAssertTrue(resumed.label.hasPrefix("1 / 2"))
            let finish=app.buttons["advanceGoalAssessment"];revealFit(finish,in:app);finish.tap()
            XCTAssertTrue(app.staticTexts["goalAssessmentProgress"].label.hasPrefix("2 / 2"));XCTAssertFalse(app.buttons["advanceGoalAssessment"].exists)
            let score=app.staticTexts["goalAssessmentScore"];revealFit(score,in:app);XCTAssertTrue(score.label.contains("최종"))
            XCTAssertFalse(app.staticTexts["goalSpecialError"].exists)
            let final=XCTAttachment(screenshot:app.screenshot());final.name="goal-assessment-"+role+"-completed";final.lifetime = .keepAlways;add(final)
            let daily=app.staticTexts["specialDailyState"];revealFit(daily,in:app);XCTAssertTrue(daily.label.contains("오늘 행동 완료"))
            XCTAssertFalse(app.buttons["startGoalSpecialTraining"].isEnabled)
            app.navigationBars.buttons.element(boundBy:0).tap()
        }
        app.terminate()
    }
    @MainActor func testGoalSpecialTrainingBothRolesUsesExistingMinigameAndResumes() throws {
        let app=XCUIApplication();app.launchArguments=["-career-path-verification","-career-age20","-selection-qualified","-college-pro-verification","-career-objectives-verification","-goal-special-verification"];app.launch()
        XCTAssertTrue(app.buttons["homeRole-batter"].waitForExistence(timeout:120))
        for role in ["batter","pitcher"] {
            let player=app.buttons["homeRole-"+role];revealFit(player,in:app);player.tap()
            let open=app.buttons["openGoalSpecial"];revealFit(open,in:app);open.tap()
            let start=app.buttons["startGoalSpecialTraining"];revealFit(start,in:app);start.tap()
            let progress=app.staticTexts.matching(identifier:"trainingProgress").matching(NSPredicate(format:"label CONTAINS %@", "0 / 5")).firstMatch;XCTAssertTrue(progress.waitForExistence(timeout:15))
            XCTAssertFalse(app.staticTexts["trainingError"].exists)
            let capture=XCTAttachment(screenshot:app.screenshot());capture.name="goal-special-training-"+role;capture.lifetime = .keepAlways;add(capture)
            app.navigationBars.buttons.element(boundBy:0).tap()
            let resume=app.buttons["startGoalSpecialTraining"];revealFit(resume,in:app);resume.tap()
            XCTAssertTrue(progress.waitForExistence(timeout:15));XCTAssertFalse(app.staticTexts["trainingError"].exists)
            app.navigationBars.buttons.element(boundBy:0).tap();app.navigationBars.buttons.element(boundBy:0).tap()
        }
        app.terminate()
    }
}

extension CareerFlowTests {
    @MainActor func testObservationReviewBothRolesFrozenChangesTargetAndMarketNavigation() throws {
        let app=XCUIApplication();app.launchArguments=["-career-path-verification","-career-age20","-selection-qualified","-college-pro-verification","-career-objectives-verification","-observation-review-verification"];app.launch()
        XCTAssertTrue(app.buttons["homeRole-batter"].waitForExistence(timeout:120))
        for role in ["batter","pitcher"] {
            let player=app.buttons["homeRole-"+role];revealFit(player,in:app);player.tap()
            let open=app.buttons["openObservationReview"];revealFit(open,in:app);open.tap()
            XCTAssertTrue(app.staticTexts["reviewCurrentDate"].waitForExistence(timeout:20));XCTAssertTrue(app.staticTexts["reviewPreviousDate"].exists)
            let growthTab = app.buttons["observationReviewSection-growth"]; revealFit(growthTab, in: app); growthTab.tap()
            let ability=app.staticTexts["reviewAbility-homeSpeed"];revealFit(ability,in:app);XCTAssertTrue(ability.label.contains("+1.0"))
            let growth=XCTAttachment(screenshot:app.screenshot());growth.name="observation-review-"+role+"-growth";growth.lifetime = .keepAlways;add(growth)
            let summaryTab = app.buttons["observationReviewSection-summary"]; revealFit(summaryTab, in: app); summaryTab.tap()
            let target=app.staticTexts["reviewTarget"];revealFit(target,in:app);XCTAssertTrue(target.exists)
            let market=app.buttons["reviewAction-market"];revealFit(market,in:app);XCTAssertTrue(market.exists)
            XCTAssertFalse(app.staticTexts["reviewError"].exists)
            let next=XCTAttachment(screenshot:app.screenshot());next.name="observation-review-"+role+"-target-next";next.lifetime = .keepAlways;add(next)
            market.tap();XCTAssertTrue(app.navigationBars["계약 시장"].waitForExistence(timeout:15))
            app.navigationBars.buttons.element(boundBy:0).tap()
            app.navigationBars.buttons.element(boundBy:0).tap()
        }
        app.terminate()
    }
}

extension CareerFlowTests {
    @MainActor func testClubAssignmentBothRolesStartFrozenTasksAndNextReport() throws {
        let app=XCUIApplication()
        let base=["-career-path-verification","-career-age20","-selection-qualified","-college-pro-verification","-career-objectives-verification","-club-assignment-verification"]
        for reportMode in [false,true] {
            app.launchArguments=base+(reportMode ? ["-club-assignment-report-verification"]:[]);app.launch()
            XCTAssertTrue(app.buttons["homeRole-batter"].waitForExistence(timeout:120))
            for role in ["batter","pitcher"] {
                let player=app.buttons["homeRole-"+role];revealFit(player,in:app);player.tap()
                if reportMode {
                    let open=app.buttons["openObservationReview"];revealFit(open,in:app);open.tap()
                    revealFit(app.buttons["observationReviewSection-projects"], in: app); app.buttons["observationReviewSection-projects"].tap()
                    let frozen=app.staticTexts["reportAssignmentFocus"];guard frozen.waitForExistence(timeout:20) else {XCTFail("fixed assignment evidence missing");return};revealFit(frozen,in:app);XCTAssertTrue(frozen.exists)
                    XCTAssertTrue(app.staticTexts["reportProjectEvidence"].exists)
                    XCTAssertFalse(app.staticTexts["reviewError"].exists)
                } else {
                    let open=app.buttons["openCareerObjectives"];revealFit(open,in:app);open.tap()
                    let start=app.buttons["startCareerProject"];revealFit(start,in:app);start.tap()
                    let focus=app.staticTexts["projectAssignmentFocus"];revealFit(focus,in:app);XCTAssertTrue(focus.exists)
                    if role == "batter" {XCTAssertTrue(focus.label.contains("포지션"))}
                    let reason=app.staticTexts["projectAssignmentReason"];XCTAssertTrue(reason.exists)
                    let task=app.staticTexts.matching(identifier:"projectTask").firstMatch;revealFit(task,in:app);XCTAssertTrue(task.exists)
                    XCTAssertFalse(app.staticTexts["projectError"].exists)
                }
                let image=XCTAttachment(screenshot:app.screenshot());image.name="club-assignment-"+role+(reportMode ? "-report":"-tasks");image.lifetime = .keepAlways;add(image)
                app.navigationBars.buttons.element(boundBy:0).tap()
            }
            app.terminate()
        }
    }
}

extension CareerFlowTests {
    @MainActor func testInteractiveAssessmentBothRolesManualInputResumeTwoGamesAndDiagnosis() throws {
        let app=XCUIApplication();app.launchArguments=["-career-path-verification","-career-age20","-selection-qualified","-college-pro-verification","-career-objectives-verification","-goal-special-verification"];app.launch()
        XCTAssertTrue(app.buttons["homeRole-batter"].waitForExistence(timeout:120))
        for role in ["batter","pitcher"] {
            let player=app.buttons["homeRole-"+role];revealFit(player,in:app);player.tap()
            let open=app.buttons["openGoalSpecial"];revealFit(open,in:app);open.tap()
            let start=app.buttons["startGoalInteractiveAssessment"];revealFit(start,in:app);start.tap()
            let play=app.buttons["playGoalAssessment"];revealFit(play,in:app);play.tap()
            XCTAssertTrue(app.staticTexts["interactiveAssessmentLabel"].waitForExistence(timeout:15))
            let primary=app.buttons[role == "pitcher" ? "gamePitch":"requestGamePitch"]
            revealFit(primary,in:app);XCTAssertTrue(primary.exists)
            let live=XCTAttachment(screenshot:app.screenshot());live.name="interactive-assessment-"+role+"-live";live.lifetime = .keepAlways;add(live)
            primary.tap()
            if role == "pitcher" {app.buttons["gameRelease"].tap()}else{
                let hit=app.buttons["gameHit"];XCTAssertTrue(hit.waitForExistence(timeout:2));hit.tap()
            }
            waitForEnabled(app.buttons["gameAutomatic"],timeout:30)
            let count=app.otherElements["careerGameCount"].label
            app.navigationBars.buttons.element(boundBy:0).tap()
            let resume=app.buttons["playGoalAssessment"];revealFit(resume,in:app);XCTAssertTrue(resume.label.contains("이어하기"));resume.tap()
            XCTAssertTrue(app.staticTexts["interactiveAssessmentLabel"].waitForExistence(timeout:15));XCTAssertEqual(app.otherElements["careerGameCount"].label,count)
            for game in 1...2 {
                let automatic=app.buttons["gameAutomatic"];waitForEnabled(automatic,timeout:30);automatic.tap();app.buttons["진행하고 결과 저장"].tap()
                XCTAssertTrue(app.staticTexts["assessmentGameCompleted"].waitForExistence(timeout:20))
                let back=app.buttons["assessmentReturn"];revealFit(back,in:app);back.tap()
                let progress=app.staticTexts["goalAssessmentProgress"];revealFit(progress,in:app);XCTAssertTrue(progress.label.hasPrefix("\(game) / 2"))
                if game == 1 {let next=app.buttons["playGoalAssessment"];revealFit(next,in:app);next.tap();XCTAssertTrue(app.staticTexts["interactiveAssessmentLabel"].waitForExistence(timeout:15))}
            }
            let diagnosis=app.staticTexts.matching(identifier:"goalAssessmentRoleDiagnosis").firstMatch;revealFit(diagnosis,in:app);XCTAssertTrue(diagnosis.exists)
            let mode=app.staticTexts["goalAssessmentInputMode"];XCTAssertTrue(mode.label.contains("직접+자동"))
            XCTAssertFalse(app.staticTexts["goalSpecialError"].exists)
            Thread.sleep(forTimeInterval:1) // Capture after the native pop transition, not during its rounded-card animation.
            let result=XCTAttachment(screenshot:app.screenshot());result.name="interactive-assessment-"+role+"-diagnosis";result.lifetime = .keepAlways;add(result)
            let daily=app.staticTexts["specialDailyState"];revealFit(daily,in:app);XCTAssertTrue(daily.label.contains("오늘 행동 완료"))
            app.navigationBars.buttons.element(boundBy:0).tap()
        }
        app.terminate()
    }
}


extension CareerFlowTests {
    @MainActor func testClubRoleAndSeasonGoalsBothRolesKeepDayAndReopen() throws {
        let app=XCUIApplication();app.launchArguments=["-career-path-verification","-career-age20","-selection-qualified","-club-season-verification"];app.launch()
        XCTAssertTrue(app.buttons["homeRole-batter"].waitForExistence(timeout:120))
        for role in ["batter","pitcher"] {
            let pick=app.buttons["homeRole-"+role];revealFit(pick,in:app);pick.tap()
            let date=app.staticTexts["calendarDate"].label,fatigue=app.staticTexts["homeFatigue"].label
            let open=app.buttons["openClubRole"];revealFit(open,in:app);open.tap()
            XCTAssertTrue(app.staticTexts["clubAcceptedRole"].waitForExistence(timeout:15))
            XCTAssertFalse(app.staticTexts["clubRoleError"].exists)
            XCTAssertTrue(app.staticTexts["clubNextAppearance"].exists)
            Thread.sleep(forTimeInterval:1)
            let file=XCTAttachment(screenshot:app.screenshot());file.name="club-role-"+role;file.lifetime = .keepAlways;add(file)
            app.navigationBars.buttons.element(boundBy:0).tap()
            let goals=app.buttons["openClubSeasonGoals"];revealFit(goals,in:app);goals.tap()
            let start=app.buttons["startClubSeasonGoal"];XCTAssertTrue(start.waitForExistence(timeout:10));revealFit(start,in:app)
            Thread.sleep(forTimeInterval:1)
            let preview=XCTAttachment(screenshot:app.screenshot());preview.name="club-goal-preview-"+role;preview.lifetime = .keepAlways;add(preview)
            start.tap()
            let status=app.staticTexts["clubSeasonGoalStatus"];XCTAssertTrue(status.waitForExistence(timeout:10));revealFit(status,in:app);XCTAssertTrue(status.label.contains("수행 중"))
            XCTAssertFalse(app.staticTexts["clubSeasonGoalError"].exists)
            Thread.sleep(forTimeInterval:1)
            let saved=XCTAttachment(screenshot:app.screenshot());saved.name="club-goal-saved-"+role;saved.lifetime = .keepAlways;add(saved)
            app.navigationBars.buttons.element(boundBy:0).tap()
            revealFit(goals,in:app);goals.tap();XCTAssertTrue(app.staticTexts["clubSeasonGoalStatus"].waitForExistence(timeout:10));XCTAssertFalse(app.buttons["startClubSeasonGoal"].exists)
            app.navigationBars.buttons.element(boundBy:0).tap()
            let day=app.staticTexts["calendarDate"];revealFit(day,in:app);XCTAssertEqual(day.label,date);XCTAssertEqual(app.staticTexts["homeFatigue"].label,fatigue)
            let homeSummary=app.staticTexts["clubSeasonHomeSummary"];revealFit(homeSummary,in:app);XCTAssertTrue(homeSummary.label.contains("/"))
            XCTAssertGreaterThan(homeSummary.frame.minX,goals.frame.minX,"summary should have inner padding")
            Thread.sleep(forTimeInterval:1)
            let home=XCTAttachment(screenshot:app.screenshot());home.name="club-goal-home-"+role;home.lifetime = .keepAlways;add(home)
        }
        app.terminate()
    }
}

extension CareerFlowTests {
    @MainActor func testClubSeasonObservationBothRolesShowsFrozenChangesAndAction() throws {
        let app=XCUIApplication();app.launchArguments=["-career-path-verification","-career-age20","-selection-qualified","-club-season-verification","-club-observation-verification"];app.launch()
        XCTAssertTrue(app.buttons["homeRole-batter"].waitForExistence(timeout:120))
        for role in ["batter","pitcher"] {
            let pick=app.buttons["homeRole-"+role];revealFit(pick,in:app);pick.tap()
            let goals=app.buttons["openClubSeasonGoals"];revealFit(goals,in:app);goals.tap()
            let open=app.buttons["openClubSeasonObservations"];XCTAssertTrue(open.waitForExistence(timeout:10));open.tap()
            XCTAssertTrue(app.staticTexts.matching(identifier:"clubObservationDate").firstMatch.waitForExistence(timeout:15))
            let delta=app.staticTexts.matching(NSPredicate(format:"identifier == %@ AND label BEGINSWITH %@","clubObservationChange","이전 관찰 대비")).firstMatch
            revealFit(delta,in:app);XCTAssertTrue(delta.exists)
            XCTAssertFalse(app.staticTexts["clubObservationError"].exists)
            Thread.sleep(forTimeInterval:1)
            let picture=XCTAttachment(screenshot:app.screenshot());picture.name="club-observation-"+role;picture.lifetime = .keepAlways;add(picture)
            let action=app.buttons.matching(identifier:"clubObservationAction-play").firstMatch;revealFit(action,in:app);XCTAssertTrue(action.exists)
            app.navigationBars.buttons.element(boundBy:0).tap();app.navigationBars.buttons.element(boundBy:0).tap()
            let review=app.buttons["openObservationReview"];revealFit(review,in:app);review.tap()
            revealFit(app.buttons["observationReviewSection-projects"], in: app); app.buttons["observationReviewSection-projects"].tap()
            let proof=app.staticTexts.matching(identifier:"clubObservationGames").firstMatch
            XCTAssertTrue(proof.waitForExistence(timeout:15));revealFit(proof,in:app)
            Thread.sleep(forTimeInterval:1)
            let actual=XCTAttachment(screenshot:app.screenshot());actual.name="report-club-goal-"+role;actual.lifetime = .keepAlways;add(actual)
            app.navigationBars.buttons.element(boundBy:0).tap()
        }
        app.terminate()
    }
}

extension CareerFlowTests {
    @MainActor func testClubSeasonReviewBothRolesSettlementFeedbackReopenAndHome() throws {
        let app=XCUIApplication();app.launchArguments=["-career-path-verification","-career-age20","-selection-qualified","-club-season-verification","-club-observation-verification","-club-review-verification"];app.launch()
        XCTAssertTrue(app.buttons["homeRole-batter"].waitForExistence(timeout:120))
        for role in ["batter","pitcher"] {
            let pick=app.buttons["homeRole-"+role];revealFit(pick,in:app);pick.tap()
            let date=app.staticTexts["calendarDate"].label,fatigue=app.staticTexts["homeFatigue"].label
            let goals=app.buttons["openClubSeasonGoals"];revealFit(goals,in:app);goals.tap()
            let open=app.buttons["openClubSeasonReviews"];XCTAssertTrue(open.waitForExistence(timeout:10));open.tap()
            XCTAssertTrue(app.staticTexts["clubReviewWaiting"].waitForExistence(timeout:10))
            Thread.sleep(forTimeInterval:1)
            let before=XCTAttachment(screenshot:app.screenshot());before.name="club-review-waiting-"+role;before.lifetime = .keepAlways;add(before)
            app.navigationBars.buttons.element(boundBy:0).tap()
            let settle=app.buttons["settleClubSeasonGoal"];revealFit(settle,in:app);XCTAssertTrue(settle.exists);settle.tap()
            let closed=app.staticTexts["clubSeasonGoalStatus"];XCTAssertTrue(closed.waitForExistence(timeout:10));XCTAssertTrue(closed.label.contains("결산 보존"))
            revealFit(open,in:app);open.tap()
            let advice=app.staticTexts["clubNextRoleAdvice"];XCTAssertTrue(advice.waitForExistence(timeout:15))
            XCTAssertFalse(app.staticTexts["clubReviewError"].exists);XCTAssertTrue(app.staticTexts["clubReviewReportBasis"].exists)
            let fixed=advice.label
            Thread.sleep(forTimeInterval:1)
            let result=XCTAttachment(screenshot:app.screenshot());result.name="club-review-summary-"+role;result.lifetime = .keepAlways;add(result)
            let action=app.buttons["clubReviewNextAction"];revealFit(action,in:app);XCTAssertTrue(action.exists)
            Thread.sleep(forTimeInterval:1)
            let next=XCTAttachment(screenshot:app.screenshot());next.name="club-review-feedback-"+role;next.lifetime = .keepAlways;add(next)
            app.navigationBars.buttons.element(boundBy:0).tap();revealFit(open,in:app);open.tap()
            XCTAssertTrue(advice.waitForExistence(timeout:10));XCTAssertEqual(advice.label,fixed)
            app.navigationBars.buttons.element(boundBy:0).tap();app.navigationBars.buttons.element(boundBy:0).tap()
            let home=app.staticTexts["clubSeasonHomeFeedback"];revealFit(home,in:app);XCTAssertTrue(home.label.contains("2031"))
            Thread.sleep(forTimeInterval:1)
            let summary=XCTAttachment(screenshot:app.screenshot());summary.name="club-review-home-"+role;summary.lifetime = .keepAlways;add(summary)
            let day=app.staticTexts["calendarDate"];revealFit(day,in:app);XCTAssertEqual(day.label,date);XCTAssertEqual(app.staticTexts["homeFatigue"].label,fatigue)
        }
        app.terminate()
    }
}

extension CareerFlowTests {
    @MainActor func testFirstBaseMarkerSuspendsAutomaticPitchUntilDismissal() throws {
        continueAfterFailure = false
        let app = try launchIsolatedCareerQA(pitcher: false, arguments: [
            "-qa-first-base-marker", "-qa-running-lifecycle", "-qa-reopen-audit", "-bm-music-enabled", "NO",
            "-bm-sound-enabled", "NO", "-bm-haptics-enabled", "NO", "-bm-umpire-voice-enabled", "NO"
        ])
        defer { app.terminate() }
        typealias S = V161CareerIntegrationScenario
        let marker = app.buttons["inplayRunner-1"]
        XCTAssertTrue(marker.waitForExistence(timeout: 35))
        let state = S.element(app, "playerMarkerState")
        func current() throws -> [String: String] {
            let json = try XCTUnwrap(state.value as? String)
            return try XCTUnwrap(JSONDecoder().decode([String: [String: String]].self, from: Data(json.utf8))["current"])
        }
        let before = try current()
        let revision = try XCTUnwrap(before["revision"].flatMap(Int.init))
        let who = marker.label
        XCTAssertTrue(who.contains("ProfileQA"))
        S.capture(app, name: "player-first-base-marker", test: self)
        marker.tap()
        let close = app.buttons["inplayRunnerClose"]
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts[who].exists)
        S.capture(app, name: "player-first-base-details", test: self)
        RunLoop.current.run(until: Date().addingTimeInterval(6))
        XCTAssertTrue(close.isHittable)
        close.tap()
        XCTAssertTrue(marker.waitForExistence(timeout: 3))
        XCTAssertEqual(marker.label, who)
        let held = try current()
        XCTAssertEqual(held, before)
        XCTAssertTrue(app.buttons["runningNextPitch"].exists)
        let until = Date().addingTimeInterval(12)
        var advanced = held
        while Date() < until, advanced == held {
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
            if state.exists { advanced = try current() }
        }
        XCTAssertEqual(advanced["revision"], String(revision + 1))
        let evidence = XCTAttachment(data: try JSONEncoder().encode(["before": before, "held": held, "next": advanced]),
                                     uniformTypeIdentifier: "public.json")
        evidence.name = "player-marker-clock"
        evidence.lifetime = .keepAlways
        add(evidence)
    }

    @MainActor func testOpponentFacesFollowLineupAndSelectedPlayerIntoGame() throws {
        try checkOpponentPortraits(large: false)
    }

    @MainActor func testOpponentFacesWithLargestTextKeepTheLineupAndIdentityVisible() throws {
        try checkOpponentPortraits(large: true)
    }

    @MainActor private func checkOpponentPortraits(large: Bool) throws {
        continueAfterFailure = false
        var arguments = ["-qa-full-career-root", "-bm-music-enabled", "NO", "-bm-sound-enabled", "NO",
                         "-bm-haptics-enabled", "NO", "-bm-umpire-voice-enabled", "NO"]
        if large { arguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"] }
        let app = try launchIsolatedCareerQA(pitcher: large, arguments: arguments)
        defer { app.terminate() }
        func capture(_ key: String) {
            let shot = XCTAttachment(screenshot: app.screenshot())
            shot.name = "opponent-faces-\(large ? "large" : "normal")-\(key)"
            shot.lifetime = .keepAlways
            add(shot)
        }
        func press(_ id: String) {
            V161CareerIntegrationScenario.tap(app, id, timeout: 30)
        }
        XCTAssertTrue(app.buttons["homeTodayAction"].waitForExistence(timeout: 60))
        press("homeTodayAction")
        press("openCareerGame")
        let portrait = app.descendants(matching: .any)["opponentPortrait"].firstMatch
        XCTAssertTrue(portrait.waitForExistence(timeout: 15))
        XCTAssertTrue(app.frame.contains(portrait.frame))
        XCTAssertGreaterThan(portrait.frame.height, 40)
        XCTAssertLessThanOrEqual(portrait.frame.maxY, app.buttons["reviewOpponentPlan"].frame.minY)
        capture("pitcher")
        if !large {
            let relief = V161CareerIntegrationScenario.element(app, "opponentReliefPreview")
            XCTAssertTrue(relief.waitForExistence(timeout: 10))
            V161CareerIntegrationScenario.reveal(relief, app: app)
            capture("relief")
        }
        press("opponentTab-lineup")
        let row = V161CareerIntegrationScenario.element(app, "opponentBatter-1")
        for _ in 0..<8 where !row.exists { app.swipeUp() }
        XCTAssertTrue(row.exists)
        V161CareerIntegrationScenario.reveal(row, app: app)
        capture("lineup")
        let title = try XCTUnwrap(row.label.components(separatedBy: " · ").first)
        XCTAssertTrue(row.label.contains("컨택"))
        if !large {
            press("opponentLineupSeason")
            V161CareerIntegrationScenario.reveal(row, app: app)
            XCTAssertTrue(row.label.hasPrefix(title + " · "))
            XCTAssertTrue(row.label.contains("타율"))
            capture("season")
        }
        row.tap()
        let selected = app.staticTexts["opponentIdentity"]
        XCTAssertTrue(selected.waitForExistence(timeout: 10))
        XCTAssertEqual(selected.label, title)
        XCTAssertEqual(portrait.label, title + " 얼굴")
        capture("selected")
        press("opponentTab-plan")
        press(large ? "planChoice-control" : "planChoice-power")
        press("confirmGamePlan")
        let input = app.buttons[large ? "gamePitch" : "battingTouchSurface"]
        V161CareerIntegrationScenario.waitEnabled(input, app: app, timeout: 40)
        capture("live")
    }

    @MainActor func testOpponentAttackBothRolesPreviewLivePitchResumeAndResult() throws {
        let app=XCUIApplication();app.launchArguments=["-career-path-verification"];app.launch()
        XCTAssertTrue(app.buttons["homeRole-batter"].waitForExistence(timeout:90))
        func capture(_ name:String) {let shot=XCTAttachment(screenshot:app.screenshot());shot.name=name;shot.lifetime = .keepAlways;add(shot)}
        for role in ["batter","pitcher"] {
            let pick=app.buttons["homeRole-"+role];revealFit(pick,in:app);pick.tap()
            let rest=app.buttons["restToday"];revealFit(rest,in:app);rest.tap()
            let game=app.buttons["openCareerGame"];revealFit(game,in:app);game.tap()
            let ratings=app.staticTexts["opponentPitcherRatings"]
            XCTAssertTrue(ratings.waitForExistence(timeout:10));revealFit(ratings,in:app)
            let fixed=ratings.label
            XCTAssertTrue(fixed.contains("km/h"));XCTAssertTrue(fixed.contains("제구"))
            XCTAssertTrue(app.descendants(matching:.any)["opponentPortrait"].firstMatch.exists)
            capture("native-opponent-pitcher-"+role)
            let stats=app.buttons["opponentStatsInfo"];XCTAssertTrue(stats.waitForExistence(timeout:5));guard stats.exists else {return};revealFit(stats,in:app);stats.tap()
            XCTAssertTrue(app.descendants(matching: .any)["opponentStatsInformation"].firstMatch.waitForExistence(timeout: 5))
            app.buttons["확인"].tap()
            app.buttons["opponentTab-lineup"].tap()
            XCTAssertTrue(app.descendants(matching:.any)["opponentLineupRatings"].firstMatch.waitForExistence(timeout:5))
            capture("native-opponent-lineup-"+role)
            let season=app.buttons["opponentLineupSeason"];season.tap()
            XCTAssertTrue(app.descendants(matching:.any)["opponentBatter-1"].firstMatch.label.contains("미집계"))
            app.buttons["opponentLineupAbilities"].tap()
            let ninth=app.descendants(matching:.any)["opponentBatter-9"].firstMatch;XCTAssertTrue(ninth.waitForExistence(timeout:5));guard ninth.exists else {return};revealFit(ninth,in:app);ninth.tap()
            XCTAssertTrue(app.staticTexts["opponentIdentity"].waitForExistence(timeout:5));XCTAssertEqual(app.staticTexts["opponentIdentity"].label,"9번 타자")
            XCTAssertTrue(app.descendants(matching:.any)["opponentBatterRadar"].firstMatch.exists)
            capture("native-opponent-batter-"+role)
            app.buttons["opponentTab-plan"].tap()
            capture("native-opponent-matchup-"+role)
            let selected=app.buttons["planChoice-"+(role == "batter" ? "power":"strikeout")]
            revealFit(selected,in:app);selected.tap();XCTAssertEqual(selected.value as? String,"선택됨")
            capture("native-opponent-plan-"+role)
            let confirm=app.buttons["confirmGamePlan"];XCTAssertTrue(confirm.isHittable);confirm.tap()
            let primary=app.buttons[role == "pitcher" ? "gamePitch":"requestGamePitch"]
            XCTAssertTrue(primary.waitForExistence(timeout:15))
            assertArenaFits(app,button:role == "pitcher" ? "gamePitch":"requestGamePitch",ratio:role == "pitcher" ? CGFloat(1219)/1290:1)
            if role == "pitcher" {primary.tap();XCTAssertTrue(app.buttons["gameRelease"].waitForExistence(timeout:3));app.buttons["gameRelease"].tap()}
            else {app.buttons["gameInput-watch"].tap();primary.tap()}
            waitForEnabled(primary,timeout:40)
            let speed=app.descendants(matching:.any)["boardPitchSpeed"].firstMatch
            XCTAssertTrue(speed.exists);XCTAssertFalse(speed.label.contains("–––"))
            let plan=app.buttons["openLiveGamePlan"];revealFit(plan,in:app);plan.tap()
            XCTAssertTrue(ratings.waitForExistence(timeout:10));revealFit(ratings,in:app);XCTAssertEqual(ratings.label,fixed)
            capture("native-opponent-frozen-"+role)
            app.buttons["opponentTab-plan"].tap();revealFit(selected,in:app);XCTAssertFalse(selected.isEnabled);XCTAssertEqual(selected.value as? String,"선택됨")
            app.navigationBars.buttons.element(boundBy:0).tap();app.navigationBars.buttons.element(boundBy:0).tap()
            revealFit(game,in:app);game.tap()
            XCTAssertTrue(plan.waitForExistence(timeout:15));XCTAssertFalse(app.buttons["confirmGamePlan"].exists)
            let auto=app.buttons["gameAutomatic"];revealFit(auto,in:app);auto.tap();app.buttons["진행하고 결과 저장"].tap()
            XCTAssertTrue(app.staticTexts["gamePlanOutcome"].waitForExistence(timeout:90))
            app.navigationBars.buttons.element(boundBy:0).tap()
        }
        app.terminate()
    }
}


extension CareerFlowTests {
    @MainActor func testOpponentVisualCenterLargeTextKeepsTabsPortraitAndStartAccessible() throws {
        let app=XCUIApplication();app.launchArguments=["-career-path-verification","-UIPreferredContentSizeCategoryName","UICTContentSizeCategoryAccessibilityXXXL"];app.launch()
        XCTAssertTrue(app.buttons["homeRole-pitcher"].waitForExistence(timeout:90))
        let role=app.buttons["homeRole-pitcher"];revealFit(role,in:app);role.tap()
        let rest=app.buttons["restToday"];revealFit(rest,in:app);rest.tap()
        let game=app.buttons["openCareerGame"];revealFit(game,in:app);game.tap()
        XCTAssertTrue(app.buttons["opponentTab-lineup"].waitForExistence(timeout:15));app.buttons["opponentTab-lineup"].tap()
        let ninth=app.descendants(matching:.any)["opponentBatter-9"].firstMatch;XCTAssertTrue(ninth.waitForExistence(timeout:5));guard ninth.exists else {return};revealFit(ninth,in:app);ninth.tap()
        XCTAssertTrue(app.staticTexts["opponentIdentity"].waitForExistence(timeout:10))
        let card=XCTAttachment(screenshot:app.screenshot());card.name="native-opponent-large-batter";card.lifetime = .keepAlways;add(card)
        app.buttons["opponentTab-plan"].tap()
        let chosen=app.buttons["planChoice-control"];revealFit(chosen,in:app);chosen.tap()
        let confirm=app.buttons["confirmGamePlan"];XCTAssertTrue(confirm.isHittable)
        XCTAssertLessThanOrEqual(confirm.frame.maxX,app.windows.firstMatch.frame.maxX);XCTAssertLessThanOrEqual(confirm.frame.maxY,app.windows.firstMatch.frame.maxY)
        let shot=XCTAttachment(screenshot:app.screenshot());shot.name="native-opponent-large-plan";shot.lifetime = .keepAlways;add(shot)
        app.terminate()
    }
}

extension CareerFlowTests {
    @MainActor func testAutomaticLeagueBothRolesCompletedGameThenDayShowsThreeResultsWithoutExtraPersonalGame() throws {
        let app=XCUIApplication();app.launchArguments=["-career-path-verification"];app.launch()
        XCTAssertTrue(app.buttons["homeRole-batter"].waitForExistence(timeout:90))
        for role in ["batter","pitcher"] {
            let pick=app.buttons["homeRole-"+role];revealFit(pick,in:app);pick.tap()
            let rest=app.buttons["restToday"];revealFit(rest,in:app);rest.tap()
            revealFit(app.buttons["openCareerGame"],in:app);openCareerGame(in:app)
            let auto=app.buttons["gameAutomatic"];XCTAssertTrue(auto.waitForExistence(timeout:10));revealFit(auto,in:app);auto.tap()
            app.buttons["진행하고 결과 저장"].tap()
            XCTAssertTrue(app.staticTexts["careerGameFinished"].waitForExistence(timeout:15))
            let home=app.buttons["gameReturnHome"];revealFit(home,in:app);home.tap()
            let personal=app.staticTexts["homeLeagueRecord"];revealFit(personal,in:app);let before=personal.label
            let league=app.buttons["openAnnualLeague"];revealFit(league,in:app);league.tap()
            XCTAssertTrue(app.staticTexts["leagueProgress"].waitForExistence(timeout:8));XCTAssertTrue(app.staticTexts["leagueProgress"].label.contains("완료 1 / 대상 90"))
            app.navigationBars.buttons.element(boundBy:0).tap()
            let next=app.buttons["advanceDay"];revealFit(next,in:app);next.tap()
            let advanced=XCTNSPredicateExpectation(predicate:NSPredicate(format:"label == %@","2026-04-02"),object:app.staticTexts["calendarDate"])
            XCTAssertEqual(XCTWaiter.wait(for:[advanced],timeout:10),.completed)
            revealFit(personal,in:app);XCTAssertEqual(personal.label,before)
            revealFit(league,in:app);league.tap()
            XCTAssertTrue(app.staticTexts["leagueProgress"].waitForExistence(timeout:8));XCTAssertTrue(app.staticTexts["leagueProgress"].label.contains("완료 3 / 대상 90"))
            let shot=XCTAttachment(screenshot:app.screenshot());shot.name="automatic-league-records-"+role;shot.lifetime = .keepAlways;add(shot)
            app.navigationBars.buttons.element(boundBy:0).tap()
        }
        app.terminate()
    }
}

extension CareerFlowTests {
    @MainActor func testV75GripSelectionPreparationAndPitchFeedback() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-management-career-verification"]
        app.launch()
        XCTAssertTrue(app.staticTexts["homePlayerName"].waitForExistence(timeout: 15))
        app.buttons["roomProfile"].tap(); app.buttons["homeRole-pitcher"].tap()
        if app.buttons["closeRoomDetail"].exists { app.buttons["closeRoomDetail"].tap() }
        app.buttons["managementTab-training"].tap(); app.buttons["facility-training"].tap()
        reveal(app.buttons["openTraining"], in: app); app.buttons["openTraining"].tap()
        let slider = app.buttons["trainingPitch-slider"]
        XCTAssertTrue(slider.waitForExistence(timeout: 5)); reveal(slider, in: app); slider.tap()
        XCTAssertTrue(slider.isSelected)
        XCTAssertFalse(app.pickers.firstMatch.exists)
        var shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "v75-grip-selection"; shot.lifetime = .keepAlways; add(shot)
        reveal(app.buttons["startTraining"], in: app)
        shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "v75-bullpen-preparation"; shot.lifetime = .keepAlways; add(shot)
        app.buttons["startTraining"].tap()
        let action = app.buttons["trainingAttempt"]
        XCTAssertTrue(action.waitForExistence(timeout: 5)); XCTAssertTrue(action.isHittable)
        shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "v75-bullpen-ready"; shot.lifetime = .keepAlways; add(shot)
        action.tap(); action.tap()
        XCTAssertTrue(app.buttons["trainingNext"].waitForExistence(timeout: 10))
        shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "v75-bullpen-feedback"; shot.lifetime = .keepAlways; add(shot)
        app.buttons["trainingNext"].tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "trainingProgress").firstMatch.label.contains("2 / 5"))
    }
    @MainActor func testV75LocationLargeTextReducedMotionKeepsControlsAndResult() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-management-career-verification", "-management-reduced-motion-verification", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        XCTAssertTrue(app.staticTexts["homePlayerName"].waitForExistence(timeout: 15))
        app.buttons["managementLargeMenu"].tap(); app.buttons["훈련"].tap(); reveal(app.buttons["facility-physical"], in: app); app.buttons["facility-physical"].tap()
        reveal(app.buttons["trainingKind-defense"], in: app); app.buttons["trainingKind-defense"].tap()
        reveal(app.buttons["openTraining"], in: app); app.buttons["openTraining"].tap()
        reveal(app.buttons["startTraining"], in: app); app.buttons["startTraining"].tap()
        reveal(app.buttons["locationMove-오른쪽"], in: app); app.buttons["locationMove-오른쪽"].tap()
        reveal(app.buttons["trainingAttempt"], in: app)
        XCTAssertTrue(app.buttons["trainingAttempt"].isHittable)
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "v75-defense-largest-text-controls"; shot.lifetime = .keepAlways; add(shot)
        app.buttons["trainingAttempt"].tap()
        XCTAssertTrue(app.buttons["trainingNext"].waitForExistence(timeout: 10)); reveal(app.buttons["trainingNext"], in: app)
        let review = XCTAttachment(screenshot: app.screenshot()); review.name = "v75-defense-largest-text-feedback"; review.lifetime = .keepAlways; add(review)
        app.buttons["trainingNext"].tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "trainingProgress").firstMatch.label.contains("2 / 5"))
    }
}

@MainActor private enum V161CareerIntegrationScenario {
    static let bundleID = "dev.bm.career.performanceqa"

    static func game(test: XCTestCase, reopenOnly: Bool = false) throws {
        let app = XCUIApplication(bundleIdentifier: bundleID)
        defer { app.terminate() }
        var audits: [[String: Any]] = []
        for pitcher in [false, true] {
            let role = pitcher ? "pitcher" : "batter"
            let session = UUID().uuidString
            let direct = gameArguments(session: session, pitcher: pitcher)
            // 타자는 첫 타석부터 조작해, 준비된 후반 타석만으로 경기가 끝나는 누락을 막는다.
            let preparedInputs = pitcher ? 16 : 0
            app.launchArguments = direct + ["-qa-prepare-inputs", String(preparedInputs)]
            app.launch()
            waitEnabled(app.buttons["gameAutomatic"], app: app, timeout: 60)
            app.terminate()

            // The first direct launch created this UUID store; full-root never needs a fixed fixture.
            let root = direct + ["-qa-full-career-root", "-qa-running-lifecycle", "-qa-reopen-audit"]
            app.launchArguments = root
            app.launch()
            waitHome(app)
            let homeBefore = homeState(app)
            openGame(app)
            let inputs = driveToInplay(app, pitcher: pitcher, test: test)
            print("REOPEN_PROBE",role,session,"live-read-start",ProcessInfo.processInfo.systemUptime)
            let liveAudit = try pausedReopenAudit(app)
            let live = try XCTUnwrap(liveAudit["current"])
            print("REOPEN_PROBE",role,session,"live-read-end",ProcessInfo.processInfo.systemUptime,live)
            app.terminate()
            print("REOPEN_PROBE",role,session,"terminated",ProcessInfo.processInfo.systemUptime)
            XCTAssertFalse(app.launchArguments.contains("-qa-prepare-inputs"))
            app.launch()
            waitHome(app)
            XCTAssertEqual(homeState(app), homeBefore, "An unfinished game must not consume another daily action or fatigue.")
            openGame(app)
            print("REOPEN_PROBE",role,session,"reopened-read-start",ProcessInfo.processInfo.systemUptime)
            let reopenedAudit = try pausedReopenAudit(app)
            let reopened = try XCTUnwrap(reopenedAudit["loaded"])
            print("REOPEN_PROBE",role,session,"reopened-read-end",ProcessInfo.processInfo.systemUptime,reopened)
            XCTAssertEqual(reopened, live,"추가 공이 진행되기 전 저장된 같은 revision을 복원해야 한다")
            if reopenOnly {
                audits.append(["role":role,"session":session,"uiInputsUntilInplay":inputs,
                    "before":live,"loaded":reopened,"currentAfterObservation":reopenedAudit["current"] ?? [:]])
                app.terminate()
                continue
            }
            tap(app, "closeGameDetails")
            tap(app, "gameAutomatic")
            tap(app, "진행하고 결과 저장")
            let saved = element(app, "gameResultSaved")
            XCTAssertTrue(saved.waitForExistence(timeout: 90))
            let result = labels(app, ["careerGameFinished", "gameFinalScore", "gameResultFatigue"])
            capture(app, name: "V161 " + role + " completed game", test: test)
            tap(app, "gameReturnHome")
            closeDetail(app)
            chooseTab(app, "home")
            let completedHome = homeState(app)
            let ticket = soleGameTicket(app)
            app.terminate()
            app.launch()
            waitHome(app)
            XCTAssertEqual(homeState(app), completedHome)
            XCTAssertEqual(soleGameTicket(app), ticket, "Relaunch must keep exactly one completed personal-game ticket.")
            openGame(app, completed: true)
            XCTAssertEqual(labels(app, ["careerGameFinished", "gameFinalScore", "gameResultFatigue"]), result)
            XCTAssertFalse(app.buttons["gameAutomatic"].exists)
            tap(app, "gameReturnHome")
            closeDetail(app)
            chooseTab(app, "home")
            XCTAssertEqual(homeState(app), completedHome, "Reopening the result must not pay fatigue or daily action twice.")
            XCTAssertEqual(soleGameTicket(app), ticket)
            audits.append(["role": role, "session": session, "bundle": bundleID,
                           "sessionStore": "live-career-" + session + ".store",
                           "preparedInputs": preparedInputs, "uiInputsUntilInplay": inputs,
                           "resumedState": live, "result": result, "completedHome": completedHome,
                           "singleCompletedTicket": ticket,
                           "scope": "XCTest UI inputs until one inplay, then remaining entire game automatic. No in-app QA autoplay driver or user store."])
            app.terminate()
        }
        try attach(audits, name: reopenOnly ? "타자·투수 동일 저장 시점 재열기" : "V161 isolated both-role game resume and one-result audit", test: test)
    }

    static func gameArguments(session: String, pitcher: Bool) -> [String] {
        var arguments = ["-live-career-autoplay", "-qa-session", session]
        if pitcher { arguments.append("-qa-pitcher") }
        XCTAssertFalse(arguments.contains("-live-career-performance"))
        if ProcessInfo.processInfo.environment["BM_P15_SILENT"] == "1" {
            arguments += ["-bm-music-enabled","NO","-bm-sound-enabled","NO","-bm-umpire-voice-enabled","NO"]
        }
        return arguments
    }

    static func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    static func reveal(_ value: XCUIElement, app: XCUIApplication) {
        for _ in 0..<10 {
            if value.isHittable { return }
            if value.exists && !value.frame.isEmpty && value.frame.maxY < app.windows.firstMatch.frame.midY {
                app.swipeDown()
            } else { app.swipeUp() }
        }
        for _ in 0..<10 {
            if value.isHittable { return }
            app.swipeDown()
        }
        XCTAssertTrue(value.isHittable, value.identifier)
    }

    static func waitEnabled(_ button: XCUIElement, app: XCUIApplication, timeout: TimeInterval = 30) {
        XCTAssertTrue(button.waitForExistence(timeout: timeout), button.identifier)
        reveal(button, app: app)
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND enabled == true"), object: button)
        XCTAssertEqual(XCTWaiter.wait(for: [enabled], timeout: timeout), .completed, button.identifier)
    }

    static func tap(_ app: XCUIApplication, _ id: String, timeout: TimeInterval = 15) {
        let button = app.buttons[id].firstMatch
        waitEnabled(button, app: app, timeout: timeout)
        button.tap()
    }

    static func waitHome(_ app: XCUIApplication) {
        XCTAssertTrue(app.staticTexts["homePlayerName"].waitForExistence(timeout: 60))
        closeDetail(app)
        chooseTab(app, "home")
    }

    static func closeDetail(_ app: XCUIApplication) {
        let close = app.buttons["closeRoomDetail"]
        if close.exists { reveal(close, app: app); close.tap() }
    }

    static func chooseTab(_ app: XCUIApplication, _ name: String) {
        let tab = app.buttons["managementTab-" + name]
        if tab.exists {
            reveal(tab, app: app); tab.tap()
        } else {
            tap(app, "managementLargeMenu")
            tap(app, "managementMenu-" + name)
        }
    }

    static func labels(_ app: XCUIApplication, _ ids: [String]) -> [String] {
        ids.map { id in
            let value = element(app, id)
            XCTAssertTrue(value.waitForExistence(timeout: 15), id)
            // 상태 읽기에 터치 가능 여부를 요구하지 않는다. 불필요한 스와이프로 경기 시트를 닫지 않는다.
            XCTAssertFalse(value.label.isEmpty, id)
            return value.label
        }
    }

    /// 실제 정보 시트로 진행을 멈추고 현재 저장과 입장 직후 복원 상태를 한 번에 읽는다.
    static func pausedReopenAudit(_ app:XCUIApplication) throws -> [String:[String:String]] {
        tap(app,"gamePlaybackMenu")
        tap(app,"openGameDetails")
        let close=app.buttons["closeGameDetails"]
        waitEnabled(close,app:app)
        let value=try XCTUnwrap(close.value as? String)
        return try XCTUnwrap(JSONSerialization.jsonObject(with:Data(value.utf8)) as? [String:[String:String]])
    }

    static func homeState(_ app: XCUIApplication) -> [String] {
        labels(app, ["calendarDate", "homeFatigue", "calendarAction"])
    }

    static func openGame(_ app: XCUIApplication, completed: Bool = false, prepared: Bool = false) {
        chooseTab(app, "game")
        tap(app, completed ? "facility-gameRecords" : "facility-analysis")
        tap(app, "gameSection-schedule")
        tap(app, "openCareerGame", timeout: 30)
        let plan = app.buttons["opponentTab-plan"]
        if !prepared, plan.waitForExistence(timeout: 2) {
            tap(app, "opponentTab-plan"); tap(app, "confirmGamePlan")
        }
        XCTAssertTrue(element(app, completed ? "gameResultSaved" : "gameAutomatic").waitForExistence(timeout: 60))
    }

    static func driveToInplay(_ app: XCUIApplication, pitcher: Bool, test: XCTestCase) -> Int {
        let field = element(app, "inplayFieldStage"), homer = element(app, "homeRunStage")
        for index in 0..<24 {
            if app.buttons["finishAfterPitcherChange"].exists { break }
            waitEnabled(app.buttons["gameAutomatic"], app: app)
            if pitcher {
                tap(app, "gamePitch")
                let release = app.buttons["gameRelease"]
                XCTAssertTrue(release.waitForExistence(timeout: 3))
                Thread.sleep(forTimeInterval: 0.9)
                if release.exists && release.isEnabled { release.tap() }
            } else {
                tap(app, index.isMultiple(of: 3) ? "gameInput-bunt" : "gameInput-swing")
                let surface = app.buttons["battingTouchSurface"]
                XCTAssertTrue(surface.waitForExistence(timeout: 10))
                reveal(surface, app: app); surface.tap()
                Thread.sleep(forTimeInterval: 1.0)
                if surface.exists && surface.isHittable { surface.tap() }
            }
            let appeared = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in field.exists || homer.exists }, object: nil)
            if XCTWaiter.wait(for: [appeared], timeout: 4) == .completed {
                capture(app, name: pitcher ? "V161 pitcher actual inplay" : "V161 batter actual inplay", test: test)
                if field.exists {
                    let context=element(app,"inplayContext").label
                    let inning=Int(context.prefix(while:{$0.isNumber}))
                    if let inning,inning < 9 {
                        // 확정 시안의 고정 R 전광판과 인플레이 화면에 실제 노출된 문구를 읽는다.
                        let score=app.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator:" ")
                        for future in (inning+1)...9 {
                            XCTAssertFalse(score.range(of:"\(future)회 [1-9][0-9]*점",options:.regularExpression) != nil,"미래 이닝 득점을 먼저 공개하지 않는다: "+score)
                        }
                    }
                }
                let next=app.buttons["pitchEventContinue"]
                if next.waitForExistence(timeout:35) {tap(app,"pitchEventContinue")}
                let finished = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in !field.exists && !homer.exists }, object: nil)
                XCTAssertEqual(XCTWaiter.wait(for: [finished], timeout: 45), .completed)
                XCTAssertFalse(app.buttons["retryGameInput"].exists)
                return index + 1
            }
        }
        capture(app, name: "V161 missing actual inplay", test: test)
        XCTFail("Current game controls must resolve at least one inplay before automatic completion.")
        return 0
    }

    static func soleGameTicket(_ app: XCUIApplication) -> [String] {
        chooseTab(app, "player")
        tap(app, "facility-records")
        let tickets = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "recentGame-"))
        XCTAssertEqual(tickets.count, 1, "The isolated fresh role must have exactly one completed personal-game record.")
        let ticket = tickets.firstMatch
        XCTAssertTrue(ticket.exists); reveal(ticket, app: app)
        let state = [ticket.identifier, ticket.label] + labels(app, ["homeAnnualAbilityBudget", "homeAbilityXP"])
        closeDetail(app); chooseTab(app, "home")
        return state
    }

    static func capture(_ app: XCUIApplication, name: String, test: XCTestCase) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name; attachment.lifetime = .keepAlways; test.add(attachment)
    }

    static func attach(_ value: Any, name: String, test: XCTestCase) throws {
        let data = try JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys])
        let attachment = XCTAttachment(string: String(decoding: data, as: UTF8.self))
        attachment.name = name; attachment.lifetime = .keepAlways; test.add(attachment)
    }
}

@MainActor extension CareerFlowTests {
    func testP14ExtraBoardRunnerDetailsAndCompletionFromOrdinaryRoleEntries() throws {try verifyP14OrdinaryEntry(1)}
    func testP14LargePitcherBoardDetailsAndCompletionFromOrdinaryEntry() throws {try verifyP14OrdinaryEntry(2)}
    private func verifyP14OrdinaryEntry(_ index:Int) throws {
        continueAfterFailure=false
        typealias Scenario=V161CareerIntegrationScenario
        let app=XCUIApplication(bundleIdentifier:Scenario.bundleID)
        defer {app.terminate()}
        app.launchArguments=Scenario.gameArguments(session:String(format:"B276B276-2026-4130-8000-%012d",index),pitcher:index == 2)+["-qa-full-career-root"]
        if index == 2 {app.launchArguments += ["-UIPreferredContentSizeCategoryName","UICTContentSizeCategoryAccessibilityXXXL"]}
        app.launch()
        Scenario.waitHome(app);Scenario.openGame(app)
        let scroller=app.scrollViews["boardInningScroll"],total=Scenario.element(app,"boardFixedRuns")
        XCTAssertTrue(scroller.waitForExistence(timeout:20));XCTAssertTrue(total.exists)
        XCTAssertTrue(Scenario.element(app,"careerGameInning").label.contains("12회"))
        XCTAssertTrue(Scenario.element(app,"boardInning-12").isHittable)
        let away=Scenario.element(app,"boardTeam-away"),home=Scenario.element(app,"boardTeam-home")
        XCTAssertLessThanOrEqual(away.frame.maxY,home.frame.minY+0.5)
        let frame=total.frame
        Scenario.capture(app,name:"P14 \(index) · 12회 준비와 자동주자",test:self)
        scroller.swipeRight();scroller.swipeRight();scroller.swipeRight()
        XCTAssertEqual(total.frame.minX,frame.minX,accuracy:0.5);XCTAssertEqual(total.frame.width,index == 2 ? 44:40,accuracy:0.5)
        XCTAssertTrue(Scenario.element(app,"boardInning-1").isHittable)
        Scenario.capture(app,name:"P14 \(index) · 1~9회 조회·합계 고정",test:self)
        let runners=app.buttons.matching(NSPredicate(format:"label CONTAINS %@","주자 정보 보기")).firstMatch
        Scenario.waitEnabled(runners,app:app);runners.tap()
        XCTAssertTrue(Scenario.element(app,"runnerDetailsSheet").waitForExistence(timeout:15))
        XCTAssertTrue(app.staticTexts["자동주자 · 배치 이유"].exists)
        Scenario.capture(app,name:"P14 \(index) · 자동주자 배치 이유·원 책임",test:self)
        Scenario.tap(app,"closeRunnerDetails")
        XCTAssertTrue(Scenario.element(app,"boardInning-1").isHittable)
        Scenario.waitEnabled(app.buttons["gameAutomatic"],app:app);Scenario.tap(app,"gameAutomatic")
        Scenario.tap(app,"진행하고 결과 저장")
        XCTAssertTrue(Scenario.element(app,"gameResultSaved").waitForExistence(timeout:45))
        Scenario.capture(app,name:"P14 \(index) · 원 경기 결과 저장",test:self)
        app.terminate();app.launch()
        Scenario.waitHome(app);Scenario.openGame(app,completed:true)
        XCTAssertTrue(Scenario.element(app,"gameResultSaved").waitForExistence(timeout:20))
    }
}

@MainActor extension CareerFlowTests {
    func testMercyBatterCompletesFromOrdinaryEntryAndReopensSavedResult() throws { try verifyMercyEntry(1) }
    func testMercyPitcherCompletesFromOrdinaryEntryAndReopensSavedResult() throws { try verifyMercyEntry(2) }
    private func verifyMercyEntry(_ index: Int) throws {
        continueAfterFailure = false
        typealias Scenario = V161CareerIntegrationScenario
        let app = XCUIApplication(bundleIdentifier: Scenario.bundleID)
        defer { app.terminate() }
        app.launchArguments = Scenario.gameArguments(session: String(format: "B277B277-2026-4130-8000-%012d", index), pitcher: index == 2) + ["-qa-full-career-root"]
        app.launch(); Scenario.waitHome(app); Scenario.openGame(app)
        XCTAssertFalse(Scenario.element(app, "gameEndRule").exists)
        XCTAssertTrue(Scenario.element(app, "careerGameInning").label.contains("7회"))
        Scenario.capture(app, name: "P14 콜드 \(index) · 마지막 아웃 전", test: self)
        Scenario.tap(app, "gameAutomatic"); Scenario.tap(app, "진행하고 결과 저장")
        XCTAssertTrue(Scenario.element(app, "gameResultSaved").waitForExistence(timeout: 45))
        let notice = Scenario.element(app, "gameEndRule")
        XCTAssertTrue(notice.label.contains("점수 차 콜드")); XCTAssertTrue(notice.label.contains("승리"))
        XCTAssertLessThanOrEqual(notice.frame.maxY,Scenario.element(app,"careerGameInning").frame.minY)
        if index == 1 { XCTAssertTrue(Scenario.element(app, "gameMercyPlateSummary").exists) }
        Scenario.capture(app, name: "P14 콜드 \(index) · 종료 안내·실제 개인 기록", test: self)
        let scroller = app.scrollViews["boardInningScroll"]
        scroller.swipeLeft(); scroller.swipeLeft()
        Scenario.capture(app, name: "P14 콜드 \(index) · 미진행 이닝", test: self)
        app.terminate(); app.launch(); Scenario.waitHome(app); Scenario.openGame(app, completed: true)
        XCTAssertTrue(Scenario.element(app, "gameEndRule").label.contains("점수 차 콜드"))
        XCTAssertTrue(Scenario.element(app, "gameResultSaved").exists)
    }
}

@MainActor extension CareerFlowTests {
    func testWeatherBatterRainNoticeManualResumeAndReopen() throws { try verifyWeatherEntry(1) }
    func testWeatherPitcherSnowNoticeManualResumeAndReopen() throws { try verifyWeatherEntry(2) }
    private func verifyWeatherEntry(_ index: Int) throws {
        continueAfterFailure = false
        typealias Scenario = V161CareerIntegrationScenario
        let app = XCUIApplication(bundleIdentifier: Scenario.bundleID)
        defer { app.terminate() }
        app.launchArguments = Scenario.gameArguments(session: String(format:"B278B278-2026-4130-8000-%012d",index),pitcher:index == 2) + ["-qa-full-career-root"]
        app.launch(); Scenario.waitHome(app); Scenario.openGame(app)
        XCTAssertTrue(Scenario.element(app,"weatherNotice").waitForExistence(timeout:20))
        Scenario.capture(app,name:"P14 날씨 \(index) · 중단 공지",test:self)
        Scenario.tap(app,"weatherNoticeConfirm")
        let skip = app.buttons["weatherSkip"]
        if skip.waitForExistence(timeout:3), skip.isEnabled { skip.tap() }
        let resume = app.buttons["weatherResume"]
        XCTAssertTrue(resume.waitForExistence(timeout:10)); XCTAssertFalse(app.buttons["gameAutomatic"].isEnabled)
        XCTAssertGreaterThanOrEqual(app.buttons["weatherNoticeReplay"].frame.height,44)
        XCTAssertGreaterThanOrEqual(resume.frame.height,44)
        Scenario.capture(app,name:"P14 날씨 \(index) · 정비 뒤 직접 재개 대기",test:self)
        app.terminate(); app.launch(); Scenario.waitHome(app); Scenario.openGame(app)
        XCTAssertFalse(Scenario.element(app,"weatherNotice").exists)
        XCTAssertTrue(resume.waitForExistence(timeout:15))
        let before = Scenario.element(app,"boardPitchCount").label
        resume.tap()
        XCTAssertEqual(Scenario.element(app,"boardPitchCount").label,before)
        Scenario.capture(app,name:"P14 날씨 \(index) · 같은 타석 준비·투구 없음",test:self)
        if app.buttons["weatherContinueTeam"].exists { Scenario.tap(app,"weatherContinueTeam") }
        Scenario.waitEnabled(app.buttons["gameAutomatic"],app:app)
        Scenario.tap(app,"gameAutomatic"); Scenario.tap(app,"진행하고 결과 저장")
        XCTAssertTrue(Scenario.element(app,"gameResultSaved").waitForExistence(timeout:60))
        app.terminate(); app.launch(); Scenario.waitHome(app); Scenario.openGame(app,completed:true)
        XCTAssertTrue(Scenario.element(app,"gameResultSaved").waitForExistence(timeout:20))
    }
}

@MainActor extension CareerFlowTests {
    func testWeatherCarryBatterOrdinaryRosterNoticeAndReopen() throws {try verifyWeatherTerminal(1,ending:false)}
    func testWeatherCarryPitcherOrdinaryRosterNoticeAndReopen() throws {try verifyWeatherTerminal(2,ending:false)}
    func testWeatherEndingBatterOrdinaryResultAndReopen() throws {try verifyWeatherTerminal(1,ending:true)}
    func testWeatherEndingPitcherOrdinaryResultAndReopen() throws {try verifyWeatherTerminal(2,ending:true)}
    private func verifyWeatherTerminal(_ index:Int,ending:Bool) throws {
        continueAfterFailure=false
        typealias S=V161CareerIntegrationScenario
        let app=XCUIApplication(bundleIdentifier:S.bundleID);defer {app.terminate()}
        let session=String(format:ending ? "B280B280-2026-4130-8000-%012d":"B279B279-2026-4130-8000-%012d",index)
        app.launchArguments=S.gameArguments(session:session,pitcher:index == 2)+["-qa-full-career-root"]
        app.launch();S.waitHome(app);S.openGame(app)
        if ending {
            if app.buttons["weatherContinueTeam"].exists {S.tap(app,"weatherContinueTeam")} else {
                S.tap(app,"gameAutomatic");S.tap(app,"진행하고 결과 저장")
            }
            XCTAssertTrue(S.element(app,"gameResultSaved").waitForExistence(timeout:45))
            XCTAssertTrue(S.element(app,"gameEndRule").label.contains("기상 종료"))
            S.capture(app,name:"P14 기상 종료 \(index) · 확정 결과",test:self)
        } else {
            XCTAssertTrue(S.element(app,"weatherNotice").waitForExistence(timeout:20))
            S.capture(app,name:"P14 기상 이월 \(index) · 중단 공지",test:self)
            S.tap(app,"weatherNoticeConfirm")
            XCTAssertTrue(S.element(app,"weatherCarryStatus").waitForExistence(timeout:15))
            XCTAssertFalse(app.buttons["gameAutomatic"].isEnabled)
            S.tap(app,"weatherCarryRoster")
            XCTAssertTrue(S.element(app,"resumeRosterSheet").waitForExistence(timeout:15))
            S.capture(app,name:"P14 기상 이월 \(index) · 명단과 예정일",test:self)
            S.tap(app,"closeResumeRoster")
        }
        app.terminate();app.launch();S.waitHome(app);S.openGame(app,completed:ending)
        if ending {
            XCTAssertTrue(S.element(app,"gameEndRule").label.contains("기상 종료"))
            XCTAssertTrue(S.element(app,"gameResultSaved").exists)
        } else {
            XCTAssertFalse(S.element(app,"weatherNotice").exists)
            XCTAssertTrue(S.element(app,"weatherCarryStatus").exists)
        }
    }
}

@MainActor extension CareerFlowTests {
    private func launchP08Lifecycle(_ index:Int,large:Bool=false) -> XCUIApplication {
        continueAfterFailure=false
        typealias S=V161CareerIntegrationScenario
        let app=XCUIApplication(bundleIdentifier:S.bundleID)
        app.launchArguments=S.gameArguments(session:String(format:"B286B286-2026-4130-8000-%012d",index),pitcher:false)
            + ["-qa-full-career-root","-qa-running-lifecycle"]
        if large {app.launchArguments += ["-UIPreferredContentSizeCategoryName","UICTContentSizeCategoryAccessibilityXXXL"]}
        app.launch();S.waitHome(app);S.openGame(app)
        return app
    }
    /// 실제 앱 전환을 수행하고 시계의 재시작·투구는 앱의 QA 단조시각 로그와 함께 대조한다.
    func testP08BackgroundReturnsToFreshFiveSecondPreparation() throws {
        let app=launchP08Lifecycle(1);defer {app.terminate()}
        XCUIDevice.shared.press(.home)
        Thread.sleep(forTimeInterval:7)
        app.activate();Thread.sleep(forTimeInterval:6)
        XCTAssertTrue(app.buttons["gameAutomatic"].isHittable)
        V161CareerIntegrationScenario.capture(app,name:"P08 · 앱 전환 후 복귀",test:self)
    }
    func testP08RunnerInformationPausesThenRestartsPreparation() throws {
        typealias S=V161CareerIntegrationScenario
        let app=launchP08Lifecycle(2);defer {app.terminate()}
        let runners=app.buttons.matching(NSPredicate(format:"label CONTAINS %@","주자 정보 보기")).firstMatch
        XCTAssertTrue(runners.waitForExistence(timeout:5));runners.tap()
        XCTAssertTrue(S.element(app,"runnerDetailsSheet").waitForExistence(timeout:5))
        Thread.sleep(forTimeInterval:7)
        S.capture(app,name:"P08 · 주자 정보 조회 중 대기",test:self)
        S.tap(app,"closeRunnerDetails");Thread.sleep(forTimeInterval:6)
        XCTAssertTrue(app.buttons["gameAutomatic"].isHittable)
        S.capture(app,name:"P08 · 주자 정보 닫은 뒤 복귀",test:self)
    }
    func testP08GameInformationPausesThenRestartsPreparation() throws {
        typealias S=V161CareerIntegrationScenario
        let app=launchP08Lifecycle(6);defer {app.terminate()}
        let pitchCount=S.element(app,"boardPitchCount").label
        // 준비 5초 안에서 열어야 조회 중 정지를 검사할 수 있다.
        app.buttons["gamePlaybackMenu"].tap();app.buttons["openGameDetails"].tap()
        XCTAssertTrue(app.scrollViews["gameInformationScroll"].waitForExistence(timeout:5))
        Thread.sleep(forTimeInterval:7)
        S.capture(app,name:"P08 · 경기 정보 조회 중 대기",test:self)
        app.buttons["closeGameDetails"].tap()
        XCTAssertEqual(S.element(app,"boardPitchCount").label,pitchCount)
        Thread.sleep(forTimeInterval:6)
        XCTAssertTrue(app.buttons["gameAutomatic"].isHittable)
        S.capture(app,name:"P08 · 경기 정보 닫은 뒤 복귀",test:self)
    }
}

@MainActor extension CareerFlowTests {
}

@MainActor extension CareerFlowTests {
    func testP13BothRolesOrdinaryBenchRequestExitAndExplicitFinish() throws {
        continueAfterFailure=false
        typealias S=V161CareerIntegrationScenario
        for index in [1,2] {
            let app=XCUIApplication(bundleIdentifier:S.bundleID);defer {app.terminate()}
            var args = S.gameArguments(session: UUID().uuidString, pitcher: index == 2)
            for key in ["-bm-music-enabled", "-bm-sound-enabled", "-bm-umpire-voice-enabled", "-bm-haptics-enabled"]
                where !args.contains(key) { args += [key, "NO"] }
            app.launchArguments = args + ["-qa-full-career-root"]
            app.launch();S.waitHome(app);S.openGame(app)
            S.tap(app,"gamePlaybackMenu");S.tap(app,"openBench")
            S.tap(app,"benchReserveOpportunity");S.tap(app,"benchSubmit")
            XCTAssertTrue(app.staticTexts["코치 수락"].waitForExistence(timeout:15))
            XCTAssertTrue(S.element(app,"benchOwnExitReport").exists)
            S.capture(app,name:"P13 일반 교체 코치 수락",test:self)
            S.tap(app,"closeBench")
            S.capture(app,name:"bench-confirmed-visit-\(index)",test:self)
            S.waitEnabled(app.buttons["finishAfterBenchExit"],app:app)
            S.capture(app,name:"P13 내 기록과 명시적 자동 마무리",test:self)
            S.tap(app,"finishAfterBenchExit")
            XCTAssertTrue(S.element(app,"gameResultSaved").waitForExistence(timeout:60))
            app.terminate();app.launch();S.waitHome(app);S.openGame(app,completed:true)
            XCTAssertTrue(S.element(app,"gameResultSaved").exists)
        }
    }
}

@MainActor extension CareerFlowTests {
}

@MainActor extension CareerFlowTests {
    func testOrdinaryBothRolesManualInplaySaveReopenAndOneResult() throws {
        continueAfterFailure = false
        try V161CareerIntegrationScenario.game(test: self)
    }
}

@MainActor extension CareerFlowTests {
    private func launchReopenObservation(_ index:Int,prepared:Bool) -> XCUIApplication {
        typealias S=V161CareerIntegrationScenario
        let app=XCUIApplication(bundleIdentifier:S.bundleID)
        app.launchArguments=S.gameArguments(session:String(format:"B292B292-2026-4130-8000-%012d",index),pitcher:false)
            + ["-qa-full-career-root","-qa-running-lifecycle","-qa-reopen-audit"]
        app.launch();S.waitHome(app);S.openGame(app,prepared:prepared)
        return app
    }
    /// 오래된 화면 값과 이후 자동 진행된 저장을 비교하면 같은 상태 검사가 되지 않는다.
    func testP08ReopenLegacyObservationCrossesAutomaticAdvance() throws {
        guard ProcessInfo.processInfo.environment["BM_REOPEN_STEP01"] == "1" else { throw XCTSkip("1번 재열기 검증 전용") }
        continueAfterFailure=false
        typealias S=V161CareerIntegrationScenario
        let app=launchReopenObservation(1,prepared:false);defer {app.terminate()}
        let ids=["careerGameCount","boardFixedRuns","boardPitchCount"]
        print("REOPEN_BOUNDARY","legacy","before-start",ProcessInfo.processInfo.systemUptime)
        let before=S.labels(app,ids)
        print("REOPEN_BOUNDARY","legacy","before-end",ProcessInfo.processInfo.systemUptime,before)
        Thread.sleep(forTimeInterval:6)
        app.terminate();app.launch();S.waitHome(app);S.openGame(app)
        let after=S.labels(app,ids)
        print("REOPEN_BOUNDARY","legacy","after",ProcessInfo.processInfo.systemUptime,after)
        XCTAssertNotEqual(after,before,"자동 진행 후의 상태를 과거 관측과 같은 값으로 요구할 수 없다")
        try S.attach(["before":before,"after":after],name:"P08 자동 진행을 가로지른 관측",test:self)
    }
    func testP08ReopenAtPausedInformationBoundaryKeepsSameState() throws {
        guard ProcessInfo.processInfo.environment["BM_REOPEN_STEP01"] == "1" else { throw XCTSkip("1번 재열기 검증 전용") }
        continueAfterFailure=false
        typealias S=V161CareerIntegrationScenario
        let app=launchReopenObservation(2,prepared:true);defer {app.terminate()}
        let beforeAudit=try S.pausedReopenAudit(app)
        let before=try XCTUnwrap(beforeAudit["current"])
        print("REOPEN_BOUNDARY","stable","before",ProcessInfo.processInfo.systemUptime,before)
        Thread.sleep(forTimeInterval:6)
        app.terminate();app.launch();S.waitHome(app);S.openGame(app,prepared:true)
        let afterAudit=try S.pausedReopenAudit(app)
        let after=try XCTUnwrap(afterAudit["loaded"])
        print("REOPEN_BOUNDARY","stable","after",ProcessInfo.processInfo.systemUptime,after)
        XCTAssertEqual(after,before,"입장 후 새 공이 진행되기 전의 원문·revision·카운트를 비교한다")
        try S.attach(["before":before,"after":after],name:"P08 동일 준비 시점 재열기",test:self)
    }
}

@MainActor extension CareerFlowTests {
    func testOrdinaryBothRolesReopenUsesStoredBoundary() throws {
        guard ProcessInfo.processInfo.environment["BM_REOPEN_STEP01"] == "1" else { throw XCTSkip("1번 재열기 검증 전용") }
        continueAfterFailure=false
        try V161CareerIntegrationScenario.game(test:self,reopenOnly:true)
    }
}

@MainActor extension CareerFlowTests {
    /// 같은 일반 경기 진입점에서 공통 인플레이의 실제 프레임을 측정한다.
    func testStep02PortraitWholeFieldMatchesGameStructure() throws {
        guard ProcessInfo.processInfo.environment["BM_REOPEN_STEP01"] == "1" else {
            throw XCTSkip("별도 QA 저장과 무음 설정을 준비한 실행에서만 측정합니다.")
        }
        continueAfterFailure=false
        typealias S=V161CareerIntegrationScenario
        var measurements:[[String:Any]]=[]
        for index in 0..<6 {
            let pitcher=index == 2 || index == 5
            let app=XCUIApplication(bundleIdentifier:S.bundleID)
            app.launchArguments=S.gameArguments(session:String(format:"B008B008-2026-4124-8000-%012d",index+1),pitcher:pitcher)+["-qa-full-career-root","-qa-reopen-audit","-qa-running-lifecycle"]
            if index == 3 {app.launchArguments += ["-UIPreferredContentSizeCategoryName","UICTContentSizeCategoryAccessibilityXXXL"]}
            app.launch()
            S.waitHome(app);S.chooseTab(app,"game")
            S.tap(app,"facility-analysis");S.tap(app,"gameSection-schedule");S.tap(app,"openCareerGame",timeout:30)
            if pitcher {S.tap(app,"gamePitch")}
            else {
                // 기준 사진을 찍다 5초 자동 진행을 넘지 않도록 입력 직전 대기를 중복하지 않는다.
                let reserve=app.buttons["reserveSteal"]
                S.waitEnabled(reserve,app:app);reserve.tap()
                let saved=XCTNSPredicateExpectation(predicate:NSPredicate(format:"label == %@","예약 취소"),object:reserve)
                XCTAssertEqual(XCTWaiter.wait(for:[saved],timeout:5),.completed,"예약 저장 응답을 확인한다.")
                let next=app.buttons["runningNextPitch"]
                XCTAssertTrue(next.isHittable && next.isEnabled);next.tap()
            }
            let stage=S.element(app,"inplayFieldStage"),canvas=S.element(app,"fieldReplayCanvas")
            XCTAssertTrue(stage.waitForExistence(timeout:30))
            XCTAssertTrue(canvas.waitForExistence(timeout:15))
            S.capture(app,name:"V275 field moving \(index)",test:self)
            XCTAssertTrue(app.buttons["pitchEventContinue"].waitForExistence(timeout:40))
            if index == 3 {
                S.tap(app,"inplayJumpField")
                let scroll=S.element(app,"inplayFieldScroll").frame
                XCTAssertGreaterThanOrEqual(canvas.frame.minY,scroll.minY-1)
                XCTAssertLessThanOrEqual(canvas.frame.maxY,scroll.maxY+1)
            }
            func rect(_ value:CGRect)->[String:Double] {
                ["x":value.minX,"y":value.minY,"width":value.width,"height":value.height]
            }
            let summary=S.element(app,"inplayLastPlaySummary").label
            let row:[String:Any]=["case":index,"role":pitcher ? "pitcher":"batter","summary":summary,
                                 "window":rect(app.windows.firstMatch.frame),"stage":rect(stage.frame),
                                 "canvas":rect(canvas.frame),"scroll":S.element(app,"inplayFieldScroll").exists ? rect(S.element(app,"inplayFieldScroll").frame):[:],
                                 "continue":rect(app.buttons["pitchEventContinue"].frame)]
            measurements.append(row)
            XCTAssertGreaterThan(canvas.frame.height/canvas.frame.width,1.30,"승인된 세로 원화 비율을 유지한다.")
            if index != 3 {
                XCTAssertGreaterThan(canvas.frame.height/stage.frame.height,0.55,"큰 상하 여백 없이 경기 영역을 사용한다.")
                let actualHeight=min(canvas.frame.height,canvas.frame.width*1.5)
                XCTAssertGreaterThan(actualHeight/canvas.frame.height,0.90,"세로 원화가 표시 영역을 채운다.")
            }
            XCTAssertTrue(app.windows.firstMatch.frame.insetBy(dx:-1,dy:-1).contains(canvas.frame))
            if index != 3 {
                XCTAssertTrue(app.windows.firstMatch.frame.contains(app.buttons["pitchEventContinue"].frame))
                XCTAssertGreaterThanOrEqual(app.buttons["pitchEventContinue"].frame.height,44)
            }
            XCTAssertTrue(summary.contains(pitcher ? "견제":index == 1 ? "협살":"도루"),summary)
            S.capture(app,name:"V275 field resolved \(index)",test:self)
            S.tap(app,"inplayReplayAgain")
            XCTAssertTrue(app.buttons["pitchEventContinue"].waitForExistence(timeout:40))
            XCTAssertEqual(S.element(app,"inplayLastPlaySummary").label,summary)
            S.tap(app,"pitchEventContinue")
            XCTAssertFalse(stage.exists)
            app.terminate()
        }
        let attachment=XCTAttachment(data:try JSONSerialization.data(withJSONObject:measurements,options:[.prettyPrinted,.sortedKeys]),uniformTypeIdentifier:"public.json")
        attachment.name="V275 viewport measurements";attachment.lifetime = .keepAlways;add(attachment)
    }
}

@MainActor extension CareerFlowTests {
    /// 현재 전광판과 저장 원문으로 파울 표식·다시 보기·재열기를 함께 확인한다.
    func testStep02PortraitFoulAndSameBoundary() throws {
        guard ProcessInfo.processInfo.environment["BM_REOPEN_STEP01"] == "1" else {throw XCTSkip("격리 QA 자료가 필요합니다.")}
        continueAfterFailure=false
        typealias S=V161CareerIntegrationScenario
        let app=XCUIApplication(bundleIdentifier:S.bundleID)
        app.launchArguments=S.gameArguments(session:"B009B010-2026-4125-8000-000000000002",pitcher:true)+["-qa-full-career-root","-qa-reopen-audit"]
        app.launch();defer {app.terminate()}
        S.waitHome(app);S.openGame(app)
        S.waitEnabled(app.buttons["gamePitch"],app:app)
        let touch=app.buttons["gamePitch"].coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.5))
        touch.tap();touch.tap()
        let stage=S.element(app,"inplayFieldStage"),canvas=S.element(app,"fieldReplayCanvas")
        XCTAssertTrue(stage.waitForExistence(timeout:25))
        XCTAssertTrue(app.buttons["pitchEventContinue"].waitForExistence(timeout:45))
        let summary=S.element(app,"inplayLastPlaySummary").label
        XCTAssertTrue(summary.contains("파울"),summary)
        XCTAssertGreaterThan(canvas.frame.height/canvas.frame.width,1.30)
        XCTAssertTrue(app.windows.firstMatch.frame.insetBy(dx:-1,dy:-1).contains(canvas.frame))
        S.capture(app,name:"Portrait final foul ruling",test:self)
        S.tap(app,"inplayReplayAgain")
        XCTAssertTrue(app.buttons["pitchEventContinue"].waitForExistence(timeout:45))
        XCTAssertEqual(S.element(app,"inplayLastPlaySummary").label,summary)
        S.tap(app,"pitchEventContinue")
        let before=try XCTUnwrap(S.pausedReopenAudit(app)["current"])
        app.terminate();app.launch();S.waitHome(app);S.openGame(app)
        let after=try XCTUnwrap(S.pausedReopenAudit(app)["loaded"])
        XCTAssertEqual(after,before,"조회·재생·재열기에서 같은 저장 원문과 revision을 복원한다.")
        let attachment=XCTAttachment(data:try JSONSerialization.data(withJSONObject:["before":before,"loaded":after],options:[.prettyPrinted,.sortedKeys]),uniformTypeIdentifier:"public.json")
        attachment.name="Step02 foul same-boundary audit";attachment.lifetime = .keepAlways;add(attachment)
    }
}

@MainActor extension CareerFlowTests {
    /// 일반 준비 화면의 전광판 값을 현재 HUD/저장 경계와 대조한다. VoiceOver는 켜지 않는다.
    func testStadiumBoardBothRolesTracksVisibleStateAndReopensWithoutChanges() throws {
        guard Bundle(for: CareerFlowTests.self).bundleIdentifier == "dev.bm.career.performanceqa.bmuitests" else {
            throw XCTSkip("전용 QA 자료")
        }
        continueAfterFailure=false;typealias S=V161CareerIntegrationScenario
        var rows:[[String:Any]]=[]
        for pitcher in [false,true] {
            let app=XCUIApplication(bundleIdentifier:S.bundleID)
            let session=UUID().uuidString
            app.launchArguments=S.gameArguments(session:session,pitcher:pitcher)+["-qa-full-career-root","-qa-reopen-audit","-bm-music-enabled","NO","-bm-sound-enabled","NO","-bm-umpire-voice-enabled","NO","-bm-haptics-enabled","NO"]
            app.launch();S.waitHome(app);S.openGame(app)
            func observed(_ key:String) throws -> ([String:String],String) {
                let raw=try XCTUnwrap(S.pausedReopenAudit(app)[key]);S.tap(app,"closeGameDetails")
                let field=S.element(app,"careerMatchField")
                XCTAssertTrue(field.waitForExistence(timeout:15))
                let value=try XCTUnwrap(field.value as? String)
                XCTAssertTrue(value.contains("\(raw["balls"] ?? "?")볼 \(raw["strikes"] ?? "?")스트라이크 \(raw["outs"] ?? "?")아웃"),value)
                let half=try XCTUnwrap(Int(raw["half"] ?? ""))
                XCTAssertTrue(value.contains("\(half/2+1)회 \(half.isMultiple(of:2) ? "초":"말")"),value)
                XCTAssertFalse(value.isEmpty);return(raw,value)
            }
            let before=try observed("current")
            S.capture(app,name:"Stadium board ready \(pitcher ? "pitcher":"batter")",test:self)
            if pitcher {
                S.waitEnabled(app.buttons["gamePitch"],app:app)
                let point=app.buttons["gamePitch"].coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.5));point.tap();point.tap()
            } else {
                S.tap(app,"gameInput-watch")
                let surface=app.buttons["battingTouchSurface"]
                S.waitEnabled(surface,app:app);surface.tap()
            }
            let stage=S.element(app,"inplayFieldStage"),homer=S.element(app,"homeRunStage")
            // 경기장 위 입력층 때문에 배경의 hit-test 대신 실제 조작부의 준비 상태를 읽는다.
            let arrived=XCTNSPredicateExpectation(predicate:NSPredicate {_,_ in
                app.buttons["pitchEventContinue"].exists || app.buttons["homeRunContinue"].exists || (!stage.exists && !homer.exists && app.buttons["gameAutomatic"].isEnabled && (pitcher ? app.buttons["gamePitch"].isEnabled : app.buttons["battingTouchSurface"].label == "경기장 · 투구 요청"))
            },object:nil)
            XCTAssertEqual(XCTWaiter.wait(for:[arrived],timeout:50),.completed)
            if app.buttons["pitchEventContinue"].exists {S.tap(app,"pitchEventContinue")}
            if app.buttons["homeRunContinue"].exists {S.tap(app,"homeRunContinue")}
            let after=try observed("current")
            XCTAssertNotEqual(after.0["payloadSHA256"],before.0["payloadSHA256"],"실제 공 입력이 저장되어야 한다.")
            S.capture(app,name:"Stadium board after pitch \(pitcher ? "pitcher":"batter")",test:self)
            let saved=try XCTUnwrap(S.pausedReopenAudit(app)["current"])
            app.terminate();app.launch();S.waitHome(app);S.openGame(app)
            let reopened=try observed("loaded")
            XCTAssertEqual(reopened.0,saved,"재열기는 같은 원문/revision과 전광판 상태를 복원한다.")
            rows.append(["role":pitcher ? "pitcher":"batter","before":before.0,"after":after.0,"reopened":reopened.0,"display":reopened.1])
            app.terminate()
        }
        try S.attach(rows,name:"Stadium board both-role state and reopen audit",test:self)
    }
}

@MainActor extension CareerFlowTests {
    func testV270PendingGameRegisterCoachReopenAndResumeFromNormalSchedule() throws {
        continueAfterFailure=false
        typealias Scenario=V161CareerIntegrationScenario
        let app=XCUIApplication(bundleIdentifier:Scenario.bundleID)
        app.launchArguments=Scenario.gameArguments(session:"B270B270-2026-4130-8000-000000000001",pitcher:false)+["-qa-full-career-root"]
        app.launch();defer {app.terminate()}
        func openRoster() {
            Scenario.waitHome(app);Scenario.chooseTab(app,"game");Scenario.tap(app,"facility-analysis");Scenario.tap(app,"gameSection-schedule")
            let button=app.buttons.matching(NSPredicate(format:"identifier BEGINSWITH %@","openPendingResumeRoster-")).firstMatch
            XCTAssertTrue(button.waitForExistence(timeout:15));button.tap()
        }
        openRoster()
        let register=app.buttons.matching(NSPredicate(format:"identifier BEGINSWITH %@","registerResumeCandidate-")).firstMatch
        XCTAssertTrue(register.waitForExistence(timeout:15));register.tap()
        let confirm=app.buttons.matching(NSPredicate(format:"identifier BEGINSWITH %@","confirmResumeCandidate-")).firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout:15))
        Scenario.capture(app,name:"V270 원 명단 후보 등록·출전 전",test:self)
        app.terminate();app.launch();openRoster()
        XCTAssertTrue(confirm.waitForExistence(timeout:15));confirm.tap()
        XCTAssertTrue(Scenario.element(app,"resumeRosterNotice").waitForExistence(timeout:15))
        Scenario.capture(app,name:"V270 코치 기용·재개일 배정",test:self)
        Scenario.waitEnabled(app.buttons["resumeFromRoster"],app:app);Scenario.tap(app,"resumeFromRoster")
        let next=app.buttons.matching(NSPredicate(format:"identifier BEGINSWITH %@","continuePendingMatch-")).firstMatch
        XCTAssertTrue(next.waitForExistence(timeout:15));next.tap()
        XCTAssertTrue(app.buttons["finishAfterBenchExit"].waitForExistence(timeout:20))
        Scenario.tap(app,"finishAfterBenchExit")
        XCTAssertTrue(Scenario.element(app,"gameResultSaved").waitForExistence(timeout:45))
        Scenario.capture(app,name:"V270 원 경기 재개·명시적 완료",test:self)
    }
}

@MainActor extension CareerFlowTests {
    func testP13BenchMenuBothRolesRequestReopenAndExplicitFinish() throws {
        continueAfterFailure=false
        typealias Scenario=V161CareerIntegrationScenario
        for pitcher in [false,true] {
            let app=XCUIApplication(bundleIdentifier:Scenario.bundleID)
            app.launchArguments=Scenario.gameArguments(session:pitcher ? "B013B013-2026-4128-8000-000000000002":"B013B013-2026-4128-8000-000000000001",pitcher:pitcher)+["-qa-full-career-root"]
            app.launch();defer {app.terminate()}
            func enter() {
                Scenario.waitHome(app);Scenario.openGame(app)
            }
            enter()
            Scenario.tap(app,"gamePlaybackMenu",timeout:30);Scenario.tap(app,"openBench")
            Scenario.tap(app,"benchReserveOpportunity")
            Scenario.waitEnabled(app.buttons["benchSubmit"],app:app);Scenario.tap(app,"benchSubmit")
            XCTAssertTrue(Scenario.element(app,"benchOwnExitReport").waitForExistence(timeout:10))
            XCTAssertTrue(Scenario.element(app,"benchCoachResponse").exists)
            Scenario.capture(app,name:"P13 \(pitcher ? "투수":"타자") 역할 요청·코치 수락",test:self)
            Scenario.tap(app,"closeBench")
            XCTAssertTrue(app.buttons["finishAfterBenchExit"].waitForExistence(timeout:10))
            Scenario.capture(app,name:"P13 \(pitcher ? "투수":"타자") 명시적 자동 진행 대기",test:self)
            app.terminate();app.launch();enter()
            XCTAssertTrue(app.buttons["finishAfterBenchExit"].waitForExistence(timeout:20))
            Scenario.tap(app,"gamePlaybackMenu");Scenario.tap(app,"openBench")
            XCTAssertTrue(Scenario.element(app,"benchCoachResponse").waitForExistence(timeout:10))
            Scenario.tap(app,"closeBench");Scenario.tap(app,"finishAfterBenchExit")
            XCTAssertTrue(Scenario.element(app,"gameResultSaved").waitForExistence(timeout:40))
            Scenario.capture(app,name:"P13 \(pitcher ? "투수":"타자") 결과 저장",test:self)
        }
    }
}

@MainActor extension CareerFlowTests {
    func testP13OneAdditionalCandidateFromSavedDenialThroughNormalMenu() throws {
        continueAfterFailure=false
        typealias Scenario=V161CareerIntegrationScenario
        let app=XCUIApplication(bundleIdentifier:Scenario.bundleID)
        app.launchArguments=Scenario.gameArguments(session:"B013B013-2026-4128-8000-000000000003",pitcher:false)+["-qa-full-career-root"]
        app.launch();defer {app.terminate()}
        Scenario.waitHome(app);Scenario.openGame(app)
        Scenario.tap(app,"gamePlaybackMenu");Scenario.tap(app,"openBench")
        XCTAssertTrue(Scenario.element(app,"benchCoachResponse").waitForExistence(timeout:15))
        XCTAssertTrue(Scenario.element(app,"benchProposalStatus").label.contains("1명"))
        XCTAssertFalse(app.buttons["benchSubmit"].isEnabled)
        Scenario.capture(app,name:"P13 저장된 거절·다른 후보 1명 안내",test:self)
        Scenario.tap(app,"closeBench");Scenario.tap(app,"gamePlaybackMenu");Scenario.tap(app,"openBench")
        XCTAssertFalse(app.buttons["benchSubmit"].isEnabled)
        let preferred=app.buttons.matching(NSPredicate(format:"label BEGINSWITH %@","희망 후보 ·")).firstMatch
        preferred.tap()
        let candidate=app.buttons.matching(NSPredicate(format:"identifier BEGINSWITH %@","benchCandidate-")).firstMatch
        XCTAssertTrue(candidate.waitForExistence(timeout:10));candidate.tap()
        Scenario.waitEnabled(app.buttons["benchSubmit"],app:app);Scenario.tap(app,"benchSubmit")
        XCTAssertTrue(Scenario.element(app,"benchOwnExitReport").waitForExistence(timeout:15))
        Scenario.capture(app,name:"P13 추가 후보 1명·수락 1회",test:self)
        Scenario.tap(app,"closeBench")
        app.terminate();app.launch();Scenario.waitHome(app);Scenario.openGame(app)
        XCTAssertTrue(app.buttons["finishAfterBenchExit"].waitForExistence(timeout:15))
        Scenario.tap(app,"finishAfterBenchExit")
        XCTAssertTrue(Scenario.element(app,"gameResultSaved").waitForExistence(timeout:40))
        Scenario.capture(app,name:"P13 재열기·명시적 경기 완료",test:self)
    }
}

@MainActor extension CareerFlowTests {
    func testP08PhysicalScreenLockAndUnlockReturnsToFreshCountdown() throws {
        guard ProcessInfo.processInfo.environment["BM_P15_MANUAL_LOCK"] == "1" else {throw XCTSkip("사용자가 준비한 실제 측면 잠금 검사 전용")}
        #if targetEnvironment(simulator)
        throw XCTSkip("실제 화면 잠금은 연결된 iPhone에서 검증")
        #else
        let app=launchP08Lifecycle(4);defer {app.terminate()}
        // 홈으로 이동해 준비를 멈춘 뒤 사용자가 실제 측면 버튼 잠금·해제를 수행한다.
        XCUIDevice.shared.press(.home)
        print("BM_P08_LOCK_NOW")
        Thread.sleep(forTimeInterval:20)
        let locked=XCTAttachment(screenshot:XCUIScreen.main.screenshot())
        locked.name="P08 · 실제 잠금 화면";locked.lifetime = .keepAlways;add(locked)
        Thread.sleep(forTimeInterval:35)
        app.activate();Thread.sleep(forTimeInterval:6)
        XCTAssertTrue(app.buttons["gameAutomatic"].isHittable)
        V161CareerIntegrationScenario.capture(app,name:"P08 · 실제 잠금 해제 후 복귀",test:self)
        #endif
    }
}
