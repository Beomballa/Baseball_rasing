import Foundation
import SwiftData

@MainActor extension CareerMatchStore {
    /// 공지 확인과 재개를 경기 입력과 분리한다. 같은 사건 재전송은 저장·투구를 반복하지 않는다.
    static func weatherAction(player: CareerPlayer, state: CareerCalendarState, record: CareerMatchRecord,
                              revision: Int, event: Int, resume: Bool, in context: ModelContext,
                              save: CalendarProgression.Save = { try $0.save() }) throws {
        guard player.modelContext === context, state.modelContext === context, record.modelContext === context,
              record.playerID == player.id, state.playerID == player.id, !record.completed else { throw MatchError.stale }
        var match = try record.snapshot()
        guard (!resume || match.continuationInputAllowed), match.weather?.date == record.gameDate,
              record.fixtureID == (try today(player: player, state: state)).id,
              let plan = match.weather, plan.stops.indices.contains(event) else { throw MatchError.stale }
        let saved = plan.stops[event]
        if resume ? saved.resumed : saved.noticeSeen { return }
        guard record.revision == revision, match.weather?.pending?.id == event else { throw MatchError.stale }
        if resume { try match.resumeWeather(id: event) } else { try match.acknowledgeWeather(id: event) }
        try match.weather?.validate()
        record.payload = try JSONEncoder().encode(match); record.revision += 1
        do { try save(context) } catch { context.rollback(); throw error }
    }
}

@MainActor extension AutomaticLeagueStore {
    /// 보류 중에는 재개에 필요한 원장을 보존하고, 종료된 뒤에만 미사용 재생 자료를 걷는다.
    static func discardReplay(_ match: inout CareerMatch) {
        match.fieldPlays = []; match.homeRuns = nil; match.pitchEvents = nil
        match.playerRecords?.plateTrace = nil; match.officialReview = nil
    }

    static func weatherReservations(playerID: UUID, teams: [String], excluding: String? = nil,
                                    in context: ModelContext) throws -> Set<String> {
        var dates = Set<String>()
        for row in try records(playerID:playerID,includePending:true,in:context)
            where row.key != excluding && row.rulesVersion == "native-league-weather-v2" {
            if let value = try row.snapshot().continuation, value.phase != .held,
               teams.contains(where: { $0 == value.homeID || $0 == value.awayID }) {
                dates.insert(value.resumeDate ?? value.activeDate)
            }
        }
        return dates
    }

    /// 타 팀도 원 경기일 순·기존 예약 보호·팀당 하루 한 경기로 배정한다. 사용자 행동은 소비하지 않는다.
    static func scheduleWeatherGames(player: CareerPlayer, state: CareerCalendarState, date: GameDate,
                                     in context: ModelContext) throws {
        let rows = try records(playerID:player.id,includePending:true,in:context)
            .filter { $0.rulesVersion == "native-league-weather-v2" }
            .sorted { ($0.gameDate,$0.key) < ($1.gameDate,$1.key) }
        let owner = player.id
        let personal = try context.fetch(FetchDescriptor<CareerMatchRecord>(predicate:#Predicate { $0.playerID == owner }))
        for row in rows {
            var match = try row.snapshot()
            guard !match.completed, var value = match.continuation, value.phase == .held else { continue }
            let check = MatchEligibilityAssessment(match:match,on:date.description).check
            guard check.outcome == .eligible else { continue }
            var occupied = try weatherReservations(playerID:owner,teams:[value.homeID,value.awayID],excluding:row.key,in:context)
            for record in personal {
                if let c = try record.snapshot().continuation, c.phase != .held,
                   [value.homeID,value.awayID].contains(where: { $0 == c.homeID || $0 == c.awayID }) {
                    occupied.insert(c.resumeDate ?? c.activeDate)
                }
            }
            let assigned = try MatchResumeScheduling.firstFreeDate(for:value,confirmedOn:date,occupied:occupied) { year in
                let expanded = try state.isExpandedCompetition(level:row.competition,year:year)
                return try CareerTeamDirectory.fixtures(level:row.competition,year:year,expanded:expanded)
            }
            value.rosterCheck = check; value.phase = .scheduled; value.resumeDate = assigned.description
            match.continuation = value
            try value.validate(match:match,original:row.gameDate)
            row.payload = try JSONEncoder().encode(match)
        }
    }

    /// 달력의 하루 저장 안에서만 재개한다. 원 날짜·난수·책임은 유지하며 날씨를 다시 뽑지 않는다.
    static func continueWeatherGames(player: CareerPlayer, state: CareerCalendarState, date: GameDate,
                                     in context: ModelContext) throws {
        for row in try records(playerID:player.id,includePending:true,in:context)
            where row.rulesVersion == "native-league-weather-v2" {
            var match = try row.snapshot()
            guard !match.completed, var value = match.continuation,
                  value.phase == .scheduled, value.resumeDate == date.description else { continue }
            let check = MatchEligibilityAssessment(match:match,on:date.description).check
            if check.outcome == .unknown { throw CalendarError.fixturePending }
            if check.outcome == .exhausted {
                value.phase = .held; value.resumeDate = nil; value.rosterCheck = check
                match.continuation = value; row.payload = try JSONEncoder().encode(match); continue
            }
            value.phase = .active; value.activeDate = date.description; value.resumeDate = nil; value.rosterCheck = check
            match.continuation = value; match.resumeCarriedWeather()
            try match.advance(.automatic)
            try match.observeNPCWorkload(on:date.description)
            guard match.completed else { throw LeagueError.invalidRecord }
            _ = try value.post(total:0,on:date.description); value.phase = .completed
            match.continuation = value
            discardReplay(&match)
            row.payload = try JSONEncoder().encode(match); _ = try row.snapshot()
        }
    }

    static func freezeWeatherSeasons(player: CareerPlayer, state: CareerCalendarState, in context: ModelContext) throws {
        let rows = try records(playerID:player.id,includePending:true,in:context)
            .filter { $0.rulesVersion == "native-league-weather-v2" }
        for year in Set(rows.compactMap { Int($0.gameDate.prefix(4)) }) {
            let closing = try GameDate(String(format:"%04d-04-01",year)).adding(days:174)
            if player.gameDate > closing.description {
                CareerSeasonAwardStore.freezeIfDue(player:player,state:state,closingDate:closing,allowDeferredCompletion:true,in:context)
            }
        }
    }
}
