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
        guard match.continuationInputAllowed, match.weather?.date == player.gameDate,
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
