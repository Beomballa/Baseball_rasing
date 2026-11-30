import Foundation

/// 원 경기 ID와 누적 부담은 유지하고, 재개일의 준비·피로만 새 구간으로 연결한다.
struct MatchContinuation: Codable, Equatable, Sendable {
    enum Phase: String, Codable, Sendable { case held, scheduled, active, completed }
    struct Posting: Codable, Equatable, Sendable {
        let date: String
        let total: Int
        let delta: Int
    }
    var version = 1
    let originalDate: String
    let fixtureNumber: Int
    let homeID: String
    let awayID: String
    var activeDate: String
    var resumeDate: String?
    var rosterCheck: MatchResumeRosterCheck? = nil
    var candidates: [MatchResumeCandidate]? = nil
    var phase: Phase = .held
    var postedCost = 0
    var sessionPostedCost = 0
    var sessionRawCost: Double
    var sessionFatigue: Int
    var postings: [Posting] = []

    /// 소수 부담을 구간별로 올리지 않고 원 경기 누적 올림의 차액만 청구한다.
    mutating func post(total: Int, on date: String) throws -> Int {
        guard total >= postedCost, postings.last.map({ $0.date < date }) ?? true else { throw MatchError.invalidRecord }
        let delta = total - postedCost
        postings.append(Posting(date: date, total: total, delta: delta))
        postedCost = total
        return delta
    }

    func validate(match: CareerMatch, original: String) throws {
        _ = try GameDate(activeDate)
        guard version == 1, originalDate == original, activeDate >= original, fixtureNumber > 0, homeID != awayID,
              sessionRawCost.isFinite, sessionRawCost >= 0, sessionRawCost <= match.fatigueCost,
              (0...100).contains(sessionFatigue), (0...postedCost).contains(sessionPostedCost),
              (0...match.appliedFatigueCost).contains(postedCost),
              phase == .completed ? match.completed : !match.completed else { throw MatchError.invalidRecord }
        var total = 0, previous = ""
        for posting in postings {
            _ = try GameDate(posting.date)
            guard posting.date >= original, posting.date <= activeDate, posting.date > previous,
                  posting.total >= total, posting.delta == posting.total - total else { throw MatchError.invalidRecord }
            total = posting.total; previous = posting.date
        }
        guard total == postedCost else { throw MatchError.invalidRecord }
        if phase != .active { guard postedCost == match.appliedFatigueCost else { throw MatchError.invalidRecord } }
        if phase == .scheduled {
            guard let resumeDate, try GameDate(resumeDate) > GameDate(activeDate) else { throw MatchError.invalidRecord }
        } else if resumeDate != nil { throw MatchError.invalidRecord }
        try match.validateResumeCandidates()
        if let rosterCheck {
            try rosterCheck.validate(continuation: self)
            if phase == .active || phase == .completed {
                guard rosterCheck.outcome == .eligible, rosterCheck.date == activeDate else { throw MatchError.invalidRecord }
            }
        }
    }
}

/// 양 팀의 필수 명단 확인 결과다. 미확인 자료를 후보 소진이나 출전 가능으로 추정하지 않는다.
struct MatchResumeRosterCheck: Codable, Equatable, Sendable {
    enum Status: String, Codable, Sendable { case unknown, exhausted, eligible }
    let date: String
    let homeID: String
    let awayID: String
    let home: Status
    let away: Status
    var outcome: Status {
        if home == .unknown || away == .unknown { return .unknown }
        return home == .exhausted || away == .exhausted ? .exhausted : .eligible
    }
    func validate(continuation: MatchContinuation) throws {
        guard try GameDate(date) >= GameDate(continuation.originalDate),
              homeID == continuation.homeID, awayID == continuation.awayID,
              continuation.resumeDate.map({ date <= $0 }) ?? true else { throw MatchError.invalidRecord }
    }
}

struct MatchResumeRosterConfirmation {
    let key: String
    let revision: Int
    let check: MatchResumeRosterCheck
    var eligibility: MatchEligibilityJournal? = nil
    var candidateID: String? = nil
}

/// 정규 경기와 기존 예약은 보호하고, 확인한 오늘 이후의 첫 공통 빈 날을 찾는다.
enum MatchResumeScheduling {
    static func firstFreeDate(for continuation: MatchContinuation, confirmedOn date: GameDate,
                              occupied: Set<String>, fixtures: (Int) throws -> [SeasonFixture]) throws -> GameDate {
        var candidate = max(date, try GameDate(continuation.activeDate).adding(days: 1))
        var year = 0, regularDates = Set<String>()
        while true {
            // 표현 가능한 날짜를 넘기면 상태를 바꾸지 않고 오류를 반환한다.
            candidate = try GameDate(candidate.description)
            if candidate.year != year {
                year = candidate.year
                regularDates = Set(try fixtures(year).filter {
                    $0.includes(continuation.homeID) || $0.includes(continuation.awayID)
                }.map { $0.date.description })
            }
            if !regularDates.contains(candidate.description), !occupied.contains(candidate.description) { return candidate }
            candidate = candidate.adding(days: 1)
        }
    }
}

/// 실제 완료 순서의 예산과 현재 기량에 더한 성장분을 고정한다. 과거 보고서는 다시 쓰지 않는다.
struct MatchCompletionSettlement: Codable, Equatable {
    var version = 1
    let date: String
    let order: Int
    let growth: MatchAbilityGrowth?
    let positionBefore: PositionSkill?
    let positionAfter: PositionSkill?

    func validate(match: CareerMatch, original: String) throws {
        guard version == 1, match.completed, order > 0, try GameDate(date) >= GameDate(original) else { throw MatchError.invalidRecord }
        if let expected = match.abilityExperience?.result {
            guard let growth, growth.rawXP == expected.rawXP, growth.participation == expected.participation,
                  growth.quality == expected.quality, growth.awards.count == expected.awards.count else { throw MatchError.invalidRecord }
            for (actual, source) in zip(growth.awards, expected.awards) {
                guard actual.kind == source.kind, actual.rawXP == source.rawXP, actual.before.isFinite,
                      (0...100).contains(actual.before), actual.after == TrainingRules.round(min(100, actual.before + source.after - source.before))
                else { throw MatchError.invalidRecord }
            }
        } else if growth != nil { throw MatchError.invalidRecord }
        if let experience = match.positionExperience {
            guard let positionBefore, let positionAfter, positionBefore.mastery.isFinite,
                  (0...100).contains(positionBefore.mastery), positionBefore.xp.isFinite, (0..<100).contains(positionBefore.xp),
                  positionBefore.mastery < 100 || positionBefore.xp == 0,
                  positionAfter == PositionTrainingRules.adding(experience.gainedXP, to: positionBefore) else { throw MatchError.invalidRecord }
        } else if positionBefore != nil || positionAfter != nil { throw MatchError.invalidRecord }
    }
}

extension CareerMatch {
    var continuationInputAllowed: Bool { continuation == nil || continuation?.phase == .active }
    /// 원 팀에서 실제 교체가 끝난 선수는 직접 출전하지 않고 명시적 자동 마무리만 한다.
    var requiresResumePreparation: Bool { appearance && ownBenchExit == nil }
    var executionFatigue: Double {
        if let continuation {
            // 앞 구간에서 올림해 이미 낸 소수 몫도 다음 구간의 실행 피로에 다시 더하지 않는다.
            return min(100, Double(continuation.sessionFatigue) + max(0, fatigueCost - Double(continuation.sessionPostedCost)))
        }
        return min(100, Double(abilityStats?.fatigue ?? pitching?.startingFatigue ?? 0) + fatigueCost)
    }
}
