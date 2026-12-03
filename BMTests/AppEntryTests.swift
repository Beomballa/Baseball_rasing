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
