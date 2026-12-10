import SwiftUI

@MainActor struct ManagerAppointmentsView: View {
    let world: ManagerWorld
    let perform: (ManagerJobCommand) throws -> Void
    @State private var selected: ManagerJobOffer?
    @State private var reviewing = false
    @State private var confirming = false
    @State private var failure: String?
    @State private var pending: ManagerJobCommand?
    @Environment(\.dynamicTypeSize) private var typeSize

    private var active: Bool { ManagerJobRules.isOpen(in: world) }
    private var offers: [ManagerJobOffer] { ManagerJobRules.opportunities(in: world) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Group {
                caption("국내 1군 · 감독 커리어")
                club(world.controlledClubID, note: "현재 운영 중")
                if let appointment = world.appointments?.last, appointment.clubID == world.controlledClubID {
                    Text("부임 완료 · " + appointment.appointmentDate)
                        .managementFont(.label).foregroundStyle(ManagerInfoPalette.gold)
                        .accessibilityIdentifier("managerJobCompleted")
                }
                if let agreement = world.jobs?.agreement {
                    Text("합의 완료 · " + name(agreement.offer.clubID))
                        .managementFont(.sectionTitle).foregroundStyle(ManagerInfoPalette.gold)
                        .accessibilityIdentifier("managerJobAgreed")
                    caption("다음 시즌 개막 저장이 완료되면 새 구단에 부임합니다. 그전에는 현재 구단을 운영합니다.")
                } else if !active {
                    caption(world.seasonYear == 2028 ? "지원 가능한 다음 시즌이 없어 새 합의를 할 수 없습니다."
                        : "올 시즌 공식 경기가 모두 끝나면 제의와 공석을 확인할 수 있습니다.")
                        .accessibilityIdentifier("managerJobClosed")
                }
            }
            if let failure {
                caption(failure).foregroundStyle(Color(hex: 0xffc1a3)).accessibilityIdentifier("managerJobError")
            }
            if active && world.jobs?.agreement == nil {
                Text("받은 제의").managementFont(.sectionTitle).accessibilityAddTraits(.isHeader)
                let received = offers.filter { $0.invited || world.jobs?.application(for: $0.clubID)?.successful == true }
                if received.isEmpty { caption("확인할 제의가 없습니다.") }
                ForEach(received) { offer in
                    panel {
                        club(offer.clubID, note: offer.invited ? "구단에서 보낸 제의" : "지원 수락 · 제의 도착")
                        caption("\(offer.openingYear)년 개막 부임 · 지난 시즌 \(offer.clubRank)위")
                        Button("조건 비교") { selected = offer; reviewing = false; failure = nil }
                            .buttonStyle(ManagementButtonStyle())
                            .accessibilityIdentifier("managerJobOffer-" + offer.clubID)
                    }
                }
                Text("직접 지원").managementFont(.sectionTitle).accessibilityAddTraits(.isHeader)
                let vacancies = offers.filter { !$0.invited }
                if vacancies.isEmpty { caption("현재 지원할 공석이 없습니다.") }
                ForEach(vacancies) { offer in
                    panel {
                        club(offer.clubID, note: "감독 공석")
                        caption("지원 기준 · 이번 시즌 \(offer.managerRankRequired)위 이내")
                        if let receipt = world.jobs?.application(for: offer.clubID) {
                            Text(receipt.successful ? "심사 통과 · 받은 제의에서 확인" : "심사 미통과 · 현재 구단 유지")
                                .managementFont(.label).accessibilityIdentifier("managerJobResult-" + offer.clubID)
                        } else {
                            Button("지원하기") { _ = commit(.apply(offer.clubID)) }
                                .buttonStyle(ManagementButtonStyle(variant: .secondary))
                                .accessibilityIdentifier("managerJobApply-" + offer.clubID)
                        }
                    }
                }
            }
            Text("감독 경력").managementFont(.sectionTitle).accessibilityAddTraits(.isHeader)
            let history = world.appointments ?? []
            panel {
                club(history.first?.agreement.offer.fromClubID ?? world.controlledClubID, note: "첫 부임 · 2026년 4월 1일")
            }
            ForEach(history) { appointment in
                panel { club(appointment.clubID, note: "부임 · " + appointment.appointmentDate) }
            }
        }
        .sheet(item: $selected) { offer in
            NavigationStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(reviewing ? "구단 인계 확인" : "부임 조건 비교")
                            .managementFont(.screenTitle).accessibilityAddTraits(.isHeader)
                        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
                            : AnyLayout(HStackLayout(alignment: .top, spacing: 10))
                        layout {
                            clubTerms(offer.fromClubID, label: "현재 구단")
                            clubTerms(offer.clubID, label: "제의 구단")
                        }
                        panel {
                            Text("부임 시점").managementFont(.label)
                            caption("\(offer.openingYear)년 개막 저장 성공 시")
                        }
                        if reviewing {
                            panel {
                                Text("인계할 내용").managementFont(.label)
                                caption("기존 선수단·코치·계약·예산은 각 구단에 남습니다. 이전 경기와 감독 경력은 그대로 기록됩니다.")
                            }
                        }
                        if let failure { caption(failure).accessibilityIdentifier("managerJobSheetError") }
                    }.padding(16)
                }.accessibilityIdentifier("managerJobCompareScroll")
                .safeAreaInset(edge: .bottom) {
                    Button(reviewing ? "부임 합의 확인" : "인계 검토") {
                        if reviewing { confirming = true } else { reviewing = true }
                    }.buttonStyle(ManagementButtonStyle())
                        .accessibilityIdentifier(reviewing ? "managerJobConfirmReview" : "managerJobHandoff")
                        .padding(12).frame(maxWidth: .infinity).background(ManagerInfoPalette.canvas)
                }
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(reviewing ? "조건 비교로" : "닫기") {
                            if reviewing { reviewing = false } else { selected = nil }
                        }.accessibilityIdentifier("managerJobCompareBack")
                    }
                }
                .managementAlert("부임 합의를 저장할까요?", isPresented: $confirming, kind: .confirmation,
                                 identifier: "managerJobAgreementDialog") {
                    Button("돌아가기", role: .cancel) {}.accessibilityIdentifier("managerJobCancelAgreement")
                    Button("부임 합의 저장") {
                        if commit(.agree(offer.id)) { selected = nil; reviewing = false }
                    }.accessibilityIdentifier("managerJobSaveAgreement")
                } message: {
                    Text(name(offer.clubID) + " · \(offer.openingYear)년 개막 시 부임. 지금은 현재 소속과 날짜를 유지합니다.")
                }
                .background(ManagerInfoPalette.canvas)
            }.preferredColorScheme(.dark)
        }
    }

    private func commit(_ action: ManagerJobAction) -> Bool {
        let command: ManagerJobCommand
        if let pending, pending.revision == world.revision, pending.action == action {
            command = pending
        } else {
            command = .init(id: UUID(), revision: world.revision, date: world.gameDate, action: action)
        }
        pending = command
        do { try perform(command); pending = nil; failure = nil; return true }
        catch { failure = error.localizedDescription; return false }
    }

    private func name(_ team: String) -> String { ClubIdentity.resolve(teamID: team)?.name ?? team }

    private func won(_ amount: Int) -> String {
        amount.formatted(.number.locale(Locale(identifier: "ko_KR"))) + "원"
    }

    private func caption(_ content: String) -> some View {
        Text(content).managementFont(.helper).foregroundStyle(ManagerInfoPalette.muted)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func club(_ team: String, note: String) -> some View {
        HStack(spacing: 8) {
            if let identity = ClubIdentity.resolve(teamID: team) {
                Image(identity.asset).resizable().interpolation(.none).scaledToFit()
                    .frame(width: 36, height: 36).accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 3) {
                caption(note)
                Text(name(team)).managementFont(.label).fixedSize(horizontal: false, vertical: true)
            }
        }.accessibilityElement(children: .combine)
    }

    private func clubTerms(_ team: String, label: String) -> some View {
        panel {
            club(team, note: label)
            if let limit = ManagerTransferRules.futureLimit(in: world, team: team) {
                caption("다음 시즌 확정 급여 한도")
                Text(won(limit)).managementFont(.label).monospacedDigit()
            } else if let account = world.finances?.account(for: team) {
                caption("이번 시즌 급여 한도")
                Text(won(account.payrollLimit)).managementFont(.label).monospacedDigit()
            }
            caption("구단 예산은 감독과 함께 이동하지 않습니다.")
        }
    }

    private func panel<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8, content: content)
            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(ManagerInfoPalette.panel)
            .overlay(Rectangle().strokeBorder(ManagerInfoPalette.rule).allowsHitTesting(false))
    }
}
