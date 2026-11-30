import Foundation

extension CareerMatch {
    func benchCandidates(role: MatchBenchRole, outgoing: String, home: Bool) -> [String] {
        guard let state = bench, let records = playerRecords else { return [] }
        let team = home ? records.home:records.away
        guard let row = team.batting.first(where: { $0.id == outgoing }) ?? team.batting.first(where: { $0.position == "P" }),
              (1...9).contains(row.order) else { return [] }
        if role == .relief {
            return state.team(home:home).pitchers.filter { !state.used($0.id) && $0.id != team.pitching[team.pitcherIndex()].id }.map(\.id)
        }
        return state.team(home:home).fielders.filter { !state.used($0.id) && $0.positions.contains(row.position) }.map(\.id)
    }
    func benchProposals(role: MatchBenchRole, outgoing: String) -> [MatchBenchResponse] {
        (bench?.responses ?? []).filter {
            $0.request.half == half && $0.request.order == benchOrder && $0.request.role == role && $0.request.outgoing == outgoing
        }
    }
    private func benchCandidateScore(_ id: String, role: MatchBenchRole) -> Double {
        if let p=benchFielder(id)?.player {
            switch role {case .pinchRun:return p.speed;case .pinchHit:return p.contact+p.power+p.discipline;default:return p.defense+p.arm}
        }
        return bench?.team(home:isHome).pitchers.first {$0.id == id}.map {$0.velocity+$0.control} ?? 0
    }
    private func benchSuggestedCandidate(role: MatchBenchRole, outgoing: String) -> String? {
        benchCandidates(role:role,outgoing:outgoing,home:isHome).sorted {
            let a=benchCandidateScore($0,role:role),b=benchCandidateScore($1,role:role)
            return a == b ? $0 < $1:a > b
        }.first
    }
    /// 저장된 응답이 제안 횟수의 원장이다. 새 요청 ID나 시트 재열기로 횟수를 초기화하지 않는다.
    func savedBenchResponse(for request: MatchBenchRequest) throws -> MatchBenchResponse? {
        if let saved=bench?.responses.first(where: {$0.id == request.id}) {
            guard saved.request == request else {throw MatchError.invalidInput};return saved
        }
        guard benchWindow,bench?.ownExit == nil,request.half == half,request.order == benchOrder else {return nil}
        return benchProposals(role:request.role,outgoing:request.outgoing).first {
            $0.request.preferred == request.preferred || request.preferred != nil && $0.proposed == request.preferred
        }
    }
    func benchProposalIssue(role: MatchBenchRole, outgoing: String, preferred: String?) -> String? {
        let previous=benchProposals(role:role,outgoing:outgoing)
        guard let first=previous.first else {return nil}
        if previous.count >= 2 {return "이번 교체 기회의 제안을 모두 사용했습니다. 다음 타석에서 다시 확인해 주세요."}
        guard !first.accepted else {return "기용이 확정됐습니다. 현재 명단을 확인해 주세요."}
        guard let preferred else {return "다른 희망 후보 1명을 선택하면 한 번 더 제안할 수 있습니다."}
        let tried=first.proposed ?? first.request.preferred ?? benchSuggestedCandidate(role:role,outgoing:outgoing)
        guard preferred != tried else {return "이미 보낸 후보입니다. 기존 코치 응답을 확인해 주세요."}
        guard benchCandidates(role:role,outgoing:outgoing,home:isHome).contains(preferred) else {return "현재 적격한 다른 후보를 선택해 주세요."}
        return nil
    }
    /// 신규 확률 대신 같은 자리·능력·상태에서 같은 코치 응답을 만든다.
    mutating func requestBench(_ request: MatchBenchRequest) throws -> MatchBenchResponse {
        guard bench != nil else { throw MatchError.invalidInput }
        if let saved=try savedBenchResponse(for:request) {return saved}
        guard weatherInputAllowed, benchWindow, request.half == half, request.order == benchOrder, bench?.ownExit == nil,
              let records = playerRecords else { throw MatchError.stale }
        guard benchProposalIssue(role:request.role,outgoing:request.outgoing,preferred:request.preferred) == nil else {throw MatchError.invalidInput}
        let home = isHome, team = home ? records.home:records.away
        let active = team.pitching[team.pitcherIndex()].id
        let row = team.batting.first(where: { $0.id == request.outgoing })
        let slot = row?.order ?? team.batting.first(where: { $0.position == "P" })?.order ?? 9
        let position = row?.position ?? "P"
        let ids = benchCandidates(role:request.role,outgoing:request.outgoing,home:home)
        let preferred = request.preferred
        let proposed=preferred ?? benchSuggestedCandidate(role:request.role,outgoing:request.outgoing)
        func response(_ accepted: Bool, _ incoming: String?, _ reason: String) -> MatchBenchResponse {
            MatchBenchResponse(request:request,accepted:accepted,incoming:incoming,reason:reason,proposed:proposed)
        }
        var denial: String?
        switch request.role {
        case .relief:
            if offense || request.outgoing != active { denial = "현재 수비 투수에게만 구원을 요청할 수 있습니다." }
        case .pinchRun:
            if !offense || !records.runners.contains(request.outgoing) { denial = "현재 출루한 우리 팀 주자만 교체할 수 있습니다." }
        case .pinchHit:
            if !offense || team.batterID(order:benchOrder,relief:team.pitcherIndex()>0) != request.outgoing { denial = "이번 타석의 타자에게만 대타를 요청할 수 있습니다." }
            if position == "P" { denial = "투수 타순은 구원 교체로 연결합니다." }
        case .defense:
            if offense || row == nil || position == "P" || team.batterID(order:slot-1,relief:team.pitcherIndex()>0) != request.outgoing { denial = "현재 수비 야수의 자리에서 요청해 주세요." }
        }
        if !ids.contains(preferred ?? ids.first ?? "") { denial = preferred == nil ? "적격한 대기 선수가 없습니다." : "지명한 선수를 지금 기용할 수 없습니다. 다른 선수로 대체하지 않습니다." }
        let own = request.outgoing == records.careerID.uuidString
        func score(_ id:String) -> Double {benchCandidateScore(id,role:request.role)}
        let incoming=proposed
        if denial == nil, !own, let incoming {
            let index = DetailedFieldRules.names.firstIndex(of:position)
            let source = index.flatMap { npcAttack?.team(home:home).batters[$0] }
            let defender = index.flatMap { npcFielders?.team(home:home).players[$0] }
            let currentFielder=benchFielder(request.outgoing)?.player
            if request.role == .pinchRun, let base = records.runners.firstIndex(of:request.outgoing),
               score(incoming) <= (runnerProfiles?[base]?.speed ?? defender?.speed ?? 60) { denial = "주력 우위가 없어 현재 주자를 유지합니다." }
            if request.role == .pinchHit, score(incoming) <= (currentFielder.map {$0.contact+$0.power+$0.discipline} ?? source.map {$0.contact+$0.power+$0.discipline} ?? 180) { denial = "타격 능력 우위가 없어 현재 타자를 유지합니다." }
            if request.role == .defense, score(incoming) <= (currentFielder.map {$0.defense+$0.arm} ?? defender.map {$0.defense+$0.arm} ?? 120) { denial = "수비·송구 우위가 없어 현재 야수를 유지합니다." }
            if request.role == .relief {
                let count = pitching?.pitches(home:home,index:team.pitcherIndex()) ?? 0
                let current = team.pitcherIndex() == 0 ? npcAttack?.team(home:home).starter:benchPitcher(home:home,index:team.pitcherIndex())
                if count == 0 || score(incoming) <= (current.map {$0.velocity+$0.control} ?? 120) {
                    denial = count == 0 ? "등판 직후에는 현재 투수의 승부를 이어갑니다.":"구속·제구 우위가 없어 현재 투수의 등판을 유지합니다."
                }
            }
        }
        let result: MatchBenchResponse
        if let denial { result = response(false,nil,denial) }
        else if let incoming {
            if request.role == .relief, let index = team.pitching.firstIndex(where: { $0.id == incoming }) {
                replaceBenchPitcher(home:home,incoming:index,reason:"교체 요청",eventID:request.id)
            } else {
                try replaceBenchFielder(home:home,role:request.role,outgoing:request.outgoing,incoming:incoming,
                                        slot:slot,position:position,reason:"교체 요청",eventID:request.id)
            }
            result = response(true,incoming,"코치가 \(request.role.label) 기용을 확정했습니다.")
        } else { result = response(false,nil,"적격한 대기 선수가 없습니다.") }
        bench?.responses.append(result)
        finalizeAbilityExperience()
        return result
    }
    mutating func replaceBenchFielder(home: Bool, role: MatchBenchRole, outgoing: String, incoming: String,
        slot: Int, position: String, reason: String, eventID: String) throws {
        guard var records = playerRecords, let candidate = benchFielder(incoming), let state=bench, state.team(home:home).fielders.contains(candidate), !state.used(incoming),
              candidate.positions.contains(position), (1...9).contains(slot) else { throw MatchError.invalidInput }
        var team = home ? records.home:records.away
        guard team.batterID(order:slot-1,relief:team.pitcherIndex()>0) == outgoing else { throw MatchError.stale }
        let base = role == .pinchRun ? records.runners.firstIndex(of:outgoing).map {$0+1}:nil
        if role == .pinchRun && base == nil { throw MatchError.stale }
        let change = MatchBenchChange(id:eventID,home:home,role:role,half:half,order:benchOrder,slot:slot,position:position,
            outgoing:outgoing,incoming:incoming,reason:reason,base:base)
        var counts = MatchBattingCounts();counts.hitByPitch=0;counts.stolenBases=0;counts.caughtStealing=0
        team.batting.append(MatchBattingRecord(id:incoming,order:slot,position:position,counts:counts))
        if team.fielding != nil { team.fielding?.append(MatchFieldingRecord(id:incoming,position:position)) }
        team.slotChanges?.append(change);bench?.changes.append(change)
        if let base {
            let previous = runnerProfiles?[base-1]
            let runner = MatchRunnerChange(half:half,order:benchOrder,base:base,slot:slot,original:outgoing,replacement:incoming,
                position:position,responsiblePitcher:previous?.responsiblePitcher)
            team.runnerChanges=(team.runnerChanges ?? [])+[runner];runnerManagement?.changes.append(runner)
            let p = candidate.player
            let profile = FieldRunnerProfile(speed:p.speed,own:false,responsiblePitcher:previous?.responsiblePitcher,id:incoming)
            runnerProfiles?[base-1]=profile;records.runners[base-1]=incoming
            records.earned?.replaceRunner(outgoing,with:profile)
            if officialReview?.pending?.half == half {officialReview?.pending?.inputs.append(.replacement(outgoing,profile))}
        }
        if outgoing == records.careerID.uuidString { bench?.ownExit=MatchBenchOwnExit(half:half,line:line,runners:records.runners) }
        if home {records.home=team} else {records.away=team};playerRecords=records
    }
    mutating func autoBenchRunnerChange() {
        guard half >= 12, abs(homeScore-awayScore)<=2, balls == 0, strikes == 0,
              let state=bench, let records=playerRecords, let last=records.plateTrace?.last,
              last.half == half,last.result == "볼넷",last.order+1 == benchOrder,
              let original=records.runners[0], original != records.careerID.uuidString,
              !state.changes.contains(where: {$0.home == !half.isMultiple(of:2) && $0.role == .pinchRun && $0.reason == "코치 자동 대주자"}),
              let row=records.homeTeam(batting:half).batting.first(where: {$0.id == original}),row.position != "P" else {return}
        let home = !half.isMultiple(of:2)
        let candidates=benchCandidates(role:.pinchRun,outgoing:original,home:home).compactMap(benchFielder).sorted {$0.player.speed == $1.player.speed ? $0.id<$1.id:$0.player.speed>$1.player.speed}
        guard let candidate=candidates.first,candidate.player.speed > (runnerProfiles?[0]?.speed ?? 60) else {return}
        try? replaceBenchFielder(home:home,role:.pinchRun,outgoing:original,incoming:candidate.id,slot:row.order,position:row.position,
            reason:"코치 자동 대주자",eventID:"auto-runner/\(home)/\(half)/\(benchOrder)")
    }
    func validateBench() throws {
        guard let state=bench else {return}
        guard state.version == 1, let expected=MatchBenchState.make(match:self),state.home == expected.home,state.away == expected.away,
              let records=playerRecords,pitching?.version == 2,
              Set(state.changes.map(\.id)).count == state.changes.count,
              Set(state.responses.map(\.id)).count == state.responses.count,
              !state.waiting || !state.waitRequested,
              appearance || (!state.waiting && !state.waitRequested && state.responses.isEmpty),
              !state.waiting || (balls == 0 && strikes == 0 && !completed) else {throw MatchError.invalidRecord}
        for home in [true,false] {
            let team=home ? records.home:records.away, source=state.team(home:home)
            let events=state.changes.filter {$0.home == home}
            var slots=team.lineup,used=Set<String>(),index=0
            for event in events {
                guard (0..<maximumHalf).contains(event.half),(1...9).contains(event.slot),event.order >= 0,
                      event.outgoing != event.incoming,used.insert(event.incoming).inserted, !event.id.isEmpty,
                      event.order <= (event.half.isMultiple(of:2) ? awayOrder:homeOrder),
                      event.base.map({(1...3).contains($0)}) ?? true else {throw MatchError.invalidRecord}
                if event.role == .relief {
                    guard team.pitching.indices.contains(index),event.outgoing == team.pitching[index].id,
                          let next=team.pitching.firstIndex(where: {$0.id == event.incoming}),next>0,
                          source.pitchers.contains(where: {$0.id == event.incoming}) else {throw MatchError.invalidRecord}
                    index=next
                } else {
                    guard slots[event.slot-1] == event.outgoing,let candidate=source.fielders.first(where: {$0.id == event.incoming}),
                          candidate.positions.contains(event.position) else {throw MatchError.invalidRecord}
                    slots[event.slot-1]=event.incoming
                }
            }
            guard team.activePitcherIndex == index,team.slotChanges == events.filter({$0.role != .relief}) else {throw MatchError.invalidRecord}
        }
        guard state.proposalVersion == nil || state.proposalVersion == 1 else {throw MatchError.invalidRecord}
        for response in state.responses {
            if state.proposalVersion == 1 {
                let peers=state.responses.filter {$0.request.half == response.request.half && $0.request.order == response.request.order && $0.request.role == response.request.role && $0.request.outgoing == response.request.outgoing}
                guard peers.count <= 2,Set(peers.map {$0.request.preferred ?? "role-only"}).count == peers.count,
                      !response.accepted || response.proposed == response.incoming else {throw MatchError.invalidRecord}
                if peers.count == 2 {
                    guard !peers[0].accepted,let additional=peers[1].request.preferred,
                          additional != (peers[0].proposed ?? peers[0].request.preferred) else {throw MatchError.invalidRecord}
                }
            }
            guard !response.request.id.isEmpty,response.accepted == (response.incoming != nil),
                  !response.accepted || state.changes.contains(where: {$0.id == response.id && $0.incoming == response.incoming}) else {throw MatchError.invalidRecord}
        }
        if let exit=state.ownExit { guard state.changes.contains(where: {$0.outgoing == records.careerID.uuidString}),exit.half<=half else {throw MatchError.invalidRecord} }
    }
    func validateBenchPitching(_ staff: MatchPitching) throws {
        guard staff.version == 2,let active=staff.active,active.count == 2,active.allSatisfy({(0...3).contains($0)}),
              let counts=staff.counts,let exits=staff.exits,exits.count<=6,
              counts.allSatisfy({staff.allowedTags.contains($0.key) && $0.value>=0}),
              staff.runs.allSatisfy({staff.allowedTags.contains($0.key) && $0.value>=0}),
              staff.tags(home:true).reduce(0,{$0+staff.runs[$1,default:0]}) == awayScore,
              staff.tags(home:false).reduce(0,{$0+staff.runs[$1,default:0]}) == homeScore else {throw MatchError.invalidRecord}
        for home in [true,false] {
            guard staff.count(home:home) == counts[MatchPitching.starterID(home:home),default:0],
                  staff.change(home:home) == exits.first(where: {$0.home == home})?.detail else {throw MatchError.invalidRecord}
            var index=0,used=Set<Int>()
            for exit in exits.filter({$0.home == home}) {
                let c=exit.detail
                guard exit.outgoing == index,(1...3).contains(exit.incoming),used.insert(exit.incoming).inserted,
                      (0..<maximumHalf).contains(c.half),c.half.isMultiple(of:2) == home,(0...3).contains(c.outs),
                      c.pitches == staff.pitches(home:home,index:index),c.pitches>=0,c.order>=0,
                      c.fatigue.isFinite,(0...100).contains(c.fatigue),c.outsAtExit>=0,c.runsAtExit>=0,
                      Set(c.inheritedBases).count == c.inheritedBases.count,c.inheritedBases.allSatisfy({(1...3).contains($0)}),
                      ["투구 수 한도","피로 한도","교체 요청","재개 명단 보완"].contains(c.reason) else {throw MatchError.invalidRecord}
                index=exit.incoming
            }
            guard index == staff.index(home:home),let team=playerRecords.map({home ? $0.home:$0.away}),team.activePitcherIndex == index,
                  team.pitching.count == 4 else {throw MatchError.invalidRecord}
            for i in team.pitching.indices {
                let tag=MatchPitching.tag(home:home,index:i)
                guard team.pitching[i].counts.pitches == counts[tag,default:0],team.pitching[i].counts.runsAllowed == staff.runs[tag,default:0] else {throw MatchError.invalidRecord}
            }
        }
        let profiles=(runnerProfiles ?? []).compactMap {$0}+(fieldPlays ?? []).flatMap {$0.runners.map(\.profile)}
        guard profiles.allSatisfy({$0.responsiblePitcher.map {staff.allowedTags.contains($0)} ?? true}) else {throw MatchError.invalidRecord}
        if role == "pitcher",appearance {guard line.pitches == staff.count(home:isHome),line.runsAllowed == staff.runs[MatchPitching.starterID(home:isHome),default:0] else {throw MatchError.invalidRecord}}
    }
}
