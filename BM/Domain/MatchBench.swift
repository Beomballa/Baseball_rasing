import Foundation

struct MatchBenchFielder: Codable, Equatable, Identifiable {
    let player: MatchReserveRunner
    let positions: [String]
    let name: String
    var id: String { player.id }
}
struct MatchBenchTeam: Codable, Equatable {
    let fielders: [MatchBenchFielder]
    let pitchers: [MatchNPCPitcher]
}
enum MatchBenchRole: String, Codable, CaseIterable {
    case pinchHit, pinchRun, defense, relief
    var label: String {
        switch self { case .pinchHit: "대타"; case .pinchRun: "대주자"; case .defense: "수비 교체"; case .relief: "구원 투수" }
    }
}
struct MatchBenchChange: Codable, Equatable, Identifiable {
    let id: String
    let home: Bool
    let role: MatchBenchRole
    let half: Int
    let order: Int
    let slot: Int
    let position: String
    let outgoing: String
    let incoming: String
    let reason: String
    let base: Int?
}
struct MatchPitcherExit: Codable, Equatable {
    let home: Bool
    let outgoing: Int
    let incoming: Int
    let detail: PitcherChange
}
struct MatchBenchRequest: Codable, Equatable, Identifiable {
    let id: String
    let role: MatchBenchRole
    let outgoing: String
    let preferred: String?
    let half: Int
    let order: Int
}
struct MatchBenchResponse: Codable, Equatable, Identifiable {
    let request: MatchBenchRequest
    let accepted: Bool
    let incoming: String?
    let reason: String
    var proposed: String? = nil
    var id: String { request.id }
}
struct MatchBenchOwnExit: Codable, Equatable {
    let half: Int
    let line: MatchLine
    let runners: [String?]
}
/// 양 팀의 고정 3+3 명단과 확정 기용만 저장한다. 요청 초안은 앱 재실행 복원을 약속하지 않는다.
struct MatchBenchState: Codable, Equatable {
    var version = 1
    var proposalVersion: Int? = 1
    let home: MatchBenchTeam
    let away: MatchBenchTeam
    var changes: [MatchBenchChange] = []
    var responses: [MatchBenchResponse] = []
    var waitRequested = false
    var waiting = false
    var ownExit: MatchBenchOwnExit?
    func team(home: Bool) -> MatchBenchTeam { home ? self.home : away }
    func used(_ id: String) -> Bool { changes.contains { $0.incoming == id || $0.outgoing == id } }
    static func make(match: CareerMatch) -> Self? {
        guard let field = match.npcFielders, let attack = match.npcAttack else { return nil }
        return make(field:field,attack:attack)
    }
    static func make(field: MatchNPCFielders, attack: MatchNPCAttack) -> Self {
        func team(_ home: Bool) -> MatchBenchTeam {
            let original = field.team(home: home), source = attack.team(home: home)
            let first = MatchReserveRunner.make(team: original, attack: source)
            let key = "npc-v1/\(attack.competition)/\(attack.year)/\(original.teamID)"
            let roles = [["C"], ["1B","2B","3B","SS"], ["LF","CF","RF"]]
            func stat(_ id: String, _ kind: String, _ offset: Double = 0) -> Double {
                min(95, max(20, original.strength + offset + Double(Int(MatchNPCFielders.hash(id+"/"+kind)%15)-7)))
            }
            let fielders = roles.indices.map { index -> MatchBenchFielder in
                let position = index == 0 ? "C" : index == 1 ? "SS" : "CF"
                let id = index == 0 ? first.id : key+"/\(position)/bench/\(index)"
                let player = index == 0 ? first : MatchReserveRunner(id:id,speed:stat(id,"speed",8),defense:stat(id,"defense"),arm:stat(id,"arm"),
                    contact:stat(id,"contact"),power:stat(id,"power"),discipline:stat(id,"discipline"))
                return MatchBenchFielder(player:player,positions:roles[index],name:NPCIdentity.name(key+"/\(position)/bench/\(index)"))
            }
            let pitchers = [source.relief] + (2...3).map { index in
                let id = key+"/P/bullpen/\(index)"
                return MatchNPCPitcher(id:id,velocity:stat(id,"velocity"),control:stat(id,"control"),pitches:source.relief.pitches,
                    name:NPCIdentity.name(id),profile:source.relief.profile)
            }
            return MatchBenchTeam(fielders:fielders,pitchers:pitchers)
        }
        return Self(home:team(true),away:team(false))
    }
}

extension CareerMatch {
    var ownBenchExit: MatchBenchOwnExit? { bench?.ownExit }
    var ownFieldingActive: Bool { appearance && (bench == nil || (bench?.ownExit == nil && (role != "pitcher" || ownPitcherActive))) }
    var benchOrder: Int { half.isMultiple(of: 2) ? awayOrder : homeOrder }
    var benchWindow: Bool { bench != nil && appearance && !completed && balls == 0 && strikes == 0 && bench?.waiting == true }
    func benchFielder(_ id: String) -> MatchBenchFielder? { (bench?.home.fielders ?? []).first { $0.id == id } ?? bench?.away.fielders.first { $0.id == id } }
    func benchPitcher(home: Bool, index: Int) -> MatchNPCPitcher? {
        guard index > 0, let pitchers = bench?.team(home: home).pitchers, pitchers.indices.contains(index-1) else { return nil }
        return pitchers[index-1]
    }
    func currentPitcherIndex(home: Bool) -> Int { pitching?.index(home: home) ?? 0 }
    func currentPitcherTag(home: Bool) -> String { pitching?.activeID(home: home) ?? MatchPitching.starterID(home: home) }
    func benchName(_ id: String, careerName: String) -> String {
        if id == playerRecords?.careerID.uuidString { return careerName }
        if let fielder = benchFielder(id) { return fielder.name }
        return NPCIdentity.name(id)
    }
    mutating func enableBench() {
        guard bench == nil, half == 0, homeOrder == 0, awayOrder == 0, let roster = MatchBenchState.make(match:self) else { return }
        bench = roster; pitching?.version = 2; pitching?.active = [0,0]; pitching?.counts = [:]; pitching?.exits = []
    }
    mutating func reserveBenchOpportunity() throws {
        guard weatherInputAllowed, bench != nil, appearance, !completed, bench?.ownExit == nil else { throw MatchError.invalidInput }
        if balls == 0 && strikes == 0 { bench?.waiting = true; bench?.waitRequested = false }
        else { bench?.waitRequested = true }
    }
    mutating func releaseBenchWindow() throws {
        guard benchWindow else { throw MatchError.invalidInput }
        bench?.waiting = false; bench?.waitRequested = false
        settle(); finalizeAbilityExperience()
    }
    mutating func observeBenchBoundary(previousHalf: Int, previousOrder: Int) {
        guard bench?.waitRequested == true, !completed, bench?.ownExit == nil,
              balls == 0, strikes == 0, half != previousHalf || homeOrder+awayOrder != previousOrder else { return }
        bench?.waitRequested = false; bench?.waiting = true
    }
    mutating func replaceBenchPitcher(home: Bool, incoming: Int, reason: String, eventID: String? = nil, boundaryHalf: Int? = nil) {
        guard var staff = pitching, staff.version == 2, var records = playerRecords,
              let roster = bench?.team(home:home), (1...3).contains(incoming) else { return }
        var team = home ? records.home : records.away
        let old = staff.index(home:home)
        guard incoming != old, !(staff.exits ?? []).contains(where: { $0.home == home && $0.incoming == incoming }), team.pitching.indices.contains(incoming), roster.pitchers.indices.contains(incoming-1) else { return }
        let own = role == "pitcher" && appearance && home == isHome && old == 0
        let count = staff.pitches(home:home,index:old)
        let atHalf = boundaryHalf ?? half
        let sameHalf = atHalf == half
        let detail = PitcherChange(half:atHalf,outs:sameHalf ? outs:3,order:home ? awayOrder:homeOrder,pitches:count,
            fatigue:own ? executionFatigue:0,reason:reason,inheritedBases:sameHalf ? bases.indices.filter {bases[$0]}.map {$0+1}:[],
            outsAtExit:own ? line.pitchingOuts:0,runsAtExit:staff.runs[MatchPitching.tag(home:home,index:old),default:0])
        staff.exits?.append(.init(home:home,outgoing:old,incoming:incoming,detail:detail))
        if old == 0 { if home {staff.homeChange=detail} else {staff.awayChange=detail} }
        staff.active?[home ? 0:1] = incoming; team.activePitcherIndex = incoming
        let slot = team.batting.first {team.lineup.contains($0.id) && $0.position == "P"}?.order ?? 9
        let change = MatchBenchChange(id:eventID ?? "pitcher/\(home)/\(incoming)",home:home,role:.relief,half:atHalf,order:home ? awayOrder:homeOrder,
            slot:slot,position:"P",outgoing:team.pitching[old].id,incoming:team.pitching[incoming].id,reason:reason,base:nil)
        bench?.changes.append(change)
        if own { bench?.ownExit = MatchBenchOwnExit(half:half,line:line,runners:records.runners.enumerated().map { runnerProfiles?[$0.offset]?.responsiblePitcher == MatchPitching.starterID(home:home) ? $0.element:nil }) }
        if home {records.home=team} else {records.away=team};playerRecords=records;pitching=staff
    }
}
