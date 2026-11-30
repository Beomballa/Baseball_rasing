import Foundation

/// 경기 판정 RNG와 분리한 날씨 계획이다. 화면 시간·저장 재시도로 추첨하지 않는다.
struct MatchWeather: Codable, Equatable, Sendable {
    // 기상 종료·이월 처리기를 인수한 다음 버전에서만 자연 발생을 켠다.
    static let naturalEventsEnabled = false
    enum Kind: String, Codable, Sendable { case rain, snow }
    struct Window: Codable, Equatable, Sendable {
        let half: Int
        let pitch: Int
    }
    struct Stop: Codable, Equatable, Sendable, Identifiable {
        let index: Int
        let half: Int
        let pitchCount: Int
        let nextPitch: Int
        var noticeSeen = false
        var resumed = false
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
    var pending: Stop? { stops.last.flatMap { $0.resumed ? nil : $0 } }
    var precipitation: Bool { kind != nil && observedHalf >= onsetHalf }

    static func make(fixture: SeasonFixture) -> Self {
        var seed = DomesticSelection.hash("weather-day-v1/" + fixture.id)
        func draw(_ limit: Int) -> Int {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Int((seed >> 32) % UInt64(limit))
        }
        let scenario = draw(100)
        let parts = fixture.date.description.split(separator: "-")
        let snow = parts[1] == "04" && Int(parts[2])! <= 15 && draw(10) == 0
        let count = scenario < 95 ? 0 : scenario < 99 ? 1 : 2
        let unavailable = count > 0 && draw(10) == 0
        let first = Window(half: 2 + draw(8), pitch: 1 + draw(5))
        let second = Window(half: 12 + draw(6), pitch: 1 + draw(5))
        return Self(fixtureID: fixture.id, date: fixture.date.description, homeID: fixture.homeID,
            kind: scenario < 80 ? nil : snow ? .snow : .rain,
            onsetHalf: first.half, windows: count == 0 ? [] : count == 1 ? [first] : [first, second], unavailableOnLast: unavailable)
    }

    func validate() throws {
        _ = try GameDate(date)
        guard version == 1, !fixtureID.isEmpty, !homeID.isEmpty, windows.count <= 2,
              kind != nil || windows.isEmpty, (2...9).contains(onsetHalf), (0...24).contains(observedHalf), pitchesInHalf >= 0,
              stops.count <= windows.count else { throw MatchError.invalidRecord }
        for (i, window) in windows.enumerated() {
            guard (i == 0 ? 2...9 : 12...17).contains(window.half), (1...5).contains(window.pitch) else { throw MatchError.invalidRecord }
        }
        for (i, stop) in stops.enumerated() {
            guard stop.index == i, stop.pitchCount > 0, stop.nextPitch > 0, (windows[i].half...windows[i].half+1).contains(stop.half),
                  i == stops.count-1 || stop.resumed, !stop.resumed || stop.noticeSeen,
                  i == 0 || stop.half >= stops[i-1].half+2 else { throw MatchError.invalidRecord }
        }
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
                plan.stops.append(.init(index: index, half: half, pitchCount: pitchCount, nextPitch: next))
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
        guard let id = weather?.pending?.id else { return }
        try acknowledgeWeather(id: id)
        try resumeWeather(id: id)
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
