import XCTest
import SwiftData
@testable import BM

@MainActor final class AppEntryTests: XCTestCase {
    override func setUpWithError() throws {
        let args = ProcessInfo.processInfo.arguments
        guard Bundle.main.bundleIdentifier == "dev.bm.career.performanceqa", args.contains("-app-entry-verification"),
              let index = args.firstIndex(of: "-entry-session"), args.indices.contains(index + 1),
              UUID(uuidString: args[index + 1]) != nil, args.contains("empty") else {
            throw XCTSkip("새 UUID의 empty AppEntryVerification 호스트가 필요한 QA 검사입니다.")
        }
        let evidence = XCTAttachment(string: "QA host: dev.bm.career.performanceqa\n-app-entry-verification\n-entry-session " + args[index + 1] + "\n-entry-scenario empty")
        evidence.name = "isolated-host-arguments"; evidence.lifetime = .keepAlways; add(evidence)
    }

    private func fixture(_ role: PlayerRole, in context: ModelContext) throws -> (CareerPlayer, PlayerAbilities) {
        let schools = try SchoolCatalog.load()
        var draft = PlayerDraft(); draft.schoolID = schools[0].id; draft.role = role
        draft.name = role == .batter ? "OVRBatter" : "OVRPitcher"
        let player = try CareerStore.create(draft, schools: schools, in: context)
        return (player, try XCTUnwrap(PlayerAbilityStore.profile(playerID: player.id, in: context)))
    }

    func testOverallUsesSixAxesAndRoundsOnlyFinalMean() throws {
        let store = try CareerStore.makeContainer(inMemory: true)
        let (batter, bat) = try fixture(.batter, in: store.mainContext)
        batter.contact = 84; batter.power = 78; batter.discipline = 81; batter.speed = 75
        batter.defense = 76; batter.arm = 78; bat.mental = 76
        XCTAssertEqual(PlayerEntryOverall.read(player: batter, abilities: bat), .rated(78))
        let (pitcher, pitch) = try fixture(.pitcher, in: store.mainContext)
        pitch.velocity = 89; pitch.control = 82; pitch.stuff = 86; pitch.stamina = 80; pitch.mental = 85.4
        pitcher.pitches = [CareerPitchMastery(code: "four-seam", name: "포심", mastery: 93, order: 0),
                           CareerPitchMastery(code: "cutter", name: "커터", mastery: 90, order: 1),
                           CareerPitchMastery(code: "slider", name: "슬라이더", mastery: 87, order: 2),
                           CareerPitchMastery(code: "changeup", name: "체인지업", mastery: 81, order: 3),
                           CareerPitchMastery(code: "curve", name: "커브", mastery: 73, order: 4)]
        XCTAssertEqual(PlayerEntryOverall.read(player: pitcher, abilities: pitch), .rated(85))
        pitcher.fatigue = 100
        XCTAssertEqual(PlayerEntryOverall.read(player: pitcher, abilities: pitch), .rated(85))
    }

    func testOverallDistinguishesMissingInvalidAndValidZeroAndHundred() throws {
        let store = try CareerStore.makeContainer(inMemory: true)
        let (player, profile) = try fixture(.batter, in: store.mainContext)
        XCTAssertEqual(PlayerEntryOverall.read(player: player, abilities: nil), .unrecorded)
        for value in [0.0, 100.0] {
            player.contact = value; player.power = value; player.discipline = value; player.speed = value
            player.defense = value; player.arm = value; profile.mental = value
            XCTAssertEqual(PlayerEntryOverall.read(player: player, abilities: profile), .rated(Int(value)))
        }
        player.contact = .nan
        XCTAssertEqual(PlayerEntryOverall.read(player: player, abilities: profile), .unavailable)
        player.contact = 101
        XCTAssertEqual(PlayerEntryOverall.read(player: player, abilities: profile), .unavailable)
        player.contact = 100; profile.mental = -.infinity
        XCTAssertEqual(PlayerEntryOverall.read(player: player, abilities: profile), .unavailable)
    }

    func testPitchInputsRejectUnknownDuplicateAndMissingWithoutPartialAverage() throws {
        let store = try CareerStore.makeContainer(inMemory: true)
        let (player, profile) = try fixture(.pitcher, in: store.mainContext)
        profile.velocity = 60; profile.control = 60; profile.stuff = 60; profile.stamina = 60; profile.mental = 60
        player.pitches = [CareerPitchMastery(code: "four-seam", name: "포심", mastery: 100, order: 0)]
        XCTAssertEqual(PlayerEntryOverall.read(player: player, abilities: profile), .rated(50), "검증된 속구만 있으면 변화구 축은 유효 0입니다.")
        player.pitches.append(CareerPitchMastery(code: "slider", name: "슬라이더", mastery: 60, order: 1))
        XCTAssertEqual(PlayerEntryOverall.read(player: player, abilities: profile), .rated(60))
        profile.control = nil
        XCTAssertEqual(PlayerEntryOverall.read(player: player, abilities: profile), .unrecorded)
        profile.control = 60; player.pitches[1].code = "unknown"
        XCTAssertEqual(PlayerEntryOverall.read(player: player, abilities: profile), .unavailable)
        player.pitches[1].code = "four-seam"
        XCTAssertEqual(PlayerEntryOverall.read(player: player, abilities: profile), .unavailable)
        player.pitches[1].code = "slider"; player.pitches[1].mastery = -1
        XCTAssertEqual(PlayerEntryOverall.read(player: player, abilities: profile), .unavailable)
    }

    func testEntryReadAndDiskReopenPreserveIdentityDateActionFatigueAndAbilityPayloads() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("entry-read-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("qa.store")
        var before: Data!
        var identities: [UUID] = []
        do {
            let store = try CareerStore.makeContainer(url: url)
            _ = try fixture(.batter, in: store.mainContext); _ = try fixture(.pitcher, in: store.mainContext)
            try store.mainContext.save()
            before = try snapshot(in: store.mainContext)
            for _ in 0..<3 {
                let rows = try PlayerEntrySummary.load(in: store.mainContext)
                identities = rows.map(\.id)
                XCTAssertEqual(rows.count, 2)
                XCTAssertEqual(try snapshot(in: store.mainContext), before)
                XCTAssertFalse(store.mainContext.hasChanges)
            }
        }
        let reopened = try CareerStore.makeContainer(url: url)
        XCTAssertEqual(try snapshot(in: reopened.mainContext), before)
        XCTAssertEqual(Set(try PlayerEntrySummary.load(in: reopened.mainContext).map(\.id)), Set(identities))
        XCTAssertFalse(reopened.mainContext.hasChanges)
    }

    func testRetiredAndInvalidLifecycleRemainSeparateFromActiveRoster() throws {
        let store = try CareerStore.makeContainer(inMemory: true)
        let (player, _) = try fixture(.batter, in: store.mainContext)
        var life = try player.lifecycle
        life.retirement = CareerRetirement(date: player.gameDate, age: 20, reason: "voluntary", affiliation: player.displaySchoolName,
                                           games: 0, line: MatchLine(), finalValues: [:], finalPitches: [:])
        player.lifecycleData = try JSONEncoder().encode(life)
        XCTAssertTrue(try XCTUnwrap(PlayerEntrySummary.load(in: store.mainContext).first).player.isRetired)
        player.lifecycleData = Data("not-json".utf8)
        XCTAssertThrowsError(try PlayerEntrySummary.load(in: store.mainContext))
    }

    func testCreationSaveFailureLeavesNoEntryAndRetryPersistsSingleIdentity() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("entry-create-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("Career.store")
        let store = try CareerStore.makeContainer(url: url)
        let schools = try SchoolCatalog.load()
        var draft = PlayerDraft(); draft.name = "RetryEntry"; draft.schoolID = schools[0].id
        XCTAssertThrowsError(try CareerStore.create(draft, schools: schools, in: store.mainContext,
                                                   save: { _ in throw CocoaError(.fileWriteOutOfSpace) }))
        XCTAssertTrue(try PlayerEntrySummary.load(in: store.mainContext).isEmpty)
        XCTAssertFalse(store.mainContext.hasChanges)
        let player = try CareerStore.create(draft, schools: schools, in: store.mainContext)
        XCTAssertEqual(try PlayerEntrySummary.load(in: store.mainContext).map(\.id), [player.id])
        XCTAssertThrowsError(try CareerStore.create(draft, schools: schools, in: store.mainContext))
        let reopened = try CareerStore.makeContainer(url: url)
        XCTAssertEqual(try PlayerEntrySummary.load(in: reopened.mainContext).map(\.id), [player.id])
    }

    func testRestoreFailurePreservesRosterThenRetryAndDiskReopenUseBackupIdentities() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("entry-restore-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let base = folder.appendingPathComponent("Career.store")
        let store = try CareerStore.makeContainer(url: base)
        let (batter, _) = try fixture(.batter, in: store.mainContext)
        let backupSnapshot = try snapshot(in: store.mainContext)
        let backup = try SaveArchiveStore.export(container: store)
        let (pitcher, _) = try fixture(.pitcher, in: store.mainContext)
        let current = try snapshot(in: store.mainContext)
        let prepared = try SaveArchiveStore.prepare(backup, base: base)
        let protection = SaveProtection(container: store, base: base)
        let generation = protection.generation
        XCTAssertThrowsError(try protection.restore(prepared, commit: { _, _ in throw CocoaError(.fileWriteOutOfSpace) }))
        XCTAssertEqual(protection.generation, generation)
        XCTAssertEqual(try snapshot(in: protection.container.mainContext), current)
        XCTAssertEqual(Set(try PlayerEntrySummary.load(in: protection.container.mainContext).map(\.id)), [batter.id, pitcher.id])
        let failedReopen = try SaveProtection.open(base: base)
        try withExtendedLifetime(failedReopen) {
            XCTAssertEqual(try PlayerEntrySummary.load(in: failedReopen.container.mainContext).count, 2)
        }
        try protection.restore(prepared)
        let committed = protection.generation
        try protection.restore(prepared, commit: { _, _ in XCTFail("Repeated restore must only query the committed generation") })
        XCTAssertEqual(protection.generation, committed)
        let reopened = try SaveProtection.open(base: base)
        try withExtendedLifetime(reopened) {
            XCTAssertEqual(try snapshot(in: reopened.container.mainContext), backupSnapshot)
            XCTAssertEqual(try PlayerEntrySummary.load(in: reopened.container.mainContext).map(\.id), [batter.id])
        }
    }

    func testPrepareVoiceOverRepresentativeGameFixture() throws {
        let args = ProcessInfo.processInfo.arguments
        guard let index = args.firstIndex(of: "-entry-voiceover-game-session"), args.indices.contains(index + 1),
              let session = UUID(uuidString: args[index + 1]) else {
            throw XCTSkip("대표 VoiceOver 경기 준비용 새 UUID가 필요합니다.")
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("live-career-" + session.uuidString + ".store")
        guard !["", "-wal", "-shm"].contains(where: { FileManager.default.fileExists(atPath: url.path + $0) }) else {
            throw XCTSkip("이미 존재하는 QA 경기는 덮어쓰지 않습니다.")
        }
        let (store, player, calendar) = try CareerCalendarTests().p14FirstTeamFixture(.batter, url: url)
        let context = store.mainContext
        try CalendarProgression.rest(player: player, state: calendar, revision: calendar.revision, in: context)
        let record = try CareerMatchStore.start(player: player, state: calendar, in: context)
        var match = try record.snapshot()
        match.weather = nil
        let helper = MatchExtraInningsTests()
        for _ in 0..<40 where !match.ownAtBat && !match.completed { helper.plate(in: &match) }
        XCTAssertTrue(match.ownAtBat)
        helper.plate("볼넷", in: &match)
        XCTAssertTrue(match.canPrepareRunning)
        XCTAssertEqual(match.bases, [true, false, false])
        match.finalizeAbilityExperience(); match.observeNPCWorkloadAtActiveDate()
        record.payload = try JSONEncoder().encode(match); try context.save()
        _ = try record.snapshot()
        var next = match
        try next.advanceRunning()
        let evidence = XCTAttachment(string: "session=" + session.uuidString + "\nplayer=" + player.id.uuidString
            + "\nrecord=" + record.key + "\ndate=" + player.gameDate + "\nrevision=" + String(record.revision)
            + "\npitches=" + String(match.pitchLog?.pitches.count ?? -1)
            + "\nexpectedNextPitches=" + String(next.pitchLog?.pitches.count ?? -1))
        evidence.name = "voiceover-representative-game-fixture"; evidence.lifetime = .keepAlways; add(evidence)
    }

    func testEntryDetailUsesSavedIdentityFaceAndSixValidatedAxesWithoutWrites() throws {
        let store = try CareerStore.makeContainer(inMemory: true), context = store.mainContext
        let (batter, _) = try fixture(.batter, in: context)
        let (pitcher, _) = try fixture(.pitcher, in: context)
        pitcher.skin = 2; pitcher.jerseyNumber = 28
        try context.save()
        let before = try snapshot(in: context)
        for player in [batter, pitcher] {
            let row = try XCTUnwrap(PlayerEntrySummary.load(in: context).first { $0.id == player.id })
            let detail = try PlayerEntryDetail.load(id: player.id, in: context)
            XCTAssertEqual(detail.id, row.id); XCTAssertEqual(detail.name, player.name)
            XCTAssertEqual(detail.appearance, row.affiliation.appearance)
            XCTAssertEqual(detail.number, player.jerseyNumber); XCTAssertEqual(detail.role, player.role)
            XCTAssertEqual(detail.axes.count, 6); XCTAssertEqual(detail.overall, row.overall)
            XCTAssertEqual(detail.axes.map(\.id), player.role == .batter
                ? ["homeContact", "homePower", "homeDiscipline", "homeSpeed", "homeFieldComposite", "homeMental"]
                : ["homeVelocity", "homeControl", "homeStuff", "homeBreaking", "homeStamina", "homeMental"])
            XCTAssertEqual(detail.year, 2026)
        }
        XCTAssertEqual(try snapshot(in: context), before); XCTAssertFalse(context.hasChanges)
    }

    func testEntryDetailSeasonExcludesPendingAndOtherPlayersAndReadsCompletedLedgerOnce() throws {
        let store = try CareerStore.makeContainer(inMemory: true), context = store.mainContext
        let (batter, _) = try fixture(.batter, in: context)
        let (pitcher, _) = try fixture(.pitcher, in: context)
        let calendar = try XCTUnwrap(context.fetch(FetchDescriptor<CareerCalendarState>()).first { $0.playerID == batter.id })
        try CalendarProgression.rest(player: batter, state: calendar, revision: calendar.revision, in: context)
        let record = try CareerMatchStore.start(player: batter, state: calendar, in: context)
        guard case .recorded(let pending, _) = try PlayerEntryDetail.load(id: batter.id, in: context).season else {
            return XCTFail("진행 중인 경기는 완료 누적에 합산하지 않습니다.")
        }
        XCTAssertEqual(pending.games, 0)
        try CareerMatchStore.advance(player: batter, state: calendar, record: record, revision: record.revision, input: .automatic, in: context)
        XCTAssertTrue(record.completed)
        let saved = record.payload, before = try snapshot(in: context)
        let expected = try CareerSeasonStore.load(player: batter, state: calendar, year: 2026, in: context)
        for _ in 0..<2 {
            let detail = try PlayerEntryDetail.load(id: batter.id, in: context)
            guard case .recorded(let totals, let coverage) = detail.season else { return XCTFail("실제 시즌 원장 조회 실패") }
            XCTAssertEqual(totals, expected.totals); XCTAssertEqual(coverage, expected.coverage)
            XCTAssertEqual(totals.games, 1)
        }
        guard case .recorded(let other, _) = try PlayerEntryDetail.load(id: pitcher.id, in: context).season else {
            return XCTFail("다른 선수의 실제 빈 시즌을 읽어야 합니다.")
        }
        XCTAssertEqual(other.games, 0)
        XCTAssertEqual(record.payload, saved); XCTAssertEqual(try snapshot(in: context), before)
        XCTAssertFalse(context.hasChanges)
        record.payload = Data("corrupt QA match".utf8); try context.save()
        let failed = try PlayerEntryDetail.load(id: batter.id, in: context)
        guard case .unavailable = failed.season else { return XCTFail("손상 기록을 0경기로 숨기면 안 됩니다.") }
        XCTAssertEqual(failed.axes.count, 6)
    }

    func testEntryDetailSeparatesMissingInvalidAndValidZeroWithoutPartialRadar() throws {
        let store = try CareerStore.makeContainer(inMemory: true), context = store.mainContext
        let (player, profile) = try fixture(.batter, in: context)
        player.contact = 0; player.power = 0; player.discipline = 0; player.speed = 0
        player.defense = 0; player.arm = 0; profile.mental = 0
        try context.save()
        let zero = try PlayerEntryDetail.load(id: player.id, in: context)
        XCTAssertEqual(zero.overall, .rated(0)); XCTAssertEqual(zero.axes.map(\.current), Array(repeating: 0, count: 6))
        player.pitches = [CareerPitchMastery(code: "unknown", name: "QA", mastery: 10, order: 0)]
        try context.save()
        let invalid = try PlayerEntryDetail.load(id: player.id, in: context)
        XCTAssertEqual(invalid.overall, .unavailable); XCTAssertTrue(invalid.axes.isEmpty)
        context.delete(profile)
        for calendar in try context.fetch(FetchDescriptor<CareerCalendarState>()) { context.delete(calendar) }
        try context.save()
        let missing = try PlayerEntryDetail.load(id: player.id, in: context)
        XCTAssertEqual(missing.overall, .unrecorded); XCTAssertTrue(missing.axes.isEmpty)
        guard case .unrecorded = missing.season else { return XCTFail("미기록 시즌을 정상 0으로 채우지 않습니다.") }
    }

    private func snapshot(in context: ModelContext) throws -> Data {
        let players = try context.fetch(FetchDescriptor<CareerPlayer>()).sorted { $0.id.uuidString < $1.id.uuidString }
        let calendars = try context.fetch(FetchDescriptor<CareerCalendarState>()).sorted { $0.playerID.uuidString < $1.playerID.uuidString }
        let profiles = try context.fetch(FetchDescriptor<PlayerAbilities>()).sorted { $0.playerID.uuidString < $1.playerID.uuidString }
        let data: [String: Any] = [
            "players": players.map { p in ["id": p.id.uuidString, "role": p.roleRaw, "name": p.name, "date": p.gameDate,
                "fatigue": String(p.fatigue), "raw": [p.contact,p.power,p.discipline,p.speed,p.defense,p.arm].description,
                "lifecycle": p.lifecycleData?.base64EncodedString() ?? "nil",
                "pitches": p.pitches.sorted { $0.order < $1.order }.map { "\($0.code):\($0.mastery):\($0.order)" }.joined(separator: ",")] },
            "calendars": calendars.map { ["id": $0.playerID.uuidString, "origin": $0.originDate, "action": $0.actionDate ?? "nil",
                "revision": String($0.revision), "rules": $0.rulesVersion, "schools": $0.schoolIDs.joined(separator: ",")] },
            "profiles": profiles.map { ["id": $0.playerID.uuidString, "initial": $0.initialValues?.base64EncodedString() ?? "nil",
                "mental": String($0.mental), "pitch": [$0.velocity,$0.control,$0.stuff,$0.stamina].description,
                "preset": $0.productionPresetVersion] }
        ]
        return try JSONSerialization.data(withJSONObject: data, options: [.sortedKeys])
    }
}
