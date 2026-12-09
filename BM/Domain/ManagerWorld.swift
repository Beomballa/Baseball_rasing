import Foundation

enum ManagerBattingSide: String, Codable, Equatable {
    case left, right

    var label: String { self == .left ? "좌타" : "우타" }
}

/// Fictional batting sides are fixed once without changing player abilities or match RNG.
struct ManagerBattingSides: Codable, Equatable {
    var version = 1
    let adoptedRevision: Int
    let startCommandID: UUID
    let values: [String: ManagerBattingSide]

    @MainActor static func make(seed: UInt64, players: [ManagerWorldPlayer], adoptedRevision: Int,
                                startCommandID: UUID) -> Self {
        let values = Dictionary(uniqueKeysWithValues: players.map { player in
            var value = ManagerWorldGeneration.key("manager-batting-side-v1/\(seed)/\(player.id.uuidString)")
            value = (value ^ (value >> 30)) &* 0xbf58476d1ce4e5b9
            value = (value ^ (value >> 27)) &* 0x94d049bb133111eb
            value ^= value >> 31
            return (player.id.uuidString, value.isMultiple(of: 2) ? ManagerBattingSide.left : .right)
        })
        return Self(adoptedRevision: adoptedRevision, startCommandID: startCommandID, values: values)
    }

    func subset(for players: [ManagerWorldPlayer]) -> [String: ManagerBattingSide] {
        let ids = Set(players.map { $0.id.uuidString })
        return values.filter { ids.contains($0.key) }
    }

    @MainActor func validate(in world: ManagerWorld) throws {
        guard version == 1, world.version == 4, adoptedRevision > 0, adoptedRevision <= world.revision,
              values.count == 260, Set(values.keys) == Set(world.players.map { $0.id.uuidString }),
              values == Self.make(seed: world.seed, players: world.players,
                adoptedRevision: adoptedRevision, startCommandID: startCommandID).values,
              let play = world.play,
              let receipt = play.receipts.first(where: { $0.id == startCommandID }),
              case .start(let command) = receipt.command,
              command.expectedRevision >= 0, command.expectedRevision < Int.max,
              command.expectedRevision + 1 == adoptedRevision, receipt.resultRevision == adoptedRevision,
              let match = play.match(fixtureID: command.fixtureID), match.startCommand == command,
              match.startedRevision == adoptedRevision,
              play.matches.filter({ $0.startedRevision < adoptedRevision }).allSatisfy({
                  $0.completedRevision.map { $0 < adoptedRevision } == true
              }) else { throw ManagerWorldError.invalidFile }
    }
}

struct ManagerWorldRules: Codable, Equatable {
    let version: Int
    let teamIDs: [String]
    let gamesPerTeam: Int
    let gapDays: Int
    let pitchersPerTeam: Int
    let battersPerTeam: Int
}

struct ManagerWorldAbilities: Codable, Equatable {
    var contact: Double
    var power: Double
    var discipline: Double
    var speed: Double
    var defense: Double
    var arm: Double
    var mental: Double
    var velocity: Double
    var control: Double
    var stuff: Double
    var breaking: Double
    var stamina: Double

    var values: [Double] {
        [contact, power, discipline, speed, defense, arm, mental, velocity, control, stuff, breaking, stamina]
    }
}

struct ManagerWorldPlayer: Codable, Equatable, Identifiable {
    let id: UUID
    let name: String
    let birthDate: String
    var number: Int
    var teamID: String
    let role: PlayerRole
    let position: String
    var abilities: ManagerWorldAbilities
    var fatigue: Int

    func hasSameIdentity(as other: ManagerWorldPlayer) -> Bool {
        id == other.id && name == other.name && birthDate == other.birthDate
            && number == other.number && role == other.role && position == other.position
    }
}

struct ManagerWorldClub: Codable, Equatable, Identifiable {
    let id: String
    var playerIDs: [UUID]
}

struct ManagerWorldFixture: Codable, Equatable, Identifiable {
    let id: UUID
    let round: Int
    let date: String
    let homeID: String
    let awayID: String

    func includes(_ teamID: String) -> Bool { homeID == teamID || awayID == teamID }
}

/// One aggregate is the atomic boundary. Profile dates remain a legacy initialization input.
struct ManagerWorld: Codable, Equatable, Identifiable {
    var version: Int
    let id: UUID
    let managerID: UUID
    let managerName: String
    let controlledClubID: String
    let leagueID: String
    let startDate: String
    let seasonYear: Int
    let seed: UInt64
    let generationVersion: Int
    let rules: ManagerWorldRules
    var revision: Int
    var gameDate: String
    var clubs: [ManagerWorldClub]
    var players: [ManagerWorldPlayer]
    var fixtures: [ManagerWorldFixture]
    var preparation: ManagerPreparationState? = nil
    var play: ManagerSeasonPlay? = nil
    var training: ManagerTrainingState? = nil
    var battingSides: ManagerBattingSides? = nil
    var coachStaff: ManagerCoachStaff? = nil
    var finances: ManagerClubFinances? = nil
    var market: ManagerTransferMarket? = nil

    func roster(_ teamID: String, through revision: Int = .max) -> [ManagerWorldPlayer] {
        marketPlayers(players, through: revision, registeredOnly: true).filter { $0.teamID == teamID }
    }

    @MainActor func playableConfirmation(for fixtureID: UUID) -> ManagerConfirmLineupCommand? {
        guard let confirmation = preparation?.confirmations.first(where: { $0.fixtureID == fixtureID }) else { return nil }
        return market == nil || ManagerLineupRules.issues(confirmation.lineup,in:self).isEmpty ? confirmation : nil
    }
    var controlledFixtures: [ManagerWorldFixture] { fixtures.filter { $0.includes(controlledClubID) } }
    var nextFixture: ManagerWorldFixture? {
        let completed = play?.completedFixtureIDs() ?? []
        return controlledFixtures.first { $0.date >= gameDate && !completed.contains($0.id) }
    }

    @MainActor func validate(for career: ManagerCareer, reusing completedGames: ManagerValidatedCompletedGames? = nil) throws {
        func require(_ condition: Bool) throws { if !condition { throw ManagerWorldError.invalidFile } }
        try require((1...4).contains(version) && generationVersion == 1 && rules.version == 1 && revision >= 0)
        let legacyVersion = (version == 1 && training == nil)
            || (version == 2 && training?.version == 1 && training?.clubAI == nil)
            || (version == 3 && training?.version == 2 && training?.clubAI != nil)
        let sideVersion = version == 4 && battingSides != nil && (training == nil
            || (training?.version == 1 && training?.clubAI == nil)
            || (training?.version == 2 && training?.clubAI != nil))
        try require((legacyVersion && battingSides == nil) || sideVersion)
        try require(managerID == career.id && managerName == career.name && controlledClubID == career.teamID)
        try require(leagueID == career.leagueID && startDate == career.startDate && seasonYear == 2026)
        try require(leagueID == "domestic-first" && rules.teamIDs.contains(controlledClubID))
        let start = try GameDate(startDate), current = try GameDate(gameDate)
        try require(startDate == ManagerCareerStore.initialDate && current >= start && current.year == seasonYear)
        try require(rules.teamIDs == ManagerCareerStore.teamIDs && rules.gamesPerTeam == 30 && rules.gapDays == 6)
        try require(rules.pitchersPerTeam == 12 && rules.battersPerTeam == 14)
        try require(Set(clubs.map(\.id)) == Set(rules.teamIDs) && clubs.count == 10)
        try require(players.count == 260 && Set(players.map(\.id)).count == players.count)
        for player in players {
            let birthday = try GameDate(player.birthDate)
            try require(!player.name.isEmpty && player.name.count <= 12 && birthday < start)
            try require((1...26).contains(player.number) && (0...100).contains(player.fatigue))
            try require(player.abilities.values.allSatisfy { $0.isFinite && (0...100).contains($0) })
            try require(player.role == .pitcher ? player.position == "P" : FieldPosition(rawValue: player.position) != nil)
        }
        for club in clubs {
            let roster = players.filter { $0.teamID == club.id }
            try require(roster.count == 26 && roster.filter { $0.role == .pitcher }.count == 12)
            try require(Set(roster.map(\.number)).count == 26 && club.playerIDs.count == 26 && Set(club.playerIDs).count == 26)
            try require(Set(club.playerIDs) == Set(roster.map(\.id)))
            try require(Set(roster.filter { $0.role == .batter }.map(\.position)).isSuperset(of: Set(FieldPosition.allCases.map(\.rawValue))))
        }
        try require(fixtures.count == 150 && Set(fixtures.map(\.id)).count == 150)
        var occupied = Set<String>()
        for fixture in fixtures {
            try require((1...30).contains(fixture.round) && fixture.homeID != fixture.awayID)
            try require(rules.teamIDs.contains(fixture.homeID) && rules.teamIDs.contains(fixture.awayID))
            try require(fixture.date == start.adding(days: (fixture.round - 1) * 6).description)
            try require(occupied.insert(fixture.date + "/" + fixture.homeID).inserted)
            try require(occupied.insert(fixture.date + "/" + fixture.awayID).inserted)
        }
        try require(fixtures.map(\.round) == fixtures.map(\.round).sorted())
        for team in rules.teamIDs {
            let games = fixtures.filter { $0.includes(team) }
            try require(games.count == 30 && games.filter { $0.homeID == team }.count == 15)
            let counts = rules.teamIDs.filter { $0 != team }.map { other in
                games.filter { $0.includes(other) }.count
            }
            try require(counts.filter { $0 == 4 }.count == 3 && counts.filter { $0 == 3 }.count == 6)
            for opponent in rules.teamIDs where opponent != team {
                let pair = games.filter { $0.includes(opponent) }
                try require(abs(pair.filter { $0.homeID == team }.count - pair.filter { $0.awayID == team }.count) <= 1)
            }
        }
        try ManagerTransferRules.validate(in: self)
        try battingSides?.validate(in: self)
        try preparation?.validate(in: self)
        try play?.validate(in: self, reusing: completedGames)
        try finances?.validate(in: self)
        try coachStaff?.validate(in: self)
        try training?.validate(in: self)
    }
}

enum ManagerWorldError: LocalizedError {
    case invalidFile, unsupportedProfileDate, conflict, missingWorld
    var errorDescription: String? {
        switch self {
        case .invalidFile: "감독 운영 자료를 확인할 수 없습니다. 기존 자료를 보존했습니다."
        case .unsupportedProfileDate: "이미 진행한 감독에게 운영 자료가 없습니다. 과거 경기나 날짜를 새로 만들 수 없습니다."
        case .conflict: "운영 자료가 변경됐습니다. 다시 불러온 뒤 진행해 주세요."
        case .missingWorld: "연결된 감독 운영 자료가 없습니다. 새 세계를 만들지 않았으며 자료 복구가 필요합니다."
        }
    }
}

@MainActor enum ManagerWorldGeneration {
    // A saved seed and generation version are independent of Swift's randomized Hasher.
    static func key(_ text: String) -> UInt64 { MatchNPCFielders.hash(text) }
    static func identity(_ text: String) -> UUID {
        let a = key(text + "/a"), b = key(text + "/b")
        let hex = String(format: "%016llx%016llx", a, b)
        let chars = Array(hex)
        let groups = [0..<8, 8..<12, 12..<16, 16..<20, 20..<32].map { String(chars[$0]) }
        return UUID(uuidString: groups.joined(separator: "-"))!
    }

    static func make(for career: ManagerCareer) throws -> ManagerWorld {
        guard career.gameDate == career.startDate else { throw ManagerWorldError.unsupportedProfileDate }
        let teams = ManagerCareerStore.teamIDs
        let seed = key("manager-world-v1/" + career.id.uuidString)
        let prefix = "manager-world-v1/\(seed)"
        var players: [ManagerWorldPlayer] = []
        // Initial population only; no rotation or starting lineup is assigned by these slots.
        let positions = ["C", "C", "1B", "2B", "3B", "SS", "LF", "CF", "RF", "1B", "2B", "3B", "LF", "RF"]
        for (teamIndex, team) in teams.enumerated() {
            let reference = MatchNPCFielders.make(year: 2026, competition: "domestic-first-team",
                                                homeID: team, awayID: teams[(teamIndex + 1) % teams.count]).home
            for slot in 0..<26 {
                let path = prefix + "/\(team)/\(slot)"
                func stat(_ name: String) -> Double {
                    min(95, max(20, reference.strength + Double(Int(key(path + "/" + name) % 19) - 9)))
                }
                let nameIndex = key(path + "/name")
                let last = NPCIdentity.koreanLast[Int(nameIndex % UInt64(NPCIdentity.koreanLast.count))]
                let first = NPCIdentity.koreanFirst[Int((nameIndex / 31) % UInt64(NPCIdentity.koreanFirst.count))]
                let birthYear = 2026 - 19 - Int(key(path + "/age") % 17)
                players.append(ManagerWorldPlayer(id: identity(path), name: last + first,
                    birthDate: "\(birthYear)-01-01", number: slot + 1, teamID: team,
                    role: slot < 12 ? .pitcher : .batter, position: slot < 12 ? "P" : positions[slot - 12],
                    abilities: ManagerWorldAbilities(contact: stat("contact"), power: stat("power"), discipline: stat("discipline"),
                        speed: stat("speed"), defense: stat("defense"), arm: stat("arm"), mental: stat("mental"),
                        velocity: stat("velocity"), control: stat("control"), stuff: stat("stuff"), breaking: stat("breaking"),
                        stamina: stat("stamina")), fatigue: 0))
            }
        }
        let fixtures = try SeasonSchedule.domesticExpandedFixtures(year: 2026, teamIDs: teams).map {
            ManagerWorldFixture(id: identity(prefix + "/fixture/" + $0.id), round: $0.number,
                                date: $0.date.description, homeID: $0.homeID, awayID: $0.awayID)
        }
        var initialStaff = ManagerCoachStaff.opening(for: career.teamID, withPresets: true)
        initialStaff?.recruitmentOrigin = .newTeamV1
        let result = ManagerWorld(version: 1, id: identity(prefix), managerID: career.id, managerName: career.name,
            controlledClubID: career.teamID, leagueID: career.leagueID, startDate: career.startDate, seasonYear: 2026,
            seed: seed, generationVersion: 1,
            rules: ManagerWorldRules(version: 1, teamIDs: teams, gamesPerTeam: 30, gapDays: 6, pitchersPerTeam: 12, battersPerTeam: 14),
            revision: 0, gameDate: career.gameDate,
            clubs: teams.map { team in ManagerWorldClub(id: team, playerIDs: players.filter { $0.teamID == team }.map(\.id)) },
            players: players, fixtures: fixtures, coachStaff: initialStaff)
        try result.validate(for: career)
        return result
    }
}
