import Foundation

/// 새 프로 1군 경기에서만 시작 시 고정한다. nil인 옛 경기는 9회 규칙을 유지한다.
struct MatchExtraInnings: Codable, Equatable {
    var version = 1
    var placements: [MatchAutomaticRunner] = []
    static let maximumInnings = 12
    static let competitions = ["domestic-first-team", "npb-first-team", "mlb-first-team"]
    static func finished(half: Int, home: Int, away: Int, maximum: Int, endedHalf: Bool = false) -> Bool {
        half == maximum || (half >= 17 && !half.isMultiple(of: 2) && home > away)
            || (endedHalf && half >= 18 && half.isMultiple(of: 2) && home != away)
    }
}

struct MatchAutomaticRunner: Codable, Equatable, Identifiable {
    let half: Int
    let order: Int
    let slot: Int
    let nextBatter: String
    let runner: FieldRunnerProfile
    let pitcherID: String
    let changes: Int
    let runnerChanges: Int
    let battingPitcher: Int
    var id: String { "automatic-runner/\(half)" }
    var token: String { "\(half)/automatic" }
}

extension CareerMatch {
    var maximumHalf: Int { extraInnings == nil ? 18 : MatchExtraInnings.maximumInnings * 2 }
    var winningHalf: Bool { half >= 17 && !half.isMultiple(of: 2) }
    var shouldFinish: Bool {
        let index = half / 2
        let ended = half.isMultiple(of: 2) && (inningScores.map { !$0.away.indices.contains(index) || $0.away[index] == nil } ?? true)
        return weather?.endedHalf == half || mercyRule?.endedHalf == half || MatchExtraInnings.finished(half: half, home: homeScore, away: awayScore, maximum: maximumHalf, endedHalf: ended)
    }
    var displayedInnings: Int { max(9, min(maximumHalf / 2, half / 2 + (completed && half.isMultiple(of: 2) ? 0 : 1))) }

    mutating func enableExtraInnings() {
        guard extraInnings == nil, half == 0, homeOrder == 0, awayOrder == 0,
              MatchExtraInnings.competitions.contains(competition ?? ""),
              playerRecords?.earned != nil, pitching != nil else { return }
        extraInnings = MatchExtraInnings()
        inningScores = MatchInningScores(version: 2)
    }

    /// 직전 플레이·공식 검토와 자동 교체 뒤에 별도 사건으로 배치한다. 가짜 타석을 만들지 않는다.
    mutating func prepareAutomaticRunner() {
        guard extraInnings != nil, [22, 23].contains(half), !completed,
              outs == 0, balls == 0, strikes == 0, officialReview?.pending == nil,
              extraInnings?.placements.contains(where: { $0.half == half }) == false,
              bases == [false, false, false], var records = playerRecords, let staff = pitching else { return }
        let home = !half.isMultiple(of: 2), order = home ? homeOrder : awayOrder
        var attack = home ? records.home : records.away
        let defense = home ? records.away : records.home
        let slot = (order + 8) % 9 + 1
        let index = attack.battingIndex(order: slot - 1, relief: attack.pitcherIndex() > 0)
        let id = attack.batting[index].id, next = attack.batterID(order: order, relief: attack.pitcherIndex() > 0)
        let pitcher = currentPitcherIndex(home: !home)
        guard id != next, defense.pitching.indices.contains(pitcher) else { return }
        let own = appearance && id == records.careerID.uuidString && ownBenchExit == nil
        var frame = self
        if home { frame.homeOrder = slot - 1 } else { frame.awayOrder = slot - 1 }
        let runner = FieldRunnerProfile(speed: own ? fieldStats?.speed ?? 60 : frame.npcBatterSpeed,
            traits: own ? (fieldStats?.activeTraits ?? []).filter { $0 == .cheetah } : [], own: own,
            responsiblePitcher: staff.activeID(home: !home), id: id)
        let placement = MatchAutomaticRunner(half: half, order: order, slot: slot, nextBatter: next, runner: runner,
            pitcherID: defense.pitching[pitcher].id, changes: attack.slotChanges?.count ?? 0,
            runnerChanges: attack.runnerChanges?.count ?? 0, battingPitcher: attack.pitcherIndex())
        if home { records.home = attack } else { records.away = attack }
        records.runners = [nil, id, nil]
        let earned = EarnedRunner(token: placement.token, profile: runner, unearned: true)
        records.earned?.runners = [nil, earned, nil]
        playerRecords = records
        runnerProfiles = [nil, runner, nil]; bases = [false, true, false]
        extraInnings?.placements.append(placement)
    }

    func validateExtraInnings() throws {
        guard let rules = extraInnings else {
            guard (0...18).contains(half) else { throw MatchError.invalidRecord }
            return
        }
        guard rules.version == 1, MatchExtraInnings.competitions.contains(competition ?? ""),
              (0...24).contains(half), completed == shouldFinish,
              inningScores?.version == 2, let records = playerRecords, pitching != nil,
              Set(rules.placements.map(\.half)).count == rules.placements.count,
              rules.placements.map(\.half) == [22, 23].filter({ value in
                  guard value <= half, let scores = inningScores, scores.away.indices.contains(11), scores.home.indices.contains(11) else { return false }
                  return (value == 22 ? scores.away[11] : scores.home[11]) != nil
              }) else { throw MatchError.invalidRecord }
        for p in rules.placements {
            let home = !p.half.isMultiple(of: 2)
            var attack = home ? records.home : records.away
            let defense = home ? records.away : records.home
            guard p.order >= 0, p.slot == (p.order + 8) % 9 + 1,
                  (0...(attack.slotChanges?.count ?? 0)).contains(p.changes),
                  (0...(attack.runnerChanges?.count ?? 0)).contains(p.runnerChanges),
                  attack.pitching.indices.contains(p.battingPitcher),
                  let tag = p.runner.responsiblePitcher, pitching!.tags(home: !home).contains(tag),
                  defense.pitching.indices.contains(MatchPitching.index(tag)), defense.pitching[MatchPitching.index(tag)].id == p.pitcherID,
                  p.runner.speed.isFinite, (0...100).contains(p.runner.speed), TraitLoadout.valid(p.runner.traits) else { throw MatchError.invalidRecord }
            attack.slotChanges = attack.slotChanges.map { Array($0.prefix(p.changes)) }
            attack.runnerChanges = attack.runnerChanges.map { Array($0.prefix(p.runnerChanges)) }
            attack.activePitcherIndex = p.battingPitcher
            guard p.runner.id == attack.batterID(order: p.slot - 1, relief: p.battingPitcher > 0),
                  p.nextBatter == attack.batterID(order: p.order, relief: p.battingPitcher > 0), p.nextBatter != p.runner.id else { throw MatchError.invalidRecord }
        }
    }
}
