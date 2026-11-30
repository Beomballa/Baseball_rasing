import Foundation

/// 경기 판정 RNG와 분리한 날씨 계획이다. 화면 시간·저장 재시도로 추첨하지 않는다.
struct MatchWeather: Codable, Equatable, Sendable {
    // 새 경기의 v2 계획만 자연 발생한다. 기존 nil·v1 저장은 다시 추첨하지 않는다.
    static let naturalEventsEnabled = true
    enum Kind: String, Codable, Sendable { case rain, snow }
    struct Window: Codable, Equatable, Sendable {
        let half: Int
        let pitch: Int
    }
    struct Stop: Codable, Equatable, Sendable, Identifiable {
        enum Disposition: String, Codable, Sendable { case carry, ended }
        let index: Int
        let half: Int
        let pitchCount: Int
        let nextPitch: Int
        var noticeSeen = false
        var resumed = false
        var disposition: Disposition? = nil
        var completedHalf: Int? = nil
        var id: Int { index }
    }
    var version = 1
    let fixtureID: String
    let date: String
    let homeID: String
    let kind: Kind?
    var onsetHalf = 2
    let windows: [Window]
    var unavailableOnLast = false
    var stops: [Stop] = []
    var observedHalf = 0
    var pitchesInHalf = 0
    var endedHalf: Int? = nil
    var pending: Stop? { stops.last.flatMap { $0.resumed || $0.disposition == .ended ? nil : $0 } }
    var needsCarry: Bool { pending?.disposition == .carry }
    var precipitation: Bool { kind != nil && observedHalf >= onsetHalf }

    static func make(fixture: SeasonFixture) -> Self {
        var seed = DomesticSelection.hash("weather-day-v1/" + fixture.id)
        func draw(_ limit: Int) -> Int {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Int((seed >> 32) % UInt64(limit))
        }
        let scenario = draw(100)
        let parts = fixture.date.description.split(separator: "-")
        let winter = [11,12,1,2,3].contains(Int(parts[1])!)
        let snow = winter && draw(10) == 0
        let count = scenario < 95 ? 0 : scenario < 99 ? 1 : 2
        let unavailable = count > 0 && draw(10) == 0
        let first = Window(half: 2 + draw(8), pitch: 1 + draw(5))
        let second = Window(half: 12 + draw(6), pitch: 1 + draw(5))
        return Self(version: 2, fixtureID: fixture.id, date: fixture.date.description, homeID: fixture.homeID,
            kind: scenario < 80 ? nil : snow ? .snow : .rain,
            onsetHalf: first.half, windows: count == 0 ? [] : count == 1 ? [first] : [first, second], unavailableOnLast: unavailable)
    }

    func validate() throws {
        _ = try GameDate(date)
        if version == 2, kind == .snow {
            guard [11,12,1,2,3].contains(Int(date.split(separator:"-")[1])!) else { throw MatchError.invalidRecord }
        }
        guard [1,2].contains(version), !fixtureID.isEmpty, !homeID.isEmpty, windows.count <= 2,
              kind != nil || windows.isEmpty, (2...9).contains(onsetHalf), (0...24).contains(observedHalf), pitchesInHalf >= 0,
              stops.count <= windows.count else { throw MatchError.invalidRecord }
        for (i, window) in windows.enumerated() {
            guard (i == 0 ? 2...9 : 12...17).contains(window.half), (1...5).contains(window.pitch) else { throw MatchError.invalidRecord }
        }
        for (i, stop) in stops.enumerated() {
            guard stop.index == i, stop.pitchCount > 0, stop.nextPitch > 0, (windows[i].half...windows[i].half+1).contains(stop.half),
                  i == stops.count-1 || stop.resumed, !stop.resumed || stop.noticeSeen,
                  i == 0 || stop.half >= stops[i-1].half+2 else { throw MatchError.invalidRecord }
            if stop.disposition != nil {
                guard version == 2, unavailableOnLast, i == windows.count-1 else { throw MatchError.invalidRecord }
            }
            if let completedHalf = stop.completedHalf {
                guard completedHalf == stop.half, completedHalf.isMultiple(of:2) else { throw MatchError.invalidRecord }
            }
        }
        if let endedHalf {
            guard version == 2, [12,14,16,18].contains(endedHalf),
                  stops.last?.disposition == .ended, stops.last?.completedHalf == endedHalf else { throw MatchError.invalidRecord }
        } else if stops.last?.disposition == .ended { throw MatchError.invalidRecord }
    }
}

extension CareerMatch {
    var weatherSameDayEligible: Bool {
        guard let plan = weather, let stop = plan.pending else { return false }
        return !plan.unavailableOnLast || stop.index != plan.windows.count - 1
    }
    var weatherInputAllowed: Bool { weather?.pending == nil }
    var canContinueWeatherCPU: Bool {
        weatherInputAllowed && weather?.stops.last?.resumed == true && !completed && appearance
            && bench?.ownExit == nil && bench?.waiting != true && !canPrepareRunning
            && (role == "batter" ? !ownAtBat : offense && ownPitcherActive)
    }
    mutating func continueWeatherCPU() throws {
        guard canContinueWeatherCPU else { throw MatchError.invalidInput }
        settle(); finalizeAbilityExperience()
    }
    mutating func enableWeather(fixture: SeasonFixture, enabled: Bool = MatchWeather.naturalEventsEnabled) {
        guard enabled, MatchWeatherVenues.isOutdoor(fixture.homeID), MatchExtraInnings.competitions.contains(competition ?? ""),
              weather == nil, half == 0, homeOrder == 0, awayOrder == 0 else { return }
        weather = MatchWeather.make(fixture: fixture)
    }
    /// 모든 플레이·어필·도래한 공식 검토가 끝난 뒤, 다음 입력 직전에만 중단한다.
    mutating func observeWeather(previousHalf: Int, previousPitches: Int) {
        guard var plan = weather, !completed, plan.pending == nil,
              let pitchCount = pitchLog?.pitches.count, pitchCount > previousPitches else { return }
        if plan.observedHalf != previousHalf { plan.observedHalf = previousHalf; plan.pitchesInHalf = 0 }
        plan.pitchesInHalf += 1
        let index = plan.stops.count
        if plan.windows.indices.contains(index) {
            let window = plan.windows[index]
            if previousHalf == window.half, plan.pitchesInHalf >= window.pitch,
               index == 0 || previousHalf >= (plan.stops.last?.half ?? 0) + 1 {
                let team = half.isMultiple(of: 2) ? playerRecords?.home : playerRecords?.away
                let next = team.map { $0.pitching[$0.pitcherIndex()].counts.pitches + 1 } ?? 1
                var stop = MatchWeather.Stop(index: index, half: half, pitchCount: pitchCount, nextPitch: next)
                if previousHalf != half, half.isMultiple(of:2) { stop.completedHalf = half }
                if plan.version == 2, plan.unavailableOnLast, index == plan.windows.count-1 {
                    let canEnd = stop.completedHalf != nil && half >= 12 && (homeScore != awayScore || half >= 18)
                    stop.disposition = canEnd ? .ended : .carry
                    if canEnd {
                        plan.endedHalf = half; completed = true
                        // 다음 회 준비로 넣은 0점을 지우고 미진행 공격은 빈칸으로 남긴다.
                        if inningScores?.away.indices.contains(half/2) == true { inningScores?.away[half/2] = nil }
                        while let count = inningScores?.away.count, count > max(9,half/2) {
                            inningScores?.away.removeLast(); inningScores?.home.removeLast()
                        }
                        if var records = playerRecords, var decisions = records.decisions {
                            decisions.finish(records: records); records.decisions = decisions; playerRecords = records
                        }
                    }
                }
                plan.stops.append(stop)
            }
        }
        weather = plan
    }
    mutating func acknowledgeWeather(id: Int) throws {
        guard weather?.pending?.id == id else { throw MatchError.stale }
        weather?.stops[id].noticeSeen = true
    }
    /// 강수 약화·정비 완료는 당일 재개 계획의 확정 자격이다. 3초는 표시만 제어한다.
    mutating func resumeWeather(id: Int) throws {
        guard weatherSameDayEligible, let stop = weather?.pending, stop.id == id, stop.noticeSeen else { throw MatchError.stale }
        weather?.stops[id].resumed = true
    }
    mutating func automaticallyResumeWeather() throws {
        guard weather?.needsCarry != true else { return }
        guard let id = weather?.pending?.id else { return }
        try acknowledgeWeather(id: id)
        try resumeWeather(id: id)
    }

    /// 재개일 배정과 함께 보류한다. 원 경기·실제 부담·기록은 그대로 이어진다.
    mutating func holdWeather(fixture: SeasonFixture, date: String, fatigue: Int) throws -> Int {
        guard weather?.needsCarry == true, continuationVersion == 1 else { throw MatchError.invalidRecord }
        if continuation?.phase == .held || continuation?.phase == .scheduled { return 0 }
        if continuation == nil {
            continuation = MatchContinuation(originalDate: fixture.date.description, fixtureNumber: fixture.number,
                homeID: fixture.homeID, awayID: fixture.awayID, activeDate: date, sessionRawCost: 0, sessionFatigue: fatigue)
        }
        guard var value = continuation, value.activeDate == date else { throw MatchError.stale }
        let delta = try value.post(total: appliedFatigueCost, on: date)
        value.phase = .held; value.resumeDate = nil; continuation = value
        return delta
    }

    mutating func resumeCarriedWeather() {
        guard let stop = weather?.pending, stop.disposition == .carry else { return }
        weather?.stops[stop.id].noticeSeen = true; weather?.stops[stop.id].resumed = true
    }
}

/// 사용자 승인 게임 운영표다. 미술용 turf나 알 수 없는 ID를 야외로 추정하지 않는다.
enum MatchWeatherVenues {
    static let aliases: [String: String] = {
        var result: [String: String] = [:]
        let domestic = ["harbors", "comets", "tides", "stars", "foxes", "falcons", "gears", "silverhorns", "auroras", "crowns"]
        for (i, name) in domestic.enumerated() { result["pro-"+name] = "kbo-\(i)" }
        for i in 0..<15 { result["jp-pro-\(i)"] = "npb-\(i)"; result["us-pro-\(i)"] = "mlb-\(i)" }
        return result
    }()
    static let indoor: Set<String> = ["kbo-3", "mlb-6"]
    static let unknown: Set<String> = ["npb-3", "npb-5", "npb-8", "npb-13", "mlb-7", "mlb-14"]
    static let outdoor = Set(aliases.values).subtracting(indoor).subtracting(unknown)
    static func isOutdoor(_ homeID: String) -> Bool { outdoor.contains(aliases[homeID] ?? homeID) }
}
