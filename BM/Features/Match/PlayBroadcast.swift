import SwiftUI

/// A read-only cut of an official play. Times are in the source scene's clock.
struct BroadcastClip: Identifiable {
    struct Score: Equatable {
        let away: Int
        let home: Int

        func adding(_ runs: Int, half: Int) -> Self {
            half.isMultiple(of: 2) ? Self(away: away + runs, home: home) : Self(away: away, home: home + runs)
        }

        func result(isHome: Bool) -> String {
            if away == home { return "무승부" }
            return (home > away) == isHome ? "승리" : "패배"
        }
    }

    struct Contact: Equatable {
        let time: Double
        let label: String
    }

    let row: MatchHighlights.Row
    let eventIndex: Int?
    let before: Score?
    let outs: Int?
    let clock: InplayScoreboardTimeline
    let contribution: String?
    let endsGame: Bool
    var id: String { row.id }
    var duration: Double { clock.stopAt }
    var after: Score? { before?.adding(clock.officialRuns, half: row.half) }

    func score(at time: Double, slow: Bool) -> Score? {
        slow ? after : before?.adding(clock.visibleRuns(at: time), half: row.half)
    }

    var contacts: [Contact] {
        guard let before, duration.isFinite, duration > 0 else { return [] }
        if case .field(let play) = row.play {
            guard play.appeal == nil, play.review?.ruling?.kind != .foul, play.misplay == nil else { return [] }
            if play.out, play.outsAdded == 2, let second = play.secondThrow, second.out,
               play.outAt > 0, second.controlAt > play.outAt, second.controlAt <= duration {
                return [Contact(time: play.outAt, label: "병살 · 첫 아웃"),
                        Contact(time: second.controlAt, label: "병살 · 두 번째 아웃")]
            }
            if BallparkMotion.greatCatch(play), play.pickupAt > 0, play.pickupAt <= duration {
                return [Contact(time: play.pickupAt, label: "호수비 · 포구")]
            }
        }
        let deficit = row.half.isMultiple(of: 2) ? before.home - before.away : before.away - before.home
        if deficit >= 0, clock.scoringTimes.count == clock.officialRuns, clock.scoringTimes.indices.contains(deficit) {
            if endsGame, row.half >= 17, !row.half.isMultiple(of: 2) {
                return [Contact(time: clock.scoringTimes[deficit], label: "끝내기 · 결승 홈인")]
            }
            if deficit > 0 { return [Contact(time: clock.scoringTimes[deficit], label: "역전 · 홈인")] }
        }
        if case .homeRun(let hr) = row.play, hr.duration > 0, hr.flight > 0, hr.flight <= hr.duration {
            return [Contact(time: hr.fenceCrossedAt / hr.duration * duration, label: "홈런 · 담장 너머")]
        }
        return []
    }

    static func allowsSlow(enabled: Bool, reduced: Bool, speed: Int, live: Bool) -> Bool {
        enabled && !reduced && speed == 1 && live
    }

    static func commentary(_ play: MatchDetailedPlay, at time: Double) -> String? {
        guard time >= 0, play.runningEvent == nil, play.pitchEvent == nil, play.special == nil,
              play.appeal == nil, play.review?.ruling?.kind != .foul, play.misplay == nil else { return nil }
        if time < play.pickupAt { return play.fly != nil ? "타구를 쫓아갑니다" : "야수가 타구에 접근합니다" }
        if let second = play.secondThrow, play.out, time >= play.outAt {
            if time < second.decisionAt { return "첫 아웃 · 연결 송구" }
            return second.out && play.outsAdded == 2 ? "두 번째 아웃 · 병살" : "후속 주자 세이프"
        }
        if play.fly?.caught == true, time >= play.outAt {
            return BallparkMotion.greatCatch(play) ? "호수비로 잡아냅니다" : "뜬공 아웃"
        }
        if time >= play.releaseAt, time < play.decisionAt {
            return play.targetBase == 4 ? "홈으로 송구합니다" : "베이스로 송구합니다"
        }
        return nil
    }

    static func player(row: MatchHighlights.Row, names: MatchPitchEventNames? = nil, careerName: String = "") -> Self {
        let state: MatchFieldReview?
        let clock: InplayScoreboardTimeline
        let prior: Score?
        let batter: FieldRunnerProfile?
        let credit: String?
        let outsAdded: Int
        switch row.play {
        case .field(let play):
            state = play.review
            prior = nil
            let officialRuns: Int
            if let start = state?.before, let end = state?.after {
                officialRuns = play.half.isMultiple(of: 2) ? end.away - start.away : end.home - start.home
            } else {
                officialRuns = play.runs
            }
            let timed = play.appeal == nil && state?.ruling?.kind != .foul
            clock = .init(runners: timed ? play.runners : [], stopAt: play.duration,
                          officialRuns: officialRuns, homeOutAt: play.outAt)
            batter = play.runners.first { $0.from == 0 }?.profile
            if timed, play.rbi > 0, play.rbi <= officialRuns {
                credit = "\(play.rbi)타점"
            } else {
                credit = timed && play.hitBases > 0 && play.misplay == nil && play.pitchEvent == nil ? "안타" : nil
            }
            outsAdded = play.outsAdded
        case .homeRun(let hr):
            state = hr.review
            prior = hr.scoreBefore.map { Score(away: $0.away, home: $0.home) }
            clock = .init(runners: hr.runners, stopAt: hr.duration, officialRuns: hr.runs)
            batter = hr.batter
            credit = "홈런 · \(hr.runs)타점"
            outsAdded = 0
        }
        let name = batter?.own == true ? careerName : batter?.id.flatMap { names?.name($0) }
        let credited = name.flatMap { value in
            value.isEmpty || value == "이름 미기록" ? nil : credit.map { value + " · " + $0 }
        }
        return Self(row: row, eventIndex: nil, before: state?.before.map { Score(away: $0.away, home: $0.home) } ?? prior,
                    outs: state?.before.map { $0.outs + outsAdded }, clock: clock,
                    contribution: credited, endsGame: state?.after?.completed == true)
    }

    static func manager(_ event: ManagerMatchEvent, in game: ManagerMatchGame, own: String, before: Score) -> Self? {
        guard let scene = event.presentation, scene.stopAt > 0, scene.stopAt.isFinite,
              game.events.indices.contains(event.number) else { return nil }
        let play: MatchHighlights.Play
        let clock: InplayScoreboardTimeline
        let ids = Set(event.scored.map(\.uuidString))
        var credit: String?
        var contributor = event.batterID
        if event.rbi > 0 { credit = "\(event.rbi)타점" }
        if event.outcome == .homeRun {
            let hr = ManagerSpectatorPlayback.homeRunVisual(in: game, event: event, managedTeamID: own)
            play = .homeRun(hr)
            clock = .init(runners: hr.runners, stopAt: scene.stopAt, scale: scene.stopAt / hr.duration,
                          officialRuns: event.scored.count, creditedIDs: ids)
        } else if let field = scene.play {
            play = .field(field)
            clock = .init(runners: field.runners, stopAt: scene.stopAt, officialRuns: event.scored.count, creditedIDs: ids)
            if BallparkMotion.greatCatch(field), let fielder = event.fielderID {
                contributor = fielder
                credit = "호수비"
            }
        } else { return nil }
        func name(_ id: UUID) -> String? { (game.away.player(id) ?? game.home.player(id))?.name }
        let row = MatchHighlights.Row(half: event.half, order: event.number, title: event.outcome.label,
                                      detail: name(event.batterID) ?? "", tags: ["\(event.pitches.count)구", "\(event.scored.count)득점"], play: play)
        return Self(row: row, eventIndex: event.number, before: before, outs: event.outsBefore + event.outsAdded,
                    clock: clock, contribution: name(contributor).flatMap { value in credit.map { value + " · " + $0 } },
                    endsGame: game.complete && event.number == game.events.count - 1)
    }

    static func gallery(_ game: ManagerMatchGame, own: String) -> [Self] {
        guard game.complete else { return [] }
        var score = Score(away: 0, home: 0)
        return game.events.compactMap { event in
            defer { score = score.adding(event.scored.count, half: event.half) }
            return manager(event, in: game, own: own, before: score)
        }
    }
}
