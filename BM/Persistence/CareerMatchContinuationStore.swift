import Foundation
import SwiftData

@MainActor extension CareerMatchStore {
    private static func continuationRecords(playerID: UUID, in context: ModelContext) throws -> [CareerMatchRecord] {
        try context.fetch(FetchDescriptor<CareerMatchRecord>(predicate: #Predicate { $0.playerID == playerID }))
    }

    /// 종료 결과를 만들지 않고 원 경기의 확정 부담과 중단 상태를 함께 저장한다.
    static func suspend(player: CareerPlayer, state: CareerCalendarState, record: CareerMatchRecord,
                        revision: Int, in context: ModelContext,
                        save: CalendarProgression.Save = { try $0.save() }) throws {
        guard player.modelContext === context, state.modelContext === context, record.modelContext === context,
              record.playerID == player.id, record.revision == revision, !record.completed,
              state.playerID == player.id else { throw MatchError.stale }
        try CareerTrainingStore.requireNoPending(player: player, in: context)
        var match = try record.snapshot()
        guard match.continuationVersion == 1 else { throw MatchError.invalidRecord }
        let fixture = try today(player: player, state: state)
        guard record.fixtureID == fixture.id else { throw MatchError.stale }
        if match.continuation == nil {
            match.continuation = MatchContinuation(originalDate: record.gameDate, fixtureNumber: fixture.number,
                homeID: fixture.homeID, awayID: fixture.awayID, activeDate: player.gameDate,
                sessionRawCost: 0, sessionFatigue: record.fatigueBefore)
        }
        guard var continuation = match.continuation,
              continuation.phase == .active || continuation.postings.isEmpty,
              continuation.activeDate == player.gameDate else { throw MatchError.stale }
        let delta = try continuation.post(total: match.appliedFatigueCost, on: player.gameDate)
        continuation.phase = .held; continuation.resumeDate = nil
        match.continuation = continuation
        try continuation.validate(match: match, original: record.gameDate)
        let payload = try JSONEncoder().encode(match)
        record.payload = payload; record.rulesVersion = "native-continuation-v1"; record.revision += 1
        // 상한으로 화면 피로가 덜 늘었어도 청구한 부담은 다시 청구하지 않는다.
        player.fatigue = min(100, player.fatigue + delta); record.fatigueAfter = player.fatigue
        state.revision += 1
        do { try save(context) } catch { context.rollback(); throw error }
    }

    /// 명단 자격을 확인한 호출부가 지정한 공통 빈 날만 예약한다. 조회 실패를 예약으로 바꾸지 않는다.
    static func scheduleResume(player: CareerPlayer, state: CareerCalendarState, record: CareerMatchRecord,
                               revision: Int, on date: GameDate, in context: ModelContext,
                               save: CalendarProgression.Save = { try $0.save() }) throws {
        guard player.modelContext === context, state.modelContext === context, record.modelContext === context,
              record.playerID == player.id, state.playerID == player.id, record.revision == revision,
              !record.completed else { throw MatchError.stale }
        var match = try record.snapshot()
        guard var continuation = match.continuation, continuation.phase == .held,
              date.description > continuation.activeDate, date >= (try GameDate(player.gameDate)) else { throw MatchError.stale }
        // 새 명단 확인 경로는 지정일로 우회하지 않고 첫 빈 날 배정 명령만 사용한다.
        guard continuation.rosterCheck == nil else { throw MatchError.preparation }
        let plan = try state.competition(for: player, year: date.year)
        guard !plan.fixtures.contains(where: { $0.date == date && ($0.includes(continuation.homeID) || $0.includes(continuation.awayID)) }) else { throw MatchError.preparation }
        guard try !AutomaticLeagueStore.weatherReservations(playerID:player.id,teams:[continuation.homeID,continuation.awayID],in:context).contains(date.description) else { throw MatchError.preparation }
        for other in try continuationRecords(playerID: player.id, in: context) where other.key != record.key {
            if let reserved = try other.snapshot().continuation,
               (reserved.resumeDate ?? reserved.activeDate) == date.description,
               reserved.phase != .held,
               [reserved.homeID, reserved.awayID].contains(where: { $0 == continuation.homeID || $0 == continuation.awayID }) {
                throw MatchError.preparation
            }
        }
        continuation.phase = .scheduled; continuation.resumeDate = date.description
        match.continuation = continuation
        try continuation.validate(match: match, original: record.gameDate)
        record.payload = try JSONEncoder().encode(match); record.revision += 1; state.revision += 1
        do { try save(context) } catch { context.rollback(); throw error }
    }

    /// 확인 결과와 예약 변경을 한 번에 저장한다. 실제 자격 조회·후보 기용은 호출부의 별도 책임이다.
    @discardableResult static func reviewResumeRosters(player: CareerPlayer, state: CareerCalendarState,
        revision: Int, confirmations: [MatchResumeRosterConfirmation], in context: ModelContext,
        save: CalendarProgression.Save = { try $0.save() }) throws -> [String: String] {
        guard player.modelContext === context, state.modelContext === context, state.playerID == player.id,
              state.revision == revision, !confirmations.isEmpty,
              Set(confirmations.map(\.key)).count == confirmations.count else { throw MatchError.stale }
        try CareerTrainingStore.requireNoPending(player: player, in: context)
        let today = try GameDate(player.gameDate)
        let records = try continuationRecords(playerID: player.id, in: context)
        let rows = Dictionary(uniqueKeysWithValues: records.map { ($0.key, $0) })
        var matches: [String: CareerMatch] = [:]
        for row in records where row.rulesVersion == "native-continuation-v1" {
            matches[row.key] = try row.snapshot()
        }
        for confirmation in confirmations {
            guard let row = rows[confirmation.key], !row.completed, row.revision == confirmation.revision,
                  var match = matches[row.key], var continuation = match.continuation,
                  continuation.phase == .held || continuation.phase == .scheduled,
                  confirmation.check.date == player.gameDate else { throw MatchError.stale }
            if let candidateID=confirmation.candidateID {
                try match.confirmResumeCandidate(candidateID,on:player.gameDate)
                guard let updated=match.continuation,MatchEligibilityAssessment(match:match,on:player.gameDate).check == confirmation.check else {throw MatchError.invalidRecord}
                continuation=updated
            }
            try confirmation.check.validate(continuation: continuation)
            if let ledger = confirmation.eligibility {
                guard let before = match.eligibility, ledger.fixtureID == before.fixtureID,
                      ledger.startedOn == before.startedOn, ledger.members == before.members,
                      ledger.changes.starts(with: before.changes),
                      ledger.changes.allSatisfy({ $0.date <= player.gameDate }) else { throw MatchError.invalidRecord }
                try ledger.validate(match: match, fixture: row.fixtureID, date: row.gameDate)
                match.eligibility = ledger
            }
            continuation.rosterCheck = confirmation.check
            if confirmation.check.outcome == .exhausted {
                continuation.phase = .held; continuation.resumeDate = nil
            }
            match.continuation = continuation; matches[row.key] = match
        }
        // 함께 확인한 미예약 경기만 원 경기일 순으로 배정하고 기존 예약은 움직이지 않는다.
        let pending = confirmations.map(\.key).filter {
            matches[$0]?.continuation?.phase == .held && matches[$0]?.continuation?.rosterCheck?.outcome == .eligible
        }.sorted { (rows[$0]!.gameDate, $0) < (rows[$1]!.gameDate, $1) }
        for key in pending {
            guard var match = matches[key], var continuation = match.continuation else { throw MatchError.invalidRecord }
            var occupied = Set(matches.filter { $0.key != key }.values.compactMap { other -> String? in
                guard let reserved = other.continuation, reserved.phase != .held,
                      [reserved.homeID, reserved.awayID].contains(where: {
                          $0 == continuation.homeID || $0 == continuation.awayID
                      }) else { return nil }
                return reserved.resumeDate ?? reserved.activeDate
            })
            occupied.formUnion(try AutomaticLeagueStore.weatherReservations(playerID:player.id,teams:[continuation.homeID,continuation.awayID],in:context))
            let assigned = try MatchResumeScheduling.firstFreeDate(for: continuation, confirmedOn: today,
                occupied: occupied, fixtures: { year in
                    if let level = match.competition {
                        let expanded = try state.isExpandedCompetition(level: level, year: year)
                        let ids = CareerTeamDirectory.teams(level: level, expanded: expanded)
                        guard ids.contains(continuation.homeID), ids.contains(continuation.awayID) else { throw CalendarError.invalidGroup }
                        return try CareerTeamDirectory.fixtures(level: level, year: year, expanded: expanded)
                    }
                    guard state.schoolIDs.contains(continuation.homeID), state.schoolIDs.contains(continuation.awayID) else { throw CalendarError.invalidGroup }
                    return try SeasonSchedule.fixtures(year: year, schoolIDs: state.schoolIDs)
                })
            continuation.phase = .scheduled; continuation.resumeDate = assigned.description
            match.continuation = continuation; matches[key] = match
        }
        var updates: [(CareerMatchRecord, Data)] = []
        var assigned: [String: String] = [:]
        for confirmation in confirmations {
            guard let row = rows[confirmation.key], let match = matches[row.key] else { throw MatchError.invalidRecord }
            try match.continuation?.validate(match: match, original: row.gameDate)
            if match != (try row.snapshot()) { updates.append((row, try JSONEncoder().encode(match))) }
            if let date = match.continuation?.resumeDate { assigned[row.key] = date }
        }
        guard !updates.isEmpty else { return assigned }
        for (row, payload) in updates { row.payload = payload; row.revision += 1 }
        state.revision += 1
        do { try save(context) } catch { context.rollback(); throw error }
        return assigned
    }

    /// 실제 시작 명단·교체·당일 소속을 읽고 확인 결과와 배정을 함께 저장한다.
    @discardableResult static func recheckResumeEligibility(player: CareerPlayer, state: CareerCalendarState,
        record: CareerMatchRecord, revision: Int, in context: ModelContext,
        save: CalendarProgression.Save = { try $0.save() }) throws -> MatchEligibilityAssessment {
        guard record.playerID == player.id, record.revision == revision,
              record.modelContext === context, state.modelContext === context,
              player.modelContext === context, state.playerID == player.id else { throw MatchError.stale }
        var match = try record.snapshot()
        guard match.continuation != nil else { throw MatchError.invalidInput }
        if var ledger = match.eligibility {
            ledger.observe(match, on: player.gameDate)
            let retired = try player.lifecycle.retirement != nil
            let team = try retired ? nil : state.displayTeamID(for: player, on: GameDate(player.gameDate))
            ledger.observeRegistration(playerID: player.id.uuidString, currentTeam: team, on: player.gameDate)
            match.eligibility = ledger
        }
        let result = MatchEligibilityAssessment(match: match, on: player.gameDate)
        let confirmation = MatchResumeRosterConfirmation(key: record.key, revision: revision,
            check: result.check, eligibility: match.eligibility)
        _ = try reviewResumeRosters(player: player, state: state, revision: state.revision,
            confirmations: [confirmation], in: context, save: save)
        return result
    }

    /// 후보 등록과 실제 출전은 별도 저장이다. 등록만으로 교체·투구·기록을 만들지 않는다.
    @discardableResult static func registerResumeCandidate(player:CareerPlayer,state:CareerCalendarState,record:CareerMatchRecord,
        revision:Int,home:Bool,position:String,incoming:String,in context:ModelContext,
        save:CalendarProgression.Save = {try $0.save()}) throws -> MatchResumeCandidate {
        guard record.playerID == player.id,record.modelContext === context,player.modelContext === context,
              state.modelContext === context,state.playerID == player.id,record.revision == revision else {throw MatchError.stale}
        var match=try record.snapshot(),before=match
        let candidate=try match.registerResumeCandidate(home:home,position:position,incoming:incoming,on:player.gameDate)
        guard match != before else {return candidate}
        try match.continuation?.validate(match:match,original:record.gameDate)
        record.payload=try JSONEncoder().encode(match);record.revision += 1;state.revision += 1
        do {try save(context)} catch {context.rollback();throw error}
        return candidate
    }
    static func confirmResumeCandidate(player:CareerPlayer,state:CareerCalendarState,record:CareerMatchRecord,
        revision:Int,candidateID:String,in context:ModelContext,save:CalendarProgression.Save = {try $0.save()}) throws {
        guard record.playerID == player.id,record.modelContext === context,player.modelContext === context,
              state.modelContext === context,state.playerID == player.id else {throw MatchError.stale}
        var match=try record.snapshot()
        if match.continuation?.candidates?.contains(where: {$0.id == candidateID && $0.confirmedOn != nil}) == true {return}
        guard record.revision == revision else {throw MatchError.stale}
        try match.confirmResumeCandidate(candidateID,on:player.gameDate)
        let confirmation=MatchResumeRosterConfirmation(key:record.key,revision:revision,
            check:MatchEligibilityAssessment(match:match,on:player.gameDate).check,eligibility:match.eligibility,candidateID:candidateID)
        _ = try reviewResumeRosters(player:player,state:state,revision:state.revision,confirmations:[confirmation],in:context,save:save)
    }

    /// 재개는 준비 상태만 복원한다. 첫 실제 투구·타격은 기존 입력 저장 경로가 처리한다.
    static func resume(player: CareerPlayer, state: CareerCalendarState, record: CareerMatchRecord,
                       revision: Int, in context: ModelContext,
                       save: CalendarProgression.Save = { try $0.save() }) throws {
        guard player.modelContext === context, state.modelContext === context, record.modelContext === context,
              record.playerID == player.id, state.playerID == player.id, record.revision == revision,
              !record.completed else { throw MatchError.stale }
        try CareerTrainingStore.requireNoPending(player: player, in: context)
        var match = try record.snapshot()
        guard var continuation = match.continuation, continuation.phase == .scheduled,
              continuation.resumeDate == player.gameDate else { throw MatchError.stale }
        if let check = continuation.rosterCheck {
            guard check.outcome == .eligible, check.date == player.gameDate else { throw MatchError.preparation }
        }
        guard !match.requiresResumePreparation || state.hasAction(on: player.gameDate) else { throw MatchError.preparation }
        let team = match.isHome ? continuation.homeID : continuation.awayID
        guard try state.displayTeamID(for: player, on: GameDate(player.gameDate)) == team || match.ownBenchExit != nil else { throw MatchError.preparation }
        continuation.activeDate = player.gameDate; continuation.resumeDate = nil; continuation.phase = .active
        continuation.sessionFatigue = player.fatigue; continuation.sessionRawCost = match.fatigueCost
        continuation.sessionPostedCost = continuation.postedCost
        match.continuation = continuation
        match.resumeCarriedWeather()
        try continuation.validate(match: match, original: record.gameDate)
        record.payload = try JSONEncoder().encode(match); record.revision += 1; state.revision += 1
        do { try save(context) } catch { context.rollback(); throw error }
    }

    static func resumedRecord(player: CareerPlayer, state: CareerCalendarState) throws -> CareerMatchRecord? {
        guard let context = state.modelContext,
              context.container.schema.entities.contains(where: { $0.name == "MatchRecord" }) else { return nil }
        let owner = player.id
        // 완료된 일반 경기는 매 투구마다 디코딩하지 않고 중단 경로만 조회한다.
        let candidates = try context.fetch(FetchDescriptor<CareerMatchRecord>(predicate: #Predicate {
            $0.playerID == owner && (!$0.completed || $0.rulesVersion == "native-continuation-v1")
        }))
        let matches = try candidates.filter {
            guard let continuation = try $0.snapshot().continuation else { return false }
            return continuation.phase == .scheduled ? continuation.resumeDate == player.gameDate
                : continuation.phase != .held && continuation.activeDate == player.gameDate && $0.gameDate != player.gameDate
        }
        guard matches.count <= 1 else { throw MatchError.invalidRecord }
        return matches.first
    }

    static func originalFixture(_ record: CareerMatchRecord) throws -> SeasonFixture {
        guard let continuation = try record.snapshot().continuation else { throw MatchError.invalidRecord }
        return SeasonFixture(number: continuation.fixtureNumber, date: try GameDate(record.gameDate),
                             homeID: continuation.homeID, awayID: continuation.awayID)
    }

    static func daySettled(_ record: CareerMatchRecord, on date: String? = nil) throws -> Bool {
        let match = try record.snapshot()
        if match.completed || match.continuation?.phase == .held { return true }
        if let continuation = match.continuation, continuation.phase == .scheduled,
           let resumeDate = continuation.resumeDate { return resumeDate > (date ?? continuation.activeDate) }
        return false
    }

    /// 과거 완료 기록을 건드리지 않고 실제 완료 순서의 잔여 XP와 현재 기량의 증분을 고정한다.
    static func prepareCompletionSettlement(_ match: inout CareerMatch, player: CareerPlayer,
                                            record: CareerMatchRecord, in context: ModelContext) throws {
        let year = try GameDate(record.gameDate).year
        let rows = try continuationRecords(playerID: player.id, in: context).filter { $0.key != record.key && $0.gameDate.hasPrefix(String(year) + "-") }
        let snapshots = try rows.map { try $0.snapshot() }
        guard match.continuation != nil || snapshots.contains(where: { $0.continuation != nil || $0.completionSettlement != nil }) else { return }
        if let original = match.abilityExperience {
            var adjusted = MatchAbilityExperience(year: original.year, age: original.age, fatigue: original.fatigue,
                before: original.before, annualBefore: try annualAbilityXP(playerID: player.id, year: year, records: rows))
            adjusted.result = adjusted.reward(for: match)
            match.abilityExperience = adjusted
        }
        let growth = try match.abilityExperience?.result.map { original in
            MatchAbilityGrowth(rawXP: original.rawXP, participation: original.participation, quality: original.quality,
                awards: try original.awards.map { award in
                    let before = try CareerTrainingStore.value(player: player, code: nil, kind: award.kind, in: context)
                    return MatchAbilityAward(kind: award.kind, rawXP: award.rawXP, before: before,
                        after: TrainingRules.round(min(100, before + award.after - award.before)))
                })
        }
        var positionBefore: PositionSkill?, positionAfter: PositionSkill?
        if let experience = match.positionExperience {
            guard let profile = try PlayerPositionStore.profile(playerID: player.id, in: context) else { throw MatchError.stale }
            let current = try profile.snapshot().skill(experience.position)
            positionBefore = current
            positionAfter = PositionTrainingRules.adding(experience.gainedXP, to: current)
        }
        let order = (snapshots.compactMap { $0.completionSettlement?.order }.max() ?? 0) + 1
        match.completionSettlement = MatchCompletionSettlement(date: player.gameDate, order: order, growth: growth,
            positionBefore: positionBefore, positionAfter: positionAfter)
        if var continuation = match.continuation {
            _ = try continuation.post(total: match.appliedFatigueCost, on: player.gameDate)
            continuation.phase = .completed
            match.continuation = continuation
        }
        try match.continuation?.validate(match: match, original: record.gameDate)
        try match.completionSettlement?.validate(match: match, original: record.gameDate)
    }
}
