import SwiftUI
import SwiftData

/// 확정 V251 B·V252 A·V254 A: 역할을 먼저 고르고 코치의 한 줄 응답을 같은 자리에서 읽는다.
struct MatchBenchSheet: View {
    let player: CareerPlayer
    let calendar: CareerCalendarState
    let record: CareerMatchRecord
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var match: CareerMatch?
    @State private var role = MatchBenchRole.pinchHit
    @State private var outgoing = ""
    @State private var preferred: String?
    @State private var pending: MatchBenchRequest?
    @State private var pendingRevision: Int?
    @State private var response: MatchBenchResponse?
    @State private var error: String?
    @State private var saving = false
    private var team: MatchTeamRecords? { match.flatMap { $0.isHome ? $0.playerRecords?.home:$0.playerRecords?.away } }
    private func name(_ id: String) -> String { match?.benchName(id,careerName:player.name) ?? "선수 미기록" }
    private var targets: [String] {
        guard let match, let team else { return [] }
        switch role {
        case .relief: return match.offense ? []:[team.pitching[team.pitcherIndex()].id]
        case .pinchRun: return match.offense ? match.playerRecords?.runners.compactMap {$0} ?? []:[]
        case .pinchHit: return match.offense ? [team.batterID(order:match.benchOrder,relief:team.pitcherIndex()>0)]:[]
        case .defense: return match.offense ? []:(0..<9).map {team.batterID(order:$0,relief:team.pitcherIndex()>0)}.filter {id in team.batting.first {$0.id == id}?.position != "P"}
        }
    }
    private var candidates: [String] { match?.benchCandidates(role:role,outgoing:outgoing,home:match?.isHome ?? false) ?? [] }
    private var canRequest: Bool { match?.benchWindow == true && match?.ownBenchExit == nil && !outgoing.isEmpty && !saving && pending == nil && proposalIssue == nil }
    private var proposalIssue:String? {match?.benchProposalIssue(role:role,outgoing:outgoing,preferred:preferred)}
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment:.leading,spacing:24) {
                    if let match {
                        VStack(alignment:.leading,spacing:8) {
                            Text("벤치·불펜").font(.title2.bold()).foregroundStyle(GameTheme.gold)
                            Text("\(match.inningLabel) · \(match.outs)아웃 · \(match.balls)볼 \(match.strikes)스트라이크").font(.subheadline)
                        }
                        if let state=match.bench {
                            if let exit=match.ownBenchExit {
                                MatchBenchExitReport(match:match,exit:exit)
                                Text("남은 경기 자동 진행은 경기 화면에서 직접 선택해 주세요.").font(.subheadline)
                            } else {
                                if !match.benchWindow {
                                    Text(match.completed ? "종료 경기 · 명단 조회" : !match.appearance ? "비출전 경기 · 명단 조회" : state.waitRequested ? "다음 교체 기회 예약됨 · 가까운 타석 경계에서 한 번 대기합니다." : "명단 조회 · 요청은 타석 사이와 공수교대 때 가능합니다.")
                                        .font(.subheadline).foregroundStyle(GameTheme.boardMuted)
                                    if !match.completed && match.appearance && match.continuationInputAllowed {
                                        Button(state.waitRequested ? "교체 기회 예약 취소":"다음 교체 기회 예약") { reserve(!state.waitRequested) }
                                            .buttonStyle(MatchPixelButtonStyle(primary:true)).accessibilityIdentifier("benchReserveOpportunity")
                                    }
                                }
                                roleForm(match)
                            }
                            if let response {
                                VStack(alignment:.leading,spacing:8) {
                                    Text(response.accepted ? "코치 수락":"출전 유지").font(.headline).foregroundStyle(GameTheme.gold)
                                    Text(response.reason).font(.body)
                                    if let incoming=response.incoming { Text("들어온 선수 · "+name(incoming)).font(.body.bold()) }
                                }.accessibilityIdentifier("benchCoachResponse")
                            }
                            if let pending {
                                Text("요청을 저장하지 못했습니다. 출전 선수와 기록은 마지막 저장 상태를 유지합니다.").font(.subheadline)
                                Button("같은 요청 다시 저장") { submit(pending,revision:pendingRevision ?? record.revision) }
                                    .buttonStyle(MatchPixelButtonStyle(primary:true)).disabled(saving).accessibilityIdentifier("benchRetrySave")
                                Button("현재 명단 확인") { self.pending=nil;pendingRevision=nil;reload();resetTarget() }
                                    .buttonStyle(MatchPixelButtonStyle()).disabled(saving)
                            }
                            DisclosureGroup("대기 명단 · 야수 \(state.team(home:match.isHome).fielders.count) · 구원 \(state.team(home:match.isHome).pitchers.count)") {
                                VStack(alignment:.leading,spacing:16) {
                                    ForEach(state.team(home:match.isHome).fielders) { p in
                                        VStack(alignment:.leading,spacing:4) { Text(p.name).font(.body.bold());Text(p.positions.joined(separator:" · ")+" · "+(state.used(p.id) ? "기용 완료":"대기")).font(.subheadline) }
                                    }
                                    ForEach(state.team(home:match.isHome).pitchers,id:\.id) { p in
                                        VStack(alignment:.leading,spacing:4) { Text(p.displayName).font(.body.bold());Text("구원 · "+(state.used(p.id) ? "기용 완료":"대기")).font(.subheadline) }
                                    }
                                }.padding(.top,12)
                            }.accessibilityIdentifier("benchRosterList")
                        } else { Text("이 경기는 기존 명단을 유지합니다. 새 경기부터 3+3 교체 요청을 사용할 수 있습니다.").font(.body) }
                    }
                    if let error { Text(error).font(.subheadline).foregroundStyle(GameTheme.gold).accessibilityIdentifier("benchError") }
                }.padding(16).frame(maxWidth:620,alignment:.leading).frame(maxWidth:.infinity)
            }.background(GameTheme.boardPanel).foregroundStyle(GameTheme.boardInk)
                .navigationTitle("벤치·불펜").navigationBarTitleDisplayMode(.inline)
                .toolbar {ToolbarItem(placement:.topBarTrailing) {Button("닫기") {dismiss()}.frame(minWidth:44,minHeight:44).accessibilityIdentifier("closeBench")}}
        }.tint(GameTheme.gold).onAppear {reload();response=match?.bench?.responses.last;role = match?.offense == false ? .relief:.pinchHit;resetTarget()}
    }
    private func roleForm(_ match: CareerMatch) -> some View {
        VStack(alignment:.leading,spacing:16) {
            Text("요청할 역할").font(.headline)
            Picker("역할",selection:$role) {ForEach(MatchBenchRole.allCases,id:\.rawValue) {Text($0.label).tag($0)}}
                .accessibilityIdentifier("benchRole").disabled(pending != nil || saving)
                .onChange(of:role) {_,_ in resetTarget()}
            if targets.isEmpty {Text("현재 공격·수비 상황에서 요청할 대상이 없습니다.").font(.subheadline)}
            else {
                Picker("나갈 선수",selection:$outgoing) {ForEach(targets,id:\.self) {Text(name($0)).tag($0)}}
                    .accessibilityIdentifier("benchOutgoing").disabled(pending != nil || saving)
                    .onChange(of:outgoing) {_,_ in preferred=nil}
            }
            DisclosureGroup("희망 후보 · "+(preferred.map(name) ?? "코치에게 맡김")) {
                VStack(alignment:.leading,spacing:12) {
                    Button("역할만 요청 · 코치에게 맡김") {preferred=nil}.buttonStyle(MatchPixelButtonStyle(primary:preferred == nil))
                    ForEach(candidates,id:\.self) { id in
                        Button {preferred=id} label: {
                            VStack(alignment:.leading,spacing:4) {Text(name(id)).font(.body.bold());Text(summary(id,match:match)).font(.subheadline)}.frame(maxWidth:.infinity,alignment:.leading)
                        }.buttonStyle(MatchPixelButtonStyle(primary:preferred == id)).accessibilityIdentifier("benchCandidate-"+id)
                    }
                    if candidates.isEmpty {Text("해당 역할에 적격한 미사용 후보가 없습니다.").font(.subheadline)}
                }.padding(.top,12)
            }.disabled(pending != nil || saving)
            if let issue=proposalIssue {Text(issue).font(.subheadline).foregroundStyle(GameTheme.boardMuted).accessibilityIdentifier("benchProposalStatus")}
            else if match.benchProposals(role:role,outgoing:outgoing).count == 1 {
                Text("다른 후보 추가 제안 · 이번 기회의 마지막 요청입니다.").font(.subheadline).accessibilityIdentifier("benchProposalStatus")
            }
            Button("코치에게 \(role.label) 요청") {
                let request=MatchBenchRequest(id:UUID().uuidString,role:role,outgoing:outgoing,preferred:preferred,half:match.half,order:match.benchOrder)
                submit(request,revision:record.revision)
            }.buttonStyle(MatchPixelButtonStyle(primary:true)).disabled(!canRequest).accessibilityIdentifier("benchSubmit")
        }
    }
    private func summary(_ id: String, match: CareerMatch) -> String {
        if let p=match.benchFielder(id)?.player {return "주력 \(Int(p.speed)) · 타격 \(Int(p.contact)) · 수비 \(Int(p.defense)) · 송구 \(Int(p.arm))"}
        if let p=match.bench?.team(home:match.isHome).pitchers.first(where: {$0.id == id}) {return "구속 능력 \(Int(p.velocity)) · 제구 \(Int(p.control))"}
        return "기량 미기록"
    }
    private func resetTarget() {if !targets.contains(outgoing) {outgoing=targets.first ?? ""};preferred=nil}
    private func reload() { do {match=try record.snapshot()} catch {self.error=error.localizedDescription} }
    private func reserve(_ value: Bool) {
        do {try CareerMatchStore.benchOpportunity(player:player,state:calendar,record:record,revision:record.revision,reserve:value,in:context);reload();resetTarget()}
        catch {self.error=error.localizedDescription}
    }
    private func submit(_ request: MatchBenchRequest, revision: Int) {
        guard !saving else {return};saving=true;defer {saving=false}
        do {
            response=try CareerMatchStore.requestBench(player:player,state:calendar,record:record,revision:revision,request:request,in:context)
            pending=nil;pendingRevision=nil;error=nil;reload();resetTarget()
        } catch {pending=request;pendingRevision=revision;self.error=error.localizedDescription;reload()}
    }
}

/// V253 A: 교체 순간 성적은 고정하고, 남긴 주자의 이후 실점은 현재 원장에서 읽는다.
struct MatchBenchExitReport: View {
    let match: CareerMatch
    let exit: MatchBenchOwnExit
    var body: some View {
        VStack(alignment:.leading,spacing:8) {
            Text("내 기록 · 출전 종료").font(.headline).foregroundStyle(GameTheme.gold)
            if match.role == "pitcher" {
                Text("교체 당시 \(exit.line.pitchingOuts/3).\(exit.line.pitchingOuts%3)이닝 · \(exit.line.pitches)구 · \(exit.line.runsAllowed)실점").font(.body.bold())
                let bases=exit.runners.enumerated().compactMap {$0.element == nil ? nil:String($0.offset+1)}
                Text(bases.isEmpty ? "남긴 책임주자 없음":"남긴 책임주자 · \(bases.joined(separator:"·"))루").font(.subheadline)
                Text("현재 \(match.line.runsAllowed)실점 · 강판 후 \(max(0,match.line.runsAllowed-exit.line.runsAllowed))점 반영").font(.subheadline)
            } else {Text("\(exit.line.atBats)타수 \(exit.line.hits)안타 · \(exit.line.rbi)타점").font(.body.bold())}
            Text("교체 이후 동료를 직접 조작하지 않습니다.").font(.subheadline).foregroundStyle(GameTheme.boardMuted)
        }.accessibilityIdentifier("benchOwnExitReport")
    }
}
