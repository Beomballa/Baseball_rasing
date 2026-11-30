import XCTest
import Darwin
import SwiftData
import SwiftUI
import AVFoundation
@testable import BM

@MainActor final class CareerMatchTests: XCTestCase {
    func testV100HonorSnapshotValidatesAndLegacyJSONStaysUnchanged() throws {
        let field = MatchNPCFielders.make(year: 2026, competition: "highschool", homeID: "a", awayID: "b")
        let attack = MatchNPCAttack.makeComplete(roster: field)
        let analysis = MatchOppositionAnalysis.make(roster: field, isHome: true, attack: attack)
        let id = attack.away.ordered[0].id
        let row = MatchOpponentSeasonPlayer(id: id, battingGames: 5, pitchingGames: 0, earnedRunGames: 0, unscoredPitchingGames: 0,
            batting: MatchBattingCounts(plateAppearances: 20, atBats: 20, singles: 8), pitching: MatchPitchingCounts())
        var snapshot = MatchOpponentSeason(version: 1, year: 2026, competition: "highschool", teamID: "b", through: "2026-04-14", uncollectedGames: 0, players: [row])
        snapshot.honors = [LeagueHonor(playerID: id, teamID: "b", kind: .average, value: 0.4, tied: false, final: false)]
        try snapshot.validate(analysis: analysis, date: GameDate("2026-04-15"))
        let bytes = try JSONEncoder().encode(snapshot)
        XCTAssertEqual(try JSONDecoder().decode(MatchOpponentSeason.self, from: bytes), snapshot)
        var old = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any]); old.removeValue(forKey: "honors")
        let legacy = try JSONDecoder().decode(MatchOpponentSeason.self, from: JSONSerialization.data(withJSONObject: old))
        XCTAssertNil(legacy.honors); try legacy.validate(analysis: analysis, date: GameDate("2026-04-15"))
        snapshot.honors = [LeagueHonor(playerID: id, teamID: "b", kind: .average, value: 0.9, tied: false, final: false)]
        XCTAssertThrowsError(try snapshot.validate(analysis: analysis, date: GameDate("2026-04-15")))
    }
    func testV100NamesAreStableUniqueAndLegacyProfilesKeepRatings() throws {
        for level in ["highschool", "npb-first-team", "mlb-first-team"] {
            for index in 1...50 {
                let team = "school-\(index)"
                let a = MatchNPCAttack.makeComplete(roster: MatchNPCFielders.make(year: 2026, competition: level, homeID: team, awayID: "other")).home
                let b = MatchNPCAttack.makeComplete(roster: MatchNPCFielders.make(year: 2027, competition: level, homeID: team, awayID: "other")).home
                XCTAssertEqual(a.batters.map(\.displayName), b.batters.map(\.displayName))
                XCTAssertEqual(Set(a.batters.map(\.displayName) + [a.relief.displayName]).count, 10)
                XCTAssertEqual(a.batters[0].displayName, a.starter.displayName)
                var legacy = a; legacy.batters = a.batters.map { var b = $0; b.name = nil; return b }
                legacy.starter.name = nil; legacy.relief.name = nil
                let decoded = try JSONDecoder().decode(MatchNPCAttackTeam.self, from: JSONEncoder().encode(legacy))
                try decoded.validate(complete: true)
                XCTAssertNil(decoded.starter.name); XCTAssertEqual(decoded.starter.displayName, a.starter.displayName)
                XCTAssertEqual(decoded.starter.velocity, a.starter.velocity)
            }
        }
    }
    func testV100HonorsUseQualifiedRecordsTiesCoverageAndSeasonCompletion() {
        var a = SeasonPlayerRecord(teamID: "a", id: "a1")
        a.batting = MatchBattingCounts(plateAppearances: 20, atBats: 20, singles: 6, homeRuns: 2)
        a.pitching = MatchPitchingCounts(pitches: 80, battersFaced: 20, outs: 15, strikeouts: 8, runsAllowed: 1, earnedRuns: 1)
        var b = a; b = SeasonPlayerRecord(teamID: "b", id: "b1", batting: a.batting, pitching: a.pitching)
        var low = SeasonPlayerRecord(teamID: "c", id: "tiny")
        low.batting = MatchBattingCounts(plateAppearances: 1, atBats: 1, singles: 1)
        low.pitching = MatchPitchingCounts(outs: 1, earnedRuns: 0)
        var ledger = SeasonPlayerLedger(careerID: UUID(), year: 2026, competition: "highschool", fixtureIDs: [], uncollectedGames: 0, players: [a,b,low], teamGames: Dictionary(uniqueKeysWithValues: ["a","b","c","d","e","f"].map { ($0, 5) }))
        let leaders = LeagueHonorRules.leaders(ledger)
        XCTAssertNil(LeagueHonorRules.pendingReason(ledger, requiredFixtureIDs: []))
        XCTAssertTrue(LeagueHonorRules.pendingReason(ledger, requiredFixtureIDs: ["missing"])?.contains("1경기") == true)
        XCTAssertEqual(leaders.count, 8); XCTAssertTrue(leaders.allSatisfy(\.tied)); XCTAssertFalse(leaders.contains { $0.playerID == "tiny" })
        XCTAssertTrue(LeagueHonorRules.leaders(ledger, requiredFixtureIDs: ["legacy-score-only-fixture"]).isEmpty)
        XCTAssertEqual(LeagueHonorRules.leaders(ledger, requiredFixtureIDs: []), leaders)
        XCTAssertFalse(leaders.contains( where: \.final))
        var legacy = ledger; legacy = SeasonPlayerLedger(careerID: ledger.careerID, year: 2026, competition: ledger.competition, fixtureIDs: [], uncollectedGames: 1, players: ledger.players, teamGames: ledger.teamGames)
        XCTAssertTrue(LeagueHonorRules.leaders(legacy).isEmpty)
        XCTAssertTrue(LeagueHonorRules.pendingReason(legacy, requiredFixtureIDs: [])?.contains("미수집 1경기") == true)
        ledger.teamGames["f"] = nil; XCTAssertTrue(LeagueHonorRules.leaders(ledger).isEmpty)
        XCTAssertTrue(LeagueHonorRules.pendingReason(ledger, requiredFixtureIDs: [])?.contains("5/6팀") == true)
        ledger.teamGames = Dictionary(uniqueKeysWithValues: ["a","b","c","d","e","f"].map { ($0, 30) })
        let final = LeagueHonorRules.leaders(ledger)
        XCTAssertTrue(final.allSatisfy(\.final)); XCTAssertFalse(final.contains { $0.kind == .average || $0.kind == .era })
        var unknown = a; unknown.pitching.earnedRuns = nil; unknown.unscoredPitchingGames = 1
        let noERA = SeasonPlayerLedger(careerID: ledger.careerID, year: 2026, competition: ledger.competition, fixtureIDs: [], uncollectedGames: 0, players: [unknown], teamGames: Dictionary(uniqueKeysWithValues: ["a","b","c","d","e","f"].map { ($0, 5) }))
        XCTAssertFalse(LeagueHonorRules.leaders(noERA).contains { $0.kind == .era })
    }
    func testSeasonAwardTitlesUseExactFourLeagueSchedulesAndQualification() throws {
        let year = 2026
        let closing = try GameDate("2026-09-23")
        for (level, gameCount) in [("highschool", 90), ("domestic-first-team", 150),
                                   ("npb-first-team", 225), ("mlb-first-team", 225)] {
            let teams = level == "highschool"
                ? Array(try SchoolCatalog.load().prefix(6)).map(\.id)
                : CareerTeamDirectory.teams(level: level, expanded: true)
            let fixtures = try level == "highschool" ? SeasonSchedule.fixtures(year: year, schoolIDs: teams)
                : CareerTeamDirectory.fixtures(level: level, year: year, expanded: true)
            XCTAssertEqual(fixtures.count, gameCount, level)
            let career = UUID(), first = teams[0], second = teams[1]
            var leader = SeasonPlayerRecord(teamID: first, id: career.uuidString, wins: 12)
            leader.batting = MatchBattingCounts(plateAppearances: 93, atBats: 93, singles: 22, homeRuns: 9)
            leader.pitching = MatchPitchingCounts(outs: 90, strikeouts: 40, earnedRuns: 10)
            var rival = SeasonPlayerRecord(teamID: second, id: "rival", wins: 11)
            rival.batting = MatchBattingCounts(plateAppearances: 93, atBats: 93, singles: 18, homeRuns: 9)
            rival.pitching = MatchPitchingCounts(outs: 90, strikeouts: 38, earnedRuns: 15)
            var short = SeasonPlayerRecord(teamID: second, id: "short")
            short.batting = MatchBattingCounts(plateAppearances: 92, atBats: 92, singles: 92)
            short.pitching = MatchPitchingCounts(outs: 89, earnedRuns: 0)
            let shortSeasonGames = Dictionary(uniqueKeysWithValues: teams.map { ($0, 30) })
            let fixtureIDs = fixtures.map(\.id)
            func ledger(ids: [String] = fixtureIDs, players: [SeasonPlayerRecord]? = nil) -> SeasonPlayerLedger {
                SeasonPlayerLedger(careerID: career, year: year, competition: level, fixtureIDs: ids,
                                   uncollectedGames: 0, players: players ?? [leader, rival, short], teamGames: shortSeasonGames)
            }
            let award = try XCTUnwrap(CareerSeasonAwardRecord.make(ledger: ledger(), teamID: first, teamIDs: teams, fixtures: fixtures))
            XCTAssertEqual(award.date, closing.description, level)
            XCTAssertEqual(Set(award.honors.map(\.kind)), Set(LeagueHonor.Kind.allCases), level)
            XCTAssertEqual(award.honors.filter { $0.kind == .homeRuns }.count, 2, level)
            XCTAssertTrue(award.honors.filter { $0.kind == .homeRuns }.allSatisfy(\.tied), level)
            XCTAssertTrue(award.honors.filter { $0.kind != .homeRuns }.allSatisfy { !$0.tied && $0.playerID == career.uuidString }, level)
            XCTAssertEqual(award.personalHonors.count, 5, level)
            XCTAssertTrue(award.unresolvedKinds.isEmpty, level)
            XCTAssertTrue(award.honors.allSatisfy(\.final), level)
            XCTAssertEqual(try JSONDecoder().decode(CareerSeasonAwardRecord.self, from: JSONEncoder().encode(award)), award)
            XCTAssertNil(try CareerSeasonAwardRecord.make(ledger: ledger(ids: Array(fixtureIDs.dropLast())),
                                                          teamID: first, teamIDs: teams, fixtures: fixtures), level)
            XCTAssertNil(try CareerSeasonAwardRecord.make(ledger: ledger(ids: Array(fixtureIDs.dropLast()) + fixtureIDs.prefix(1)),
                                                          teamID: first, teamIDs: teams, fixtures: fixtures), level)

            var unscoredERA = rival
            unscoredERA.pitching.earnedRuns = nil
            unscoredERA.unscoredPitchingGames = 1
            var partialLedger = ledger(players: [leader, unscoredERA, short])
            partialLedger.unscoredDecisionGames = 1
            let partial = try XCTUnwrap(CareerSeasonAwardRecord.make(ledger: partialLedger, teamID: first, teamIDs: teams, fixtures: fixtures))
            XCTAssertEqual(Set(partial.unresolvedKinds), [.era, .wins], level)
            XCTAssertEqual(partial.fixtureIDs, award.fixtureIDs, level)

            var zero = leader
            zero.batting = MatchBattingCounts(plateAppearances: 93, atBats: 93)
            XCTAssertFalse(LeagueHonorRules.leaders(ledger(players: [zero]), teamCount: teams.count).contains { $0.kind == .average }, level)
            let zeroAverage = CareerSeasonAwardRecord(playerID: career, year: year, competition: level, date: award.date,
                teamID: first, teamIDs: award.teamIDs, fixtureIDs: award.fixtureIDs,
                honors: [LeagueHonor(playerID: career.uuidString, teamID: first, kind: .average, value: 0, tied: false, final: true)])
            let persisted = try JSONDecoder().decode(CareerSeasonAwardRecord.self, from: JSONEncoder().encode(zeroAverage))
            XCTAssertNoThrow(try persisted.validate(playerID: career, today: closing), level)
        }
    }

    func testBestNineReadsActualSavedPositionsAndDefensiveOutsWithoutRewritingGames() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("positions.store")
        let before = try autoreleasepool {
            let container = try CareerStore.makeContainer(url: url), context = container.mainContext
            let (player, state) = try growthSetup(in: context)
            let schedule = try state.competition(for: player, year: 2026)
            let fixtures = try state.fixtures(for: player, year: 2026)
            let positions: [FieldPosition] = [.center, .shortstop]
            var expected = [String: SeasonFieldingSample]()
            var rows = [CareerMatchRecord]()
            for (fixture, position) in zip(fixtures, positions) {
                player.gameDate = fixture.date.description
                player.positionRaw = position.rawValue
                state.actionDate = nil
                try context.save()
                let record = try ready(player, state, in: context)
                XCTAssertFalse(record.completed)
                XCTAssertEqual(try record.snapshot().fieldStats?.position, position.rawValue)
                XCTAssertEqual(try CareerMatchStore.seasonPlayerRecords(playerID: player.id, year: 2026,
                    competition: "highschool", verifiedAgainst: schedule, in: context).fixtureIDs.count, rows.count)
                try CareerMatchStore.advance(player: player, state: state, record: record, revision: record.revision,
                                             input: .automatic, in: context)
                let match = try record.snapshot()
                let ledger = try XCTUnwrap(match.playerRecords)
                let own = match.isHome ? ledger.home : ledger.away
                XCTAssertGreaterThan(own.pitchingTotal.outs, 0)
                let defense = try XCTUnwrap(own.fielding)
                let fielding = try XCTUnwrap(defense.first { $0.id == player.id.uuidString })
                XCTAssertEqual(fielding.position, position.rawValue)
                XCTAssertEqual(defense.reduce(0) { $0 + $1.putouts }, own.pitchingTotal.outs)
                expected[position.rawValue] = SeasonFieldingSample(outs: own.pitchingTotal.outs, games: 1,
                    putouts: fielding.putouts, assists: fielding.assists, errors: fielding.errors, scoredGames: 1)
                rows.append(record)
            }

            let rival = try XCTUnwrap(schedule.fixtures.first { !$0.includes(player.schoolID) })
            let simulated = try AutomaticLeagueStore.simulate(playerID: player.id, fixture: rival, competition: "highschool")
            let rivalRow = try CareerLeagueGameRecord(playerID: player.id, fixture: rival, competition: "highschool", match: simulated)
            context.insert(rivalRow)
            player.positionRaw = FieldPosition.right.rawValue
            try context.save()
            let season = try CareerMatchStore.seasonPlayerRecords(playerID: player.id, year: 2026, competition: "highschool",
                                                                  verifiedAgainst: schedule, in: context)
            let own = try XCTUnwrap(season.players.first { $0.id == player.id.uuidString })
            XCTAssertEqual(own.fielding, expected)
            XCTAssertEqual(season.unverifiedFieldingGames, 0)
            XCTAssertEqual(season.unscoredDefensiveGames, 0)
            XCTAssertEqual(season.fixtureIDs.count, 3)
            let npcLedger = try XCTUnwrap(simulated.playerRecords)
            for team in [npcLedger.home, npcLedger.away] {
                let fielding = try XCTUnwrap(team.fielding)
                XCTAssertEqual(fielding.reduce(0) { $0 + $1.putouts }, team.pitchingTotal.outs)
                for line in team.batting where line.position != "P" {
                    let tracked = try XCTUnwrap(season.players.first { $0.id == line.id }?.fielding[line.position])
                    XCTAssertGreaterThanOrEqual(tracked.outs, team.pitchingTotal.outs)
                }
                for line in team.pitching where line.counts.outs > 0 {
                    let tracked = try XCTUnwrap(season.players.first { $0.id == line.id }?.fielding["P"])
                    XCTAssertGreaterThanOrEqual(tracked.outs, line.counts.outs)
                }
            }
            XCTAssertEqual(try CareerMatchStore.seasonPlayerRecords(playerID: player.id, year: 2026,
                competition: "highschool", records: rows + rows, automatic: [rivalRow], verifiedAgainst: schedule), season)
            return (playerID: player.id, season: season, payloads: Dictionary(uniqueKeysWithValues: rows.map { ($0.key, $0.payload) }))
        }
        try autoreleasepool {
            let container = try CareerStore.makeContainer(url: url), context = container.mainContext
            let player = try XCTUnwrap(context.fetch(FetchDescriptor<CareerPlayer>()).first)
            let state = try XCTUnwrap(context.fetch(FetchDescriptor<CareerCalendarState>()).first)
            let schedule = try state.competition(for: player, year: 2026)
            XCTAssertEqual(player.id, before.playerID)
            XCTAssertEqual(player.positionRaw, FieldPosition.right.rawValue)
            XCTAssertEqual(try CareerMatchStore.seasonPlayerRecords(playerID: player.id, year: 2026,
                competition: "highschool", verifiedAgainst: schedule, in: context), before.season)
            let rows = try context.fetch(FetchDescriptor<CareerMatchRecord>())
            XCTAssertEqual(Dictionary(uniqueKeysWithValues: rows.map { ($0.key, $0.payload) }), before.payloads)
            XCTAssertFalse(context.hasChanges)
        }
    }

    func testBestNineLegacyMatchWithNoKnownOwnPositionKeepsBattingButHoldsDefense() throws {
        let container = try CareerStore.makeContainer(inMemory: true), context = container.mainContext
        let (player, state) = try growthSetup(in: context)
        let schedule = try state.competition(for: player, year: 2026)
        let fixtures = try state.fixtures(for: player, year: 2026)
        let fixture = try XCTUnwrap(fixtures.first)
        var legacy = CareerMatch(random: 3, isHome: fixture.homeID == player.schoolID,
            role: player.roleRaw, appearance: true, contact: player.contact, power: player.power, discipline: player.discipline, mastery: [:])
        legacy.controlVersion = 2
        legacy.detailedFieldVersion = 5
        legacy.battedBallVersion = 1
        legacy.fieldPlays = []
        legacy.runnerProfiles = [nil, nil, nil]
        legacy.pitching = MatchPitching(startingFatigue: player.fatigue)
        let roster = MatchNPCFielders.make(year: 2026, competition: "highschool", homeID: fixture.homeID, awayID: fixture.awayID)
        legacy.npcFielders = roster
        legacy.npcAttack = MatchNPCAttack.makeComplete(roster: roster)
        legacy.playerRecords = MatchPlayerRecords.make(match: legacy, careerID: player.id, fixtureID: fixture.id,
                                                      trackEarnedRuns: true, trackDecisions: true)
        legacy.settle()
        try legacy.advance(.automatic)
        let careerMatch = try CareerMatchRecord(verificationPlayerID: player.id, teamID: player.schoolID,
                                                fixture: fixture, match: legacy, fatigue: player.fatigue)
        let bytes = careerMatch.payload
        let validated = try careerMatch.snapshot()
        XCTAssertNil(validated.fieldStats)
        let season = try CareerMatchStore.seasonPlayerRecords(playerID: player.id, year: 2026,
            competition: "highschool", records: [careerMatch], verifiedAgainst: schedule)
        let own = try XCTUnwrap(season.players.first { $0.id == player.id.uuidString })
        XCTAssertEqual(season.uncollectedGames, 0)
        XCTAssertEqual(season.unverifiedFieldingGames, 1)
        XCTAssertEqual(season.unscoredDefensiveGames, 1)
        XCTAssertGreaterThan(own.batting.plateAppearances, 0)
        XCTAssertEqual(own.batting.plateAppearances, legacy.line.plateAppearances)
        XCTAssertTrue(own.fielding.isEmpty)
        XCTAssertEqual(careerMatch.payload, bytes)
    }

    func testBestNinePrimaryPositionQualificationAndTieAreIndependentOfLedgerOrder() throws {
        let teams = Array(try SchoolCatalog.load().prefix(6)).map(\.id).sorted()
        let fixtures = try SeasonSchedule.fixtures(year: 2026, schoolIDs: teams)
        let career = UUID()
        func fielder(_ id: String, team: String, outs: Int = 450, appearances: Int = 60,
                     position: FieldPosition, singles: Int = 20) -> SeasonPlayerRecord {
            var row = SeasonPlayerRecord(teamID: team, id: id)
            row.batting = MatchBattingCounts(plateAppearances: appearances, atBats: appearances, singles: singles, homeRuns: 5)
            row.fielding[position.rawValue] = SeasonFieldingSample(outs: outs, games: 20)
            return row
        }
        func pitcher(_ id: String, team: String, outs: Int = 90, earned: Int? = 10) -> SeasonPlayerRecord {
            var row = SeasonPlayerRecord(teamID: team, id: id, pitchingGames: 5)
            row.pitching = MatchPitchingCounts(outs: outs, strikeouts: 40, earnedRuns: earned)
            return row
        }

        let leftTie = fielder("best-catcher", team: teams[0], position: .catcher)
        let rightTie = fielder("aaa", team: teams[1], position: .catcher)
        var first = fielder(career.uuidString, team: teams[0], outs: 465, position: .catcher, singles: 30)
        first.fielding[FieldPosition.first.rawValue] = SeasonFieldingSample(outs: 465, games: 21)
        var short = fielder("short", team: teams[0], position: .shortstop)
        short.fielding[FieldPosition.center.rawValue] = SeasonFieldingSample(outs: 450, games: 20)
        let shortOfOuts = fielder("short-outs", team: teams[2], outs: 449, position: .right, singles: 40)
        let shortOfPlateAppearances = fielder("short-pa", team: teams[3], appearances: 59, position: .right, singles: 40)
        let topPitch = pitcher("pitch-a", team: teams[0])
        let tiedPitch = pitcher("pitch-b", team: teams[1])
        let shortOfPitchingOuts = pitcher("short-pitch", team: teams[2], outs: 89, earned: nil)
        let players = [leftTie, rightTie, first, short, shortOfOuts, shortOfPlateAppearances, topPitch, tiedPitch, shortOfPitchingOuts]
        let games = Dictionary(uniqueKeysWithValues: teams.map { ($0, 30) })
        func ledger(_ rows: [SeasonPlayerRecord], unverified: Int = 0) -> SeasonPlayerLedger {
            SeasonPlayerLedger(careerID: career, year: 2026, competition: "highschool", fixtureIDs: fixtures.map(\.id),
                               uncollectedGames: 0, players: rows, teamGames: games, unverifiedFieldingGames: unverified)
        }
        let best = LeagueBestNine.make(ledger(players))
        XCTAssertEqual(best, LeagueBestNine.make(ledger(Array(players.reversed()))))
        XCTAssertEqual(best.slots.map(\.position), LeagueBestNine.Position.allCases)
        func slot(_ position: LeagueBestNine.Position, from result: LeagueBestNine = best) throws -> LeagueBestNine.Slot {
            try XCTUnwrap(result.slots.first { $0.position == position })
        }
        XCTAssertEqual(try slot(.catcher).winner?.playerID, leftTie.id)
        XCTAssertEqual(try slot(.first).winner?.playerID, career.uuidString)
        XCTAssertEqual(try slot(.shortstop).winner?.playerID, short.id)
        XCTAssertEqual(try slot(.center).reason, .noEligiblePlayer)
        XCTAssertEqual(try slot(.right).reason, .noEligiblePlayer)
        XCTAssertEqual(try slot(.pitcher).winner?.playerID, topPitch.id)
        XCTAssertEqual(try slot(.first).winner?.evidence,
            .fielder(.init(games: 21, outs: 465, plateAppearances: 60, ops: try XCTUnwrap(first.batting.ops), homeRuns: 5)))

        var moreHomeRuns = leftTie
        moreHomeRuns.batting = MatchBattingCounts(plateAppearances: 60, atBats: 60, singles: 2, homeRuns: 10)
        var fewerHomeRuns = rightTie
        fewerHomeRuns.batting = MatchBattingCounts(plateAppearances: 60, atBats: 60, singles: 7, homeRuns: 8)
        let sameOPS = LeagueBestNine.make(ledger([fewerHomeRuns, moreHomeRuns]))
        XCTAssertEqual(try slot(.catcher, from: sameOPS).winner?.playerID, moreHomeRuns.id)
        XCTAssertEqual(try slot(.catcher, from: sameOPS).winner?.evidence.rankingSummary, "OPS 0.900 · 홈런 10개")

        let missingFielding = LeagueBestNine.make(ledger(players, unverified: 1))
        XCTAssertEqual(try slot(.pitcher, from: missingFielding).winner?.playerID, topPitch.id)
        XCTAssertTrue(missingFielding.slots.dropFirst().allSatisfy { $0.reason == .missingDefensiveCoverage && $0.winner == nil })
        var missingEarnedRuns = tiedPitch
        missingEarnedRuns.pitching.earnedRuns = nil
        missingEarnedRuns.unscoredPitchingGames = 1
        let missingPitch = LeagueBestNine.make(ledger(players.filter { $0.id != tiedPitch.id } + [missingEarnedRuns]))
        XCTAssertEqual(try slot(.pitcher, from: missingPitch).reason, .missingEarnedRunCoverage)
        XCTAssertEqual(try slot(.first, from: missingPitch).winner?.playerID, career.uuidString)

        let archived = try XCTUnwrap(CareerSeasonAwardRecord.make(ledger: ledger(players), teamID: teams[0], teamIDs: teams, fixtures: fixtures))
        XCTAssertEqual(archived.bestNine, best)
        let reopened = try JSONDecoder().decode(CareerSeasonAwardRecord.self, from: JSONEncoder().encode(archived))
        try reopened.validate(playerID: career, today: GameDate("2026-09-23"))
        XCTAssertEqual(reopened.bestNine, best)
        var legacyArchive = archived
        legacyArchive.bestNine = nil
        let legacy = try JSONDecoder().decode(CareerSeasonAwardRecord.self, from: JSONEncoder().encode(legacyArchive))
        XCTAssertNil(legacy.bestNine)
        XCTAssertEqual(legacy.honors, reopened.honors)
        try legacy.validate(playerID: career, today: GameDate("2026-09-23"))

        var malformed = best.slots
        let selectedFirst = try slot(.first)
        let catcherIndex = try XCTUnwrap(malformed.firstIndex { $0.position == .catcher })
        malformed[catcherIndex] = LeagueBestNine.Slot(position: .catcher, winner: selectedFirst.winner, reason: nil)
        XCTAssertThrowsError(try LeagueBestNine(slots: malformed).validate(teamIDs: teams))
    }

    func testGoldGloveQualifiesFourLeaguesAndPreservesSeasonSnapshot() throws {
        let year = 2026
        let closing = try GameDate("2026-09-23")
        let policies = [
            ("highschool", 10, 120, 135),
            ("domestic-first-team", 10, 135, 150),
            ("npb-first-team", 30, 135, 135),
            ("mlb-first-team", 30, 135, 165)
        ]
        for (level, pitcherInnings, catcherInnings, fielderInnings) in policies {
            let teams = level == "highschool"
                ? Array(try SchoolCatalog.load().prefix(6)).map(\.id)
                : CareerTeamDirectory.teams(level: level, expanded: true)
            let fixtures = try level == "highschool" ? SeasonSchedule.fixtures(year: year, schoolIDs: teams)
                : CareerTeamDirectory.fixtures(level: level, year: year, expanded: true)
            let playerID = UUID()
            func row(_ id: String, _ position: String, team: String? = nil,
                     outs: Int, chances: Int, errors: Int = 0, assists: Int = 0) -> SeasonPlayerRecord {
                var record = SeasonPlayerRecord(teamID: team ?? teams[0], id: id)
                record.fielding[position] = SeasonFieldingSample(outs: outs, games: 25,
                    putouts: chances - errors - assists, assists: assists, errors: errors, scoredGames: 25)
                return record
            }
            let leagueGames = Dictionary(uniqueKeysWithValues: teams.map { ($0, 30) })
            let pitch = row("pitching", "P", outs: pitcherInnings * 3, chances: 5)
            let catcher = row("catcher", "C", outs: catcherInnings * 3, chances: 20)
            let highRate = row("high-rate", "1B", team: teams[1],
                               outs: fielderInnings * 3, chances: 80, errors: 2, assists: 3)
            let sameRate = row("same-rate", "1B", outs: fielderInnings * 3, chances: 40, errors: 1)
            var slugger = row(playerID.uuidString, "1B", outs: max(450, fielderInnings * 3 + 3), chances: 30, errors: 1)
            slugger.batting = MatchBattingCounts(plateAppearances: 60, atBats: 60, singles: 20, homeRuns: 5)
            let underInnings = row("one-out-short", "SS", outs: fielderInnings * 3 - 1, chances: 40)
            let underChances = row("one-chance-short", "CF", outs: fielderInnings * 3, chances: 11)
            let rows = [pitch, catcher, highRate, sameRate, slugger, underInnings, underChances]
            func ledger(_ players: [SeasonPlayerRecord], unscored: Int = 0) -> SeasonPlayerLedger {
                SeasonPlayerLedger(careerID: playerID, year: year, competition: level, fixtureIDs: fixtures.map(\.id),
                    uncollectedGames: 0, players: players, teamGames: leagueGames, unscoredDefensiveGames: unscored)
            }
            let scored = LeagueGoldGlove.make(ledger(rows))
            let slots = Dictionary(uniqueKeysWithValues: scored.slots.map { ($0.position, $0) })
            XCTAssertEqual(scored, LeagueGoldGlove.make(ledger(Array(rows.reversed()))), level)
            XCTAssertEqual(scored.slots.map(\.position), LeagueBestNine.Position.allCases, level)
            XCTAssertEqual(slots[.pitcher]?.minimumInnings, pitcherInnings, level)
            XCTAssertEqual(slots[.catcher]?.minimumInnings, catcherInnings, level)
            XCTAssertEqual(slots[.first]?.minimumInnings, fielderInnings, level)
            XCTAssertEqual(slots[.pitcher]?.winner?.playerID, pitch.id, level)
            XCTAssertEqual(slots[.catcher]?.winner?.playerID, catcher.id, level)
            XCTAssertEqual(slots[.first]?.winner?.playerID, highRate.id, level)
            let evidence = try XCTUnwrap(slots[.first]?.winner?.evidence)
            XCTAssertEqual(evidence.putouts, 75, level)
            XCTAssertEqual(evidence.assists, 3, level)
            XCTAssertEqual(evidence.errors, 2, level)
            XCTAssertEqual(evidence.chances, 80, level)
            XCTAssertEqual(evidence.fieldingPercentage, 0.975, accuracy: 0.00001, level)
            XCTAssertEqual(slots[.shortstop]?.reason, .belowMinimumInnings, level)
            XCTAssertEqual(slots[.center]?.reason, .belowMinimumChances, level)
            let held = LeagueGoldGlove.make(ledger(rows, unscored: 1))
            XCTAssertTrue(held.slots.allSatisfy { $0.reason == .missingFieldingRecords && $0.winner == nil }, level)

            let record = try XCTUnwrap(CareerSeasonAwardRecord.make(ledger: ledger(rows), teamID: teams[0],
                                                                    teamIDs: teams, fixtures: fixtures))
            XCTAssertEqual(record.goldGlove, scored, level)
            XCTAssertEqual(record.bestNine?.slots.first { $0.position == .first }?.winner?.playerID, slugger.id, level)
            let reopened = try JSONDecoder().decode(CareerSeasonAwardRecord.self, from: JSONEncoder().encode(record))
            try reopened.validate(playerID: playerID, today: closing)
            XCTAssertEqual(reopened, record, level)

            var legacyRecord = record
            legacyRecord.goldGlove = nil
            let reopenedLegacy = try JSONDecoder().decode(CareerSeasonAwardRecord.self, from: JSONEncoder().encode(legacyRecord))
            XCTAssertNil(reopenedLegacy.goldGlove, level)
            XCTAssertEqual(reopenedLegacy.bestNine, reopened.bestNine, level)
            try reopenedLegacy.validate(playerID: playerID, today: closing)
        }
    }

    func testGoldGloveAutomaticSeasonUsesCompleteScoredDefenseInFourLeagues() throws {
        let year = 2026
        let careerID = try XCTUnwrap(UUID(uuidString: "D8D6CB58-95FD-457B-B48F-18A885932709"))
        for (competition, expectedGames) in [("highschool", 90), ("domestic-first-team", 150),
                                             ("npb-first-team", 225), ("mlb-first-team", 225)] {
            let teams = competition == "highschool"
                ? Array(try SchoolCatalog.load().prefix(6)).map(\.id)
                : CareerTeamDirectory.teams(level: competition, expanded: true)
            let fixtures = try competition == "highschool" ? SeasonSchedule.fixtures(year: year, schoolIDs: teams)
                : CareerTeamDirectory.fixtures(level: competition, year: year, expanded: true)
            var missing = [String]()
            var track = MatchFieldingRecord(id: "league-total", position: "")
            let records = try fixtures.map { fixture in
                let game = try AutomaticLeagueStore.simulate(playerID: careerID, fixture: fixture, competition: competition)
                let ledger = try XCTUnwrap(game.playerRecords, fixture.id)
                for team in [ledger.home, ledger.away] {
                    guard let fielding = team.fielding else {
                        missing.append("\(fixture.id):\(team.teamID)")
                        continue
                    }
                    XCTAssertEqual(fielding.reduce(0) { $0 + $1.putouts }, team.pitchingTotal.outs, fixture.id)
                    for entry in fielding {
                        track.putouts += entry.putouts
                        track.assists += entry.assists
                        track.errors += entry.errors
                    }
                }
                return try CareerLeagueGameRecord(playerID: careerID, fixture: fixture, competition: competition, match: game)
            }
            XCTAssertTrue(missing.isEmpty, "\(competition): \(missing.count) missing team records: \(missing.prefix(5))")
            XCTAssertGreaterThan(track.errors, 0, competition)
            XCTAssertGreaterThan(track.assists, 0, competition)
            let season = try CareerMatchStore.seasonPlayerRecords(playerID: careerID, year: year, competition: competition,
                                                                  records: [], automatic: records)
            XCTAssertEqual(season.fixtureIDs.count, expectedGames, competition)
            XCTAssertEqual(season.unscoredDefensiveGames, 0, competition)
            let samples = season.players.flatMap { $0.fielding.values }
            XCTAssertEqual(samples.reduce(0) { $0 + $1.putouts }, track.putouts, competition)
            XCTAssertEqual(samples.reduce(0) { $0 + $1.assists }, track.assists, competition)
            XCTAssertEqual(samples.reduce(0) { $0 + $1.errors }, track.errors, competition)
            XCTAssertTrue(samples.allSatisfy { $0.scoredGames == $0.games }, competition)
            let glove = LeagueGoldGlove.make(season)
            XCTAssertNotNil(glove.slots.first { $0.position == .first }?.winner, competition)
            XCTAssertNotNil(glove.slots.first { $0.position == .catcher }?.winner, competition)
        }
    }

    func testV27InningScoresDiskResumeRollbackAndCompletedResultApplyOnce() throws {
        enum Failure: Error { case injected }
        for role in PlayerRole.allCases {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: directory) }
            let url = directory.appendingPathComponent("innings.store")
            let pending: Data = try autoreleasepool {
                let container = try CareerStore.makeContainer(url: url), context = container.mainContext
                let (player, state) = try setup(role: role, in: context)
                let record = try ready(player, state, in: context)
                XCTAssertNotNil(try record.snapshot().inningScores)
                try CareerMatchStore.advance(player: player, state: state, record: record, revision: record.revision,
                    input: role == .batter ? .watch : .pitch, pitchCode: role == .pitcher ? "four-seam" : nil,
                    control: role == .pitcher ? ManualMatchInput(release: 0.68) : nil, in: context)
                let match = try record.snapshot()
                try XCTUnwrap(match.inningScores).validate(match: match)
                XCTAssertFalse(record.completed)
                return record.payload
            }
            try autoreleasepool {
                let container = try CareerStore.makeContainer(url: url), context = container.mainContext
                let player = try XCTUnwrap(context.fetch(FetchDescriptor<CareerPlayer>()).first)
                let state = try XCTUnwrap(context.fetch(FetchDescriptor<CareerCalendarState>()).first)
                let record = try XCTUnwrap(context.fetch(FetchDescriptor<CareerMatchRecord>()).first)
                XCTAssertEqual(record.payload, pending)
                let before = (record.payload, record.revision, state.revision, player.fatigue)
                XCTAssertThrowsError(try CareerMatchStore.advance(player: player, state: state, record: record, revision: record.revision,
                    input: .automatic, in: context, save: { _ in throw Failure.injected }))
                XCTAssertEqual(record.payload, before.0); XCTAssertEqual(record.revision, before.1)
                XCTAssertEqual(state.revision, before.2); XCTAssertEqual(player.fatigue, before.3)
                try CareerMatchStore.advance(player: player, state: state, record: record, revision: record.revision, input: .automatic, in: context)
                let completed = try record.snapshot(), final = record.payload, fatigue = player.fatigue
                try XCTUnwrap(completed.inningScores).validate(match: completed)
                XCTAssertTrue(record.completed)
                XCTAssertEqual(try CareerMatchStore.start(player: player, state: state, in: context).payload, final)
                XCTAssertThrowsError(try CareerMatchStore.advance(player: player, state: state, record: record, revision: record.revision, input: .automatic, in: context))
                XCTAssertEqual(record.payload, final); XCTAssertEqual(player.fatigue, fatigue)
                XCTAssertEqual(try context.fetchCount(FetchDescriptor<CareerMatchRecord>()), 1)
            }
        }
    }

    func testV27LegacyNilInningsRemainMissingAndCorruptionDoesNotRepairPayload() throws {
        let container = try CareerStore.makeContainer(inMemory: true), context = container.mainContext
        let (player, state) = try setup(in: context), record = try ready(player, state, in: context)
        var legacy = try record.snapshot(); legacy.inningScores = nil
        record.payload = try JSONEncoder().encode(legacy); try context.save()
        let original = record.payload
        XCTAssertEqual(try CareerMatchStore.start(player: player, state: state, in: context).payload, original)
        XCTAssertNil(try record.snapshot().inningScores)
        try CareerMatchStore.advance(player: player, state: state, record: record, revision: record.revision, input: .automatic, in: context)
        let completed = try record.snapshot()
        XCTAssertNil(completed.inningScores)
        var corrupt = completed; corrupt.inningScores = MatchInningScores()
        record.payload = try JSONEncoder().encode(corrupt); try context.save()
        let damaged = record.payload
        XCTAssertThrowsError(try record.snapshot())
        XCTAssertThrowsError(try CareerMatchStore.start(player: player, state: state, in: context))
        XCTAssertEqual(record.payload, damaged)
    }

    private func setup(role: PlayerRole = .batter, date: String = "2026-04-01", in context: ModelContext) throws -> (CareerPlayer, CareerCalendarState) {
        var draft = PlayerDraft(); draft.name = role == .batter ? "경기타자" : "경기투수"
        draft.schoolID = "hs-ref-001"; draft.role = role; draft.throwingHand = .left
        let player = try LegacyPlayerFixture.create(draft, schools: SchoolCatalog.load(), in: context)
        player.gameDate = date
        try context.save()
        let state = try XCTUnwrap(context.fetch(FetchDescriptor<CareerCalendarState>()).first { $0.playerID == player.id })
        return (player, state)
    }
    private func ready(_ player: CareerPlayer, _ state: CareerCalendarState, in context: ModelContext) throws -> CareerMatchRecord {
        try CalendarProgression.rest(player: player, state: state, revision: state.revision, in: context)
        return try CareerMatchStore.start(player: player, state: state, in: context)
    }

    func testDisplaySnapshotDecodesOnceAcrossRepeatedFramesAndRevalidatesAfterSave() throws {
        for role in PlayerRole.allCases {
            let container=try CareerStore.makeContainer(inMemory:true),context=container.mainContext
            let (player,state)=try setup(role:role,in:context),record=try ready(player,state,in:context)
            var cache=MatchDisplaySnapshot()
            let original=record.payload,revision=record.revision,fatigue=player.fatigue
            for _ in 0..<600 { _ = try cache.refresh(record) }
            XCTAssertEqual(cache.decodeCount,1)
            XCTAssertEqual(record.payload,original);XCTAssertEqual(record.revision,revision);XCTAssertEqual(player.fatigue,fatigue)
            try CareerMatchStore.advance(player:player,state:state,record:record,revision:record.revision,input:.automatic,in:context)
            let fresh=try cache.refresh(record)
            XCTAssertEqual(cache.decodeCount,2);XCTAssertTrue(fresh.completed)
            XCTAssertEqual(fresh.line.pitches,try record.snapshot().line.pitches)
            for _ in 0..<600 { _ = try cache.refresh(record) }
            XCTAssertEqual(cache.decodeCount,2)
            var reopened=MatchDisplaySnapshot();XCTAssertEqual(try reopened.refresh(record).line.pitches,fresh.line.pitches)
            XCTAssertEqual(reopened.decodeCount,1)
        }
    }
    func testDisplaySnapshotInvalidatesCorruptPayloadAndMetadataWithoutShowingStaleData() throws {
        let container=try CareerStore.makeContainer(inMemory:true),context=container.mainContext
        let (player,state)=try setup(in:context),record=try ready(player,state,in:context)
        var cache=MatchDisplaySnapshot();_ = try cache.refresh(record)
        let payload=record.payload
        record.payload=Data("invalid".utf8)
        XCTAssertThrowsError(try cache.refresh(record));XCTAssertNil(cache.match)
        XCTAssertThrowsError(try cache.refresh(record));XCTAssertEqual(cache.decodeCount,2)
        record.payload=payload;_ = try cache.refresh(record);XCTAssertNotNil(cache.match)
        record.completed.toggle()
        XCTAssertThrowsError(try cache.refresh(record));XCTAssertNil(cache.match)
        record.completed.toggle();_ = try cache.refresh(record);XCTAssertNotNil(cache.match)
        XCTAssertEqual(record.payload,payload)
    }
    func testSystemReduceMotionNeverQuantizesDefaultMovementAndLegacyPreferenceRemainsReadable() {
        for system in [false,true] {
            XCTAssertFalse(FieldPlaybackMode.system.reducesMovement(system:system))
            XCTAssertFalse(FieldPlaybackMode.continuous.reducesMovement(system:system))
            XCTAssertTrue(FieldPlaybackMode.stills.reducesMovement(system:system))
        }
    }

    func testSystemReduceMotionStillAllowsNearbyContinuousFieldAndHomeRunTimes() throws {
        let p=try FieldVerificationScenario.single.make()
        let reduced=FieldPlaybackMode.system.reducesMovement(system:true)
        XCTAssertEqual(FieldReplayPresentation.time(p,elapsed:0.123,reduced:reduced,animated:true),0.123)
        XCTAssertEqual(FieldReplayPresentation.time(p,elapsed:0.143,reduced:reduced,animated:true),0.143)
        let h=try XCTUnwrap(MatchReplayFixture.make(pitcher:false).last?.homeRun)
        XCTAssertEqual(HomeRunPresentation.time(h,elapsed:0.123,reduced:reduced),0.123)
        XCTAssertEqual(FieldPlaybackMode.continuous.menuValue,FieldPlaybackMode.system.rawValue)
        XCTAssertEqual(FieldPlaybackMode.allCases,[.system,.stills])
    }
    func testGroundTextScheduleUsesSavedPhaseBoundariesOnly() throws {
        let play=try FieldVerificationScenario.groundOut.make()
        let times=FieldReplayPhaseSchedule.moments(play)
        XCTAssertEqual(times,Array(Set(times)).sorted())
        XCTAssertEqual(times.first,0);XCTAssertEqual(times.last,play.duration)
        for time in [play.flight,play.pickupAt,play.releaseAt,play.ballAt,play.controlAt] {XCTAssertTrue(times.contains(time))}
        XCTAssertLessThanOrEqual(times.count,7)
        for time in times.dropLast() {
            let next=times.first { $0>time }!
            XCTAssertEqual(FieldReplayPresentation.phase(play,time:time,finished:false),FieldReplayPresentation.phase(play,time:(time+next)/2,finished:false))
        }
    }

    func testBothRolesCompleteOnceAndUnlockOnlyCompletedGameDay() throws {
        for role in PlayerRole.allCases {
            let container = try CareerStore.makeContainer(inMemory: true); let context = container.mainContext
            let (player, state) = try setup(role: role, in: context)
            XCTAssertThrowsError(try CareerMatchStore.start(player: player, state: state, in: context))
            let saved = try ready(player, state, in: context)
            XCTAssertThrowsError(try CalendarProgression.advanceDay(player: player, state: state, revision: state.revision, in: context))
            XCTAssertEqual(try CareerMatchStore.start(player: player, state: state, in: context).key, saved.key)
            let initial = player.fatigue
            try CareerMatchStore.advance(player: player, state: state, record: saved, revision: 0, input: .automatic, in: context)
            let final = try saved.snapshot()
            XCTAssertTrue(saved.completed); XCTAssertTrue(final.completed)
            XCTAssertEqual(player.fatigue, min(100, initial + final.appliedFatigueCost))
            XCTAssertEqual(saved.fatigueAfter, player.fatigue)
            if role == .batter { XCTAssertGreaterThan(final.line.atBats, 0); XCTAssertEqual(final.line.pitches, 0) }
            else { XCTAssertGreaterThan(final.line.pitches, 0); XCTAssertGreaterThan(final.line.pitchingOuts, 0); XCTAssertEqual(final.line.atBats, 0) }
            let before = (player.fatigue, state.revision, saved.payload)
            for revision in [0, saved.revision] {
                XCTAssertThrowsError(try CareerMatchStore.advance(player: player, state: state, record: saved, revision: revision, input: .automatic, in: context))
            }
            XCTAssertEqual(player.fatigue, before.0); XCTAssertEqual(state.revision, before.1); XCTAssertEqual(saved.payload, before.2)
            XCTAssertEqual(try context.fetchCount(FetchDescriptor<CareerMatchRecord>()), 1)
            try CalendarProgression.advanceDay(player: player, state: state, revision: state.revision, in: context)
            XCTAssertEqual(player.gameDate, "2026-04-02"); XCTAssertEqual(player.fatigue, max(0, before.0 - 4))
            XCTAssertThrowsError(try CalendarProgression.advanceDay(player: player, state: state, revision: before.1, in: context))
        }
    }

    func testNonStartTeamGameHasNoPersonalCostOrStats() throws {
        let container = try CareerStore.makeContainer(inMemory: true); let context = container.mainContext
        let (player, state) = try setup(role: .pitcher, date: "2026-04-07", in: context)
        let saved = try ready(player, state, in: context); let fatigue = player.fatigue
        XCTAssertFalse(saved.appearance)
        XCTAssertThrowsError(try CareerMatchStore.advance(player: player, state: state, record: saved, revision: 0, input: .pitch, pitchCode: "four-seam", in: context))
        try CareerMatchStore.advance(player: player, state: state, record: saved, revision: 0, input: .automatic, in: context)
        XCTAssertEqual(try saved.snapshot().line, MatchLine()); XCTAssertEqual(player.fatigue, fatigue)
        try CalendarProgression.advanceDay(player: player, state: state, revision: state.revision, in: context)
        XCTAssertEqual(player.gameDate, "2026-04-08")
    }

    func testInvalidRolePitchRevisionAndFixtureDoNotChangeState() throws {
        let container = try CareerStore.makeContainer(inMemory: true); let context = container.mainContext
        let (player, state) = try setup(role: .pitcher, in: context)
        let saved = try ready(player, state, in: context); let payload = saved.payload
        for (input, code, revision) in [(MatchInput.pitch, "unknown", 0), (.swing, "four-seam", 0), (.pitch, "four-seam", 10)] {
            XCTAssertThrowsError(try CareerMatchStore.advance(player: player, state: state, record: saved, revision: revision, input: input, pitchCode: code, in: context))
        }
        let (other, otherState) = try setup(in: context)
        XCTAssertThrowsError(try CareerMatchStore.advance(player: other, state: otherState, record: saved, revision: 0, input: .automatic, in: context))
        XCTAssertEqual(saved.payload, payload); XCTAssertEqual(saved.revision, 0)
        player.gameDate = "2026-04-02"; try context.save()
        XCTAssertThrowsError(try CareerMatchStore.start(player: player, state: state, in: context))
    }

    func testFailedStartAndCompletionRollbackThenRetryOnce() throws {
        enum Injected: Error { case failure }
        let container = try CareerStore.makeContainer(inMemory: true); let context = container.mainContext
        let (player, state) = try setup(in: context)
        try CalendarProgression.rest(player: player, state: state, revision: state.revision, in: context)
        let revision = state.revision
        XCTAssertThrowsError(try CareerMatchStore.start(player: player, state: state, in: context, save: { _ in throw Injected.failure }))
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<CareerMatchRecord>()), 0); XCTAssertEqual(state.revision, revision)
        let saved = try CareerMatchStore.start(player: player, state: state, in: context)
        let before = try saved.snapshot(); let fatigue = player.fatigue; let startRevision = state.revision
        XCTAssertThrowsError(try CareerMatchStore.advance(player: player, state: state, record: saved, revision: 0, input: .automatic, in: context, save: { _ in throw Injected.failure }))
        XCTAssertEqual(try saved.snapshot(), before); XCTAssertEqual(saved.revision, 0); XCTAssertFalse(saved.completed)
        XCTAssertEqual(player.fatigue, fatigue); XCTAssertEqual(state.revision, startRevision)
        XCTAssertThrowsError(try CalendarProgression.advanceDay(player: player, state: state, revision: state.revision, in: context))
        var expected = before; try expected.advance(.automatic)
        expected.projectFeedback=MatchProjectFeedback(version:1,activityKey:saved.key,date:saved.gameDate,project:nil,clubName:nil,before:nil,after:nil)
        try CareerMatchStore.advance(player: player, state: state, record: saved, revision: 0, input: .automatic, in: context)
        XCTAssertEqual(try saved.snapshot(), expected); XCTAssertTrue(saved.completed)
    }

    func testPartialGameDiskReopenResumesSameRNGAndKeepsOtherRole() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("match.store")
        let expected: CareerMatch = try autoreleasepool {
            let container = try CareerStore.makeContainer(url: url); let context = container.mainContext
            let (player, state) = try setup(in: context)
            _ = try setup(role: .pitcher, in: context)
            let saved = try ready(player, state, in: context)
            try CareerMatchStore.advance(player: player, state: state, record: saved, revision: 0, input: .watch, in: context)
            let snapshot = try saved.snapshot(); XCTAssertFalse(snapshot.completed); XCTAssertEqual(snapshot.battedBallVersion,1)
            return snapshot
        }
        let reopened = try CareerStore.makeContainer(url: url); let context = reopened.mainContext
        let players = try context.fetch(FetchDescriptor<CareerPlayer>())
        let batter = try XCTUnwrap(players.first { $0.role == .batter })
        let pitcher = try XCTUnwrap(players.first { $0.role == .pitcher })
        let state = try XCTUnwrap(context.fetch(FetchDescriptor<CareerCalendarState>()).first { $0.playerID == batter.id })
        let saved = try CareerMatchStore.start(player: batter, state: state, in: context)
        XCTAssertEqual(try saved.snapshot(), expected)
        var next = expected; try next.advance(.automatic)
        next.projectFeedback=MatchProjectFeedback(version:1,activityKey:saved.key,date:saved.gameDate,project:nil,clubName:nil,before:nil,after:nil)
        try CareerMatchStore.advance(player: batter, state: state, record: saved, revision: saved.revision, input: .automatic, in: context)
        XCTAssertEqual(try saved.snapshot(), next)
        XCTAssertTrue(next.fieldPlays?.allSatisfy {$0.battedBall != nil} == true)
        XCTAssertEqual(pitcher.fatigue, 52); XCTAssertEqual(pitcher.gameDate, "2026-04-01")
        XCTAssertEqual(pitcher.pitches.sorted { $0.order < $1.order }.map(\.mastery), [72,65,48,35])
        let second = ModelContext(reopened)
        XCTAssertTrue(try XCTUnwrap(second.fetch(FetchDescriptor<CareerMatchRecord>()).first).completed)
    }

    func testV176BatterAutomaticStopsBeforeNextPlateAppearance() throws {
        for home in [false, true] {
            for midCount in [false, true] {
                var match = CareerMatch(random: 41, isHome: home, role: "batter", appearance: true,
                    contact: 65, power: 75, discipline: 60, mastery: [:])
                match.settle()
                XCTAssertTrue(match.canAdvanceToNextAppearance)
                XCTAssertEqual(match.balls + match.strikes, 0)
                if midCount { try match.advance(.watch) }
                XCTAssertEqual(match.balls + match.strikes, midCount ? 1 : 0)
                let before = match
                var full = before
                try full.advance(.automatic)

                XCTAssertEqual(try match.advanceToNextAppearance(), .nextAppearance)
                XCTAssertFalse(match.completed)
                XCTAssertTrue(match.ownAtBat)
                XCTAssertEqual(match.balls, 0)
                XCTAssertEqual(match.strikes, 0)
                XCTAssertEqual(match.line.plateAppearances, before.line.plateAppearances + 1)
                XCTAssertEqual(home ? match.homeOrder : match.awayOrder, (home ? before.homeOrder : before.awayOrder) + 9)

                var observedStops = 1
                while match.canAdvanceToNextAppearance && observedStops < 25 {
                    _ = try match.advanceToNextAppearance()
                    observedStops += 1
                }
                XCTAssertTrue(match.completed)
                XCTAssertEqual(match, full)
            }
        }
    }

    func testV176PitcherAutomaticStopsBeforeNextInningFirstPitch() throws {
        for home in [false, true] {
            var match = CareerMatch(random: 41, isHome: home, role: "pitcher", appearance: true,
                contact: 65, power: 75, discipline: 60, mastery: ["four-seam": 72, "slider": 60])
            match.settle()
            let start = match
            var full = start
            try full.advance(.automatic)

            XCTAssertEqual(try match.advanceToNextAppearance(), .nextAppearance)
            XCTAssertTrue(match.ownPitcherActive)
            XCTAssertFalse(match.offense)
            XCTAssertEqual(match.half, start.half + 2)
            XCTAssertEqual(match.outs, 0)
            XCTAssertEqual(match.balls, 0)
            XCTAssertEqual(match.strikes, 0)
            XCTAssertEqual(match.bases, [false, false, false])
            XCTAssertEqual(match.line.pitchingOuts, 3)
            XCTAssertGreaterThan(match.line.pitches, start.line.pitches)

            let firstPitch = match.line.pitches
            try match.advance(.pitch, pitchCode: "four-seam")
            XCTAssertEqual(match.line.pitches, firstPitch + 1)
            try match.advance(.automatic)
            XCTAssertEqual(match, full)
        }

        var replaced = reliefMatch()
        replaced.pitching?.startingFatigue = 100
        replaced.abilityStats = MatchAbilityStats(mental: 60, velocity: 60, control: 60, stuff: 60, stamina: 60, fatigue: 100)
        var full = replaced
        try full.advance(.automatic)
        XCTAssertEqual(try replaced.advanceToNextAppearance(), .pitcherReplaced)
        XCTAssertNotNil(replaced.ownPitcherChange)
        XCTAssertFalse(replaced.canAdvanceToNextAppearance)
        XCTAssertThrowsError(try replaced.advanceToNextAppearance())
        try replaced.advance(.automatic)
        XCTAssertEqual(replaced, full)
    }

    func testV176PartialAutomaticDiskResumePreservesStateAndAppliesCompletionOnce() throws {
        enum Failure: Error { case injected }
        for role in PlayerRole.allCases {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: directory) }
            let url = directory.appendingPathComponent("next-appearance.store")
            let interrupted = try autoreleasepool {
                let container = try CareerStore.makeContainer(url: url), context = container.mainContext
                let (player, state) = try growthSetup(role: role, in: context)
                let record = try ready(player, state, in: context)
                let input: MatchInput = role == .batter ? .watch : .pitch
                let code = role == .pitcher ? "four-seam" : nil
                let initial = try record.snapshot()
                // Select a deterministic first pitch that leaves the current count open.
                let seed = try (UInt64(1)...64).first { seed in
                    var candidate = initial
                    candidate.random = seed
                    try candidate.advance(input, pitchCode: code)
                    return candidate.balls + candidate.strikes == 1
                }
                var seeded = initial
                seeded.random = try XCTUnwrap(seed)
                record.payload = try JSONEncoder().encode(seeded)
                try context.save()
                try CareerMatchStore.advance(player: player, state: state, record: record, revision: record.revision,
                    input: input, pitchCode: code, in: context)
                let snapshot = try record.snapshot()
                XCTAssertEqual(snapshot.balls + snapshot.strikes, 1)
                return (key: record.key, payload: record.payload, revision: record.revision, calendarRevision: state.revision, snapshot: snapshot)
            }

            let savedSegment = try autoreleasepool {
                let container = try CareerStore.makeContainer(url: url), context = container.mainContext
                let player = try XCTUnwrap(context.fetch(FetchDescriptor<CareerPlayer>()).first)
                let state = try XCTUnwrap(context.fetch(FetchDescriptor<CareerCalendarState>()).first)
                let record = try CareerMatchStore.start(player: player, state: state, in: context)
                let fatigue = player.fatigue
                XCTAssertEqual(record.key, interrupted.key)
                XCTAssertEqual(record.payload, interrupted.payload)
                XCTAssertEqual(record.revision, interrupted.revision)
                XCTAssertEqual(state.revision, interrupted.calendarRevision)
                XCTAssertEqual(try record.snapshot(), interrupted.snapshot)

                XCTAssertThrowsError(try CareerMatchStore.advanceToNextAppearance(player: player, state: state, record: record,
                    revision: interrupted.revision, in: context, save: { _ in throw Failure.injected }))
                XCTAssertEqual(record.payload, interrupted.payload)
                XCTAssertEqual(record.revision, interrupted.revision)
                XCTAssertEqual(state.revision, interrupted.calendarRevision)
                XCTAssertEqual(player.fatigue, fatigue)

                var expected = interrupted.snapshot
                XCTAssertEqual(try expected.advanceToNextAppearance(), .nextAppearance)
                var saveCount = 0
                let save: CalendarProgression.Save = { context in
                    saveCount += 1
                    try context.save()
                }
                XCTAssertEqual(try CareerMatchStore.advanceToNextAppearance(player: player, state: state, record: record,
                    revision: interrupted.revision, in: context, save: save), .nextAppearance)
                XCTAssertEqual(try record.snapshot(), expected)
                XCTAssertEqual(record.revision, interrupted.revision + 1)
                XCTAssertEqual(state.revision, interrupted.calendarRevision + 1)
                XCTAssertEqual(player.fatigue, fatigue)
                XCTAssertEqual(try CareerMatchStore.annualAbilityXP(playerID: player.id, year: 2026, in: context), 0)
                XCTAssertThrowsError(try CareerMatchStore.advanceToNextAppearance(player: player, state: state, record: record,
                    revision: interrupted.revision, in: context, save: save))
                XCTAssertEqual(saveCount, 1)
                return (payload: record.payload, revision: record.revision, snapshot: expected)
            }

            let container = try CareerStore.makeContainer(url: url), context = container.mainContext
            let player = try XCTUnwrap(context.fetch(FetchDescriptor<CareerPlayer>()).first)
            let state = try XCTUnwrap(context.fetch(FetchDescriptor<CareerCalendarState>()).first)
            let record = try CareerMatchStore.start(player: player, state: state, in: context)
            XCTAssertEqual(record.key, interrupted.key)
            XCTAssertEqual(record.payload, savedSegment.payload)
            XCTAssertEqual(record.revision, savedSegment.revision)
            XCTAssertEqual(try record.snapshot(), savedSegment.snapshot)

            var expected = interrupted.snapshot
            try expected.advance(.automatic)
            let setupFatigue = player.fatigue
            let kinds = MatchAbilityExperience.kinds(role: player.roleRaw)
            let abilities = try kinds.map { try CareerTrainingStore.value(player: player, code: nil, kind: $0, in: context) }
            let positions = try PlayerPositionStore.profile(playerID: player.id, in: context)?.payload

            // Reach the final command through the new option while it is available.
            var trySegmentOnCompletion = false
            for _ in 0..<25 {
                var preview = try record.snapshot()
                if !preview.canAdvanceToNextAppearance { break }
                if try preview.advanceToNextAppearance() == .gameCompleted {
                    trySegmentOnCompletion = true
                    break
                }
                _ = try CareerMatchStore.advanceToNextAppearance(player: player, state: state, record: record,
                    revision: record.revision, in: context)
            }
            if role == .batter { XCTAssertTrue(trySegmentOnCompletion) }
            let before = (payload: record.payload, revision: record.revision, calendarRevision: state.revision)
            func finish(save: CalendarProgression.Save) throws {
                if trySegmentOnCompletion {
                    let stop = try CareerMatchStore.advanceToNextAppearance(player: player, state: state, record: record,
                        revision: before.revision, in: context, save: save)
                    XCTAssertEqual(stop, .gameCompleted)
                } else {
                    try CareerMatchStore.advance(player: player, state: state, record: record, revision: before.revision,
                        input: .automatic, in: context, save: save)
                }
            }
            XCTAssertThrowsError(try finish(save: { _ in throw Failure.injected }))
            XCTAssertEqual(record.payload, before.payload)
            XCTAssertEqual(record.revision, before.revision)
            XCTAssertEqual(state.revision, before.calendarRevision)
            XCTAssertEqual(player.fatigue, setupFatigue)
            XCTAssertEqual(try kinds.map { try CareerTrainingStore.value(player: player, code: nil, kind: $0, in: context) }, abilities)
            XCTAssertEqual(try PlayerPositionStore.profile(playerID: player.id, in: context)?.payload, positions)
            XCTAssertEqual(try CareerMatchStore.annualAbilityXP(playerID: player.id, year: 2026, in: context), 0)

            try finish(save: { try $0.save() })
            let actual = try record.snapshot(), finalPayload = record.payload
            expected.projectFeedback = actual.projectFeedback
            XCTAssertTrue(record.completed)
            XCTAssertEqual(actual, expected)
            XCTAssertEqual(record.revision, before.revision + 1)
            XCTAssertEqual(state.revision, before.calendarRevision + 1)
            XCTAssertEqual(player.fatigue, min(100, setupFatigue + actual.appliedFatigueCost))
            let reward = try XCTUnwrap(actual.abilityExperience?.result)
            XCTAssertGreaterThan(reward.rawXP, 0)
            XCTAssertEqual(try CareerMatchStore.annualAbilityXP(playerID: player.id, year: 2026, in: context), reward.rawXP)
            for award in reward.awards {
                XCTAssertEqual(try CareerTrainingStore.value(player: player, code: nil, kind: award.kind, in: context), award.after)
            }
            XCTAssertEqual(try CareerMatchStore.start(player: player, state: state, in: context).payload, finalPayload)
            XCTAssertThrowsError(try CareerMatchStore.advanceToNextAppearance(player: player, state: state, record: record,
                revision: record.revision, in: context))
            XCTAssertThrowsError(try CareerMatchStore.advance(player: player, state: state, record: record, revision: record.revision,
                input: .automatic, in: context))
            XCTAssertEqual(try context.fetchCount(FetchDescriptor<CareerMatchRecord>()), 1)
            XCTAssertEqual(record.payload, finalPayload)
            XCTAssertEqual(record.revision, before.revision + 1)
            XCTAssertEqual(state.revision, before.calendarRevision + 1)
            XCTAssertEqual(player.fatigue, min(100, setupFatigue + actual.appliedFatigueCost))
            XCTAssertEqual(try CareerMatchStore.annualAbilityXP(playerID: player.id, year: 2026, in: context), reward.rawXP)
        }
    }

    func testPitchCostRoundingUsesFourDigitPrecisionBeforeIntegerStorage() {
        var match = CareerMatch(random: 1, isHome: true, role: "pitcher", appearance: true,
                                contact: 65, power: 75, discipline: 60, mastery: ["four-seam": 72])
        match.fatigueCost = 19.00000000000001
        XCTAssertEqual(match.appliedFatigueCost, 19)
        match.fatigueCost = 19.38
        XCTAssertEqual(match.appliedFatigueCost, 20)
    }

    func testDirectAndAutomaticUseIdenticalEngineAndValidBaseballTotals() throws {
        for seed in 0..<100 {
            for home in [true, false] {
                for role in PlayerRole.allCases {
                    var direct = CareerMatch(random: UInt64(seed), isHome: home, role: role.rawValue,
                                             appearance: true, contact: 65, power: 75, discipline: 60,
                                             mastery: role == .pitcher ? ["four-seam": 72] : [:])
                    direct.settle()
                    var automatic = direct
                    try automatic.advance(.automatic)
                    var inputs = 0
                    while !direct.completed && inputs < 1000 {
                        try direct.advance(role == .batter ? .swing : .pitch, pitchCode: "four-seam")
                        inputs += 1
                    }
                    XCTAssertTrue(direct.completed); XCTAssertEqual(direct, automatic)
                    XCTAssertTrue((17...18).contains(direct.half))
                    if direct.half == 17 { XCTAssertGreaterThan(direct.homeScore, direct.awayScore) }
                    XCTAssertEqual(direct.line.plateAppearances, direct.line.atBats + direct.line.walks)
                    XCTAssertLessThanOrEqual(direct.line.homeRuns, direct.line.hits)
                    XCTAssertLessThanOrEqual(direct.line.hits, direct.line.atBats)
                    if role == .pitcher {
                        XCTAssertTrue([24, 25, 26, 27].contains(direct.line.pitchingOuts))
                        XCTAssertEqual(direct.line.runsAllowed, direct.opponentScore)
                    }
                    XCTAssertThrowsError(try direct.advance(.automatic))
                }
            }
        }
    }

    func testV2DiskMigrationPreservesCalendarActionsAndCreatesNoFakeGames() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("v2.store")
        let schools = try SchoolCatalog.load()
        let ids: [UUID] = try autoreleasepool {
            let schema = Schema(versionedSchema: CareerSchemaV2.self)
            let old = try ModelContainer(for: schema, configurations: [ModelConfiguration("Career", schema: schema, url: url, cloudKitDatabase: .none)])
            old.mainContext.autosaveEnabled = false
            var ids: [UUID] = []
            for role in PlayerRole.allCases {
                var draft = PlayerDraft(); draft.name = "기존선수"; draft.schoolID = schools[0].id; draft.role = role
                let player = CareerPlayer(draft: draft, school: schools[0]); player.gameDate = "2027-04-01"; player.speed = 72.125; player.fatigue = 37
                let state = CareerCalendarState(player: player, schools: schools, legacySave: true)
                state.actionDate = player.gameDate; state.revision = 8
                old.mainContext.insert(player); old.mainContext.insert(state); ids.append(player.id)
            }
            try old.mainContext.save(); return ids
        }
        let current = try CareerStore.makeContainer(url: url); let context = current.mainContext
        XCTAssertEqual(Set(try context.fetch(FetchDescriptor<CareerPlayer>()).map(\.id)), Set(ids))
        for player in try context.fetch(FetchDescriptor<CareerPlayer>()) {
            XCTAssertEqual(player.gameDate, "2027-04-01"); XCTAssertEqual(player.speed, 72.125); XCTAssertEqual(player.fatigue, 37)
        }
        for state in try context.fetch(FetchDescriptor<CareerCalendarState>()) {
            XCTAssertEqual(state.revision, 8); XCTAssertEqual(state.actionDate, "2027-04-01"); XCTAssertTrue(state.legacySave)
        }
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<CareerMatchRecord>()), 0)
    }
    private func reliefMatch(seed:UInt64=1) -> CareerMatch {
        var m=CareerMatch(random:seed,isHome:true,role:"pitcher",appearance:true,contact:60,power:60,discipline:60,mastery:["four-seam":60])
        m.controlVersion=2;m.detailedFieldVersion=5;m.fieldPlays=[];m.runnerProfiles=[nil,nil,nil];m.pitching=MatchPitching()
        m.abilityStats=MatchAbilityStats(mental:60,velocity:60,control:60,stuff:60,stamina:60,fatigue:0)
        return m
    }
    func testPitcherLimitUsesStaminaAndWaitsForPlateEnd() throws {
        XCTAssertEqual(MatchPitching.limit(stamina:0),70);XCTAssertEqual(MatchPitching.limit(stamina:60),94);XCTAssertEqual(MatchPitching.limit(stamina:100),110)
        var found=false
        for seed in 1...100 {
            var m=reliefMatch(seed:UInt64(seed));m.line.pitches=93;m.pitching?.homePitches=93
            try m.advance(.pitch,pitchCode:"four-seam",control:ManualMatchInput(release:0.68))
            guard m.homeOrder+m.awayOrder == 0 else {continue}
            found=true;XCTAssertEqual(m.line.pitches,94);XCTAssertNil(m.ownPitcherChange)
            for _ in 0..<20 where m.ownPitcherChange == nil {try m.advance(.pitch,pitchCode:"four-seam",control:ManualMatchInput(release:0.68))}
            let c=try XCTUnwrap(m.ownPitcherChange);XCTAssertGreaterThanOrEqual(c.pitches,94);XCTAssertEqual(c.reason,"투구 수 한도")
            XCTAssertFalse(m.completed);XCTAssertEqual(m.balls,0);XCTAssertEqual(m.strikes,0)
            XCTAssertThrowsError(try m.advance(.pitch,pitchCode:"four-seam"));try m.validatePitching();break
        }
        XCTAssertTrue(found)
    }
    func testFatigueChangeFreezesPersonalOutsPitchesAndCostThroughRelief() throws {
        var m=reliefMatch();m.pitching?.startingFatigue=100;m.abilityStats=MatchAbilityStats(mental:60,velocity:60,control:60,stuff:60,stamina:60,fatigue:100)
        for _ in 0..<20 where m.ownPitcherChange == nil {try m.advance(.pitch,pitchCode:"four-seam",control:ManualMatchInput(release:0.68))}
        XCTAssertEqual(m.ownPitcherChange?.reason,"피로 한도");XCTAssertFalse(m.completed)
        let before=m.line,cost=m.fatigueCost
        let data=try JSONEncoder().encode(m);var resumed=try JSONDecoder().decode(CareerMatch.self,from:data)
        try m.advance(.automatic);try resumed.advance(.automatic)
        XCTAssertEqual(m,resumed);XCTAssertTrue(m.completed);try m.validatePitching();try m.validateDetailedField()
        XCTAssertEqual(m.line.pitches,before.pitches);XCTAssertEqual(m.line.pitchingOuts,before.pitchingOuts);XCTAssertEqual(m.line.hitsAllowed,before.hitsAllowed)
        XCTAssertEqual(m.line.pitchingWalks,before.pitchingWalks);XCTAssertEqual(m.fatigueCost,cost)
    }
    func testInheritedScoringAndForceChoicePreserveOriginalPitcher() throws {
        var scored=false
        for seed in 1...20 {
            var m=reliefMatch(seed:UInt64(seed));m.line.pitches=94;m.pitching?.homePitches=94
            m.bases=[true,true,true];m.runnerProfiles=(0..<3).map {_ in FieldRunnerProfile(speed:60,responsiblePitcher:"home-starter")}
            m.finishPitcherPlate(home:true,previousHalf:0)
            XCTAssertEqual(m.ownPitcherChange?.inheritedBases,[1,2,3]);try m.advance(.automatic);try m.validatePitching()
            XCTAssertEqual(m.line.pitchingOuts,0);XCTAssertEqual(m.line.pitches,94);XCTAssertTrue((0...3).contains(m.line.runsAllowed))
            XCTAssertEqual(m.line.runsAllowed,m.pitching?.runs["home-starter",default:0]);XCTAssertEqual(m.opponentScore,(m.pitching?.runs["home-starter",default:0] ?? 0)+(m.pitching?.runs["home-relief",default:0] ?? 0))
            scored = scored || m.line.runsAllowed > 0
        }
        XCTAssertTrue(scored)
        var found=false
        for depth in [3.0,8,15,25,35] {
            var p=DetailedFieldRules.resolve(half:0,order:0,landing:FieldPoint(x:0,y:depth),flight:0.4,runners:[FieldRunnerProfile(speed:10,responsiblePitcher:"home-starter"),nil,nil],batter:FieldRunnerProfile(speed:100,responsiblePitcher:"home-relief"),outs:0,stats:nil,defending:false,ownBatter:false)
            guard p.runners.contains(where:{$0.from == 1 && $0.out}),p.runners.contains(where:{$0.from == 0 && !$0.out}) else {continue}
            MatchPitching.transferChoiceResponsibility(&p);XCTAssertEqual(p.runners.first(where:{$0.from == 0})?.profile.responsiblePitcher,"home-starter");try p.validate();found=true
        }
        XCTAssertTrue(found)
    }
    func testNewPitchingBothRolesAndAllSeedsValidateWithoutChangingLegacy() throws {
        for role in ["batter","pitcher"] {for seed in 1...24 {
            var m=reliefMatch(seed:UInt64(seed))
            if role == "batter" {m=CareerMatch(random:UInt64(seed),isHome:false,role:role,appearance:true,contact:60,power:60,discipline:60,mastery:[:]);m.controlVersion=2;m.pitching=MatchPitching();m.detailedFieldVersion=5;m.fieldPlays=[];m.runnerProfiles=[nil,nil,nil]}
            try m.advance(.automatic);try m.validatePitching();try m.validateDetailedField()
            XCTAssertEqual(m.pitching?.runs.values.reduce(0,+),m.homeScore+m.awayScore)
            XCTAssertEqual(m,try JSONDecoder().decode(CareerMatch.self,from:JSONEncoder().encode(m)))
        }}
        var legacy=reliefMatch();legacy.pitching=nil
        try legacy.advance(.automatic);XCTAssertEqual(legacy.line.runsAllowed,legacy.opponentScore);XCTAssertTrue([24,25,26,27].contains(legacy.line.pitchingOuts))
    }
    func testMalformedPitchingLedgerIsRejectedWithoutReset() throws {
        var m=reliefMatch();try m.validatePitching()
        m.pitching?.runs["other"]=1;XCTAssertThrowsError(try m.validatePitching())
        m=reliefMatch();m.runnerProfiles=[FieldRunnerProfile(speed:60,responsiblePitcher:"unknown"),nil,nil];XCTAssertThrowsError(try m.validatePitching())
        m=reliefMatch();m.pitching?.version=2;XCTAssertThrowsError(try m.validatePitching())
        m=reliefMatch();m.awayScore=1;m.pitching?.runs["away-starter"]=1;XCTAssertThrowsError(try m.validatePitching())
    }

    func testPitcherChangeDiskResumeRollbackAndFinalRewardOnce() throws {
        enum Failure:Error {case injected}
        let dir=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true);defer {try? FileManager.default.removeItem(at:dir)}
        let url=dir.appendingPathComponent("pitching.store")
        let partial=try autoreleasepool {
            let container=try CareerStore.makeContainer(url:url),c=container.mainContext
            let (p,s)=try setup(role:.pitcher,in:c)
            p.fatigue=100;try c.save()
            let r=try ready(p,s,in:c),fatigue=p.fatigue
            // Real pitches preserve the newer pitch-log and player-record invariants.
            for _ in 0..<160 where try r.snapshot().ownPitcherChange == nil && !r.completed {
                try CareerMatchStore.advance(player:p,state:s,record:r,revision:r.revision,input:.pitch,pitchCode:"four-seam",control:ManualMatchInput(release:0.68),in:c)
            }
            XCTAssertNotNil(try r.snapshot().ownPitcherChange);XCTAssertFalse(r.completed);XCTAssertEqual(p.fatigue,fatigue)
            XCTAssertThrowsError(try CalendarProgression.advanceDay(player:p,state:s,revision:s.revision,in:c))
            return (r.payload,p.fatigue)
        }
        let final=try autoreleasepool {
            let container=try CareerStore.makeContainer(url:url),c=container.mainContext
            let p=try XCTUnwrap(c.fetch(FetchDescriptor<CareerPlayer>()).first),s=try XCTUnwrap(c.fetch(FetchDescriptor<CareerCalendarState>()).first),r=try XCTUnwrap(c.fetch(FetchDescriptor<CareerMatchRecord>()).first)
            XCTAssertEqual(r.payload,partial.0);XCTAssertNotNil(try r.snapshot().ownPitcherChange)
            let revision=s.revision
            XCTAssertThrowsError(try CareerMatchStore.advance(player:p,state:s,record:r,revision:r.revision,input:.automatic,in:c,save:{_ in throw Failure.injected}))
            XCTAssertEqual(r.payload,partial.0);XCTAssertEqual(p.fatigue,partial.1);XCTAssertEqual(s.revision,revision)
            try CareerMatchStore.advance(player:p,state:s,record:r,revision:r.revision,input:.automatic,in:c)
            XCTAssertTrue(r.completed);let value=try r.snapshot()
            XCTAssertEqual(p.fatigue,min(100,partial.1+value.appliedFatigueCost))
            return (r.payload,p.fatigue)
        }
        try autoreleasepool {
            let container=try CareerStore.makeContainer(url:url),c=container.mainContext
            let p=try XCTUnwrap(c.fetch(FetchDescriptor<CareerPlayer>()).first),s=try XCTUnwrap(c.fetch(FetchDescriptor<CareerCalendarState>()).first),r=try CareerMatchStore.start(player:p,state:s,in:c)
            XCTAssertEqual(r.payload,final.0);XCTAssertEqual(p.fatigue,final.1)
            XCTAssertThrowsError(try CareerMatchStore.advance(player:p,state:s,record:r,revision:r.revision,input:.automatic,in:c))
            XCTAssertEqual(r.payload,final.0);XCTAssertEqual(p.fatigue,final.1)
            try CalendarProgression.advanceDay(player:p,state:s,revision:s.revision,in:c)
        }
    }

    func testPitcherChangeBoardsRenderFromSavedJSONReadOnly() throws {
        var m=reliefMatch();m.line.pitches=94;m.pitching?.homePitches=94
        m.bases=[true,false,true];m.runnerProfiles=[FieldRunnerProfile(speed:60,responsiblePitcher:"home-starter"),nil,FieldRunnerProfile(speed:60,responsiblePitcher:"home-starter")]
        m.finishPitcherPlate(home:true,previousHalf:0)
        let data=try JSONEncoder().encode(m),saved=try JSONDecoder().decode(CareerMatch.self,from:data),change=try XCTUnwrap(saved.ownPitcherChange)
        for final in [false,true] {
            let renderer=ImageRenderer(content:PitcherChangePanel(change:change,finalRuns:final ? 2:nil,appearance:PlayerAppearance()).foregroundStyle(GameTheme.boardInk).frame(width:350).padding(8).background(GameTheme.boardPanel));renderer.scale=2
            let a=XCTAttachment(image:try XCTUnwrap(renderer.uiImage));a.name=final ? "Pitcher responsibility saved result":"Pitcher change saved pending";a.lifetime = .keepAlways;add(a)
        }
        XCTAssertEqual(saved,m);XCTAssertEqual(saved,try JSONDecoder().decode(CareerMatch.self,from:JSONEncoder().encode(m)))
    }

    func testV60DiskPayloadWithoutPitchingKeepsOriginalAndOldCompleteGame() throws {
        let dir=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true);defer {try? FileManager.default.removeItem(at:dir)}
        let url=dir.appendingPathComponent("v60.store")
        let original=try autoreleasepool {
            let container=try CareerStore.makeContainer(url:url),c=container.mainContext
            let (p,s)=try setup(role:.pitcher,in:c),r=try ready(p,s,in:c)
            func oldJSON(_ object:Any) -> Any {
                if let d=object as? [String:Any] {
                    let laterFields = ["pitching", "responsiblePitcher", "playerRecords", "inningScores", "pitchLog", "npcReadiness",
                        "running", "stolenBases", "caughtStealing", "pitchEvents", "pitchEventSequence", "runnerManagement", "battingOrder", "hitByPitch", "hitBatters", "wildPitches", "passedBalls", "strikeoutsWithoutOut"]
                    return d.filter { !laterFields.contains($0.key) }.mapValues {oldJSON($0)}
                }
                if let a=object as? [Any] {return a.map {oldJSON($0)}}
                return object
            }
            r.payload=try JSONSerialization.data(withJSONObject:oldJSON(JSONSerialization.jsonObject(with:r.payload)),options:[.sortedKeys]);try c.save();return r.payload
        }
        try autoreleasepool {
            let container=try CareerStore.makeContainer(url:url),c=container.mainContext
            let p=try XCTUnwrap(c.fetch(FetchDescriptor<CareerPlayer>()).first),s=try XCTUnwrap(c.fetch(FetchDescriptor<CareerCalendarState>()).first),r=try CareerMatchStore.start(player:p,state:s,in:c)
            XCTAssertEqual(r.payload,original);var expected=try r.snapshot();XCTAssertNil(expected.pitching);try expected.advance(.automatic)
            try CareerMatchStore.advance(player:p,state:s,record:r,revision:r.revision,input:.automatic,in:c)
            expected.projectFeedback=MatchProjectFeedback(version:1,activityKey:r.key,date:r.gameDate,project:nil,clubName:nil,before:nil,after:nil)
            let final=try r.snapshot();XCTAssertEqual(final,expected);XCTAssertNil(final.pitching);XCTAssertEqual(final.line.runsAllowed,final.opponentScore)
            XCTAssertTrue([24,25,26,27].contains(final.line.pitchingOuts))
            let data=r.payload;XCTAssertEqual(try CareerMatchStore.start(player:p,state:s,in:c).payload,data)
        }
    }

}

@MainActor extension CareerMatchTests {
    private func growthSetup(role: PlayerRole = .batter, in context: ModelContext) throws -> (CareerPlayer, CareerCalendarState) {
        var draft = PlayerDraft(); draft.name = "Growth"; draft.schoolID = "hs-ref-001"; draft.role = role
        let player = try CareerStore.create(draft, schools: SchoolCatalog.load(), in: context)
        let state = try XCTUnwrap(context.fetch(FetchDescriptor<CareerCalendarState>()).first { $0.playerID == player.id })
        return (player, state)
    }
    private func growthSample(role: String = "batter", annual: Double = 0, age: Int = 16, fatigue: Int = 20) -> CareerMatch {
        var match = CareerMatch(random: 1, isHome: true, role: role, appearance: true, contact: 60, power: 60, discipline: 60, mastery: [:])
        match.abilityStats = MatchAbilityStats(mental: 60, velocity: role == "pitcher" ? 60 : nil,
            control: role == "pitcher" ? 60 : nil, stuff: role == "pitcher" ? 60 : nil, stamina: role == "pitcher" ? 60 : nil, fatigue: fatigue)
        match.abilityExperience = MatchAbilityExperience(year: 2026, age: age, fatigue: fatigue,
            before: Dictionary(uniqueKeysWithValues: MatchAbilityExperience.kinds(role: role).map { ($0.rawValue, 60.0) }), annualBefore: annual)
        match.completed = true
        return match
    }
    private func growthResult(_ match: CareerMatch) throws -> MatchAbilityGrowth {
        try XCTUnwrap(match.abilityExperience).reward(for: match)
    }
    func testMatchGrowthIndependentBatterAndPitcherAllocation() throws {
        var batter = growthSample()
        batter.line.plateAppearances = 4; batter.line.atBats = 3; batter.line.hits = 2
        batter.line.homeRuns = 1; batter.line.walks = 1; batter.line.strikeouts = 1
        let b = try growthResult(batter)
        XCTAssertEqual(b.rawXP, 2.6); XCTAssertEqual(b.quality, 1); XCTAssertEqual(b.participation, 1)
        XCTAssertEqual(b.awards.map(\.rawXP), [0.4588, 0.6118, 0.9176, 0.6118])
        XCTAssertEqual(b.awards.map(\.after), [60.0089, 60.0119, 60.0179, 60.0119])
        var pitcher = growthSample(role: "pitcher")
        pitcher.line.pitchingOuts = 18; pitcher.line.pitchingStrikeouts = 18; pitcher.line.pitches = 72
        let p = try growthResult(pitcher)
        XCTAssertEqual(p.rawXP, 13); XCTAssertEqual(p.quality, 1); XCTAssertEqual(p.participation, 1)
        XCTAssertEqual(p.awards.map(\.rawXP), [3.7143, 5.5714, 1.8571, 1.8572])
        XCTAssertEqual(p.awards.map(\.kind), [.control,.stuff,.stamina,.mental])
        XCTAssertEqual(p.awards.map(\.after), [60.0724,60.1086,60.0362,60.0362])
    }
    func testMatchGrowthParticipationBadGameAgeFatigueAndCaps() throws {
        var b = growthSample(); b.line.plateAppearances = 4; b.line.atBats = 4; b.line.strikeouts = 4
        XCTAssertEqual(try growthResult(b).rawXP, 2)
        XCTAssertEqual(try growthResult(b).awards.first { $0.kind == .power }?.rawXP, 0)
        b.line.plateAppearances = 1; b.line.atBats = 1; b.line.strikeouts = 1
        XCTAssertEqual(try growthResult(b).rawXP, 0.5)
        var p = growthSample(role: "pitcher"); p.line.pitches = 1; p.line.hitsAllowed = 1
        XCTAssertEqual(try growthResult(p).participation, 0.2); XCTAssertEqual(try growthResult(p).rawXP, 2)
        p.line.pitches = 0; XCTAssertEqual(try growthResult(p).rawXP, 0)
        var capped = growthSample(annual: 79.9); capped.line = b.line
        XCTAssertEqual(try growthResult(capped).rawXP, 0.1)
        capped.abilityExperience = MatchAbilityExperience(year: 2026, age: 16, fatigue: 20, before: ["contact":100,"power":100,"discipline":100,"mental":100], annualBefore: 0)
        XCTAssertEqual(try growthResult(capped).rawXP, 0)
        var adult = growthSample(age: 28), tired = growthSample(fatigue: 80)
        adult.line = b.line; tired.line = b.line
        XCTAssertGreaterThan(try growthResult(b).awards[0].gain, try growthResult(adult).awards[0].gain)
        XCTAssertGreaterThan(try growthResult(b).awards[0].gain, try growthResult(tired).awards[0].gain)
        var maxed = growthSample(); maxed.line = b.line
        maxed.abilityExperience = MatchAbilityExperience(year:2026,age:16,fatigue:20,before:["contact":100,"power":60,"discipline":60,"mental":60],annualBefore:0)
        let award = try growthResult(maxed)
        XCTAssertEqual(award.awards[0].rawXP, 0); XCTAssertEqual(TrainingRules.round(award.awards.reduce(0) {$0 + $1.rawXP}), award.rawXP)
    }
    func testMatchGrowthAnnualRoleParityAndAllocationBudget() throws {
        var batter = growthSample(), pitcher = growthSample(role: "pitcher")
        batter.line.plateAppearances = 4; batter.line.atBats = 4; batter.line.hits = 4
        pitcher.line.pitches = 72; pitcher.line.pitchingOuts = 18; pitcher.line.pitchingStrikeouts = 18
        XCTAssertEqual(try growthResult(batter).rawXP * 30, 78)
        XCTAssertEqual(try growthResult(pitcher).rawXP * 6, 78)
        for raw in [0.0, 77.4, 79.9999, 80] {
            var match = growthSample(annual: raw); match.line = batter.line
            let r = try growthResult(match)
            XCTAssertLessThanOrEqual(TrainingRules.round(raw + r.rawXP), 80)
            XCTAssertEqual(TrainingRules.round(r.awards.reduce(0) {$0 + $1.rawXP}), r.rawXP)
        }
    }
    func testMatchGrowthBothRolesAtomicFailureResumeAndNextSnapshot() throws {
        enum Failure: Error { case injected }
        for role in PlayerRole.allCases {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: directory) }
            let url = directory.appendingPathComponent("growth.store")
            let partial = try autoreleasepool {
                let container = try CareerStore.makeContainer(url: url), c = container.mainContext
                let (p,s) = try growthSetup(role: role, in: c), r = try ready(p,s,in:c)
                try CareerMatchStore.advance(player:p,state:s,record:r,revision:r.revision,input:role == .batter ? .watch : .pitch,pitchCode:role == .pitcher ? "four-seam" : nil,in:c)
                XCTAssertNil(try r.snapshot().abilityExperience?.result)
                return r.payload
            }
            let completed = try autoreleasepool {
                let container = try CareerStore.makeContainer(url: url), c = container.mainContext
                let p = try XCTUnwrap(c.fetch(FetchDescriptor<CareerPlayer>()).first)
                let s = try XCTUnwrap(c.fetch(FetchDescriptor<CareerCalendarState>()).first)
                let r = try XCTUnwrap(c.fetch(FetchDescriptor<CareerMatchRecord>()).first)
                XCTAssertEqual(r.payload, partial)
                let before = try r.snapshot(), revision = r.revision, fatigue = p.fatigue, calendarRevision = s.revision
                let values = try MatchAbilityExperience.kinds(role: p.roleRaw).map { try CareerTrainingStore.value(player:p,code:nil,kind:$0,in:c) }
                let pitches = Dictionary(uniqueKeysWithValues:p.pitches.map { ($0.code,$0.mastery) }), positions = try PlayerPositionStore.profile(playerID:p.id,in:c)?.payload
                XCTAssertThrowsError(try CareerMatchStore.advance(player:p,state:s,record:r,revision:revision,input:.automatic,in:c,save:{ _ in throw Failure.injected }))
                XCTAssertEqual(r.payload,partial); XCTAssertEqual(r.revision,revision); XCTAssertEqual(p.fatigue,fatigue); XCTAssertEqual(s.revision,calendarRevision)
                XCTAssertEqual(try CareerMatchStore.annualAbilityXP(playerID:p.id,year:2026,in:c),0)
                XCTAssertEqual(try MatchAbilityExperience.kinds(role:p.roleRaw).map { try CareerTrainingStore.value(player:p,code:nil,kind:$0,in:c) },values)
                XCTAssertEqual(try PlayerPositionStore.profile(playerID:p.id,in:c)?.payload,positions)
                var expected = before; try expected.advance(.automatic)
                try CareerMatchStore.advance(player:p,state:s,record:r,revision:revision,input:.automatic,in:c)
                let actual=try r.snapshot()
                // Completion feedback belongs to the store; compare every engine/growth field after carrying that validated evidence.
                expected.projectFeedback=actual.projectFeedback
                XCTAssertEqual(actual,expected)
                let growth = try XCTUnwrap(expected.abilityExperience?.result)
                for award in growth.awards { XCTAssertEqual(try CareerTrainingStore.value(player:p,code:nil,kind:award.kind,in:c),award.after) }
                XCTAssertEqual(Dictionary(uniqueKeysWithValues:p.pitches.map { ($0.code,$0.mastery) }),pitches)
                XCTAssertEqual(try CareerMatchStore.annualAbilityXP(playerID:p.id,year:2026,in:c),growth.rawXP)
                return r.payload
            }
            try autoreleasepool {
                let container = try CareerStore.makeContainer(url:url),c = container.mainContext
                let p = try XCTUnwrap(c.fetch(FetchDescriptor<CareerPlayer>()).first), s = try XCTUnwrap(c.fetch(FetchDescriptor<CareerCalendarState>()).first)
                let r = try XCTUnwrap(c.fetch(FetchDescriptor<CareerMatchRecord>()).first)
                XCTAssertEqual(r.payload,completed)
                let original = try r.snapshot(), fatigue = p.fatigue
                XCTAssertEqual(try CareerMatchStore.start(player:p,state:s,in:c).payload,completed)
                XCTAssertThrowsError(try CareerMatchStore.advance(player:p,state:s,record:r,revision:r.revision,input:.automatic,in:c))
                XCTAssertEqual(p.fatigue,fatigue); XCTAssertEqual(r.payload,completed)
                try CalendarProgression.advanceDay(player:p,state:s,revision:s.revision,in:c)
                let next = try XCTUnwrap(s.fixtures(for:p,year:2026).first { $0.date.description > p.gameDate && $0.isAppearance(for:role) })
                p.gameDate = next.date.description; try c.save()
                try CalendarProgression.rest(player:p,state:s,revision:s.revision,in:c)
                let future = try CareerMatchStore.start(player:p,state:s,in:c).snapshot()
                XCTAssertEqual(future.abilityExperience?.before,Dictionary(uniqueKeysWithValues:try XCTUnwrap(original.abilityExperience?.result).awards.map { ($0.kind.rawValue,$0.after) }))
                XCTAssertEqual(future.abilityExperience?.annualBefore,original.abilityExperience?.result?.rawXP)
                XCTAssertEqual(future.mastery,original.mastery)
            }
        }
    }
    func testMatchGrowthOldPendingAndCompletedPayloadsAreNotRetrofitted() throws {
        let container = try CareerStore.makeContainer(inMemory:true),c = container.mainContext
        let (p,s) = try growthSetup(in:c), r = try ready(p,s,in:c)
        var legacy = try r.snapshot(); legacy.abilityExperience = nil
        r.payload = try JSONEncoder().encode(legacy); try c.save()
        let values = [p.contact,p.power,p.discipline], first = r.payload
        XCTAssertEqual(try CareerMatchStore.start(player:p,state:s,in:c).payload,first)
        try CareerMatchStore.advance(player:p,state:s,record:r,revision:r.revision,input:.automatic,in:c)
        let completed = r.payload
        XCTAssertNil(try r.snapshot().abilityExperience); XCTAssertEqual([p.contact,p.power,p.discipline],values)
        XCTAssertEqual(try CareerMatchStore.annualAbilityXP(playerID:p.id,year:2026,in:c),0)
        XCTAssertEqual(try CareerMatchStore.start(player:p,state:s,in:c).payload,completed)
    }
    func testMatchGrowthStaleValuesCorruptRewardAndHistoryAreRejected() throws {
        let container = try CareerStore.makeContainer(inMemory:true),c = container.mainContext
        let (p,s) = try growthSetup(in:c),r = try ready(p,s,in:c)
        let first = r.payload, original = p.contact
        p.contact += 1; try c.save()
        XCTAssertThrowsError(try CareerMatchStore.advance(player:p,state:s,record:r,revision:r.revision,input:.automatic,in:c))
        XCTAssertEqual(r.payload,first); XCTAssertFalse(r.completed)
        p.contact = original; try c.save()
        try CareerMatchStore.advance(player:p,state:s,record:r,revision:r.revision,input:.automatic,in:c)
        var corrupted = try r.snapshot(); corrupted.abilityExperience?.version = 99
        r.payload = try JSONEncoder().encode(corrupted); XCTAssertThrowsError(try r.snapshot()); c.rollback()
        XCTAssertThrowsError(try CareerMatchStore.annualAbilityXP(playerID:p.id,year:2026,records:[r,r]))
        XCTAssertEqual(try CareerMatchStore.annualAbilityXP(playerID:UUID(),year:2026,records:[r]),0)
        XCTAssertEqual(try CareerMatchStore.annualAbilityXP(playerID:p.id,year:2027,records:[r]),0)
    }
    func testMatchGrowthFullYearAppearanceIsolationAndNewYearBudget() throws {
        for role in PlayerRole.allCases {
            let container = try CareerStore.makeContainer(inMemory:true),c = container.mainContext
            let (p,s) = try growthSetup(role:role,in:c)
            let fixtures = try s.fixtures(for:p,year:2026)
            var appearances = 0, total = 0.0
            for fixture in fixtures {
                p.gameDate = fixture.date.description; try c.save()
                try CalendarProgression.rest(player:p,state:s,revision:s.revision,in:c)
                let r = try CareerMatchStore.start(player:p,state:s,in:c)
                XCTAssertEqual(try r.snapshot().abilityExperience?.annualBefore ?? total,total)
                do {
                    try CareerMatchStore.advance(player:p,state:s,record:r,revision:r.revision,input:.automatic,in:c)
                } catch {
                    let replay=XCTAttachment(data:r.payload,uniformTypeIdentifier:"public.json")
                    replay.name="Season growth failed input \(role.rawValue) \(fixture.date.description)"
                    replay.lifetime = .keepAlways;add(replay)
                    throw error
                }
                if fixture.isAppearance(for:role) {
                    appearances += 1
                    total = TrainingRules.round(total + (try XCTUnwrap(r.snapshot().abilityExperience?.result)).rawXP)
                } else { XCTAssertNil(try r.snapshot().abilityExperience); XCTAssertEqual(try r.snapshot().line,MatchLine()) }
                XCTAssertEqual(try CareerMatchStore.annualAbilityXP(playerID:p.id,year:2026,in:c),total)
            }
            XCTAssertEqual(appearances,role == .batter ? 30 : 6); XCTAssertLessThanOrEqual(total,78)
            p.gameDate = "2027-04-01"; try c.save()
            try CalendarProgression.rest(player:p,state:s,revision:s.revision,in:c)
            XCTAssertEqual(try CareerMatchStore.start(player:p,state:s,in:c).snapshot().abilityExperience?.annualBefore,0)
            XCTAssertEqual(try CareerMatchStore.annualAbilityXP(playerID:p.id,year:2026,in:c),total)
        }
    }
    func testMatchGrowthLeavesRNGOutcomesAndExistingPitchMasteriesUnchanged() throws {
        for role in ["batter","pitcher"] {
            for seed in 1...40 {
                var match = growthSample(role:role); match.completed = false; match.random = UInt64(seed)
                var legacy = match; legacy.abilityExperience = nil
                try match.advance(.automatic); try legacy.advance(.automatic)
                XCTAssertEqual(match.random,legacy.random); XCTAssertEqual(match.line,legacy.line)
                XCTAssertEqual(match.homeScore,legacy.homeScore); XCTAssertEqual(match.awayScore,legacy.awayScore)
                XCTAssertEqual(match.fatigueCost,legacy.fatigueCost); XCTAssertEqual(match.mastery,legacy.mastery)
                try match.abilityExperience?.validate(match:match)
            }
        }
    }
    func testExistingStoredMatchDoesNotAcquireBattedRuleAndFinalResultStillAppliesOnce() throws {
        for role in PlayerRole.allCases {
            let container=try CareerStore.makeContainer(inMemory:true),context=container.mainContext
            let (player,state)=try setup(role:role,in:context)
            let record=try ready(player,state,in:context),new=try record.snapshot()
            XCTAssertEqual(new.battedBallVersion,1)
            var old=CareerMatch(random:41,isHome:new.isHome,role:role.rawValue,appearance:true,
                contact:player.contact,power:player.power,discipline:player.discipline,mastery:new.mastery)
            old.controlVersion=2;old.trainingEffectsVersion=1;old.detailedFieldVersion=5
            old.fieldPlays=[];old.runnerProfiles=[nil,nil,nil];old.fieldStats=new.fieldStats;old.abilityStats=new.abilityStats
            old.pitching=MatchPitching(startingFatigue:player.fatigue);old.settle()
            record.payload=try JSONEncoder().encode(old);try context.save()
            let bytes=record.payload,fatigue=player.fatigue
            let loaded=try CareerMatchStore.start(player:player,state:state,in:context)
            XCTAssertEqual(loaded.payload,bytes);XCTAssertNil(try loaded.snapshot().battedBallVersion)
            var expected=old;try expected.advance(.automatic)
            try CareerMatchStore.advance(player:player,state:state,record:loaded,revision:loaded.revision,input:.automatic,in:context)
            expected.projectFeedback=MatchProjectFeedback(version:1,activityKey:loaded.key,date:loaded.gameDate,project:nil,clubName:nil,before:nil,after:nil)
            XCTAssertEqual(try loaded.snapshot(),expected)
            XCTAssertTrue(expected.fieldPlays!.allSatisfy {$0.battedBall == nil})
            XCTAssertEqual(player.fatigue,min(100,fatigue+expected.appliedFatigueCost))
            let finalBytes=loaded.payload,finalFatigue=player.fatigue
            XCTAssertThrowsError(try CareerMatchStore.advance(player:player,state:state,record:loaded,revision:loaded.revision,input:.automatic,in:context))
            XCTAssertEqual(loaded.payload,finalBytes);XCTAssertEqual(player.fatigue,finalFatigue)
        }
    }

    func testNPCSnapshotDiskReopenStartRollbackAndCompletionApplyOnlyOnce() throws {
        enum Failure:Error {case injected}
        for role in PlayerRole.allCases {
            let directory=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
            defer {try? FileManager.default.removeItem(at:directory)}
            let url=directory.appendingPathComponent("npc.store")
            let partial=try autoreleasepool {
                let container=try CareerStore.makeContainer(url:url),c=container.mainContext
                let (p,s)=try growthSetup(role:role,in:c)
                try CalendarProgression.rest(player:p,state:s,revision:s.revision,in:c)
                let revision=s.revision,fatigue=p.fatigue
                XCTAssertThrowsError(try CareerMatchStore.start(player:p,state:s,in:c,save:{_ in throw Failure.injected}))
                XCTAssertEqual(s.revision,revision);XCTAssertEqual(p.fatigue,fatigue)
                XCTAssertEqual(try c.fetchCount(FetchDescriptor<CareerMatchRecord>()),0)
                let row=try CareerMatchStore.start(player:p,state:s,in:c)
                let first=try row.snapshot(),npc=try XCTUnwrap(first.npcFielders)
                try npc.validate();XCTAssertEqual(npc.year,2026)
                XCTAssertEqual(npc.team(home:!first.isHome).teamID,row.opponentID)
                XCTAssertEqual(try CareerMatchStore.start(player:p,state:s,in:c).payload,row.payload)
                try CareerMatchStore.advance(player:p,state:s,record:row,revision:row.revision,input:role == .batter ? .watch:.pitch,
                    pitchCode:role == .pitcher ? "four-seam":nil,control:role == .pitcher ? ManualMatchInput(release:0.68):nil,in:c)
                XCTAssertEqual(try row.snapshot().npcFielders,npc);XCTAssertFalse(row.completed)
                return (row.payload,npc,p.fatigue)
            }
            try autoreleasepool {
                let container=try CareerStore.makeContainer(url:url),c=container.mainContext
                let p=try XCTUnwrap(c.fetch(FetchDescriptor<CareerPlayer>()).first)
                let s=try XCTUnwrap(c.fetch(FetchDescriptor<CareerCalendarState>()).first)
                let row=try XCTUnwrap(c.fetch(FetchDescriptor<CareerMatchRecord>()).first)
                XCTAssertEqual(row.payload,partial.0);XCTAssertEqual(try row.snapshot().npcFielders,partial.1)
                let before=row.payload,revision=s.revision
                XCTAssertThrowsError(try CareerMatchStore.advance(player:p,state:s,record:row,revision:row.revision,input:.automatic,in:c,save:{_ in throw Failure.injected}))
                XCTAssertEqual(row.payload,before);XCTAssertEqual(s.revision,revision);XCTAssertEqual(p.fatigue,partial.2)
                try CareerMatchStore.advance(player:p,state:s,record:row,revision:row.revision,input:.automatic,in:c)
                let final=row.payload,fatigue=p.fatigue
                XCTAssertTrue(row.completed);XCTAssertEqual(try row.snapshot().npcFielders,partial.1)
                XCTAssertThrowsError(try CareerMatchStore.advance(player:p,state:s,record:row,revision:row.revision,input:.automatic,in:c))
                XCTAssertEqual(row.payload,final);XCTAssertEqual(p.fatigue,fatigue)
                XCTAssertEqual(try CareerMatchStore.start(player:p,state:s,in:c).payload,final)
            }
        }
    }

    func testExistingNPCNilMatchIsNotBackfilledAndCorruptNPCIsNeverReset() throws {
        let container=try CareerStore.makeContainer(inMemory:true),c=container.mainContext
        let (p,s)=try growthSetup(in:c),row=try ready(p,s,in:c)
        var old=try row.snapshot();old.npcFielders=nil;old.pitchEvents=nil;old.running=nil;old.runnerManagement=nil;old.battingOrder=nil
        old.npcAttack=nil;old.playerRecords=nil;old.preparation=nil;old.inningScores=nil;old.pitchLog=nil;old.npcReadiness=nil
        // NPC 이전 저장에는 후속 명단·자격·공식 검토 원장도 없다.
        old.bench=nil;old.eligibility=nil;old.lineupSeasons=nil;old.officialReview=nil;old.specialRulesVersion=nil;old.appealRulesVersion=nil
        old.pitching?.version=1;old.pitching?.active=nil;old.pitching?.counts=nil;old.pitching?.exits=nil
        row.payload=try JSONEncoder().encode(old);try c.save()
        let original=row.payload
        XCTAssertEqual(try CareerMatchStore.start(player:p,state:s,in:c).payload,original)
        XCTAssertNil(try row.snapshot().npcFielders)
        try CareerMatchStore.advance(player:p,state:s,record:row,revision:row.revision,input:.automatic,in:c)
        XCTAssertNil(try row.snapshot().npcFielders)
        var corrupt=try row.snapshot()
        corrupt.npcFielders=MatchNPCFielders.make(year:2025,competition:"highschool",homeID:"a",awayID:"b")
        row.payload=try JSONEncoder().encode(corrupt);try c.save()
        let damaged=row.payload
        XCTAssertThrowsError(try row.snapshot())
        XCTAssertThrowsError(try CareerMatchStore.start(player:p,state:s,in:c))
        XCTAssertEqual(row.payload,damaged)
    }

    func testHomeRunDiskRecordPreservesDistanceAndCompletionOnlyAppliesOnce() throws {
        for role in PlayerRole.allCases {
            let directory=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
            defer {try? FileManager.default.removeItem(at:directory)}
            let url=directory.appendingPathComponent("home-run.store")
            let expected:CareerMatch=try autoreleasepool {
                let container=try CareerStore.makeContainer(url:url),context=container.mainContext
                let (player,state)=try setup(role:role,in:context),record=try ready(player,state,in:context)
                // Opening auto innings may already contain home runs. Explicitly model a legacy nil-display save.
                var legacy=try record.snapshot();legacy.homeRuns=nil
                var chosen:CareerMatch?
                for seed in UInt64(1)...64 {
                    var candidate=legacy;candidate.random=seed
                    var probe=candidate;try probe.advance(.automatic)
                    if !(probe.homeRuns ?? []).isEmpty {chosen=candidate;break}
                }
                legacy=try XCTUnwrap(chosen)
                record.payload=try JSONEncoder().encode(legacy);try context.save()
                let original=record.payload
                XCTAssertNil(try record.snapshot().homeRuns)
                XCTAssertEqual(try CareerMatchStore.start(player:player,state:state,in:context).payload,original)
                try CareerMatchStore.advance(player:player,state:state,record:record,revision:record.revision,input:.automatic,in:context)
                let final=try record.snapshot();XCTAssertFalse((final.homeRuns ?? []).isEmpty)
                return final
            }
            let container=try CareerStore.makeContainer(url:url),context=container.mainContext
            let player=try XCTUnwrap(context.fetch(FetchDescriptor<CareerPlayer>()).first)
            let state=try XCTUnwrap(context.fetch(FetchDescriptor<CareerCalendarState>()).first)
            let record=try CareerMatchStore.start(player:player,state:state,in:context)
            XCTAssertEqual(try record.snapshot(),expected)
            XCTAssertEqual(try record.snapshot().homeRuns?.map(\.distance),expected.homeRuns?.map(\.distance))
            let before=(record.payload,player.fatigue,state.revision)
            XCTAssertThrowsError(try CareerMatchStore.advance(player:player,state:state,record:record,revision:record.revision,input:.automatic,in:context))
            XCTAssertEqual(record.payload,before.0);XCTAssertEqual(player.fatigue,before.1);XCTAssertEqual(state.revision,before.2)
        }
    }

    func testWalkOffGrandSlamFromActualPitchSavesBothDecisiveConditions() throws {
        var match = try pitchThatAllowsHomeRun(half: 17, home: 1, away: 2, runners: 3)
        let homeRun = try XCTUnwrap(match.homeRuns?.first)
        XCTAssertFalse(homeRun.batter.own)
        XCTAssertEqual(homeRun.scoreBefore, .init(home: 1, away: 2))
        XCTAssertEqual(homeRun.runs, 4)
        XCTAssertTrue(homeRun.isWalkOff)
        XCTAssertTrue(homeRun.isGoAhead)
        XCTAssertEqual(homeRun.celebrationKind, .walkOff)
        XCTAssertEqual(homeRun.celebrationKind.title, "WALK-OFF HOME RUN")
        XCTAssertEqual(homeRun.resultTitle, "GRAND SLAM")
        XCTAssertEqual(match.teamScore, 2)
        XCTAssertEqual(match.opponentScore, 5)
        XCTAssertEqual(match.line.runsAllowed, 4)
        XCTAssertTrue(match.completed)
        try match.validateHomeRuns()

        let data = try JSONEncoder().encode(match)
        let restored = try JSONDecoder().decode(CareerMatch.self, from: data)
        let row = try XCTUnwrap(MatchHighlights(match: restored).rows(for: .homeRun).first)
        XCTAssertEqual(row.play, .homeRun(homeRun))
        XCTAssertEqual(row.title, "GRAND SLAM")
        XCTAssertEqual(row.detail, "홈팀 · \(homeRun.distance)m")
        XCTAssertEqual(row.tags, ["홈런", "끝내기", "역전"])
        XCTAssertThrowsError(try match.advance(.pitch, pitchCode: "four-seam"))
        XCTAssertEqual(match, restored)
    }

    func testHomeRunCelebrationUsesLeadChangeAndBattingSide() throws {
        let scenarios: [(half: Int, home: Int, away: Int, runners: Int, kind: MatchHomeRun.CelebrationKind, ends: Bool)] = [
            (17, 2, 2, 0, .walkOff, true),
            (17, 1, 2, 0, .standard, false),
            (16, 1, 0, 1, .goAhead, false),
            (3, 0, 1, 3, .goAhead, false),
            (3, 2, 1, 3, .grandSlam, false),
            (3, 1, 1, 0, .standard, false),
        ]
        for scenario in scenarios {
            let match = try pitchThatAllowsHomeRun(half: scenario.half, home: scenario.home, away: scenario.away, runners: scenario.runners)
            let homeRun = try XCTUnwrap(match.homeRuns?.first)
            XCTAssertEqual(homeRun.celebrationKind, scenario.kind)
            XCTAssertEqual(match.completed, scenario.ends)
            XCTAssertEqual(match.opponentScore, (scenario.half.isMultiple(of: 2) ? scenario.away : scenario.home) + homeRun.runs)
        }
    }

    func testLegacyHomeRunDecodesWithoutScoreAndRetainsGrandSlamPresentation() throws {
        let match = try pitchThatAllowsHomeRun(half: 17, home: 1, away: 2, runners: 3)
        let homeRun = try XCTUnwrap(match.homeRuns?.first)
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(homeRun)) as? [String: Any])
        XCTAssertNotNil(legacy.removeValue(forKey: "scoreBefore"))
        let restored = try JSONDecoder().decode(MatchHomeRun.self, from: JSONSerialization.data(withJSONObject: legacy))
        try restored.validate()
        XCTAssertNil(restored.scoreBefore)
        XCTAssertEqual(restored.celebrationKind, .grandSlam)
        XCTAssertEqual(restored.resultTitle, homeRun.resultTitle)
        XCTAssertEqual(restored.resultDistance, homeRun.resultDistance)
    }

    private func pitchThatAllowsHomeRun(half: Int, home: Int, away: Int, runners: Int) throws -> CareerMatch {
        // This saved RNG seed produces contact and a home run on a centered pitch.
        var match = CareerMatch(random: 128, isHome: half.isMultiple(of: 2), role: "pitcher", appearance: true,
                                contact: 60, power: 60, discipline: 60, mastery: ["four-seam": 60])
        match.half = half
        match.homeScore = home
        match.awayScore = away
        match.bases = (0..<3).map { $0 < runners }
        try match.advance(.pitch, pitchCode: "four-seam", control: .init(release: ManualMatchRules.releaseCenter,
                                                                        pitchTarget: .init(x: 0.5, y: 0.5)))
        XCTAssertEqual(match.lastManual?.outcome, "홈런")
        return match
    }

    func testV178HighlightsMergeNumericTimelineWithoutDuplicatePlateAppearances() throws {
        let ownBatter = FieldRunnerProfile(speed: 60, own: true)
        let runner = FieldRunnerProfile(speed: 60)
        let solo = MatchHomeRun(half: 2, order: 10, seed: 91, power: 70, quality: 0.8,
                                directionOffset: 0, before: [nil, nil, nil], batter: runner,
                                defenderSpeeds: Array(repeating: 60, count: 9))
        let grandSlam = MatchHomeRun(half: 3, order: 11, seed: 21, power: 70, quality: 0.8,
                                     directionOffset: 0, before: [runner, runner, runner], batter: ownBatter,
                                     defenderSpeeds: Array(repeating: 60, count: 9))
        let early = highlightGroundBall(half: 2, order: 2)
        let tiedPlate = highlightGroundBall(half: 2, order: 10)
        let late = highlightGroundBall(half: 10, order: 16)
        var match = highlightMatch()
        match.homeRuns = [grandSlam, solo, solo]
        match.fieldPlays = [late, tiedPlate, early, early]
        let before = match

        let highlights = MatchHighlights(match: match, homeName: "서울북악고", awayName: "성남문현고")
        XCTAssertEqual(highlights.rows.map(\.id), ["2:2", "2:10", "3:11", "10:16"])
        XCTAssertEqual(highlights.rows.map(\.inningLabel), ["2회 초", "2회 초", "2회 말", "6회 초"])
        XCTAssertEqual(highlights.rows(for: .all), highlights.rows)
        XCTAssertEqual(highlights.rows(for: .homeRun).map(\.play), [.homeRun(solo), .homeRun(grandSlam)])
        XCTAssertEqual(highlights.rows(for: .field).map(\.play), [.field(early), .field(late)])
        XCTAssertEqual(highlights.homeRunCount, 2)
        XCTAssertEqual(highlights.fieldCount, 2)
        let homeRuns = highlights.rows(for: .homeRun)
        XCTAssertEqual(homeRuns[0].detail, "성남문현고 · \(solo.distance)m")
        XCTAssertEqual(homeRuns[1].detail, "서울북악고 · \(grandSlam.distance)m")
        XCTAssertEqual(homeRuns[0].title, "SOLO HOME RUN")
        XCTAssertEqual(homeRuns[1].title, "GRAND SLAM")
        XCTAssertEqual(homeRuns[1].tags, ["홈런", "내 타석"])
        XCTAssertEqual(match, before)
    }

    func testV178HighlightsKeepOneFieldRowWithRecordedOutcomeAndTags() throws {
        let failed = highlightGroundBall(half: 3, order: 9, batterSpeed: 100)
        let succeeded = highlightGroundBall(half: 3, order: 10, batterSpeed: 0)
        XCTAssertFalse(try XCTUnwrap(failed.secondThrow).out)
        XCTAssertTrue(try XCTUnwrap(succeeded.secondThrow).out)
        let relayStats = MatchFieldStats(version: 3, speed: 60, defense: 60, arm: 60,
                                         position: "2B", activeTraits: [], positionMastery: 100)
        let fly = DetailedFieldRules.resolveFly(
            half: 8, order: 22, landing: FieldPoint(x: 0, y: 100), flight: 7,
            runners: [nil, nil, FieldRunnerProfile(speed: 100)], batter: FieldRunnerProfile(speed: 60),
            outs: 0, stats: relayStats, defending: true, ownBatter: false, relayEnabled: true
        )
        XCTAssertNotNil(fly.relay)
        var draws = Array(repeating: 0.999999, count: 7)
        draws[0] = 0
        let clean = highlightGroundBall(half: 7, order: 19)
        let error = FieldMisplayRules.applying(to: clean, stats: relayStats, defending: true, draws: draws)
        XCTAssertNotNil(error.misplay)
        var match = highlightMatch()
        match.fieldPlays = [fly, failed, succeeded, error]

        let highlights = MatchHighlights(match: match)
        XCTAssertEqual(highlights.rows.count, 4)
        let miss = try XCTUnwrap(highlights.rows.first)
        XCTAssertEqual(miss.title, "병살 무산")
        XCTAssertTrue(miss.tags.contains("병살 시도"))
        XCTAssertEqual(miss.detail, "2루 아웃 → 1루 세이프 · 아웃 1개")
        let success = highlights.rows[1]
        XCTAssertEqual(success.title, "병살 성공")
        XCTAssertEqual(success.detail, "2루 아웃 → 1루 아웃 · 아웃 2개")
        XCTAssertTrue(highlights.rows[2].tags.contains("실책"))
        let tagUp = try XCTUnwrap(highlights.rows.last)
        XCTAssertEqual(tagUp.title, "뜬공 포구 · 태그업")
        XCTAssertTrue(Set(["뜬공", "중계 송구", "태그업"]).isSubset(of: Set(tagUp.tags)))
        XCTAssertEqual(tagUp.play, .field(fly))
    }

    func testV178HighlightsDoNotInventClipsForLegacyOrUnfinishedGames() {
        var match = highlightMatch()
        XCTAssertTrue(MatchHighlights(match: match).rows.isEmpty)
        match.homeRuns = []
        match.fieldPlays = []
        XCTAssertTrue(MatchHighlights(match: match).rows.isEmpty)
        match.completed = false
        match.fieldPlays = [highlightGroundBall(half: 1, order: 1)]
        XCTAssertTrue(MatchHighlights(match: match).rows.isEmpty)
    }

    private func highlightMatch() -> CareerMatch {
        var match = CareerMatch(random: 42, isHome: true, role: "batter", appearance: true,
                                contact: 60, power: 60, discipline: 60, mastery: [:])
        match.completed = true
        return match
    }

    private func highlightGroundBall(half: Int, order: Int, batterSpeed: Double = 60) -> MatchDetailedPlay {
        DetailedFieldRules.resolve(
            half: half, order: order, landing: FieldPoint(x: -14, y: 35), flight: 1,
            runners: [FieldRunnerProfile(speed: 60), nil, nil], batter: FieldRunnerProfile(speed: batterSpeed),
            outs: 0, stats: MatchFieldStats(version: 3, speed: 60, defense: 60, arm: 60,
                                            position: "SS", activeTraits: [], positionMastery: 60),
            defending: true, ownBatter: false, doublePlayEnabled: true, groundBall: true
        )
    }

}

extension CareerMatchTests {
    func testV52DirectPlayerInputsFinishBothRolesWithResumeRollbackAndOneReward() throws {
        enum Injected: Error { case save }
        for role in PlayerRole.allCases {
            let container=try CareerStore.makeContainer(inMemory:true),context=container.mainContext
            let (player,state)=try setup(role:role,in:context),row=try ready(player,state,in:context)
            let initialFatigue=player.fatigue
            var inputs=0,manualInputs=0,checkedFailure=false
            while !row.completed && inputs<250 {
                let snapshot=try row.snapshot()
                if snapshot.canPrepareRunning {
                    _ = try CareerMatchStore.running(player:player,state:state,record:row,revision:row.revision,in:context)
                    inputs += 1;continue
                }
                let manual=role == .batter || snapshot.ownPitcherActive
                let input:MatchInput=manual ? (role == .batter ? .swing:.pitch):.automatic
                let code=role == .pitcher && manual ? player.pitches.sorted {$0.order<$1.order}.first?.code:nil
                let control:ManualMatchInput?=manual ? (role == .batter ? ManualMatchInput(x:0.5,y:0.5,timing:MatchDelivery.contactPhase):ManualMatchInput(release:0.68)):nil
                let before=(row.payload,row.revision,player.fatigue,state.revision)
                if inputs >= 2 && !checkedFailure {
                    XCTAssertThrowsError(try CareerMatchStore.advance(player:player,state:state,record:row,revision:row.revision,input:input,pitchCode:code,control:control,in:context,save:{_ in throw Injected.save}))
                    XCTAssertEqual(row.payload,before.0);XCTAssertEqual(row.revision,before.1);XCTAssertEqual(player.fatigue,before.2);XCTAssertEqual(state.revision,before.3);checkedFailure=true
                }
                XCTAssertEqual(try CareerMatchStore.start(player:player,state:state,in:context).payload,before.0)
                do {
                    try CareerMatchStore.advance(player:player,state:state,record:row,revision:row.revision,input:input,pitchCode:code,control:control,in:context)
                } catch {
                    let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
                    var candidate = snapshot; try candidate.advance(input, pitchCode: code, control: control)
                    for (label, value) in [("before", snapshot), ("after", candidate)] {
                        let attachment = XCTAttachment(data: try encoder.encode(value), uniformTypeIdentifier: "public.json")
                        attachment.name = "V52 direct input \(role.rawValue) \(inputs) \(label)"
                        attachment.lifetime = .keepAlways; add(attachment)
                    }
                    throw error
                }
                inputs += 1;if manual {manualInputs += 1}
            }
            XCTAssertTrue(row.completed);XCTAssertGreaterThan(manualInputs,2);XCTAssertTrue(checkedFailure)
            let final=try row.snapshot(),before=(row.payload,player.fatigue,state.revision)
            XCTAssertEqual(final.controlVersion,2)
            XCTAssertEqual(player.fatigue,min(100,initialFatigue+final.appliedFatigueCost))
            XCTAssertEqual(try CareerMatchStore.start(player:player,state:state,in:context).payload,before.0)
            XCTAssertThrowsError(try CareerMatchStore.advance(player:player,state:state,record:row,revision:row.revision,input:.automatic,in:context))
            XCTAssertEqual(row.payload,before.0);XCTAssertEqual(player.fatigue,before.1);XCTAssertEqual(state.revision,before.2)
            XCTAssertEqual(try context.fetchCount(FetchDescriptor<CareerMatchRecord>()),1)
            try CalendarProgression.advanceDay(player:player,state:state,revision:state.revision,in:context)
            XCTAssertEqual(player.gameDate,"2026-04-02")
        }
    }
}


extension CareerMatchTests {
    @MainActor func testV102UniformPalettePreservesAppearancePayloadAndMotionCache() throws {
        let original = PlayerAppearance(skin: 2, hair: 1, kit: 4, hairStyle: 2, expression: 1, schoolKitID: "hs-ref-001", creationVersion: 1)
        let encoder = JSONEncoder(); encoder.outputFormatting = .sortedKeys
        let payload = try encoder.encode(original)
        let school = original.wearing(teamID: "hs-ref-001")
        let club = original.wearing(teamID: "dev-harbors")
        XCTAssertEqual(school.uniformColor, 0x953e3f)
        XCTAssertEqual(club.uniformColor, 0x358c85)
        XCTAssertEqual(club.uniformColor, original.wearing(teamID: "pro-harbors").uniformColor)
        for id in CareerTeamDirectory.japaneseFirstIDs + CareerTeamDirectory.americanFirstIDs + CareerTeamDirectory.americanDevelopmentIDs {
            XCTAssertNotNil(GameUniformPalette.color(teamID: id), id)
        }
        for school in try SchoolCatalog.load() { XCTAssertNotNil(GameUniformPalette.color(teamID: school.id), school.id) }
        XCTAssertEqual(original.wearing(teamID: "college-0").uniformColor, PlayerAppearance.kitColors[4])
        XCTAssertEqual(try encoder.encode(school), payload)
        XCTAssertEqual(try encoder.encode(club), payload)
        XCTAssertEqual(try JSONDecoder().decode(PlayerAppearance.self, from: payload), original)
        XCTAssertNil(try JSONDecoder().decode(PlayerAppearance.self, from: payload).uniformTeamID)
        for role in PlayerRole.allCases {
            for hand in ["left", "right"] {
                let a = PlayerMotionArt.textures(role: role, appearance: school, number: 27, hand: hand)
                let b = PlayerMotionArt.textures(role: role, appearance: club, number: 27, hand: hand)
                XCTAssertEqual(a.count, 6); XCTAssertEqual(b.count, 6)
                XCTAssertFalse(a[0] === b[0], "Different teams must not share cached colors")
                XCTAssertTrue(a[0] === PlayerMotionArt.textures(role: role, appearance: school, number: 27, hand: hand)[0])
                for frame in 0..<6 {
                    let schoolImage = try XCTUnwrap(PlayerMotionArt.image(role: role, frame: frame, appearance: school, number: 27, hand: hand))
                    let clubImage = try XCTUnwrap(PlayerMotionArt.image(role: role, frame: frame, appearance: club, number: 27, hand: hand))
                    XCTAssertNotEqual(schoolImage.pngData(), clubImage.pngData())
                    XCTAssertNotEqual(clubImage.pngData(), PlayerMotionArt.image(role: role, frame: frame, appearance: club, number: 81, hand: hand)?.pngData())
                    if frame == 0 && hand == "right" {
                        for (label, image) in [("school", schoolImage), ("club", clubImage)] {
                            let attachment = XCTAttachment(image: image)
                            attachment.name = "V102-uniform-" + role.rawValue + "-" + label + "-27"
                            attachment.lifetime = .keepAlways; add(attachment)
                        }
                    }
                }
            }
        }
    }
}

extension CareerMatchTests {
    func testV104DecisionLeadChangesInheritedRunnerAndStarterMinimum() throws {
        func team(_ name: String) -> MatchTeamRecords {
            MatchTeamRecords(teamID:name,lineup:[],batting:[],pitching:[
                MatchPitchingRecord(id:name+"-starter",role:"starter",counts:MatchPitchingCounts(pitches:70,outs:15)),
                MatchPitchingRecord(id:name+"-relief",role:"relief",counts:MatchPitchingCounts(pitches:20,outs:12))])
        }
        var records=MatchPlayerRecords(careerID:UUID(),fixtureID:"fixture",year:2026,competition:"highschool",home:team("h"),away:team("a"))
        var d=MatchPitcherDecision()
        d.observe(home:1,away:0,battingHome:true,pitcher:"h-starter",responsible:["a-starter"])
        XCTAssertEqual(d.candidates(records:records).0,"h-starter")
        d.observe(home:1,away:1,battingHome:false,pitcher:"a-starter",responsible:["h-starter"])
        XCTAssertNil(d.candidates(records:records).0)
        d.observe(home:1,away:3,battingHome:false,pitcher:"a-relief",responsible:["h-starter","h-relief"])
        XCTAssertEqual(d.candidates(records:records).0,"a-relief")
        XCTAssertEqual(d.candidates(records:records).1,"h-starter","Go-ahead inherited runner belongs to the removed pitcher")
        d.observe(home:4,away:3,battingHome:true,pitcher:"h-starter",responsible:["a-starter","a-starter","a-relief"])
        XCTAssertEqual(d.candidates(records:records).1,"a-relief","The third run is the go-ahead run")
        records.home.pitching[0].counts.outs=14
        XCTAssertEqual(d.candidates(records:records).0,"h-relief")
        d.finish(records:records);let settled=d;d.finish(records:records);XCTAssertEqual(d,settled)
    }
    func testV104NewMatchesBothRolesPreserveJudgmentResumeAndSingleResult() throws {
        for role in PlayerRole.allCases {
            let memory=try CareerStore.makeContainer(inMemory:true),context=memory.mainContext
            let (player,state)=try setup(role:role,in:context)
            let row=try ready(player,state,in:context)
            let start=try row.snapshot();XCTAssertNotNil(start.playerRecords?.decisions)
            var observed=start,legacy=start;legacy.playerRecords?.decisions=nil
            try observed.advance(.automatic);try legacy.advance(.automatic)
            XCTAssertTrue(observed.playerRecords?.decisions?.settled == true)
            var compare=observed;compare.playerRecords?.decisions=nil;XCTAssertEqual(compare,legacy)
            let decoded=try JSONDecoder().decode(CareerMatch.self,from:JSONEncoder().encode(observed))
            XCTAssertEqual(decoded,observed)
            try observed.playerRecords?.validate(match:observed)
            let oldPayload=row.payload
            XCTAssertThrowsError(try CareerMatchStore.advance(player:player,state:state,record:row,revision:row.revision,input:.automatic,in:context,save:{_ in throw MatchError.stale}))
            XCTAssertEqual(row.payload,oldPayload)
            try CareerMatchStore.advance(player:player,state:state,record:row,revision:row.revision,input:.automatic,in:context)
            let result=row.payload,fatigue=player.fatigue
            let first=try CareerMatchStore.seasonPlayerRecords(playerID:player.id,year:2026,competition:"highschool",in:context)
            let second=try CareerMatchStore.seasonPlayerRecords(playerID:player.id,year:2026,competition:"highschool",in:context)
            XCTAssertEqual(first,second);XCTAssertEqual(first.unscoredDecisionGames,0)
            XCTAssertEqual(first.players.reduce(0){$0+$1.wins},observed.homeScore == observed.awayScore ? 0:1)
            XCTAssertEqual(first.players.reduce(0){$0+$1.losses},observed.homeScore == observed.awayScore ? 0:1)
            XCTAssertThrowsError(try CareerMatchStore.advance(player:player,state:state,record:row,revision:row.revision,input:.automatic,in:context))
            XCTAssertEqual(row.payload,result);XCTAssertEqual(player.fatigue,fatigue)
        }
    }
    func testV104AutomaticGamesDecisionsAndCoverageGate() throws {
        let memory=try CareerStore.makeContainer(inMemory:true),c=memory.mainContext
        let (player,state)=try setup(in:c)
        let dates=Set(try state.fixtures(for:player,year:2026).prefix(4).map(\.date)).sorted()
        for date in dates {
            player.gameDate=date.description;try c.save()
            try AutomaticLeagueStore.completeDay(player:player,state:state,date:date,in:c)
        }
        let rows=try AutomaticLeagueStore.records(playerID:player.id,year:2026,in:c)
        XCTAssertFalse(rows.isEmpty)
        for row in rows {
            let game=try row.snapshot();try game.playerRecords?.validate(match:game)
            XCTAssertTrue(game.playerRecords?.decisions?.settled == true)
        }
        let ledger=try CareerMatchStore.seasonPlayerRecords(playerID:player.id,year:2026,competition:"highschool",in:c)
        XCTAssertEqual(ledger.unscoredDecisionGames,0)
        let repeated=try CareerMatchStore.seasonPlayerRecords(playerID:player.id,year:2026,competition:"highschool",records:[],automatic:rows+rows)
        XCTAssertEqual(ledger,repeated)
        var sample=ledger;sample.unscoredDecisionGames=1
        XCTAssertFalse(LeagueHonorRules.leaders(sample).contains {$0.kind == .wins})
        var old=try XCTUnwrap(rows.first).snapshot();old.playerRecords?.decisions=nil
        try old.playerRecords?.validate(match:old)
        let data=try JSONEncoder().encode(old)
        XCTAssertNil(try JSONDecoder().decode(CareerMatch.self,from:data).playerRecords?.decisions)
    }
    @MainActor func testV104UniformCatalogAllTeamsAndStablePreviewNoSaveMutation() throws {
        for school in try SchoolCatalog.load() {XCTAssertNotNil(GameUniformStyles.find(school.id))}
        for league in ["kbo","npb","mlb"] {for index in 0..<10 {XCTAssertNotNil(GameUniformStyles.find("\(league)-\(index)"))}}
        let a=PlayerAppearance(skin:2,hair:1,kit:4,hairStyle:2,expression:1,schoolKitID:"hs-ref-001",creationVersion:1)
        let encoder=JSONEncoder();encoder.outputFormatting = .sortedKeys
        let before=try encoder.encode(a)
        for role in PlayerRole.allCases {for hand in ["left","right"] {for frame in 0..<6 {
            let image=try XCTUnwrap(PlayerMotionArt.image(role:role,frame:frame,appearance:a,number:27,hand:hand))
            XCTAssertEqual(image.size.width,512)
            if hand == "right",frame == 0 {
                let attachment=XCTAttachment(image:image);attachment.name="V104-\(role.rawValue)-kit";attachment.lifetime = .keepAlways;add(attachment)
            }
        }}}
        XCTAssertEqual(try encoder.encode(a),before)
        XCTAssertEqual(try encoder.encode(a.wearing(teamID:"kbo-0",away:true)),before)
        XCTAssertNotEqual(GameUniformStyles.find("kbo-0")?.id,GameUniformStyles.find("kbo-0",away:true)?.id)
        XCTAssertNil(GameUniformStyles.find("unknown-team"))
        let school=try XCTUnwrap(GameUniformStyles.find("hs-ref-001"))
        XCTAssertTrue(school.mark.enumerated().contains {$0.offset%4 == 3 && $0.element > 0})
        XCTAssertNotEqual(school.shirt(x:0.5,y:0.1),school.shirt(x:0.5,y:0.8))
    }

    func testV148ProUniformsHaveDistinctHomeAndAwayConstruction() throws {
        let clubs = ClubIdentity.all
        XCTAssertEqual(clubs.count, 40)
        var constructions = Set<[String]>()
        for club in clubs {
            let home = try XCTUnwrap(GameUniformStyles.find(club.id))
            let away = try XCTUnwrap(GameUniformStyles.find(club.id, away: true))
            XCTAssertNotEqual(home.body, away.body, club.id)
            XCTAssertEqual(home.mark, away.mark, club.id)
            for kit in [home, away] {
                let design = try XCTUnwrap(kit.pro, kit.id)
                XCTAssertFalse(design.label.isEmpty, kit.id)
                XCTAssertTrue(constructions.insert([design.cut.rawValue, design.cuff.rawValue,
                    design.pantsStyle.rawValue, design.legStripe.rawValue, design.sockStyle.rawValue]).inserted, kit.id)
            }
        }
        XCTAssertEqual(constructions.count, 80)
        XCTAssertNil(GameUniformStyles.find("hs-ref-001")?.pro)

        let seoul = try XCTUnwrap(GameUniformStyles.find("kbo-3"))
        XCTAssertEqual(seoul.pro?.cut, .vest)
        XCTAssertEqual(GameUniformStyles.find("kbo-3", away: true)?.pro?.cut, .orbit)
        let gales = try XCTUnwrap(GameUniformStyles.find("npb-13"))
        XCTAssertEqual(gales.shirt(x: 0.1, y: 0.28), gales.sleeves)
        XCTAssertEqual(gales.shirt(x: 0.9, y: 0.28, back: true), gales.sleeves)
        XCTAssertEqual(gales.shirt(x: 0.9, y: 0.28), gales.body)
        XCTAssertEqual(gales.leg(base: gales.pants, x: 0.07, y: 0.5), gales.trim)
        XCTAssertEqual(gales.leg(base: gales.pants, x: 0.93, y: 0.5, back: true), gales.trim)
        let portland = try XCTUnwrap(GameUniformStyles.find("mlb-12"))
        XCTAssertEqual(portland.pro?.pantsStyle, .knicker)
        XCTAssertEqual(portland.pro?.sockStyle, .stirrup)
        XCTAssertNotEqual(portland.sock(base: portland.socks, y: 0.2), portland.sock(base: portland.socks, y: 0.33))
    }

    func testV148RepresentativeUniformsRenderBothSidesInClubDirectory() throws {
        for id in ["kbo-3", "npb-13", "mlb-12"] {
            let club = try XCTUnwrap(ClubIdentity.resolve(id: id))
            let home = try XCTUnwrap(ClubUniformArtwork.renderedPreview(club: club, away: false))
            let away = try XCTUnwrap(ClubUniformArtwork.renderedPreview(club: club, away: true))
            XCTAssertNotEqual(home.label, away.label)
            XCTAssertNotEqual(home.image.pngData(), away.image.pngData())
            for (side, preview) in [("home", home), ("away", away)] {
                XCTAssertEqual(preview.image.size, CGSize(width: 768, height: 512))
                let attachment = XCTAttachment(image: preview.image)
                attachment.name = "V148-\(id)-\(side)"
                attachment.lifetime = .keepAlways
                add(attachment)
            }
        }
    }

    func testV148UniformChangePreservesPlayerEdgesAcrossLiveAndFieldRenders() throws {
        let home = PlayerAppearance().wearing(teamID: "npb-13")
        let away = home.wearing(teamID: "npb-13", away: true)
        let field = try XCTUnwrap(FieldRasterArt.samples(FieldSpriteMotion(facing: .south, stage: .ready), kind: "fielder", left: false).first)
        let renderers: [(String, (PlayerAppearance) -> UIImage?)] = [
            ("batter", { PlayerMotionArt.image(role: .batter, frame: 0, appearance: $0, number: 27, hand: "right") }),
            ("opponent-batter", { OpponentMotionArt.image("opponent-batter-v116", frame: 2, columns: 3, rows: 2, kit: $0.uniformColor, style: $0.uniformStyle) }),
            ("fielder", { FieldRasterArt.image(field, kit: $0.uniformColor, skin: 0xefbe91, hair: 0x263b48, number: 27, back: false, style: $0.uniformStyle) })
        ]
        for (role, render) in renderers {
            let first = try XCTUnwrap(render(home)?.cgImage, role)
            let second = try XCTUnwrap(render(away)?.cgImage, role)
            let lhs = try XCTUnwrap(first.dataProvider?.data, role) as Data
            let rhs = try XCTUnwrap(second.dataProvider?.data, role) as Data
            XCTAssertEqual(first.bytesPerRow, second.bytesPerRow, role)
            XCTAssertEqual(lhs.count, rhs.count, role)
            XCTAssertNotEqual(lhs, rhs, role)
            XCTAssertEqual(stride(from: 3, to: lhs.count, by: 4).map { lhs[$0] },
                           stride(from: 3, to: rhs.count, by: 4).map { rhs[$0] }, role)
        }
    }

    func testV111BusyAudioQueueNeverBlocksGameThread() async throws {
        let queue = DispatchQueue(label: "test.audio.busy")
        let gate = DispatchSemaphore(value: 0)
        queue.async { _ = gate.wait(timeout: .now() + 2) }
        let output = GameAudioOutput(queue: queue)
        let start = ProcessInfo.processInfo.systemUptime
        output.prepare()
        output.play(.catchBall, volume: 0)
        output.announce(.strike, volume: 0)
        output.updateVolume(0)
        output.stopVoice()
        output.stop(invalidateSession: true)
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        gate.signal()
        XCTAssertLessThan(elapsed, 0.05, "Audio backend congestion must not hold the game thread")
        print("V111 audio enqueue elapsed: \(elapsed * 1000) ms")
        await withCheckedContinuation { continuation in queue.async { continuation.resume() } }
    }

    func testV110BundledRecordingsDecodeAndKeepHeadroomAndAttribution() throws {
        let waves=try GameRecording.allCases.map {try XCTUnwrap($0.data())}
        XCTAssertEqual(Set(waves).count,6)
        for (index,wave) in waves.enumerated() {
            XCTAssertEqual(wave.prefix(4),Data("RIFF".utf8));XCTAssertEqual(wave.subdata(in:8..<12),Data("WAVE".utf8))
            XCTAssertTrue((30000...500000).contains(wave.count))
            XCTAssertEqual(wave,GameRecording.allCases[index].data())
            let player = try AVAudioPlayer(data: wave)
            XCTAssertEqual(player.numberOfChannels, 1)
            XCTAssertTrue((0.3...4.9).contains(player.duration))
            let samples = stride(from: 44, to: wave.count, by: 2).map { offset in
                Double(Int16(bitPattern: UInt16(wave[offset]) | UInt16(wave[offset + 1]) << 8)) / 32768
            }
            XCTAssertLessThan(samples.map(abs).max() ?? 1, 0.91, "Avoid clipped transients")
            XCTAssertLessThan(abs(samples.last ?? 1), 0.002, "End without a discontinuity")
            XCTAssertGreaterThan(samples.map(abs).max() ?? 0, 0.7, "Do not ship a quiet/empty sample")
        }
        let credits=try XCTUnwrap(SupportInformation.audioLicense())
        for text in ["CGEffex","keus92","FoolBoyMedia","Mike Koenig","CC BY 3.0","CC BY 4.0","CC0 1.0","soundbible.com","freesound.org"] {XCTAssertTrue(credits.contains(text))}
        XCTAssertEqual(GameSoundPCM.confirmation(),GameSoundPCM.confirmation())
        XCTAssertEqual(GameSound.volume(nil),0.9,accuracy:0.001)
        XCTAssertEqual(GameSound.volume(-1),0);XCTAssertEqual(GameSound.volume(2),1)
        XCTAssertEqual(GameSound.volume(.nan),0.9,accuracy:0.001)
        XCTAssertEqual(UmpireCall.strikeout.recording,.out);XCTAssertEqual(UmpireCall.walk.recording,.ball)
        XCTAssertNil(UmpireCall.resolvedField(outsAdded:0))
        XCTAssertEqual(UmpireCall.resolvedField(outsAdded:1),.out)
        XCTAssertEqual(UmpireCall.resolvedField(outsAdded:2),.out)
    }
    func testV109UmpireCallsUseOnlyFinalSavedOutcome() {
        for outcome in ["루킹 스트라이크", "헛스윙"] {
            XCTAssertEqual(UmpireCall(outcome: outcome), .strike)
        }
        XCTAssertEqual(UmpireCall(outcome: "볼"), .ball)
        XCTAssertEqual(UmpireCall(outcome: "삼진"), .strikeout)
        XCTAssertEqual(UmpireCall(outcome: "볼넷"), .walk)
        XCTAssertNotEqual(UmpireCall(outcome: "삼진"), .strike)
        XCTAssertNotEqual(UmpireCall(outcome: "볼넷"), .ball)
        for outcome in ["", "파울", "안타", "홈런", "범타", "병살", "실책", "진행 중"] {
            XCTAssertNil(UmpireCall(outcome: outcome), outcome)
        }
    }
}

extension CareerMatchTests {
    func testV249NewBothTeamSnapshotsRollbackReopenAndCompleteOnlyOnce() throws {
        for role in PlayerRole.allCases {
            let container = try CareerStore.makeContainer(inMemory: true), context = container.mainContext
            let (player, state) = try setup(role: role, in: context)
            try CalendarProgression.rest(player: player, state: state, revision: state.revision, in: context)
            let record = try CareerMatchStore.start(player: player, state: state, in: context)
            let original = try record.snapshot(), sources = try XCTUnwrap(original.lineupSeasons)
            XCTAssertEqual(sources.count, 2)
            XCTAssertEqual(Set(sources.map(\.teamID)), Set([original.playerRecords!.home.teamID, original.playerRecords!.away.teamID]))
            XCTAssertTrue(sources.allSatisfy { $0.through == "2026-03-31" })
            XCTAssertTrue(sources.allSatisfy { $0.honorsPending != nil })
            let payload = record.payload, revision = record.revision, fatigue = player.fatigue, day = player.gameDate
            enum SaveFailure: Error { case injected }
            XCTAssertThrowsError(try CareerMatchStore.advance(player: player, state: state, record: record,
                revision: revision, input: .automatic, in: context, save: { _ in throw SaveFailure.injected }))
            XCTAssertEqual(record.payload, payload); XCTAssertEqual(record.revision, revision)
            XCTAssertEqual(player.fatigue, fatigue); XCTAssertEqual(player.gameDate, day)
            XCTAssertEqual(try record.snapshot().lineupSeasons, sources)
            try CareerMatchStore.advance(player: player, state: state, record: record, revision: revision, input: .automatic, in: context)
            XCTAssertTrue(try record.snapshot().completed)
            XCTAssertEqual(try record.snapshot().lineupSeasons, sources)
            let completed = record.payload, finalFatigue = player.fatigue
            XCTAssertThrowsError(try CareerMatchStore.advance(player: player, state: state, record: record,
                revision: record.revision, input: .automatic, in: context))
            XCTAssertEqual(record.payload, completed); XCTAssertEqual(player.fatigue, finalFatigue)
            var bad = try record.snapshot(); bad.lineupSeasons = [sources[0],sources[0]]
            record.payload = try JSONEncoder().encode(bad)
            XCTAssertThrowsError(try record.snapshot())
            record.payload = completed
            XCTAssertEqual(try record.snapshot().lineupSeasons, sources)
        }
    }
}

extension CareerMatchTests {
    /// 화면 인수용 고정 성적이다. 사용자 저장이나 실제 시즌 집계에는 쓰지 않는다.
    func testPrepareV249LineupEntryFixtures() throws {
        for index in 0..<3 {
            let session = String(format: "B249B249-2026-4125-8000-%012d", index + 1)
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("live-career-" + session + ".store")
            for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: url.path + suffix) }
            let container = try CareerStore.makeContainer(url: url), context = container.mainContext
            var draft = PlayerDraft(); draft.name = "타순인수"; draft.schoolID = "hs-ref-001"
            draft.role = index == 1 ? .pitcher : .batter
            let player = try LegacyPlayerFixture.create(draft, schools: SchoolCatalog.load(), in: context)
            let calendar = try XCTUnwrap(context.fetch(FetchDescriptor<CareerCalendarState>()).first)
            try CalendarProgression.rest(player: player, state: calendar, revision: calendar.revision, in: context)
            let record = try CareerMatchStore.startPrepared(player: player, state: calendar,
                choice: index == 1 ? .control : .contact, date: player.gameDate, revision: calendar.revision, in: context)
            var match = try record.snapshot()
            match.lineupSeasons = try [true, false].map { home in
                let team = home ? match.playerRecords!.home : match.playerRecords!.away
                let source = try XCTUnwrap(match.lineupSeasons?.first { $0.teamID == team.teamID })
                var batting = MatchBattingCounts(); batting.plateAppearances = 20; batting.atBats = 20
                batting.singles = home ? 8 : 6; batting.homeRuns = home ? 0 : 2
                let row = MatchOpponentSeasonPlayer(id: team.lineup[0], battingGames: 5, pitchingGames: 0,
                    earnedRunGames: 0, unscoredPitchingGames: 0, batting: batting, pitching: MatchPitchingCounts())
                let pitcherID = team.pitching[0].id
                var pitching = MatchPitchingCounts(earnedRuns: 2)
                pitching.pitches = 120; pitching.battersFaced = 40; pitching.outs = 27
                pitching.hits = 5; pitching.walks = 3; pitching.strikeouts = 12; pitching.runsAllowed = 2
                let pitcher = MatchOpponentSeasonPlayer(id: pitcherID, battingGames: 0, pitchingGames: 3,
                    earnedRunGames: 3, unscoredPitchingGames: 0, batting: MatchBattingCounts(), pitching: pitching, wins: 1)
                var season = MatchOpponentSeason(version: 1, year: source.year, competition: source.competition,
                    teamID: source.teamID, through: source.through, uncollectedGames: 0, players: [row, pitcher])
                season.honors = [LeagueHonor(playerID: row.id, teamID: source.teamID, kind: home ? .average : .homeRuns,
                    value: home ? 0.4 : 2, tied: false, final: false)]
                if home {
                    season.honors! += [
                        LeagueHonor(playerID: pitcherID, teamID: source.teamID, kind: .strikeouts, value: 12, tied: false, final: false),
                        LeagueHonor(playerID: pitcherID, teamID: source.teamID, kind: .era, value: 2, tied: false, final: false),
                        LeagueHonor(playerID: pitcherID, teamID: source.teamID, kind: .wins, value: 1, tied: false, final: false)
                    ]
                }
                return season
            }
            let history = match.preparation?.season?.pitchHistory
            let opponentID = match.preparation?.analysis.teamID
            match.preparation?.season = match.lineupSeasons?.first { $0.teamID == opponentID }
            match.preparation?.season?.pitchHistory = history
            record.payload = try JSONEncoder().encode(match)
            try context.save()
            XCTAssertEqual(try record.snapshot().lineupSeasons?.count, 2)
        }
    }
}

@MainActor extension CareerMatchTests {
    private func continuationPitcher(in context: ModelContext) throws -> (CareerPlayer, CareerCalendarState, CareerMatchRecord) {
        let (player, calendar) = try growthSetup(role: .pitcher, in: context)
        player.fatigue = 40; try context.save()
        let record = try ready(player, calendar, in: context)
        while try record.snapshot().line.pitches < 14 {
            try CareerMatchStore.advance(player: player, state: calendar, record: record,
                revision: record.revision, input: .pitch, pitchCode: "four-seam", in: context)
        }
        return (player, calendar, record)
    }

    func testV271ContinuationWorkloadRoundingPreservesFractionAndRejectsDuplicatePosting() throws {
        var ledger = MatchContinuation(originalDate: "2026-04-01", fixtureNumber: 1,
            homeID: "a", awayID: "b", activeDate: "2026-04-01", sessionRawCost: 0, sessionFatigue: 20)
        XCTAssertEqual(try ledger.post(total: 6, on: "2026-04-01"), 6)
        XCTAssertThrowsError(try ledger.post(total: 6, on: "2026-04-01"))
        XCTAssertEqual(try ledger.post(total: 13, on: "2026-04-03"), 7)
        XCTAssertEqual(ledger.postings.map(\.delta).reduce(0,+), 13)
        XCTAssertThrowsError(try ledger.post(total: 12, on: "2026-04-04"))
        var match = growthSample(role: "pitcher")
        ledger.sessionFatigue = 20; ledger.sessionRawCost = 5.32; ledger.sessionPostedCost = 6
        match.continuation = ledger; match.fatigueCost = 5.7
        XCTAssertEqual(match.executionFatigue, 20, accuracy: 0.0001)
        match.fatigueCost = 12.92
        XCTAssertEqual(match.executionFatigue, 26.92, accuracy: 0.0001)
    }

    func testV271SuspendAndReservationFailureRollbackAndDateRecoveryOnce() throws {
        enum Failure: Error { case injected }
        let container = try CareerStore.makeContainer(inMemory: true), context = container.mainContext
        let (player, calendar, record) = try continuationPitcher(in: context)
        let original = try record.snapshot(), payload = record.payload, fatigue = player.fatigue
        let revision = record.revision, calendarRevision = calendar.revision
        XCTAssertEqual(original.line.pitches, 14)
        XCTAssertThrowsError(try CareerMatchStore.suspend(player: player, state: calendar, record: record,
            revision: revision, in: context, save: { _ in throw Failure.injected }))
        XCTAssertEqual(record.payload, payload); XCTAssertEqual(record.revision, revision)
        XCTAssertEqual(calendar.revision, calendarRevision); XCTAssertEqual(player.fatigue, fatigue)
        try CareerMatchStore.suspend(player: player, state: calendar, record: record, revision: revision, in: context)
        XCTAssertEqual(player.fatigue, min(100, fatigue + original.appliedFatigueCost))
        XCTAssertFalse(record.completed); XCTAssertEqual(try record.snapshot().random, original.random)
        XCTAssertThrowsError(try CareerMatchStore.suspend(player: player, state: calendar, record: record, revision: revision, in: context))
        let held = record.payload, heldFatigue = player.fatigue, heldRevision = record.revision
        XCTAssertThrowsError(try CareerMatchStore.scheduleResume(player: player, state: calendar, record: record,
            revision: heldRevision, on: GameDate("2026-04-03"), in: context, save: { _ in throw Failure.injected }))
        XCTAssertEqual(record.payload, held); XCTAssertEqual(player.fatigue, heldFatigue)
        try CareerMatchStore.scheduleResume(player: player, state: calendar, record: record,
            revision: heldRevision, on: GameDate("2026-04-03"), in: context)
        try CalendarProgression.advanceDay(player: player, state: calendar, revision: calendar.revision, in: context)
        XCTAssertEqual(player.gameDate, "2026-04-02")
        XCTAssertEqual(player.fatigue, max(0, heldFatigue - 4))
        XCTAssertFalse(calendar.hasAction(on: player.gameDate))
        XCTAssertEqual(try record.snapshot().line.pitches, 14)
        XCTAssertEqual(try record.snapshot().continuation?.postings.count, 1)
    }

    func testV271DiskResumePreparationTrainingGrowthAndCompletionFailureApplyOnce() throws {
        enum Failure: Error { case injected }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("continuation.store")
        try autoreleasepool {
            let container = try CareerStore.makeContainer(url: url), context = container.mainContext
            let (p,s,r) = try continuationPitcher(in: context)
            try CareerMatchStore.suspend(player:p,state:s,record:r,revision:r.revision,in:context)
            try CareerMatchStore.scheduleResume(player:p,state:s,record:r,revision:r.revision,on:GameDate("2026-04-03"),in:context)
            try CalendarProgression.advanceDay(player:p,state:s,revision:s.revision,in:context)
            let training = try CareerTrainingStore.start(player:p,state:s,kind:.mental,in:context)
            for index in 0..<5 {
                let sample = try training.snapshot()
                let answer = RawTrainingRules.question(targets: sample.targets, round: index).answer
                try CareerTrainingStore.attempt(player:p,state:s,record:training,revision:training.revision,
                    input:TrainingInput(choice: answer),in:context)
            }
            XCTAssertTrue(training.completed)
            try CalendarProgression.advanceDay(player:p,state:s,revision:s.revision,in:context)
        }
        let completed: Data = try autoreleasepool {
            let container = try CareerStore.makeContainer(url:url),context = container.mainContext
            let p = try XCTUnwrap(context.fetch(FetchDescriptor<CareerPlayer>()).first)
            let s = try XCTUnwrap(context.fetch(FetchDescriptor<CareerCalendarState>()).first)
            let r = try XCTUnwrap(context.fetch(FetchDescriptor<CareerMatchRecord>()).first)
            let payload=r.payload, fatigue=p.fatigue
            XCTAssertEqual(try CareerMatchStore.start(player:p,state:s,in:context).key,r.key)
            XCTAssertEqual(r.payload,payload)
            XCTAssertThrowsError(try CareerMatchStore.resume(player:p,state:s,record:r,revision:r.revision,in:context))
            XCTAssertEqual(p.fatigue,fatigue); XCTAssertEqual(r.payload,payload)
            try CalendarProgression.rest(player:p,state:s,revision:s.revision,in:context)
            let preparedFatigue=p.fatigue, before=try r.snapshot(), resumeRevision=r.revision
            XCTAssertThrowsError(try CareerMatchStore.resume(player:p,state:s,record:r,revision:resumeRevision,in:context,save:{_ in throw Failure.injected}))
            XCTAssertEqual(r.revision,resumeRevision);XCTAssertEqual(try r.snapshot(),before)
            try CareerMatchStore.resume(player:p,state:s,record:r,revision:r.revision,in:context)
            XCTAssertEqual(p.fatigue,preparedFatigue)
            XCTAssertEqual(try r.snapshot().line,before.line);XCTAssertEqual(try r.snapshot().random,before.random)
            XCTAssertEqual(try r.snapshot().executionFatigue,Double(preparedFatigue))
            let mental=try CareerTrainingStore.value(player:p,code:nil,kind:.mental,in:context)
            let activePayload=r.payload,activeRevision=r.revision,calendarRevision=s.revision
            XCTAssertThrowsError(try CareerMatchStore.advance(player:p,state:s,record:r,revision:r.revision,input:.automatic,in:context,save:{_ in throw Failure.injected}))
            XCTAssertEqual(r.payload,activePayload);XCTAssertEqual(r.revision,activeRevision)
            XCTAssertEqual(s.revision,calendarRevision);XCTAssertEqual(p.fatigue,preparedFatigue)
            XCTAssertEqual(try CareerTrainingStore.value(player:p,code:nil,kind:.mental,in:context),mental)
            try CareerMatchStore.advance(player:p,state:s,record:r,revision:r.revision,input:.automatic,in:context)
            let finished=try r.snapshot(),posted=before.continuation!.postedCost
            XCTAssertTrue(finished.completed)
            XCTAssertEqual(p.fatigue,min(100,preparedFatigue+finished.appliedFatigueCost-posted))
            XCTAssertGreaterThanOrEqual(try CareerTrainingStore.value(player:p,code:nil,kind:.mental,in:context),mental)
            XCTAssertEqual(try CareerMatchStore.annualAbilityXP(playerID:p.id,year:2026,in:context),finished.abilityExperience?.result?.rawXP)
            XCTAssertEqual(finished.continuation?.postings.count,2)
            let finalFatigue=p.fatigue
            XCTAssertThrowsError(try CareerMatchStore.advance(player:p,state:s,record:r,revision:r.revision,input:.automatic,in:context))
            XCTAssertEqual(p.fatigue,finalFatigue)
            return r.payload
        }
        try autoreleasepool {
            let container=try CareerStore.makeContainer(url:url),c=container.mainContext
            let p=try XCTUnwrap(c.fetch(FetchDescriptor<CareerPlayer>()).first),s=try XCTUnwrap(c.fetch(FetchDescriptor<CareerCalendarState>()).first)
            let r=try XCTUnwrap(c.fetch(FetchDescriptor<CareerMatchRecord>()).first),fatigue=p.fatigue
            XCTAssertEqual(try CareerMatchStore.start(player:p,state:s,in:c).payload,completed)
            XCTAssertEqual(p.fatigue,fatigue);XCTAssertFalse(c.hasChanges)
        }
    }

    func testV271LaterGameCanCompleteBeforeSuspendedGameUsingActualCompletionXPOrder() throws {
        let container=try CareerStore.makeContainer(inMemory:true),c=container.mainContext
        let (p,s)=try growthSetup(in:c)
        try exerciseCompletionOrderXP(player:p,state:s,in:c)
    }

    // 같은 저장 원본을 복제해 선수 ID·경기 난수·날짜·XP 입력을 바꾸지 않고 반복한다.
    func testV271CompletionOrderXPRepeatsSameSavedInput() throws {
        let folder=FileManager.default.temporaryDirectory.appendingPathComponent("xp-repeat-"+UUID().uuidString)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        defer {try? FileManager.default.removeItem(at:folder)}
        let base=folder.appendingPathComponent("base.store"),snapshot=folder.appendingPathComponent("snapshot.store")
        try autoreleasepool {
            let container=try CareerStore.makeContainer(url:base)
            _ = try growthSetup(in:container.mainContext)
            try SaveArchiveStore.snapshot(from:base,to:snapshot)
            let attachment=XCTAttachment(data:try Data(contentsOf:snapshot),uniformTypeIdentifier:"public.data")
            attachment.name="XP-initial-same-input.store";attachment.lifetime = .keepAlways;add(attachment)
        }
        for index in 0..<4 {
            try autoreleasepool {
                let url=folder.appendingPathComponent("repeat-\(index).store")
                try FileManager.default.copyItem(at:snapshot,to:url)
                let container=try CareerStore.makeContainer(url:url),c=container.mainContext
                let p=try XCTUnwrap(c.fetch(FetchDescriptor<CareerPlayer>()).first)
                let s=try XCTUnwrap(c.fetch(FetchDescriptor<CareerCalendarState>()).first)
                try exerciseCompletionOrderXP(player:p,state:s,in:c)
            }
        }
    }

    private func exerciseCompletionOrderXP(player p:CareerPlayer,state s:CareerCalendarState,in c:ModelContext) throws {
        let started=ProcessInfo.processInfo.systemUptime,cpu=clock()
        func mark(_ stage:String) {
            // watchdog 종료 직전에도 마지막 완료 단계를 읽을 수 있도록 버퍼 없이 남긴다.
            let line="P13_XP \(p.id) \(String(format:"%.4f",ProcessInfo.processInfo.systemUptime-started))s cpu=\(String(format:"%.4f",Double(clock()-cpu)/Double(CLOCKS_PER_SEC)))s \(stage)\n"
            FileHandle.standardError.write(Data(line.utf8))
        }
        mark("initial-data")
        // 과거 지급 78 XP를 고정해 완료 순서가 뒤집힐 때 연간 잔여 2 XP의 선점을 확인한다.
        for index in 0..<30 {
            var past=growthSample(annual:TrainingRules.round(Double(index)*2.6))
            past.half=18;past.line.plateAppearances=4;past.line.atBats=4;past.line.hits=4
            let paid=try growthResult(past)
            past.abilityExperience?.result=paid
            let fixture=SeasonFixture(number:index+1,date:try GameDate("2026-01-01").adding(days:index),
                homeID:p.schoolID,awayID:"hs-ref-002")
            let row=try CareerMatchRecord(player:p,fixture:fixture,match:past)
            row.completed=true;c.insert(row)
        }
        mark("initial-save");try c.save();mark("initial-saved")
        XCTAssertEqual(try CareerMatchStore.annualAbilityXP(playerID:p.id,year:2026,in:c),78)
        mark("start-first");let first=try ready(p,s,in:c)
        try CareerMatchStore.advance(player:p,state:s,record:first,revision:first.revision,input:.swing,in:c)
        try CareerMatchStore.suspend(player:p,state:s,record:first,revision:first.revision,in:c)
        try CareerMatchStore.scheduleResume(player:p,state:s,record:first,revision:first.revision,on:GameDate("2026-04-09"),in:c)
        while p.gameDate < "2026-04-07" {
            mark("date-"+p.gameDate)
            if !s.hasAction(on:p.gameDate) {try CalendarProgression.rest(player:p,state:s,revision:s.revision,in:c)}
            try CalendarProgression.advanceDay(player:p,state:s,revision:s.revision,in:c)
        }
        mark("start-second");let second=try ready(p,s,in:c)
        mark("second-automatic seed=\(try second.snapshot().random)")
        try CareerMatchStore.advance(player:p,state:s,record:second,revision:second.revision,input:.automatic,in:c)
        mark("second-done");let secondXP=try XCTUnwrap(second.snapshot().abilityExperience?.result?.rawXP)
        let secondCompleted=try second.snapshot()
        let actualSecond=try XCTUnwrap(secondCompleted.abilityExperience)
        let uncappedSecond=MatchAbilityExperience(year:actualSecond.year,age:actualSecond.age,fatigue:actualSecond.fatigue,before:actualSecond.before,annualBefore:0)
        XCTAssertEqual(secondXP,min(2,uncappedSecond.reward(for:secondCompleted).rawXP))
        let paidPayload=second.payload
        XCTAssertEqual(try second.snapshot().completionSettlement?.order,1)
        while p.gameDate < "2026-04-09" {
            mark("later-date-"+p.gameDate)
            if !s.hasAction(on:p.gameDate) {try CalendarProgression.rest(player:p,state:s,revision:s.revision,in:c)}
            try CalendarProgression.advanceDay(player:p,state:s,revision:s.revision,in:c)
        }
        try CalendarProgression.rest(player:p,state:s,revision:s.revision,in:c)
        mark("resume-first");try CareerMatchStore.resume(player:p,state:s,record:first,revision:first.revision,in:c)
        mark("first-automatic seed=\(try first.snapshot().random)")
        try CareerMatchStore.advance(player:p,state:s,record:first,revision:first.revision,input:.automatic,in:c)
        mark("first-done");let completed=try first.snapshot()
        XCTAssertEqual(completed.completionSettlement?.order,2)
        XCTAssertEqual(completed.abilityExperience?.annualBefore,78+secondXP)
        XCTAssertEqual(completed.abilityExperience?.result?.rawXP,2-secondXP)
        XCTAssertEqual(try CareerMatchStore.annualAbilityXP(playerID:p.id,year:2026,in:c),80)
        XCTAssertEqual(second.payload,paidPayload)
        XCTAssertEqual(first.gameDate,"2026-04-01");XCTAssertEqual(second.gameDate,"2026-04-07")
        mark("verified-78-to-80-once")
    }
}

@MainActor extension CareerMatchTests {
    func testV271DaySaveFailureRestoresDateActionAndRecoveryWithoutRepeatingPostedCost() throws {
        enum Failure: Error { case injected }
        let container=try CareerStore.makeContainer(inMemory:true),c=container.mainContext
        let (p,s,r)=try continuationPitcher(in:c)
        try CareerMatchStore.suspend(player:p,state:s,record:r,revision:r.revision,in:c)
        let payload=r.payload,date=p.gameDate,fatigue=p.fatigue,revision=s.revision,action=s.actionDate
        XCTAssertThrowsError(try CalendarProgression.advanceDay(player:p,state:s,revision:revision,in:c,save:{_ in throw Failure.injected}))
        XCTAssertEqual(p.gameDate,date);XCTAssertEqual(p.fatigue,fatigue);XCTAssertEqual(s.actionDate,action)
        XCTAssertEqual(s.revision,revision);XCTAssertEqual(r.payload,payload)
        try CalendarProgression.advanceDay(player:p,state:s,revision:revision,in:c)
        XCTAssertEqual(p.gameDate,"2026-04-02");XCTAssertEqual(p.fatigue,max(0,fatigue-4))
        XCTAssertEqual(r.payload,payload)
        XCTAssertThrowsError(try CalendarProgression.advanceDay(player:p,state:s,revision:revision,in:c))
        XCTAssertEqual(p.fatigue,max(0,fatigue-4))
    }

    func testV271FatigueClampsDoNotLosePostedCostAndLegacyCannotBeRetrofitted() throws {
        for initial in [0,99] {
            let container=try CareerStore.makeContainer(inMemory:true),c=container.mainContext
            let (p,s,r)=try continuationPitcher(in:c)
            let total=try r.snapshot().appliedFatigueCost
            p.fatigue=initial;try c.save()
            try CareerMatchStore.suspend(player:p,state:s,record:r,revision:r.revision,in:c)
            XCTAssertEqual(p.fatigue,min(100,initial+total))
            XCTAssertEqual(try r.snapshot().continuation?.postedCost,total)
            try CalendarProgression.advanceDay(player:p,state:s,revision:s.revision,in:c)
            XCTAssertEqual(p.fatigue,max(0,min(100,initial+total)-4))
            XCTAssertEqual(try r.snapshot().continuation?.postedCost,total)
        }
        let container=try CareerStore.makeContainer(inMemory:true),c=container.mainContext
        let (p,s)=try growthSetup(in:c),r=try ready(p,s,in:c)
        var legacy=try r.snapshot();legacy.continuationVersion=nil
        r.payload=try JSONEncoder().encode(legacy);try c.save()
        let payload=r.payload,fatigue=p.fatigue
        XCTAssertThrowsError(try CareerMatchStore.suspend(player:p,state:s,record:r,revision:r.revision,in:c))
        XCTAssertEqual(try CareerMatchStore.start(player:p,state:s,in:c).payload,payload)
        XCTAssertEqual(p.fatigue,fatigue);XCTAssertFalse(c.hasChanges)
    }
}

@MainActor extension CareerMatchTests {
    func testV271NonAppearanceContinuationDoesNotRequireOrConsumePersonalAction() throws {
        let container=try CareerStore.makeContainer(inMemory:true),c=container.mainContext
        let (p,s)=try growthSetup(role:.pitcher,in:c)
        p.gameDate="2026-04-07";try c.save()
        let r=try ready(p,s,in:c)
        XCTAssertFalse(r.appearance)
        try CareerMatchStore.suspend(player:p,state:s,record:r,revision:r.revision,in:c)
        try CalendarProgression.advanceDay(player:p,state:s,revision:s.revision,in:c)
        XCTAssertFalse(s.hasAction(on:p.gameDate))
        let fatigue=p.fatigue
        try CareerMatchStore.scheduleResume(player:p,state:s,record:r,revision:r.revision,on:GameDate(p.gameDate),in:c)
        try CareerMatchStore.resume(player:p,state:s,record:r,revision:r.revision,in:c)
        try CareerMatchStore.advance(player:p,state:s,record:r,revision:r.revision,input:.automatic,in:c)
        XCTAssertTrue(r.completed);XCTAssertFalse(s.hasAction(on:p.gameDate))
        XCTAssertEqual(p.fatigue,fatigue);XCTAssertEqual(try r.snapshot().line,MatchLine())
        XCTAssertEqual(try CareerMatchStore.annualAbilityXP(playerID:p.id,year:2026,in:c),0)
    }
}

@MainActor extension CareerMatchTests {
    private func resumeCheck(_ row: CareerMatchRecord, on date: String,
                             home: MatchResumeRosterCheck.Status = .eligible,
                             away: MatchResumeRosterCheck.Status = .eligible) throws -> MatchResumeRosterConfirmation {
        let continuation = try XCTUnwrap(row.snapshot().continuation)
        return MatchResumeRosterConfirmation(key: row.key, revision: row.revision,
            check: MatchResumeRosterCheck(date: date, homeID: continuation.homeID, awayID: continuation.awayID,
                                         home: home, away: away))
    }
    private func heldBatter(in context: ModelContext) throws -> (CareerPlayer, CareerCalendarState, CareerMatchRecord) {
        let (player, state) = try growthSetup(in: context), row = try ready(player, state, in: context)
        try CareerMatchStore.advance(player: player, state: state, record: row, revision: row.revision, input: .watch, in: context)
        try CareerMatchStore.suspend(player: player, state: state, record: row, revision: row.revision, in: context)
        return (player, state, row)
    }
    private func advanceHeld(to date: String, player: CareerPlayer, state: CareerCalendarState, in context: ModelContext) throws {
        while player.gameDate < date {
            if !state.hasAction(on: player.gameDate) {
                try CalendarProgression.rest(player: player, state: state, revision: state.revision, in: context)
            }
            try CalendarProgression.advanceDay(player: player, state: state, revision: state.revision, in: context)
        }
    }

    func testResumeRosterUnknownKeepsReservationAndExhaustionReleaseIsAtomic() throws {
        enum Failure: Error { case save }
        let container = try CareerStore.makeContainer(inMemory: true), context = container.mainContext
        let (p,s,r) = try heldBatter(in: context)
        try CareerMatchStore.scheduleResume(player:p,state:s,record:r,revision:r.revision,on:GameDate("2026-04-03"),in:context)
        let fatigue = p.fatigue, line = try r.snapshot().line, rng = try r.snapshot().random
        _ = try CareerMatchStore.reviewResumeRosters(player:p,state:s,revision:s.revision,
            confirmations:[resumeCheck(r,on:p.gameDate,home:.unknown)],in:context)
        XCTAssertEqual(try r.snapshot().continuation?.resumeDate,"2026-04-03")
        XCTAssertEqual(try r.snapshot().continuation?.rosterCheck?.outcome,.unknown)
        let payload = r.payload, revision = r.revision, calendarRevision = s.revision
        _ = try CareerMatchStore.reviewResumeRosters(player:p,state:s,revision:s.revision,
            confirmations:[resumeCheck(r,on:p.gameDate,home:.unknown)],in:context)
        XCTAssertEqual(r.payload,payload);XCTAssertEqual(r.revision,revision);XCTAssertEqual(s.revision,calendarRevision)
        let shortage = try resumeCheck(r,on:p.gameDate,home:.exhausted)
        XCTAssertThrowsError(try CareerMatchStore.reviewResumeRosters(player:p,state:s,revision:s.revision,
            confirmations:[shortage],in:context,save:{_ in throw Failure.save}))
        XCTAssertEqual(r.payload,payload);XCTAssertEqual(s.revision,calendarRevision)
        _ = try CareerMatchStore.reviewResumeRosters(player:p,state:s,revision:s.revision,confirmations:[shortage],in:context)
        XCTAssertEqual(try r.snapshot().continuation?.phase,.held);XCTAssertNil(try r.snapshot().continuation?.resumeDate)
        XCTAssertEqual(p.fatigue,fatigue);XCTAssertEqual(try r.snapshot().line,line);XCTAssertEqual(try r.snapshot().random,rng)
        try CalendarProgression.advanceDay(player:p,state:s,revision:s.revision,in:context)
        XCTAssertEqual(p.gameDate,"2026-04-02")
    }

    func testResumeRosterConfirmedTodayAllocatesTodayAndResumeStillNeedsPreparation() throws {
        let container = try CareerStore.makeContainer(inMemory:true), c = container.mainContext
        let (p,s,r) = try heldBatter(in:c)
        _ = try CareerMatchStore.reviewResumeRosters(player:p,state:s,revision:s.revision,
            confirmations:[resumeCheck(r,on:p.gameDate,home:.exhausted)],in:c)
        try advanceHeld(to:"2026-04-03",player:p,state:s,in:c)
        XCTAssertFalse(try CalendarProgression.hasGameToday(player:p,state:s))
        let before = try r.snapshot(),fatigue = p.fatigue
        let assigned = try CareerMatchStore.reviewResumeRosters(player:p,state:s,revision:s.revision,
            confirmations:[resumeCheck(r,on:p.gameDate)],in:c)
        XCTAssertEqual(assigned[r.key],p.gameDate)
        XCTAssertEqual(try CareerMatchStore.start(player:p,state:s,in:c).key,r.key)
        XCTAssertThrowsError(try CareerMatchStore.resume(player:p,state:s,record:r,revision:r.revision,in:c))
        try CalendarProgression.rest(player:p,state:s,revision:s.revision,in:c)
        try CareerMatchStore.resume(player:p,state:s,record:r,revision:r.revision,in:c)
        XCTAssertEqual(try r.snapshot().line,before.line);XCTAssertEqual(try r.snapshot().random,before.random)
        XCTAssertEqual(p.fatigue,max(0,fatigue-18));XCTAssertEqual(r.gameDate,"2026-04-01")
        XCTAssertThrowsError(try CareerMatchStore.resume(player:p,state:s,record:r,revision:r.revision,in:c))
    }

    func testResumeRosterFutureReservationRequiresFreshCheckAndUnknownDoesNotMoveIt() throws {
        let container = try CareerStore.makeContainer(inMemory:true), c = container.mainContext
        let (p,s,r) = try heldBatter(in:c)
        let assigned = try CareerMatchStore.reviewResumeRosters(player:p,state:s,revision:s.revision,
            confirmations:[resumeCheck(r,on:p.gameDate)],in:c)
        XCTAssertEqual(assigned[r.key],"2026-04-02")
        try CalendarProgression.advanceDay(player:p,state:s,revision:s.revision,in:c)
        try CalendarProgression.rest(player:p,state:s,revision:s.revision,in:c)
        XCTAssertThrowsError(try CareerMatchStore.resume(player:p,state:s,record:r,revision:r.revision,in:c))
        _ = try CareerMatchStore.reviewResumeRosters(player:p,state:s,revision:s.revision,
            confirmations:[resumeCheck(r,on:p.gameDate,away:.unknown)],in:c)
        XCTAssertEqual(try r.snapshot().continuation?.resumeDate,p.gameDate)
        XCTAssertThrowsError(try CareerMatchStore.resume(player:p,state:s,record:r,revision:r.revision,in:c))
        XCTAssertThrowsError(try CalendarProgression.advanceDay(player:p,state:s,revision:s.revision,in:c))
        _ = try CareerMatchStore.reviewResumeRosters(player:p,state:s,revision:s.revision,
            confirmations:[resumeCheck(r,on:p.gameDate)],in:c)
        try CareerMatchStore.resume(player:p,state:s,record:r,revision:r.revision,in:c)
        XCTAssertEqual(try r.snapshot().continuation?.phase,.active)
    }

    func testResumeRosterBatchUsesOriginalDateOrderAndPreservesEarlierReservation() throws {
        let container = try CareerStore.makeContainer(inMemory:true), c = container.mainContext
        let (p,s,first) = try heldBatter(in:c)
        try advanceHeld(to:"2026-04-07",player:p,state:s,in:c)
        let second = try ready(p,s,in:c)
        try CareerMatchStore.advance(player:p,state:s,record:second,revision:second.revision,input:.watch,in:c)
        try CareerMatchStore.suspend(player:p,state:s,record:second,revision:second.revision,in:c)
        let assigned = try CareerMatchStore.reviewResumeRosters(player:p,state:s,revision:s.revision,
            confirmations:[resumeCheck(second,on:p.gameDate),resumeCheck(first,on:p.gameDate)],in:c)
        XCTAssertEqual(assigned[first.key],"2026-04-08")
        // 7일의 정규 경기는 보류됐어도 정규 일정으로 보호하므로 실제 첫 공통 빈 날은 8일이다.
        XCTAssertEqual(try first.snapshot().continuation?.resumeDate,"2026-04-08")
        XCTAssertEqual(try second.snapshot().continuation?.resumeDate,"2026-04-09")
        let firstDate = try first.snapshot().continuation?.resumeDate
        _ = try CareerMatchStore.reviewResumeRosters(player:p,state:s,revision:s.revision,
            confirmations:[resumeCheck(second,on:p.gameDate,home:.exhausted)],in:c)
        _ = try CareerMatchStore.reviewResumeRosters(player:p,state:s,revision:s.revision,
            confirmations:[resumeCheck(second,on:p.gameDate)],in:c)
        XCTAssertEqual(try first.snapshot().continuation?.resumeDate,firstDate)
        XCTAssertEqual(try second.snapshot().continuation?.resumeDate,"2026-04-09")
    }

    func testResumeRosterForeignFutureDuplicateAndStaleEvidenceCannotChangeReservation() throws {
        let container = try CareerStore.makeContainer(inMemory:true), c = container.mainContext
        let (p,s,r) = try heldBatter(in:c), original = r.payload,revision = s.revision
        let valid = try resumeCheck(r,on:p.gameDate)
        let wrong = MatchResumeRosterConfirmation(key:r.key,revision:r.revision,check:
            MatchResumeRosterCheck(date:p.gameDate,homeID:"foreign",awayID:valid.check.awayID,home:.eligible,away:.eligible))
        let future = try resumeCheck(r,on:"2026-04-02")
        let stale = MatchResumeRosterConfirmation(key:r.key,revision:r.revision+1,check:valid.check)
        for confirmations in [[wrong],[future],[stale],[valid,valid]] {
            XCTAssertThrowsError(try CareerMatchStore.reviewResumeRosters(player:p,state:s,revision:s.revision,
                confirmations:confirmations,in:c))
            XCTAssertEqual(r.payload,original);XCTAssertEqual(s.revision,revision)
        }
        _ = try CareerMatchStore.reviewResumeRosters(player:p,state:s,revision:s.revision,confirmations:[valid],in:c)
        XCTAssertThrowsError(try CareerMatchStore.reviewResumeRosters(player:p,state:s,revision:revision,confirmations:[valid],in:c))
    }

    func testResumeSchedulingSkipsBothTeamsAndReservedDatesWithoutLookingAtOtherTeams() throws {
        let continuation = MatchContinuation(originalDate:"2026-04-01",fixtureNumber:1,homeID:"a",awayID:"b",
            activeDate:"2026-04-01",sessionRawCost:0,sessionFatigue:0)
        let fixtures = [
            SeasonFixture(number:2,date:try GameDate("2026-04-02"),homeID:"a",awayID:"c"),
            SeasonFixture(number:2,date:try GameDate("2026-04-03"),homeID:"d",awayID:"b"),
            SeasonFixture(number:2,date:try GameDate("2026-04-05"),homeID:"c",awayID:"d")]
        let day = try MatchResumeScheduling.firstFreeDate(for:continuation,confirmedOn:GameDate("2026-04-01"),
            occupied:["2026-04-04"],fixtures:{_ in fixtures})
        XCTAssertEqual(day.description,"2026-04-05")
        var delayed = continuation;delayed.activeDate="2026-09-22"
        XCTAssertEqual(try MatchResumeScheduling.firstFreeDate(for:delayed,confirmedOn:GameDate("2026-09-22"),
            occupied:[],fixtures:{_ in fixtures}).description,"2026-09-23")
    }

    func testResumeRosterDiskReopenAndFailedAllocationRetryDoNotDuplicateCostOrGame() throws {
        enum Failure: Error { case save }
        let directory=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        defer {try? FileManager.default.removeItem(at:directory)}
        let url=directory.appendingPathComponent("resume-scheduling.store")
        let originalKey: String = try autoreleasepool {
            let container=try CareerStore.makeContainer(url:url),c=container.mainContext
            let (p,s,r)=try heldBatter(in:c)
            _ = try CareerMatchStore.reviewResumeRosters(player:p,state:s,revision:s.revision,
                confirmations:[resumeCheck(r,on:p.gameDate,home:.exhausted)],in:c)
            try CalendarProgression.advanceDay(player:p,state:s,revision:s.revision,in:c)
            return r.key
        }
        try autoreleasepool {
            let container=try CareerStore.makeContainer(url:url),c=container.mainContext
            let p=try XCTUnwrap(c.fetch(FetchDescriptor<CareerPlayer>()).first),s=try XCTUnwrap(c.fetch(FetchDescriptor<CareerCalendarState>()).first)
            let r=try XCTUnwrap(c.fetch(FetchDescriptor<CareerMatchRecord>()).first)
            let check=try resumeCheck(r,on:p.gameDate),payload=r.payload,fatigue=p.fatigue,revision=s.revision
            XCTAssertEqual(r.key,originalKey);XCTAssertEqual(try r.snapshot().continuation?.phase,.held)
            XCTAssertThrowsError(try CareerMatchStore.reviewResumeRosters(player:p,state:s,revision:s.revision,
                confirmations:[check],in:c,save:{_ in throw Failure.save}))
            XCTAssertEqual(r.payload,payload);XCTAssertEqual(p.fatigue,fatigue);XCTAssertEqual(s.revision,revision)
            _ = try CareerMatchStore.reviewResumeRosters(player:p,state:s,revision:s.revision,confirmations:[check],in:c)
            XCTAssertEqual(try r.snapshot().continuation?.resumeDate,p.gameDate)
            XCTAssertEqual(try r.snapshot().continuation?.postings.count,1)
        }
        try autoreleasepool {
            let container=try CareerStore.makeContainer(url:url),c=container.mainContext
            let p=try XCTUnwrap(c.fetch(FetchDescriptor<CareerPlayer>()).first),s=try XCTUnwrap(c.fetch(FetchDescriptor<CareerCalendarState>()).first)
            let r=try CareerMatchStore.start(player:p,state:s,in:c),payload=r.payload
            XCTAssertEqual(r.key,originalKey);XCTAssertEqual(try c.fetchCount(FetchDescriptor<CareerMatchRecord>()),1)
            _ = try CareerMatchStore.reviewResumeRosters(player:p,state:s,revision:s.revision,
                confirmations:[resumeCheck(r,on:p.gameDate)],in:c)
            XCTAssertEqual(r.payload,payload);XCTAssertFalse(c.hasChanges)
        }
    }
}
