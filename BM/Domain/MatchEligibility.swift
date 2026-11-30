import Foundation

/// 새 경기의 실제 시작 명단과 확인된 출전 종료만 기록한다. 과거 nil 원장에는 소급 생성하지 않는다.
struct MatchEligibilityJournal: Codable, Equatable, Sendable {
    struct Member: Codable, Equatable, Sendable {
        let id: String
        let teamID: String
        let positions: [String]
    }
    struct Change: Codable, Equatable, Identifiable, Sendable {
        enum Reason: String, Codable, Sendable { case runnerExit, pitcherExit, fieldExit, registrationExit }
        let id: String
        let playerID: String
        let teamID: String
        let date: String
        let reason: Reason
        let evidence: String
        var label: String {
            switch reason {
            case .runnerExit: "대주자 교체로 출전 종료"
            case .pitcherExit: "강판으로 등판 종료"
            case .registrationExit: "현재 소속이 원 경기 팀과 다름"
            case .fieldExit: "야수 교체로 출전 종료"
            }
        }
    }
    var version = 1
    let fixtureID: String
    let startedOn: String
    let members: [Member]
    var changes: [Change] = []

    static func make(match: CareerMatch, fixtureID: String, date: String) -> Self? {
        guard let records = match.playerRecords else { return nil }
        var members: [Member] = []
        for home in [true, false] {
            let team = home ? records.home : records.away
            guard team.lineup.count == 9 else { return nil }
            var positions: [String: Set<String>] = [:]
            for id in team.lineup {
                guard let row = team.batting.first(where: { $0.id == id }) else { return nil }
                positions[id, default: []].insert(row.position)
            }
            for pitcher in team.pitching { positions[pitcher.id, default: []].insert("P") }
            if let reserve = match.runnerManagement?.reserve(home: home) {
                // 예비 주자의 수비 포지션은 현재 원장에 없으므로 임의로 포수 등으로 등록하지 않는다.
                positions[reserve.id, default: []].insert("PR")
            }
            for fielder in match.bench?.team(home:home).fielders ?? [] { positions[fielder.id, default:[]].formUnion(fielder.positions) }
            members += positions.keys.sorted().map {
                Member(id: $0, teamID: team.teamID, positions: positions[$0]!.sorted())
            }
        }
        return Self(fixtureID: fixtureID, startedOn: date, members: members)
    }

    mutating func observe(_ match: CareerMatch, on date: String) {
        guard let records = match.playerRecords else { return }
        for change in match.runnerManagement?.changes ?? [] {
            let team = change.half.isMultiple(of: 2) ? records.away : records.home
            append(playerID: change.original, teamID: team.teamID, date: date, reason: .runnerExit,
                   evidence: "runner/\(change.half)/\(change.order)/\(change.original)")
        }
        for change in match.bench?.changes ?? [] {
            let team = change.home ? records.home:records.away
            if change.role != .pinchRun {
                append(playerID:change.outgoing,teamID:team.teamID,date:date,reason:change.role == .relief ? .pitcherExit:.fieldExit,evidence:"bench/"+change.id)
            }
        }
        for home in [true, false] {
            let team = home ? records.home : records.away
            if let change = match.pitching?.change(home: home), let starter = team.pitching.first {
                append(playerID: starter.id, teamID: team.teamID, date: date, reason: .pitcherExit,
                       evidence: "pitcher/\(change.half)/\(change.order)/\(starter.id)")
            }
        }
    }

    /// 확인 날짜를 남긴다. 미래 계약 수락만으로 현재 출전 자격을 바꾸지 않는다.
    mutating func observeRegistration(playerID: String, currentTeam: String?, on date: String) {
        guard let member = members.first(where: { $0.id == playerID }), member.teamID != currentTeam else { return }
        append(playerID: playerID, teamID: member.teamID, date: date, reason: .registrationExit,
               evidence: "registration/\(date)/\(currentTeam ?? "unregistered")")
    }
    private mutating func append(playerID: String, teamID: String, date: String, reason: Change.Reason, evidence: String) {
        guard members.contains(where: { $0.id == playerID && $0.teamID == teamID }),
              !changes.contains(where: { $0.playerID == playerID && $0.reason == reason }) else { return }
        changes.append(Change(id: "\(reason.rawValue)/\(teamID)/\(playerID)", playerID: playerID,
                              teamID: teamID, date: date, reason: reason, evidence: evidence))
    }
    func unavailable(_ id: String, on date: String) -> Change? {
        changes.last { $0.playerID == id && $0.date <= date }
    }
    func validate(match: CareerMatch, fixture: String, date: String) throws {
        guard version == 1, fixtureID == fixture, startedOn == date,
              let expected = Self.make(match: match, fixtureID: fixture, date: date), members == expected.members,
              Set(members.map(\.id)).count == members.count,
              Set(changes.map(\.id)).count == changes.count else { throw MatchError.invalidRecord }
        _ = try GameDate(startedOn)
        for change in changes {
            guard try GameDate(change.date) >= GameDate(startedOn), !change.evidence.isEmpty,
                  change.id == "\(change.reason.rawValue)/\(change.teamID)/\(change.playerID)",
                  members.contains(where: { $0.id == change.playerID && $0.teamID == change.teamID }),
                  change.reason != .registrationExit || change.playerID == match.playerRecords?.careerID.uuidString
            else { throw MatchError.invalidRecord }
            if change.reason == .runnerExit {
                guard match.runnerManagement?.changes.contains(where: {
                    $0.original == change.playerID && change.evidence == "runner/\($0.half)/\($0.order)/\($0.original)"
                }) == true else { throw MatchError.invalidRecord }
            }
            if change.reason == .fieldExit {
                guard match.bench?.changes.contains(where: {"bench/"+$0.id == change.evidence && $0.outgoing == change.playerID && $0.role != .relief && $0.role != .pinchRun}) == true else {throw MatchError.invalidRecord}
            }
            if change.reason == .pitcherExit {
                if match.bench?.changes.contains(where: {"bench/"+$0.id == change.evidence && $0.outgoing == change.playerID && $0.role == .relief}) == true {continue}
                guard let records = match.playerRecords else { throw MatchError.invalidRecord }
                let home = records.home.teamID == change.teamID
                guard let exit = match.pitching?.change(home: home),
                      (home ? records.home : records.away).pitching.first?.id == change.playerID,
                      change.evidence == "pitcher/\(exit.half)/\(exit.order)/\(change.playerID)" else { throw MatchError.invalidRecord }
            }
        }
    }
}

/// 현재 명단의 필수 자리만 판정한다. 보충 후보 자료가 없으면 실제 소진이라고 단정하지 않는다.
struct MatchEligibilityAssessment {
    struct Role: Identifiable {
        let position: String
        let playerID: String?
        let available: Bool
        let reason: String
        var id: String { position }
        var label: String { FieldPosition(rawValue: position)?.label ?? (position == "P" ? "투수" : position) }
    }
    struct Team: Identifiable {
        let id: String
        let roles: [Role]
        var status: MatchResumeRosterCheck.Status { roles.count == 9 && roles.allSatisfy(\.available) ? .eligible : .unknown }
    }
    let date: String
    let home: Team
    let away: Team
    var check: MatchResumeRosterCheck {
        MatchResumeRosterCheck(date: date, homeID: home.id, awayID: away.id, home: home.status, away: away.status)
    }
    init(match: CareerMatch, on date: String) {
        self.date = date
        func team(_ home: Bool) -> Team {
            let records = home ? match.playerRecords?.home : match.playerRecords?.away
            let id = records?.teamID ?? match.npcFielders?.team(home: home).teamID ?? ""
            let roles = DetailedFieldRules.names.map { position -> Role in
                guard let ledger = match.eligibility, ledger.startedOn <= date, let records,
                      let initial = records.batting.first(where: { records.lineup.contains($0.id) && $0.position == position })
                else { return Role(position: position, playerID: nil, available: false, reason: "경기 시작 자격 자료 미기록") }
                var current = initial.id
                for change in records.slotChanges ?? [] where change.slot == initial.order && match.resumeChangeVisible(change.id,on:date) {
                    if change.outgoing == current, ledger.unavailable(change.outgoing,on:date) != nil {current=change.incoming}
                }
                for change in records.runnerChanges ?? [] where records.slotChanges == nil && change.slot == initial.order {
                    if change.original == current, ledger.changes.contains(where: {
                        $0.reason == .runnerExit && $0.playerID == change.original && $0.date <= date
                    }) { current = change.replacement }
                }
                let starter = records.pitching.first?.id
                if position == "P", match.pitching?.change(home: home) != nil,
                   ledger.changes.contains(where: { $0.reason == .pitcherExit && $0.playerID == starter && $0.date <= date }) {
                    guard records.pitching.count > 1 else { return Role(position: position, playerID: nil, available: false, reason: "현재 투수 자료 미확인") }
                    if let bench = match.bench {
                        var activeID = records.pitching[0].id
                        for change in bench.changes where change.home == home && change.role == .relief && match.resumeChangeVisible(change.id,on:date) {
                            if change.outgoing == activeID, ledger.unavailable(change.outgoing,on:date) != nil {activeID=change.incoming}
                        }
                        current=activeID
                    } else {current = records.pitching[1].id}
                }
                guard ledger.members.contains(where: { $0.id == current && $0.teamID == id }) else {
                    return Role(position: position, playerID: current, available: false, reason: "현재 선수 자격 자료 미확인")
                }
                if let change = ledger.unavailable(current, on: date) {
                    return Role(position: position, playerID: current, available: false,
                                reason: change.label + " · 대체·보충 후보 확인 필요")
                }
                return Role(position: position, playerID: current, available: true, reason: "시작 명단 · 확인된 출전 불가 변경 없음")
            }
            return Team(id: id, roles: roles)
        }
        home = team(true); away = team(false)
    }
}

/// 원 명단의 확인된 적격 후보만 등록한다. 외부 선수 자료가 없으면 임의로 후보를 만들지 않는다.
struct MatchResumeCandidate: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let date: String
    let home: Bool
    let position: String
    let outgoing: String
    let incoming: String
    var confirmedOn: String? = nil
    var eventID: String {"resume/"+id}
}

extension CareerMatch {
    func resumeChangeVisible(_ eventID:String,on date:String) -> Bool {
        guard let candidate=continuation?.candidates?.first(where: {$0.eventID == eventID}) else {return true}
        return candidate.confirmedOn.map {$0 <= date} ?? false
    }
    func resumeCandidates(home:Bool,position:String,on date:String) -> [String] {
        guard let bench,let ledger=eligibility,let role=MatchEligibilityAssessment(match:self,on:date).team(home).roles.first(where: {$0.position == position}),
              !role.available,let outgoing=role.playerID,ledger.unavailable(outgoing,on:date) != nil else {return []}
        let members=Set(ledger.members.filter {$0.teamID == (home ? playerRecords?.home.teamID:playerRecords?.away.teamID)}.map(\.id))
        let ids=position == "P" ? bench.team(home:home).pitchers.map(\.id):bench.team(home:home).fielders.filter {$0.positions.contains(position)}.map(\.id)
        return ids.filter {members.contains($0) && !bench.used($0) && ledger.unavailable($0,on:date) == nil}
    }
    mutating func registerResumeCandidate(home:Bool,position:String,incoming:String,on date:String) throws -> MatchResumeCandidate {
        if let saved=continuation?.candidates?.last(where: {$0.date == date && $0.home == home && $0.position == position && $0.incoming == incoming}) {return saved}
        guard let continuation,continuation.phase == .held || continuation.phase == .scheduled,
              continuation.rosterCheck?.date == date, !completed,
              let role=MatchEligibilityAssessment(match:self,on:date).team(home).roles.first(where: {$0.position == position}),
              let outgoing=role.playerID,resumeCandidates(home:home,position:position,on:date).contains(incoming) else {throw MatchError.stale}
        let id="\(date)/\(home)/\(position)/\(outgoing)/\(incoming)"
        if let saved=continuation.candidates?.first(where: {$0.id == id}) {return saved}
        guard continuation.candidates?.contains(where: {$0.date == date && $0.home == home && $0.position == position && $0.outgoing == outgoing && $0.confirmedOn == nil}) != true else {throw MatchError.stale}
        let candidate=MatchResumeCandidate(id:id,date:date,home:home,position:position,outgoing:outgoing,incoming:incoming)
        self.continuation?.candidates=(continuation.candidates ?? [])+[candidate]
        return candidate
    }
    /// 필수 결원의 기용은 자발적 교체와 다르다. 기존 카운트를 유지하고 공은 실행하지 않는다.
    mutating func confirmResumeCandidate(_ id:String,on date:String) throws {
        guard let continuation,continuation.phase == .held || continuation.phase == .scheduled,
              let index=continuation.candidates?.firstIndex(where: {$0.id == id}),let candidate=continuation.candidates?[index],
              candidate.date == date, candidate.confirmedOn == nil,
              resumeCandidates(home:candidate.home,position:candidate.position,on:date).contains(candidate.incoming),
              let records=playerRecords else {throw MatchError.stale}
        let team=candidate.home ? records.home:records.away
        if candidate.position == "P",let incoming=team.pitching.firstIndex(where: {$0.id == candidate.incoming}) {
            replaceBenchPitcher(home:candidate.home,incoming:incoming,reason:"재개 명단 보완",eventID:candidate.eventID)
        } else {
            guard let row=team.batting.first(where: {$0.id == candidate.outgoing}) else {throw MatchError.invalidRecord}
            let role:MatchBenchRole=records.runners.contains(candidate.outgoing) ? .pinchRun:.defense
            try replaceBenchFielder(home:candidate.home,role:role,outgoing:candidate.outgoing,incoming:candidate.incoming,
                slot:row.order,position:candidate.position,reason:"재개 명단 보완",eventID:candidate.eventID)
        }
        guard bench?.changes.contains(where: {$0.id == candidate.eventID}) == true else {throw MatchError.invalidRecord}
        self.continuation?.candidates?[index].confirmedOn=date
        if var ledger=eligibility {ledger.observe(self,on:date);eligibility=ledger}
        finalizeAbilityExperience()
    }
    func validateResumeCandidates() throws {
        guard let candidates=continuation?.candidates else {return}
        guard let ledger=eligibility,let bench,Set(candidates.map(\.id)).count == candidates.count else {throw MatchError.invalidRecord}
        for c in candidates {
            let team=c.home ? playerRecords?.home.teamID:playerRecords?.away.teamID
            guard c.date >= ledger.startedOn,c.date <= (continuation?.rosterCheck?.date ?? continuation?.activeDate ?? ""),
                  c.id == "\(c.date)/\(c.home)/\(c.position)/\(c.outgoing)/\(c.incoming)",c.incoming != c.outgoing,
                  ledger.members.contains(where: {$0.id == c.outgoing && $0.teamID == team}),
                  ledger.members.contains(where: {$0.id == c.incoming && $0.teamID == team && $0.positions.contains(c.position)}),
                  ledger.unavailable(c.outgoing,on:c.date) != nil,
                  c.position == "P" ? bench.team(home:c.home).pitchers.contains(where: {$0.id == c.incoming}):bench.team(home:c.home).fielders.contains(where: {$0.id == c.incoming})
            else {throw MatchError.invalidRecord}
            if let confirmed=c.confirmedOn {
                guard confirmed == c.date,let change=bench.changes.first(where: {$0.id == c.eventID}),
                      change.home == c.home,change.position == c.position,change.outgoing == c.outgoing,change.incoming == c.incoming,
                      change.reason == "재개 명단 보완" else {throw MatchError.invalidRecord}
            } else if bench.changes.contains(where: {$0.id == c.eventID}) {throw MatchError.invalidRecord}
        }
    }
}

extension MatchEligibilityAssessment {
    func team(_ home:Bool) -> Team {home ? self.home:self.away}
}
