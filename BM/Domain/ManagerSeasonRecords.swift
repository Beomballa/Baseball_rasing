import Foundation

struct ManagerSeasonStanding: Equatable {
    let teamID: String
    var rank: Int? = nil
    var games = 0
    var wins = 0
    var draws = 0
    var losses = 0
    var runsFor = 0
    var runsAgainst = 0
    var contributingFixtureIDs: [UUID] = []
    var runDifference: Int { runsFor - runsAgainst }
    var winningPercentage: Double? { wins + losses == 0 ? nil : Double(wins) / Double(wins + losses) }
}

struct ManagerSeasonBatterRecord: Equatable {
    let player: ManagerWorldPlayer
    var games = 0
    var counts = MatchBattingCounts()
    var contributingFixtureIDs: [UUID] = []
}

struct ManagerSeasonPitcherRecord: Equatable {
    let player: ManagerWorldPlayer
    var games = 0
    var counts = MatchPitchingCounts()
    var contributingFixtureIDs: [UUID] = []
}

struct ManagerSeasonSnapshot: Equatable {
    let worldID: UUID
    let seasonYear: Int
    let gameDate: String
    let standings: [ManagerSeasonStanding]
    let players: [ManagerWorldPlayer]
    let batters: [ManagerSeasonBatterRecord]
    let pitchers: [ManagerSeasonPitcherRecord]
    let completedMatchCount: Int
    let totalFixtureCount: Int
    let missingPastFixtureCount: Int
    /// Scheduled future/today games are pending; only absent past results are missing coverage.
    var hasIncompleteCoverage: Bool { missingPastFixtureCount > 0 }
    var leaders: [ManagerSeasonLeader] { ManagerSeasonLeaderRules.leaders(in: self) }
}

enum ManagerSeasonLeaderKind: String, CaseIterable, Hashable {
    case average, rbi

    func title(final: Bool) -> String {
        switch self {
        case .average: final ? "타격왕" : "타율 선두"
        case .rbi: final ? "타점왕" : "타점 선두"
        }
    }
}

struct ManagerSeasonLeader: Equatable, Identifiable {
    let kind: ManagerSeasonLeaderKind
    let record: ManagerSeasonBatterRecord
    let value: Double
    let tied: Bool
    let isFinal: Bool
    var id: String { kind.rawValue + "/" + record.player.id.uuidString }
    var number: String { String(format: kind == .average ? "%.3f" : "%.0f", value) }
}

/// The existing player-mode qualification applied to manager UUID records, without awards or writes.
enum ManagerSeasonLeaderRules {
    static func requiredPlateAppearances(teamGames: Int) -> Int {
        max(15, Int(ceil(Double(teamGames) * 3.1)))
    }

    static func pendingReason(in snapshot: ManagerSeasonSnapshot) -> String? {
        if snapshot.missingPastFixtureCount > 0 { return "과거 미수집 \(snapshot.missingPastFixtureCount)경기 · 선두 집계 보류" }
        let represented = snapshot.standings.filter { $0.games > 0 }.count
        guard snapshot.standings.count == 10, Set(snapshot.standings.map(\.teamID)).count == 10,
              represented == 10 else { return "경기 기록 \(represented)/10구단 · 전 구단의 완료 기록을 기다립니다." }
        return nil
    }

    static func leaders(in snapshot: ManagerSeasonSnapshot) -> [ManagerSeasonLeader] {
        guard pendingReason(in: snapshot) == nil else { return [] }
        let games = Dictionary(uniqueKeysWithValues: snapshot.standings.map { ($0.teamID, $0.games) })
        let final = snapshot.completedMatchCount == 150 && snapshot.totalFixtureCount == 150
            && snapshot.standings.allSatisfy { $0.games == 30 }
        return ManagerSeasonLeaderKind.allCases.flatMap { kind -> [ManagerSeasonLeader] in
            let eligible = snapshot.batters.compactMap { row -> (ManagerSeasonBatterRecord, Double)? in
                guard let teamGames = games[row.player.teamID] else { return nil }
                switch kind {
                case .average:
                    guard row.counts.plateAppearances >= requiredPlateAppearances(teamGames: teamGames),
                          let average = row.counts.average, average > 0 else { return nil }
                    return (row, average)
                case .rbi:
                    return row.counts.rbi > 0 ? (row, Double(row.counts.rbi)) : nil
                }
            }
            guard let best = eligible.map(\.1).max() else { return [] }
            let winners = eligible.filter { abs($0.1 - best) < 0.000000001 }
                .sorted { $0.0.player.id.uuidString < $1.0.player.id.uuidString }
            return winners.map { ManagerSeasonLeader(kind: kind, record: $0.0, value: $0.1,
                                                     tied: winners.count > 1, isFinal: final) }
        }
    }
}

/// Read-only projection of collected games. It never opens a store, advances RNG, or backfills history.
@MainActor enum ManagerSeasonRecords {
    static func snapshot(in world: ManagerWorld) throws -> ManagerSeasonSnapshot {
        do { return try collect(in: world) }
        catch { throw ManagerWorldError.invalidFile }
    }

    private static func collect(in world: ManagerWorld) throws -> ManagerSeasonSnapshot {
        let current = try GameDate(world.gameDate), start = try GameDate(world.seasonStartDate)
        let teams = world.rules.teamIDs
        guard ((world.version == 1 && world.training == nil)
               || (world.version == 2 && world.training?.version == 1 && world.training?.clubAI == nil)
               || (world.version == 3 && world.training?.version == 2 && world.training?.clubAI != nil)
               || (world.version == 4 && world.battingSides != nil && (world.training == nil
                   || (world.training?.version == 1 && world.training?.clubAI == nil)
                   || (world.training?.version == 2 && world.training?.clubAI != nil)))),
              world.generationVersion == 1, world.rules.version == 1,
              world.revision >= 0, current >= start, current.year == world.seasonYear,
              teams.count == 10, Set(teams).count == 10, world.clubs.count == 10,
              Set(world.clubs.map(\.id)) == Set(teams), world.domesticStartingPlayers.count == 260,
              Set(world.players.map(\.id)).count == world.players.count, world.fixtures.count == 150,
              Set(world.fixtures.map(\.id)).count == 150 else { throw ManagerWorldError.invalidFile }
        try world.battingSides?.validate(in: world)
        for team in teams {
            let roster = world.players.filter { $0.teamID == team }
            guard roster.count == 26, roster.filter({ $0.role == .batter }).count == 14,
                  roster.filter({ $0.role == .pitcher }).count == 12,
                  Set(roster.map(\.number)).count == 26,
                  roster.allSatisfy({ (1...26).contains($0.number) && (0...100).contains($0.fatigue) && $0.abilities.values.allSatisfy { $0.isFinite && (0...100).contains($0) } }),
                  let club = world.clubs.first(where: { $0.id == team }), club.playerIDs.count == 26,
                  Set(club.playerIDs) == Set(roster.map(\.id)) else { throw ManagerWorldError.invalidFile }
        }
        var occupied = Set<String>()
        for fixture in world.fixtures {
            guard fixture.homeID != fixture.awayID, teams.contains(fixture.homeID), teams.contains(fixture.awayID),
                  try GameDate(fixture.date).year == world.seasonYear else { throw ManagerWorldError.invalidFile }
            guard occupied.insert(fixture.date + "/" + fixture.homeID).inserted,
                  occupied.insert(fixture.date + "/" + fixture.awayID).inserted else { throw ManagerWorldError.invalidFile }
        }
        try world.training?.validate(in: world)
        let collected = try completedMatches(in: world)
        let teamOrder = Dictionary(uniqueKeysWithValues: teams.enumerated().map { ($0.element, $0.offset) })
        let players = world.marketPlayers(world.players).sorted {
            let left = teamOrder[$0.teamID] ?? Int.max, right = teamOrder[$1.teamID] ?? Int.max
            if left != right { return left < right }
            if $0.number != $1.number { return $0.number < $1.number }
            return $0.id.uuidString < $1.id.uuidString
        }
        var table = Dictionary(uniqueKeysWithValues: teams.map { ($0, ManagerSeasonStanding(teamID: $0)) })
        var batters = Dictionary(uniqueKeysWithValues: players.filter { $0.role == .batter }.map { ($0.id, ManagerSeasonBatterRecord(player: $0)) })
        var pitchers = Dictionary(uniqueKeysWithValues: players.filter { $0.role == .pitcher }.map { ($0.id, ManagerSeasonPitcherRecord(player: $0)) })
        for match in collected {
            let game = match.game
            for (team, own, opponent) in [(game.home, game.homeScore, game.awayScore), (game.away, game.awayScore, game.homeScore)] {
                guard var row = table[team.teamID] else { throw ManagerWorldError.invalidFile }
                row.games += 1; row.runsFor += own; row.runsAgainst += opponent
                if own > opponent { row.wins += 1 }
                else if own < opponent { row.losses += 1 }
                else { row.draws += 1 }
                row.contributingFixtureIDs.append(game.fixture.id); table[team.teamID] = row
                let appeared = game.appearedBatterIDs(teamID: team.teamID)
                for player in team.players {
                    if player.role == .batter {
                        let counts = game.battingStats(for: player.id)
                        guard var entry = batters[player.id] else { throw ManagerWorldError.invalidFile }
                        if appeared?.contains(player.id) ?? (counts.plateAppearances > 0) {
                            entry.games += 1; entry.counts.add(counts); entry.contributingFixtureIDs.append(game.fixture.id)
                        }
                        batters[player.id] = entry
                    } else {
                        let counts = game.pitchingStats(for: player.id)
                        guard var entry = pitchers[player.id] else { throw ManagerWorldError.invalidFile }
                        if counts.battersFaced > 0 {
                            entry.games += 1; entry.counts.add(counts); entry.contributingFixtureIDs.append(game.fixture.id)
                        }
                        pitchers[player.id] = entry
                    }
                }
            }
        }
        let orderedBatters = try players.filter { $0.role == .batter }.map { player in
            guard let record = batters[player.id] else { throw ManagerWorldError.invalidFile }
            try record.counts.validate(); return record
        }
        let orderedPitchers = try players.filter { $0.role == .pitcher }.map { player in
            guard let record = pitchers[player.id] else { throw ManagerWorldError.invalidFile }
            try record.counts.validate(); return record
        }
        let finished = Set(collected.map { $0.game.fixture.id })
        return ManagerSeasonSnapshot(worldID: world.id, seasonYear: world.seasonYear, gameDate: world.gameDate,
            standings: try standings(table: table, games: collected.map(\.game)), players: players,
            batters: orderedBatters, pitchers: orderedPitchers, completedMatchCount: collected.count,
            totalFixtureCount: world.fixtures.count,
            missingPastFixtureCount: world.fixtures.filter { $0.date < world.gameDate && !finished.contains($0.id) }.count)
    }

    private static func completedMatches(in world: ManagerWorld) throws -> [ManagerPlayedMatch] {
        guard let play = world.play else { return [] }
        let adopted = try GameDate(play.adoptedAt), start = try GameDate(world.seasonStartDate), current = try GameDate(world.gameDate)
        guard play.version == 1, adopted >= start, adopted <= current,
              Set(play.matches.map { $0.game.fixture.id }).count == play.matches.count else { throw ManagerWorldError.invalidFile }
        for match in play.matches {
            let game = match.game
            try game.validate()
            guard world.fixtures.contains(game.fixture), game.fixture.date >= play.adoptedAt,
                  game.fixture.date <= world.gameDate, try GameDate(game.fixture.date).year == world.seasonYear,
                  game.rules.maximumInnings == 9,
                  game.seed == ManagerSeasonPlay.seed(world: world, fixture: game.fixture),
                  match.startedRevision >= 1, match.startedRevision <= world.revision,
                  game.complete == (match.completedRevision != nil) else { throw ManagerWorldError.invalidFile }
            let fatigueVersion = world.training.flatMap { match.startedRevision > $0.adoptedRevision ? 1 : nil }
            guard game.rules.battingFatigueVersion == fatigueVersion else { throw ManagerWorldError.invalidFile }
            try game.home.validateRoster(in: world, historical: match.completedRevision != nil, startedRevision: match.startedRevision)
            try game.away.validateRoster(in: world, historical: match.completedRevision != nil, startedRevision: match.startedRevision)
            try game.home.validateBattingSideSnapshot(in: world, startedRevision: match.startedRevision)
            try game.away.validateBattingSideSnapshot(in: world, startedRevision: match.startedRevision)
            if let revision = match.completedRevision {
                guard revision >= match.startedRevision, revision <= world.revision else { throw ManagerWorldError.invalidFile }
            } else {
                guard game.fixture.date == world.gameDate else { throw ManagerWorldError.invalidFile }
            }
        }
        return play.matches.filter { $0.completedRevision != nil }.sorted {
            if $0.game.fixture.date != $1.game.fixture.date { return $0.game.fixture.date < $1.game.fixture.date }
            return $0.game.fixture.id.uuidString < $1.game.fixture.id.uuidString
        }
    }

    private struct Rate {
        let wins: Int
        let decisions: Int
        func equals(_ other: Self) -> Bool { wins * other.decisions == other.wins * decisions }
        func exceeds(_ other: Self) -> Bool { wins * other.decisions > other.wins * decisions }
    }

    private static func standings(table: [String: ManagerSeasonStanding], games: [ManagerMatchGame]) throws -> [ManagerSeasonStanding] {
        var numeric = table.values.filter { $0.wins + $0.losses > 0 }.sorted {
            let left = Rate(wins: $0.wins, decisions: $0.wins + $0.losses), right = Rate(wins: $1.wins, decisions: $1.wins + $1.losses)
            return left.equals(right) ? $0.teamID < $1.teamID : left.exceeds(right)
        }
        var headToHead: [String: Rate] = [:]
        var index = 0
        while index < numeric.count {
            let rate = Rate(wins: numeric[index].wins, decisions: numeric[index].wins + numeric[index].losses)
            var end = index + 1
            while end < numeric.count && Rate(wins: numeric[end].wins, decisions: numeric[end].wins + numeric[end].losses).equals(rate) { end += 1 }
            let ids = Set(numeric[index..<end].map(\.teamID))
            if ids.count > 1 {
                var wins = Dictionary(uniqueKeysWithValues: ids.map { ($0, 0) }), losses = wins
                for game in games where ids.contains(game.home.teamID) && ids.contains(game.away.teamID) {
                    if game.homeScore > game.awayScore { wins[game.home.teamID, default: 0] += 1; losses[game.away.teamID, default: 0] += 1 }
                    else if game.homeScore < game.awayScore { wins[game.away.teamID, default: 0] += 1; losses[game.home.teamID, default: 0] += 1 }
                }
                if ids.allSatisfy({ (wins[$0] ?? 0) + (losses[$0] ?? 0) > 0 }) {
                    for id in ids { headToHead[id] = Rate(wins: wins[id] ?? 0, decisions: (wins[id] ?? 0) + (losses[id] ?? 0)) }
                }
            }
            index = end
        }
        func equivalent(_ left: ManagerSeasonStanding, _ right: ManagerSeasonStanding) -> Bool {
            guard Rate(wins: left.wins, decisions: left.wins + left.losses).equals(Rate(wins: right.wins, decisions: right.wins + right.losses)) else { return false }
            if let a = headToHead[left.teamID], let b = headToHead[right.teamID], !a.equals(b) { return false }
            return left.runDifference == right.runDifference
        }
        numeric.sort {
            let left = Rate(wins: $0.wins, decisions: $0.wins + $0.losses), right = Rate(wins: $1.wins, decisions: $1.wins + $1.losses)
            if !left.equals(right) { return left.exceeds(right) }
            if let a = headToHead[$0.teamID], let b = headToHead[$1.teamID], !a.equals(b) { return a.exceeds(b) }
            if $0.runDifference != $1.runDifference { return $0.runDifference > $1.runDifference }
            return $0.teamID < $1.teamID
        }
        for position in numeric.indices {
            numeric[position].rank = position > 0 && equivalent(numeric[position - 1], numeric[position]) ? numeric[position - 1].rank : position + 1
        }
        let unknown = table.values.filter { $0.wins + $0.losses == 0 }.sorted { $0.teamID < $1.teamID }
        return numeric + unknown
    }
}
