import SwiftUI
import SwiftData

/// V270 A: 필요한 역할을 먼저 읽고, 명시적 재확인 뒤에만 예약·재개를 변경한다.
struct MatchResumeRosterSheet: View {
    let player: CareerPlayer
    let calendar: CareerCalendarState
    let record: CareerMatchRecord
    let schools: [School]
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var match: CareerMatch?
    @State private var error: String?
    @State private var saving = false
    @State private var notice: String?
    private var assessment: MatchEligibilityAssessment? {
        match.map { MatchEligibilityAssessment(match: $0, on: player.gameDate) }
    }
    private var canResume: Bool {
        guard let match, let continuation = match.continuation else { return false }
        return continuation.phase == .scheduled && continuation.resumeDate == player.gameDate
            && continuation.rosterCheck?.outcome == .eligible && continuation.rosterCheck?.date == player.gameDate
            && (!match.requiresResumePreparation || calendar.hasAction(on: player.gameDate))
    }
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    if let match, let continuation = match.continuation, let assessment {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("필요한 역할").font(.title2.bold()).foregroundStyle(GameTheme.gold)
                            Text("\(match.inningLabel) · \(match.outs)아웃 · \(match.balls)볼 \(match.strikes)스트라이크")
                                .font(.subheadline).foregroundStyle(GameTheme.boardMuted)
                            Text(continuation.resumeDate.map { "재개 예약 · " + $0 } ?? "보류 · 재개일 미배정")
                                .font(.body.bold()).accessibilityIdentifier("resumeRosterReservation")
                        }
                        team(assessment.home, match: match)
                        team(assessment.away, match: match)
                        VStack(alignment: .leading, spacing: 12) {
                            Text("최근 확인 · " + (continuation.rosterCheck?.date ?? "아직 확인하지 않음"))
                                .font(.subheadline).foregroundStyle(GameTheme.boardMuted)
                            Text("명단을 다시 확인해도 투구·교체·개인 보상은 실행하지 않습니다.")
                                .font(.subheadline).fixedSize(horizontal: false, vertical: true)
                            Button("명단 다시 확인") { recheck() }
                                .buttonStyle(MatchPixelButtonStyle(primary: true))
                                .disabled(saving || match.completed || continuation.phase == .active)
                                .accessibilityIdentifier("recheckResumeRoster")
                            if continuation.phase == .scheduled && continuation.resumeDate == player.gameDate {
                                if match.requiresResumePreparation && !calendar.hasAction(on: player.gameDate) {
                                    Text("오늘의 훈련·휴식을 마친 뒤 재개할 수 있습니다.").font(.subheadline)
                                }
                                Button("경기 재개") { resume() }
                                    .buttonStyle(MatchPixelButtonStyle(primary: true)).disabled(!canResume || saving)
                                    .accessibilityIdentifier("resumeFromRoster")
                            }
                        }
                        if let ledger = match.eligibility {
                            DisclosureGroup("자격 확인 이력 · \(ledger.changes.count)건") {
                                VStack(alignment: .leading, spacing: 12) {
                                    Text(ledger.startedOn + " · 경기 시작 명단 기록").font(.subheadline)
                                    ForEach(ledger.changes) { change in
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text(change.date + " · " + name(change.playerID)).font(.body.bold())
                                            Text(change.label).font(.subheadline).foregroundStyle(GameTheme.boardMuted)
                                        }
                                    }
                                }.padding(.top, 8)
                            }.accessibilityIdentifier("resumeEligibilityHistory")
                        } else {
                            Text("이 경기에는 시작 자격 원장이 없습니다. 현재 자료로 소급 승인하지 않습니다.")
                                .font(.subheadline).foregroundStyle(GameTheme.boardMuted)
                        }
                    } else if error == nil { ProgressView("명단 읽는 중") }
                    if let notice {Text(notice).font(.subheadline).foregroundStyle(GameTheme.gold).accessibilityIdentifier("resumeRosterNotice")}
                    if let error { Text(error).font(.subheadline).foregroundStyle(GameTheme.gold).accessibilityIdentifier("resumeRosterError") }
                }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
            }.background(GameTheme.board).foregroundStyle(GameTheme.boardInk)
                .navigationTitle("재개 명단").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("닫기") { dismiss() }.frame(minWidth: 44, minHeight: 44)
                            .accessibilityIdentifier("closeResumeRoster")
                    }
                }
        }.preferredColorScheme(.dark).presentationDragIndicator(.visible)
            .onAppear { reload() }.accessibilityIdentifier("resumeRosterSheet")
    }
    private func name(_ id: String) -> String {
        if id == player.id.uuidString { return player.name }
        let known = NPCIdentity.name(id)
        return known == "이름 미기록" ? "선수 미기록" : known
    }
    private func team(_ team: MatchEligibilityAssessment.Team, match: CareerMatch) -> some View {
        let title = CareerTeamDirectory.name(team.id, schools: schools)
        let checkedToday = match.continuation?.rosterCheck?.date == player.gameDate
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                MatchTeamCrest(teamID: team.id, name: title, schools: schools).frame(width: 32, height: 32)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.headline)
                    Text(team.status == .eligible ? (checkedToday ? "오늘 필수 9자리 확인" : "오늘 출전 자격 재확인 필요") : "출전 자격 확인 필요")
                        .font(.subheadline).foregroundStyle(team.status == .eligible ? GameTheme.boardMuted : GameTheme.gold)
                }
            }
            let missing = team.roles.filter { !$0.available }
            if match.eligibility == nil {
                Text("경기 시작 자격 자료 미기록").font(.body).foregroundStyle(GameTheme.boardMuted)
            }
            ForEach(match.eligibility == nil ? [] : missing) { role in
                VStack(alignment: .leading, spacing: 6) {
                    Text(role.label).font(.title3.bold()).foregroundStyle(GameTheme.gold)
                    if let id = role.playerID { Text(name(id)).font(.body.bold()) }
                    Text(role.reason).font(.subheadline).fixedSize(horizontal: false, vertical: true)
                    candidateActions(home:team.id == match.playerRecords?.home.teamID,role:role,match:match)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            DisclosureGroup("현재 기용 명단 · \(team.roles.filter(\.available).count)명") {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(team.roles.filter(\.available)) { role in
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            Text(role.label).font(.subheadline).foregroundStyle(GameTheme.boardMuted)
                            Text(role.playerID.map(name) ?? "선수 미기록").font(.body)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                }.padding(.top, 8)
            }
        }.padding(16).background(GameTheme.boardPanel)
    }
    @ViewBuilder private func candidateActions(home:Bool,role:MatchEligibilityAssessment.Role,match:CareerMatch) -> some View {
        if match.continuation?.phase != .active && match.continuation?.phase != .completed {
            let registered=match.continuation?.candidates?.last(where: {$0.home == home && $0.position == role.position && $0.outgoing == role.playerID && $0.date == player.gameDate && $0.confirmedOn == nil})
            if let registered {
                Text("등록 후보 · "+name(registered.incoming)).font(.body.bold())
                Text("후보 등록 완료 · 아직 출전하지 않았습니다.").font(.subheadline).foregroundStyle(GameTheme.boardMuted)
                Button("코치에게 기용 요청") {confirm(registered)}.buttonStyle(MatchPixelButtonStyle(primary:true))
                    .disabled(saving).accessibilityIdentifier("confirmResumeCandidate-"+registered.id)
            } else {
                let candidates=match.resumeCandidates(home:home,position:role.position,on:player.gameDate)
                if !candidates.isEmpty {
                    Text("원 명단 · 미사용 적격 후보").font(.subheadline.bold())
                    ForEach(candidates,id:\.self) {id in
                        Button(name(id)+" · 재개 후보 등록") {register(home:home,position:role.position,id:id)}
                            .buttonStyle(MatchPixelButtonStyle()).disabled(saving || match.continuation?.rosterCheck?.date != player.gameDate)
                            .accessibilityIdentifier("registerResumeCandidate-"+id)
                    }
                    if match.continuation?.rosterCheck?.date != player.gameDate {Text("먼저 오늘 명단을 다시 확인해 주세요.").font(.subheadline)}
                } else {
                    Text("확인된 적격 후보가 없습니다. 외부 후보 자료를 확인할 때까지 예약을 유지합니다.")
                        .font(.subheadline).foregroundStyle(GameTheme.boardMuted)
                }
            }
        }
    }
    private func register(home:Bool,position:String,id:String) {
        guard !saving else {return};saving=true;defer {saving=false;reload()}
        do {
            _ = try CareerMatchStore.registerResumeCandidate(player:player,state:calendar,record:record,revision:record.revision,
                home:home,position:position,incoming:id,in:context)
            notice="후보를 등록했습니다. 코치 기용을 확정하면 출전 명단에 반영합니다.";error=nil
        } catch {self.error=error.localizedDescription}
    }
    private func confirm(_ candidate:MatchResumeCandidate) {
        guard !saving else {return};saving=true;defer {saving=false;reload()}
        do {
            try CareerMatchStore.confirmResumeCandidate(player:player,state:calendar,record:record,revision:record.revision,candidateID:candidate.id,in:context)
            notice="코치가 기용을 확정했습니다. 타석·투구는 실행하지 않았습니다.";error=nil
        } catch {self.error=error.localizedDescription}
    }
    private func reload() {
        do { match = try record.snapshot() } catch { self.error = error.localizedDescription }
    }
    private func recheck() {
        guard !saving else { return }; saving = true
        defer { saving = false; reload() }
        do {
            _ = try CareerMatchStore.recheckResumeEligibility(player: player, state: calendar, record: record,
                revision: record.revision, in: context)
            error = nil
        } catch { self.error = error.localizedDescription }
    }
    private func resume() {
        guard canResume, !saving else { return }; saving = true
        defer { saving = false; reload() }
        do {
            try CareerMatchStore.resume(player: player, state: calendar, record: record,
                revision: record.revision, in: context)
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}
