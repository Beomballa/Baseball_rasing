import SwiftUI
import UIKit

@MainActor struct ManagerCoachManagementView: View {
    private enum Page: String, CaseIterable {
        case board = "프리셋 배치", library = "코치 관리", recruitment = "코치 영입"
        var identifier: String {
            switch self {
            case .board: "managerCoachBoardTab"
            case .library: "managerCoachLibraryTab"
            case .recruitment: "managerCoachRecruitTab"
            }
        }
    }
    private enum CardPanel { case actions, growth, dismissal }
    private enum UpgradeCardTone {
        case preview, success, failure

        var ink: Color {
            self == .failure ? Color(hex: 0xd6dde1) : ManagerInfoPalette.gold
        }
        var frame: Color {
            switch self {
            case .preview: Color(hex: 0x9e8d67)
            case .success: ManagerInfoPalette.gold
            case .failure: Color(hex: 0x849099)
            }
        }
    }
    private enum RecruitmentIntent {
        case enroll(ManagerCoachRecruitmentEnrollCommand)
        case draw(ManagerCoachDrawCommand)
        case attendance(ManagerCoachAttendanceCommand)
    }
    @State private var world: ManagerWorld
    let career: ManagerCareer
    let store: ManagerWorldStore
    let trainingDraftPending: Bool
    let onSave: (ManagerWorld) -> Void
    @State private var page: Page = .board
    @State private var slot: ManagerCoachPresetSlot = .one
    @State private var drafts: [ManagerCoachPresetSlot: [String]] = [:]
    @State private var field: ManagerCoachSpecialty?
    @State private var filter: ManagerCoachSpecialty?
    @State private var grade: ManagerCoachGrade?
    @State private var reservesOnly = false
    @State private var selectedCard: ManagerCoachCard?
    @State private var hoveredCard: String?
    @State private var cardPanel: CardPanel = .actions
    @State private var pending: ManagerCoachPresetCommand?
    @State private var notice: String?
    @State private var saveFailed = false
    @State private var closingDrafts = false
    @State private var showingAttendance = false
    @State private var drawPresentation: ManagerCoachDrawPresentation?
    @State private var showingDraw = false
    @State private var recruitPending: RecruitmentIntent?
    @State private var attendanceNotice: String?
    @State private var upgradeIntent: ManagerCoachUpgradeRequest?
    @State private var upgradeResult: ManagerCoachUpgradeResult?
    @State private var upgradeError: String?
    @State private var showUpgradeHistory = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize

    init(world: ManagerWorld, career: ManagerCareer, store: ManagerWorldStore,
         trainingDraftPending: Bool, onSave: @escaping (ManagerWorld) -> Void) {
        _world = State(initialValue: world)
        _slot = State(initialValue: world.coachStaff?.presetState.active ?? .one)
        self.career = career; self.store = store
        self.trainingDraftPending = trainingDraftPending; self.onSave = onSave
    }

    private var staff: ManagerCoachPresetState? { world.coachStaff?.presetState }
    private var available: [ManagerCoachCard] { staff?.available ?? [] }
    private var currentDraft: [String] { drafts[slot] ?? base(for: slot) }
    private var locked: Bool { world.play?.activeMatch != nil || trainingDraftPending }
    private var canRecruit: Bool { !locked && pending == nil && recruitPending == nil && upgradeIntent == nil }
    private var editable: Bool { staff != nil && canRecruit }
    private var accent: Color { ManagerInfoPalette.gold }
    private var danger: Color { Color(hex: 0xf0a099) }
    private func base(for slot: ManagerCoachPresetSlot) -> [String] {
        if let saved = staff?.presets[slot] { return saved }
        return slot == .one && staff?.active == nil ? (staff?.legacyIDs ?? []) : []
    }

    var body: some View {
        Group {
            if showingDraw, let display = Binding($drawPresentation) {
                ManagerCoachDrawStage(presentation: display,
                    isOwned: { (staff?.quantities[$0.id] ?? 0) > 0 },
                    canPlace: { canPlaceDrawnCoach($0, in: $1) },
                    onBack: { showingDraw = false },
                    onLibrary: { showingDraw = false; page = .library },
                    onBoard: { prepareDrawnCoach($0, in: $1) })
            } else { managementScreen }
        }.background(ManagerInfoPalette.canvas.ignoresSafeArea())
            .foregroundStyle(ManagerInfoPalette.ink).tint(accent).preferredColorScheme(.dark)
            .sheet(item: $selectedCard, onDismiss: {
                cardPanel = .actions
                upgradeResult = nil; upgradeError = nil; showUpgradeHistory = false
            }) { card in
                actionSheet(card).interactiveDismissDisabled(upgradeIntent != nil)
            }
            .sheet(isPresented: $showingAttendance, onDismiss: { attendanceNotice = nil }) { attendanceSheet }
            .managementAlert("저장하지 않은 프리셋을 닫을까요?", isPresented: $closingDrafts, kind: .confirmation,
                             identifier: "managerCoachDiscardDialog") {
                Button("초안 버리기", role: .destructive) { dismiss() }
                    .accessibilityIdentifier("managerCoachDiscard")
                Button("계속 편집", role: .cancel) { }
            } message: { Text("이미 저장된 배치와 보유 코치는 그대로 남습니다.") }
    }

    private var managementScreen: some View {
        GeometryReader { viewport in
            VStack(spacing: 0) {
                header
                tabs
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        if staff == nil {
                            caption("등록된 코치가 없습니다. 네 분야 모두 공석입니다.")
                                .accessibilityIdentifier("managerCoachUnregistered")
                        } else if locked {
                            caption(trainingDraftPending ? "훈련 초안을 먼저 저장하거나 취소해 주세요." : "진행 중인 경기가 끝나면 배치를 바꿀 수 있습니다.")
                                .accessibilityIdentifier("managerCoachLocked")
                        }
                        switch page {
                        case .board: board(viewport.size.width)
                        case .library: library(viewport.size.width)
                        case .recruitment: recruitment
                        }
                    }.padding(16).frame(maxWidth: 1080).frame(maxWidth: .infinity, alignment: .top)
                }.accessibilityIdentifier("managerCoachScroll")
                footer
            }.background(ManagerInfoPalette.canvas)
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                caption("훈련 · 코치 관리")
                Text("코치 관리").managementFont(.screenTitle).fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader).accessibilityIdentifier("managerCoachHeading")
            }
            Spacer(minLength: 0)
            Button("닫기") { if drafts.isEmpty { dismiss() } else { closingDrafts = true } }
                .buttonStyle(ManagementButtonStyle(variant: .secondary, compact: true))
                .fixedSize().accessibilityIdentifier("managerCoachClose")
        }.padding(.horizontal, 16).padding(.vertical, 10)
    }

    private var tabs: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 6)) : AnyLayout(HStackLayout(spacing: 6))
        return layout {
            ForEach(Page.allCases, id: \.self) { item in
                choiceButton(item.rawValue, selected: page == item, id: item.identifier) { page = item }
            }
        }.padding(.horizontal, 16).padding(.bottom, 10)
            .overlay(alignment: .bottom) { Rectangle().fill(ManagerInfoPalette.rule).frame(height: 1) }
    }

    private func board(_ width: CGFloat) -> some View {
        let columns = typeSize.isAccessibilitySize ? 1 : width >= 740 ? 4 : 2
        let displayed = staff?.cards(for: currentDraft) ?? []
        return VStack(alignment: .leading, spacing: 14) {
            let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 6)) : AnyLayout(HStackLayout(spacing: 6))
            layout {
                ForEach(ManagerCoachPresetSlot.allCases) { option in
                    choiceButton(option.label + (staff?.active == option ? " · 적용 중" : ""),
                                 selected: slot == option, id: "managerCoachPreset-" + String(option.id)) {
                        slot = option; field = nil
                    }.disabled(pending != nil)
                }
            }
            VStack(alignment: .leading, spacing: 10) {
                ViewThatFits(in: .horizontal) {
                    HStack { boardTitle; Spacer(); boardCount }
                    VStack(alignment: .leading, spacing: 5) { boardTitle; boardCount }
                }
                if staff?.active == nil, let legacy = staff?.legacyIDs, !legacy.isEmpty {
                    caption("기존 배치 \(legacy.count)명 유지 중 · 3명 이하로 저장한 뒤 적용할 수 있습니다.")
                }
                if staff?.active == slot, staff?.isApplied(slot) == false {
                    caption("저장한 배치를 적용하기 전까지 기존 배치가 유지됩니다.")
                }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 0), spacing: 8, alignment: .top), count: columns), alignment: .leading, spacing: 8) {
                    ForEach(ManagerCoachSpecialty.allCases) { position in
                        positionTile(position, coach: displayed.first { $0.specialty == position })
                    }
                }
            }.padding(12).background {
                Color(hex: 0x15383e)
                Image(systemName: "diamond").resizable().scaledToFit().frame(width: 240)
                    .foregroundStyle(.white.opacity(0.035)).accessibilityHidden(true)
            }.overlay(Rectangle().strokeBorder(ManagerInfoPalette.rule))
            reserveRail
        }
    }

    private var boardTitle: some View {
        Text("코치 배치").managementFont(.sectionTitle).accessibilityAddTraits(.isHeader)
    }

    private var boardCount: some View {
        Text("\(currentDraft.count) / \(ManagerCoachPresetState.capacity) 배치")
            .managementFont(.label).monospacedDigit().foregroundStyle(accent)
            .accessibilityIdentifier("managerCoachDraftCount")
    }

    private func positionTile(_ position: ManagerCoachSpecialty, coach: ManagerCoachCard?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { field = field == position ? nil : position } label: {
                VStack(alignment: .leading, spacing: 6) {
                    Label(position.label, systemImage: position.icon).managementFont(.helper)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 8) {
                        if let coach { ManagerCoachPortrait(position: position, size: 46) }
                        else {
                            Image(systemName: "person.crop.rectangle").frame(width: 46, height: 46)
                                .foregroundStyle(ManagerInfoPalette.muted).accessibilityHidden(true)
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            Text(coach?.specialty.coachName ?? (field == position ? "등록할 자리" : "공석"))
                                .managementFont(.label).fixedSize(horizontal: false, vertical: true)
                                .accessibilityIdentifier("managerCoachAssignment-" + position.rawValue)
                            if let coach {
                                gradeBadge(coach.grade)
                                Text("Lv.\(staff?.upgradeProgress(coach.id).level ?? 1)").managementFont(.helper)
                            }
                        }
                    }
                }.frame(maxWidth: .infinity, minHeight: 76, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityIdentifier("managerCoachField-" + position.rawValue)
            if let coach, field == position, editable {
                Button("배치 해제") { updateDraft(currentDraft.filter { $0 != coach.id }) }
                    .buttonStyle(ManagementButtonStyle(variant: .secondary, compact: true))
                    .accessibilityIdentifier("managerCoachUnassign-" + position.rawValue)
            }
        }.padding(8).frame(maxWidth: .infinity, alignment: .leading)
            .background(ManagerInfoPalette.canvas.opacity(0.76))
            .overlay(Rectangle().strokeBorder(field == position ? accent : ManagerInfoPalette.rule))
    }

    private var reserveRail: some View {
        let pool = available.filter { !currentDraft.contains($0.id) && (field == nil || field == $0.specialty) }
        return VStack(alignment: .leading, spacing: 8) {
            Text(field.map { "미배치 코치 · " + $0.label } ?? "미배치 코치")
                .managementFont(.sectionTitle).accessibilityAddTraits(.isHeader)
            if pool.isEmpty { caption("이 자리에 배치할 보유 코치가 없습니다.") }
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(pool) { card in
                        Button { open(card) } label: {
                            cardContent(card, placed: false).frame(minWidth: 148, alignment: .leading)
                        }.buttonStyle(.plain).accessibilityIdentifier("managerCoachReserve-" + card.id)
                    }
                }
            }.accessibilityIdentifier("managerCoachReserveRail")
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func library(_ width: CGFloat) -> some View {
        let columns = width >= 740 && !typeSize.isAccessibilitySize ? 2 : 1
        let cards = available.filter { (filter == nil || filter == $0.specialty) && (grade == nil || grade == $0.grade)
            && (!reservesOnly || !currentDraft.contains($0.id)) }
        return VStack(alignment: .leading, spacing: 12) {
            let total = staff?.ownedCount ?? 0
            let inventoryTitle = total == available.count ? "보유 \(available.count)명" : "보유 \(available.count)종 · \(total)장"
            Text(inventoryTitle + " · " + slot.label).managementFont(.sectionTitle)
                .accessibilityIdentifier("managerCoachLibraryCount")
            Toggle("미배치만", isOn: $reservesOnly).managementFont(.label)
                .accessibilityIdentifier("managerCoachReserveFilter")
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 18) { filterMenus }
                VStack(alignment: .leading, spacing: 4) { filterMenus }
            }
            if cards.isEmpty { caption("조건에 맞는 코치가 없습니다.") }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 0)), count: columns), spacing: 8) {
                ForEach(cards) { card in
                    let placed = currentDraft.contains(card.id)
                    VStack(spacing: 0) {
                        Button { open(card) } label: { cardContent(card, placed: placed) }
                            .buttonStyle(.plain).accessibilityIdentifier("managerCoachCard-" + card.id)
                            .accessibilityHint("성장, 배치 또는 해고 메뉴 열기")
                        if columns == 2 {
                            if hoveredCard == card.id {
                                HStack {
                                    Button("성장") { open(card, panel: .growth) }
                                    if !placed {
                                        Button(actionTitle(card)) { open(card) }.disabled(!editable)
                                    }
                                    Button("해고", role: .destructive) { open(card, panel: .dismissal) }.disabled(!editable)
                                }.managementFont(.helper).frame(minHeight: 44).frame(maxWidth: .infinity)
                            } else { Color.clear.frame(height: 44).accessibilityHidden(true) }
                        }
                    }.background(ManagerInfoPalette.panel)
                        .overlay(Rectangle().strokeBorder(hoveredCard == card.id ? accent : ManagerInfoPalette.rule))
                        .onHover { over in
                            if over { hoveredCard = card.id }
                            else if hoveredCard == card.id { hoveredCard = nil }
                        }
                }
            }
        }
    }

    private var filterMenus: some View {
        Group {
            Menu {
                Button("전체 분야") { filter = nil }
                ForEach(ManagerCoachSpecialty.allCases) { position in Button(position.label) { filter = position } }
            } label: { Label(filter?.label ?? "전체 분야", systemImage: "line.3.horizontal.decrease").frame(minHeight: 44) }
                .accessibilityIdentifier("managerCoachSpecialtyFilter")
            Menu {
                Button("전체 등급") { grade = nil }
                ForEach(ManagerCoachGrade.allCases, id: \.self) { rank in Button(rank.rawValue) { grade = rank } }
            } label: { Label(grade.map { $0.rawValue + " 등급" } ?? "전체 등급", systemImage: "chevron.down").frame(minHeight: 44) }
                .accessibilityIdentifier("managerCoachGradeFilter")
        }.managementFont(.helper)
    }

    private var recruitment: some View {
        let tickets = world.coachStaff?.recruitmentTickets(in: world)
        return VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .center, spacing: 12) {
                HStack {
                    Text("스카우트 데스크").managementFont(.label).accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 8)
                    Text(tickets.map { "영입권 \($0)장" } ?? "영입 시작 전")
                        .managementFont(.helper).foregroundStyle(accent).monospacedDigit()
                        .accessibilityIdentifier("managerCoachTicketBalance")
                }
                ManagerCoachScoutArt.envelope.image
                    .frame(maxWidth: 230, minHeight: 150, maxHeight: 170)
                    .accessibilityIdentifier("managerCoachEnvelope")
                VStack(spacing: 3) {
                    Text("스카우트 카드").managementFont(.sectionTitle)
                    caption("봉투를 열고 코치를 만나세요.")
                }
                if let tickets {
                    let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
                    layout {
                        ForEach(ManagerCoachDrawSize.allCases, id: \.rawValue) { size in
                            Button("\(size.rawValue)장 뽑기") {
                                performRecruitment(.draw(.init(id: UUID(), expectedRevision: world.revision,
                                                               expectedGameDate: world.gameDate, size: size)))
                            }.buttonStyle(ManagementButtonStyle(variant: size == .single ? .primary : .secondary, compact: true))
                                .disabled(!canRecruit || tickets < size.ticketCost)
                                .accessibilityHint("영입권 \(size.ticketCost)장 사용")
                                .accessibilityIdentifier("managerCoachDraw-\(size.rawValue)")
                        }
                    }
                } else {
                    caption("기존 팀은 시작 보상 없이 영입을 시작합니다. 저장된 경기와 코치는 그대로입니다.")
                    Button("코치 영입 시작") {
                        performRecruitment(.enroll(.init(id: UUID(), expectedRevision: world.revision, expectedGameDate: world.gameDate)))
                    }.buttonStyle(ManagementButtonStyle(compact: true)).disabled(!canRecruit)
                        .accessibilityIdentifier("managerCoachRecruitEnroll")
                }
            }.padding(12).frame(maxWidth: .infinity).background { ManagerCoachScoutBackdrop().clipped() }
                .overlay { Rectangle().strokeBorder(ManagerInfoPalette.rule).allowsHitTesting(false) }

            if tickets != nil {
                Button("출석 보상 · \(staff?.attendance.count ?? 0) / 30일") { showingAttendance = true }
                    .buttonStyle(ManagementButtonStyle(variant: .secondary, compact: true))
                    .accessibilityIdentifier("managerCoachAttendanceOpen")
            }

            DisclosureGroup("등급별 영입 확률") {
                VStack(spacing: 6) {
                    ForEach(ManagerCoachDrawRules.oddsOrder, id: \.rawValue) { grade in
                        HStack {
                            gradeBadge(grade)
                            Spacer()
                            Text((Double(grade.drawWeight) / Double(ManagerCoachDrawRules.oddsDenominator))
                                .formatted(.percent.precision(.fractionLength(0...2)))).monospacedDigit()
                        }.managementFont(.label)
                    }
                    caption("각 영입은 독립 추첨입니다. 같은 등급에서 네 분야의 확률은 같습니다.")
                }.padding(.vertical, 8)
            }.managementFont(.label).padding(12).background(ManagerInfoPalette.panel)

            if let result = world.coachStaff?.latestRecruitment {
                let inProgress = drawPresentation?.isComplete == false
                Button(inProgress ? "개봉 이어보기" : "최근 영입 결과 · \(result.cards.count)장") {
                    if drawPresentation == nil {
                        drawPresentation = ManagerCoachDrawPresentation(cards: result.cards, completed: true)
                    }
                    showingDraw = true
                }.buttonStyle(ManagementButtonStyle(variant: .secondary, compact: true))
                    .accessibilityIdentifier("managerCoachDrawReview")
            }
        }
    }

    private var attendanceSheet: some View {
        TimelineView(.periodic(from: Date(), by: 60)) { context in
            let localDay = ManagerCoachAttendanceRules.day(for: context.date)
            let claimed = staff?.attendance ?? []
            let next = claimed.count + 1
            let reward = ManagerCoachAttendanceRules.tickets(on: next)
            let alreadyClaimed = claimed.last.map { localDay <= $0.day } ?? false
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 4) {
                            caption("스카우트 데스크 · 한국 시간")
                            Text("출석 보상").managementFont(.sectionTitle).accessibilityAddTraits(.isHeader)
                        }
                        Spacer(minLength: 0)
                        Button("닫기") { showingAttendance = false }
                            .buttonStyle(ManagementButtonStyle(variant: .secondary, compact: true)).fixedSize()
                            .accessibilityIdentifier("managerCoachAttendanceClose")
                    }
                    VStack(spacing: 7) {
                        if let count = claimed.last?.day == localDay ? claimed.last?.tickets : (!alreadyClaimed ? reward : nil) {
                            Text(alreadyClaimed ? "수령한 보상" : "오늘의 보상").managementFont(.helper)
                            ManagerCoachScoutArt.ticket.image.frame(maxWidth: 260, minHeight: 112, maxHeight: 145)
                            Text("영입권 \(count)장").managementFont(.sectionTitle).foregroundStyle(accent)
                                .accessibilityIdentifier("managerCoachAttendanceToday")
                        } else if alreadyClaimed {
                            caption("마지막으로 보상을 받은 날짜 이후에 다시 받을 수 있습니다.")
                        } else {
                            caption("30일 출석을 모두 마쳤습니다.")
                        }
                    }.padding(12).frame(maxWidth: .infinity).background { ManagerCoachScoutBackdrop().clipped() }
                    Text("누적 \(claimed.count) / 30일").managementFont(.label).foregroundStyle(accent)
                        .accessibilityIdentifier("managerCoachAttendanceCount")
                    attendanceTrack(completed: claimed.count, todayClaimed: alreadyClaimed)
                    if let milestone = ManagerCoachAttendanceRules.milestones.keys.sorted().first(where: { $0 > claimed.count }) {
                        caption("다음 보너스 · \(milestone)일차 영입권 \(ManagerCoachAttendanceRules.tickets(on: milestone) ?? 0)장")
                    }
                    if let attendanceNotice { caption(attendanceNotice).accessibilityIdentifier("managerCoachAttendanceNotice") }
                    if let recruitPending, case .attendance = recruitPending {
                        Button("다시 확인") { performRecruitment(recruitPending) }.buttonStyle(ManagementButtonStyle(compact: true))
                    } else {
                        Button(alreadyClaimed ? "수령 완료" : "보상 받기") {
                            performRecruitment(.attendance(.init(id: UUID(), expectedRevision: world.revision,
                                expectedGameDate: world.gameDate, localDay: localDay)))
                        }.buttonStyle(ManagementButtonStyle(compact: true))
                            .disabled(alreadyClaimed || !canRecruit || reward == nil)
                            .accessibilityIdentifier("managerCoachAttendanceClaim")
                    }
                    DisclosureGroup("30일 보상표") {
                        VStack(alignment: .leading, spacing: 7) {
                            caption("아래 날짜 외에는 영입권 1장입니다.")
                            ForEach(ManagerCoachAttendanceRules.milestones.keys.sorted(), id: \.self) { day in
                                HStack {
                                    Text("누적 \(day)일")
                                    Spacer(minLength: 8)
                                    Text("영입권 \(ManagerCoachAttendanceRules.tickets(on: day) ?? 0)장").foregroundStyle(accent)
                                }.managementFont(.label)
                            }
                        }.padding(.vertical, 8)
                    }.managementFont(.label)
                }.padding(16).frame(maxWidth: 580).frame(maxWidth: .infinity, alignment: .center)
            }
        }.background(ManagerInfoPalette.canvas.ignoresSafeArea()).foregroundStyle(ManagerInfoPalette.ink).tint(accent)
    }

    private func attendanceTrack(completed: Int, todayClaimed: Bool) -> some View {
        let target = max(1, min(ManagerCoachAttendanceRules.dayCount, completed + (todayClaimed ? 0 : 1)))
        let start = ((target - 1) / 7) * 7 + 1
        let end = min(ManagerCoachAttendanceRules.dayCount, start + 6)
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 0), spacing: 5),
                                       count: typeSize.isAccessibilitySize ? 2 : 4), spacing: 5) {
            ForEach(start...end, id: \.self) { day in
                let highlight = day == target
                let status = day <= completed ? "완료" : highlight ? "오늘" : ManagerCoachAttendanceRules.milestones[day].map { "\($0)장" } ?? "예정"
                VStack(spacing: 4) {
                    Text("\(day)일").managementFont(.label).monospacedDigit()
                    Text(status).managementFont(.helper).fixedSize(horizontal: false, vertical: true)
                }.padding(6).frame(maxWidth: .infinity, minHeight: 50)
                    .foregroundStyle(highlight ? ManagerInfoPalette.canvas : ManagerInfoPalette.ink)
                    .background(highlight ? accent : ManagerInfoPalette.panel)
                    .overlay(Rectangle().strokeBorder(ManagerInfoPalette.rule))
                    .accessibilityElement(children: .combine)
            }
        }
    }

    private func performRecruitment(_ action: RecruitmentIntent) {
        let intent = recruitPending ?? action
        recruitPending = intent
        do {
            let next: ManagerWorld
            switch intent {
            case let .enroll(command):
                next = try store.enrollCoachRecruitment(command, for: career)
                notice = "코치 영입을 시작했습니다."
            case let .draw(command):
                let saved = try store.drawCoaches(command, for: career)
                next = saved.world; notice = nil
                drawPresentation = ManagerCoachDrawPresentation(cards: saved.result.cards)
                showingDraw = true
            case let .attendance(command):
                let saved = try store.claimCoachAttendance(command, for: career)
                next = saved.world; attendanceNotice = "영입권 \(saved.reward.tickets)장을 받았습니다."
            }
            world = next; onSave(next); recruitPending = nil; saveFailed = false
        } catch {
            saveFailed = true
            if case .attendance = intent { attendanceNotice = "저장을 확인하지 못했습니다. 다시 확인해 주세요." }
            else { notice = "영입 저장을 확인하지 못했습니다. 다시 확인해 주세요." }
        }
    }

    private func canPlaceDrawnCoach(_ card: ManagerCoachCard, in target: ManagerCoachPresetSlot) -> Bool {
        guard editable, let staff, (staff.quantities[card.id] ?? 0) > 0 else { return false }
        let ids = drafts[target] ?? base(for: target)
        if ids.contains(card.id) { return true }
        return staff.cards(for: ids).filter { $0.specialty != card.specialty }.count < ManagerCoachPresetState.capacity
    }

    private func prepareDrawnCoach(_ card: ManagerCoachCard, in target: ManagerCoachPresetSlot) {
        guard canPlaceDrawnCoach(card, in: target), let staff else { return }
        slot = target
        let ids = staff.cards(for: currentDraft).filter { $0.specialty != card.specialty }.map(\.id)
        updateDraft(ids + [card.id])
        field = card.specialty; page = .board; showingDraw = false
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let notice {
                Text(notice).managementFont(.helper).foregroundStyle(saveFailed ? danger : accent)
                    .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("managerCoachNotice")
            }
            if let pending {
                Button("저장 재시도") { perform(pending.action) }.buttonStyle(ManagementButtonStyle(compact: true))
                    .accessibilityIdentifier("managerCoachRetry")
            } else if let recruitPending, !showingAttendance {
                Button("다시 확인") { performRecruitment(recruitPending) }.buttonStyle(ManagementButtonStyle(compact: true))
                    .accessibilityIdentifier("managerCoachRecruitRetry")
            } else if page == .board, staff != nil {
                let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 6)) : AnyLayout(HStackLayout(spacing: 8))
                layout {
                    Button("프리셋 저장") { perform(.save(slot: slot, coachIDs: currentDraft)) }
                        .buttonStyle(ManagementButtonStyle(variant: .secondary, compact: true))
                        .disabled(!editable || drafts[slot] == nil || currentDraft.count > ManagerCoachPresetState.capacity)
                        .accessibilityIdentifier("managerCoachSave")
                    Button(staff?.isApplied(slot) == true ? "적용 중" : "프리셋 적용") { perform(.activate(slot)) }
                        .buttonStyle(ManagementButtonStyle(compact: true))
                        .disabled(!editable || staff?.isApplied(slot) == true || staff?.presets[slot] == nil || drafts[slot] != nil)
                        .accessibilityIdentifier("managerCoachApply")
                }
            }
        }.ifCoachFooterVisible(notice != nil || pending != nil || recruitPending != nil || (page == .board && staff != nil))
    }

    @ViewBuilder private func actionSheet(_ card: ManagerCoachCard) -> some View {
        if cardPanel == .growth {
            upgradeSheet(card)
        } else {
            placementSheet(card)
        }
    }

    private func placementSheet(_ card: ManagerCoachCard) -> some View {
        let current = staff?.cards(for: currentDraft).first { $0.specialty == card.specialty }
        return ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text(cardPanel == .dismissal ? "해고 확인" : slot.label)
                        .managementFont(.sectionTitle).accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button("닫기") { selectedCard = nil }.buttonStyle(ManagementButtonStyle(variant: .secondary, compact: true))
                        .fixedSize().accessibilityIdentifier("managerCoachCardClose")
                }
                cardContent(card, placed: current?.id == card.id)
                if cardPanel == .dismissal {
                    caption(dismissalImpact(card))
                    caption((staff?.quantities[card.id] ?? 0) > 1
                            ? "보유 수량에서 1장을 제거합니다. 다른 카드는 그대로 유지됩니다."
                            : "모든 프리셋에서 빠지고 이 카드의 레벨과 실패 보호도 사라집니다. 강화 지출은 환불되지 않습니다.")
                    Button("해고 확정", role: .destructive) { perform(.dismiss(coachID: card.id)) }
                        .buttonStyle(ManagementButtonStyle(variant: .secondary, compact: true))
                        .foregroundStyle(danger).disabled(!editable).accessibilityIdentifier("managerCoachConfirmDismiss")
                } else {
                    if let current, current.id != card.id {
                        caption("현재 " + current.grade.rawValue + " → " + card.grade.rawValue)
                    }
                    Button(actionTitle(card)) {
                        let ids = currentDraft.filter { $0 != current?.id }
                        updateDraft(current?.id == card.id ? ids : ids + [card.id])
                        field = card.specialty; page = .board; selectedCard = nil
                    }.buttonStyle(ManagementButtonStyle(compact: true))
                        .disabled(!editable || (current == nil && currentDraft.count >= ManagerCoachPresetState.capacity))
                        .accessibilityIdentifier("managerCoachPlace")
                    if current == nil && currentDraft.count >= ManagerCoachPresetState.capacity {
                        caption("이미 3명이 배치되어 있습니다. 먼저 한 자리를 비워 주세요.")
                    }
                    Button("성장") { cardPanel = .growth }.buttonStyle(ManagementButtonStyle(variant: .secondary, compact: true))
                        .accessibilityIdentifier("managerCoachGrowth")
                    Button("해고", role: .destructive) { cardPanel = .dismissal }
                        .frame(minHeight: 44).foregroundStyle(danger).disabled(!editable)
                        .accessibilityIdentifier("managerCoachDismiss")
                }
                if saveFailed, let notice {
                    Text(notice).managementFont(.helper).foregroundStyle(danger)
                    if let pending {
                        Button("저장 재시도") { perform(pending.action) }.buttonStyle(ManagementButtonStyle(compact: true))
                    }
                }
            }.padding(16).frame(maxWidth: 560).frame(maxWidth: .infinity, alignment: .center)
        }.background(ManagerInfoPalette.canvas.ignoresSafeArea())
            .presentationDetents(typeSize.isAccessibilitySize ? [.large] : [.medium, .large])
            .foregroundStyle(ManagerInfoPalette.ink).tint(accent)
    }

    private func upgradeSheet(_ card: ManagerCoachCard) -> some View {
        let progress = staff?.upgradeProgress(card.id) ?? .init()
        let budget = try? ManagerCoachUpgradeRules.budget(in: world, revision: world.revision,
                                                          spent: ManagerCoachUpgradeRules.spent(in: world))
        let quote = staff.flatMap { try? ManagerCoachUpgradeRules.quote(for: card.id, state: $0) }
        return VStack(spacing: 0) {
            HStack(alignment: .center) {
                Text("코치 성장").managementFont(.sectionTitle).accessibilityAddTraits(.isHeader)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button("닫기") { selectedCard = nil }
                    .buttonStyle(ManagementButtonStyle(variant: .secondary, compact: true)).fixedSize()
                    .disabled(upgradeIntent != nil).accessibilityIdentifier("managerCoachCardClose")
            }.padding(12).background(ManagerInfoPalette.canvas)
            ScrollViewReader { scroll in
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if let result = upgradeResult {
                            upgradeOutcomeHeading(result)
                        } else if let quote {
                            upgradeHeading(quote.usesProtection ? "실패 보호 적용" : "강화 확인",
                                           detail: "Lv.\(quote.fromLevel) → Lv.\(quote.targetLevel)",
                                           icon: quote.usesProtection ? "shield.checkered" : "arrow.up")
                        } else {
                            upgradeHeading("강화 상태", detail: progress.level >= ManagerCoachUpgradeRules.maximum(card.grade)
                                           ? "최고 레벨 Lv.\(progress.level)" : "강화할 수 없습니다.", icon: "star")
                        }
                        upgradePortrait(card, level: upgradeResult?.levelAfter ?? progress.level,
                                        tone: upgradeResult.map { $0.succeeded ? .success : .failure } ?? .preview)
                        if let result = upgradeResult {
                            upgradeResultBody(card, result: result, budget: budget)
                        } else if let quote {
                            upgradeConfirmation(card, quote: quote, budget: budget)
                        } else {
                            caption("등급 \(card.grade.rawValue) · 현재 배치와 최고 레벨의 효과를 유지합니다.")
                                .accessibilityIdentifier("managerCoachUpgradeMax")
                        }
                        if upgradeResult == nil {
                            caption("적용 중인 프리셋의 담당 선수에게만 다음 날짜 정산 때 효과가 반영됩니다. 코치 자체의 컨디션은 사용하지 않습니다.")
                                .accessibilityIdentifier("managerCoachGrowthNotice")
                        }
                        upgradeHistory(for: card)
                    }.padding(12).frame(maxWidth: 560).frame(maxWidth: .infinity, alignment: .center)
                        .id("coach-upgrade-top")
                }.accessibilityIdentifier("managerCoachUpgradeScroll")
                .onChange(of: upgradeResult) { _, _ in
                    scroll.scrollTo("coach-upgrade-top", anchor: .top)
                }
            }
        }.background(ManagerInfoPalette.canvas.ignoresSafeArea())
            .presentationDetents([.large]).foregroundStyle(ManagerInfoPalette.ink).tint(accent)
    }

    private func upgradeHeading(_ title: String, detail: String, icon: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(title, systemImage: icon).managementFont(.label).foregroundStyle(accent)
                .accessibilityIdentifier("managerCoachUpgradeState")
            Text(detail).managementFont(.screenTitle).fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("managerCoachUpgradeLevel")
        }.frame(maxWidth: .infinity, alignment: .leading).accessibilityAddTraits(.isHeader)
    }

    private func upgradeOutcomeHeading(_ result: ManagerCoachUpgradeResult) -> some View {
        let tone: UpgradeCardTone = result.succeeded ? .success : .failure
        return HStack(alignment: .center, spacing: 12) {
            Image(systemName: result.succeeded ? "checkmark.seal.fill" : "xmark.circle")
                .font(.system(size: 27, weight: .semibold))
                .foregroundStyle(tone.ink)
                .frame(width: 44, height: 44)
                .background(tone.ink.opacity(0.13), in: ManagementStepFrame())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(result.succeeded ? "강화 성공" : "강화 실패")
                    .managementFont(.label).foregroundStyle(tone.ink)
                    .accessibilityIdentifier("managerCoachUpgradeState")
                Text(result.succeeded ? "Lv.\(result.levelAfter) 달성" : "Lv.\(result.levelAfter) 유지")
                    .managementFont(.screenTitle).fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader).accessibilityIdentifier("managerCoachUpgradeLevel")
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func upgradePortrait(_ card: ManagerCoachCard, level: Int, tone: UpgradeCardTone) -> some View {
        let muted = tone == .failure
        return VStack(spacing: 5) {
            Group {
                if typeSize.isAccessibilitySize {
                    HStack(alignment: .top, spacing: 8) {
                        ManagerCoachPortrait(position: card.specialty, size: 84)
                        gradeBadge(card.grade).background(ManagerInfoPalette.canvas)
                    }
                } else {
                    ManagerCoachPortrait(position: card.specialty, size: 106)
                        .overlay(alignment: .topTrailing) { gradeBadge(card.grade).background(ManagerInfoPalette.canvas) }
                }
            }.saturation(muted ? 0.08 : 1)
            Text(card.specialty.coachName).managementFont(.sectionTitle)
            caption(card.specialty.label + " · " + card.specialty.target).multilineTextAlignment(.center)
            Text("Lv.\(level)").managementFont(.metric).foregroundStyle(tone.ink).monospacedDigit()
        }.foregroundStyle(muted ? tone.ink : ManagerInfoPalette.ink)
            .fixedSize(horizontal: false, vertical: true)
            .padding(10).background(muted ? Color(hex: 0x363c43) : Color(hex: 0x163c3b))
            .overlay {
                Rectangle().strokeBorder(tone.frame, lineWidth: tone == .success ? 3 : 1)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
            .shadow(color: tone == .success ? accent.opacity(0.5) : .clear, radius: 11)
            .scaleEffect(tone == .success && !reduceMotion ? 1.02 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.35), value: tone)
            .frame(maxWidth: .infinity).padding(10)
            .background {
                GeometryReader { area in
                    Image("ManagerLockerroom").resizable().interpolation(.none).scaledToFill()
                        .frame(width: area.size.width, height: area.size.height).clipped()
                        .saturation(muted ? 0 : 1)
                        .overlay(muted ? Color(hex: 0x22272d).opacity(0.62) : ManagerInfoPalette.canvas.opacity(0.45))
                        .overlay {
                            if tone == .success {
                                RadialGradient(colors: [accent.opacity(0.44), .clear],
                                               center: .top, startRadius: 8, endRadius: area.size.width * 0.55)
                            }
                        }
                }.accessibilityHidden(true)
            }
    }

    private func coachWon(_ amount: Int) -> String {
        guard amount.isMultiple(of: 10_000) else {
            return amount.formatted(.number.locale(Locale(identifier: "ko_KR"))) + "원"
        }
        return (amount / 10_000).formatted(.number.locale(Locale(identifier: "ko_KR"))) + "만 원"
    }

    private func upgradeMetric(_ text: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            caption(text)
            Text(value).managementFont(.label).monospacedDigit().fixedSize(horizontal: false, vertical: true)
        }.padding(8).frame(maxWidth: .infinity, alignment: .leading).background(ManagerInfoPalette.panel)
            .accessibilityElement(children: .combine)
    }

    private func upgradeMetrics(_ first: String, value: String, second: String, secondValue: String) -> some View {
        let columns = Array(repeating: GridItem(.flexible()), count: typeSize.isAccessibilitySize ? 1 : 2)
        return LazyVGrid(columns: columns, spacing: 7) {
            upgradeMetric(first, value: value)
            upgradeMetric(second, value: secondValue)
        }
    }

    private func effectComparison(_ card: ManagerCoachCard, from: Int, to: Int) -> some View {
        let initial = ManagerCoachUpgradeRules.effect(for: card, level: from)
        let target = ManagerCoachUpgradeRules.effect(for: card, level: to)
        return VStack(alignment: .leading, spacing: 6) {
            caption("훈련 성장  +\(initial.growthPercent)% → +\(target.growthPercent)%")
            caption("선수 컨디션 관리  \(initial.conditionCare)점 → \(target.conditionCare)점")
            caption("코치 단독 추가 회복  +\(min(12, initial.conditionCare) / 4)점 → +\(min(12, target.conditionCare) / 4)점")
            caption("실제 회복은 코치 합산 상한과 선수에게 남은 피로에 따라 달라집니다.")
        }.padding(9).frame(maxWidth: .infinity, alignment: .leading).background(ManagerInfoPalette.panel)
    }

    private func upgradeConfirmation(_ card: ManagerCoachCard, quote: ManagerCoachUpgradeQuote,
                                     budget: ManagerCoachUpgradeBudget?) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            upgradeMetrics("이번 비용", value: coachWon(quote.costWon), second: "성공 확률", secondValue: "\(quote.chance)%")
                .accessibilityIdentifier("managerCoachUpgradeQuote")
            effectComparison(card, from: quote.fromLevel, to: quote.targetLevel)
            if let budget {
                upgradeMetric("강화에 쓸 수 있는 금액", value: coachWon(budget.available))
                    .accessibilityIdentifier("managerCoachUpgradeAvailable")
                if budget.available >= quote.costWon {
                    caption("확정 후 강화 가능액 " + coachWon(budget.available - quote.costWon))
                } else {
                    caption("강화 가능액이 부족합니다. 선수 급여 약정은 사용할 수 없습니다.")
                        .accessibilityIdentifier("managerCoachUpgradeBlocked")
                }
            } else {
                caption("날짜를 진행해 구단 예산 원장을 연 뒤 강화할 수 있습니다.")
                    .accessibilityIdentifier("managerCoachUpgradeBlocked")
            }
            if locked { caption("진행 중 경기 또는 저장하지 않은 훈련 계획이 있어 강화할 수 없습니다.") }
            if let upgradeError {
                Text(upgradeError).managementFont(.helper).foregroundStyle(danger)
                    .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("managerCoachUpgradeSaveError")
            }
            if upgradeIntent != nil {
                Button("같은 요청 다시 확인") { performUpgrade(card) }
                    .buttonStyle(ManagementButtonStyle()).accessibilityIdentifier("managerCoachUpgradeVerify")
                Button("저장 상태만 확인하고 닫기") { checkAndCloseUpgrade() }
                    .buttonStyle(ManagementButtonStyle(variant: .secondary, compact: true))
                    .accessibilityIdentifier("managerCoachUpgradeCloseUnconfirmed")
            } else {
                caption(quote.usesProtection ? "이번 시도는 성공이 보장됩니다."
                        : quote.chance < 100 ? "실패해도 레벨·배치는 유지됩니다. 같은 단계 다음 시도는 100%이며 다시 비용이 듭니다."
                        : "이번 단계는 확정 성공입니다.")
                Button(quote.usesProtection ? "보호 시도 확정 · " + coachWon(quote.costWon)
                       : coachWon(quote.costWon) + "으로 강화") { performUpgrade(card) }
                    .buttonStyle(ManagementButtonStyle())
                    .disabled(!editable || (budget?.available ?? 0) < quote.costWon)
                    .accessibilityIdentifier("managerCoachUpgradeConfirm")
            }
        }
    }

    private func upgradeResultBody(_ card: ManagerCoachCard, result: ManagerCoachUpgradeResult,
                                   budget: ManagerCoachUpgradeBudget?) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            upgradeReceipt(result, budget: budget)
            if !result.succeeded {
                upgradeProtection(result)
            }
            upgradeResultEffects(card, result: result)
            if !result.succeeded {
                Button("보호 시도 확인") { upgradeResult = nil }
                    .buttonStyle(ManagementButtonStyle()).accessibilityIdentifier("managerCoachUpgradeRetryReview")
            }
            Button("코치 목록으로") { page = .library; selectedCard = nil }
                .buttonStyle(ManagementButtonStyle(variant: result.succeeded ? .primary : .secondary, compact: true))
                .accessibilityIdentifier("managerCoachUpgradeReturn")
        }
    }

    private func upgradeReceipt(_ result: ManagerCoachUpgradeResult, budget: ManagerCoachUpgradeBudget?) -> some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 10))
        return VStack(alignment: .leading, spacing: 8) {
            Label("강화 정산", systemImage: "banknote").managementFont(.label).accessibilityAddTraits(.isHeader)
            Divider().overlay(ManagerInfoPalette.rule)
            layout {
                resultAmount("실제 차감", value: "−" + coachWon(result.quote.costWon), emphasized: true)
                    .accessibilityIdentifier("managerCoachUpgradeCharged")
                resultAmount("남은 강화 가능액", value: budget.map { coachWon($0.available) } ?? "확인 불가")
            }
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(ManagerInfoPalette.panel, in: ManagementStepFrame())
    }

    private func resultAmount(_ label: String, value: String, emphasized: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            caption(label)
            Text(value).managementFont(emphasized ? .sectionTitle : .body).monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
        }.frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .ignore)
            .accessibilityLabel(label).accessibilityValue(value)
    }

    private func upgradeProtection(_ result: ManagerCoachUpgradeResult) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Label("다음 시도 보호", systemImage: "shield.lefthalf.filled").managementFont(.label)
            Text("성공 확률 100%").managementFont(.sectionTitle).monospacedDigit()
            caption("같은 단계에 적용 · 재시도 확정 비용 " + coachWon(result.quote.costWon))
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(hex: 0x303b45), in: ManagementStepFrame())
            .accessibilityElement(children: .combine).accessibilityIdentifier("managerCoachUpgradeProtection")
    }

    private func upgradeResultEffects(_ card: ManagerCoachCard, result: ManagerCoachUpgradeResult) -> some View {
        let before = ManagerCoachUpgradeRules.effect(for: card, level: result.quote.fromLevel)
        let after = ManagerCoachUpgradeRules.effect(for: card, level: result.levelAfter)
        return VStack(alignment: .leading, spacing: 8) {
            Label(result.succeeded ? "훈련 효과" : "훈련 효과 유지",
                  systemImage: result.succeeded ? "chart.line.uptrend.xyaxis" : "equal.circle")
                .managementFont(.label).accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("managerCoachUpgradeEffects")
            Divider().overlay(ManagerInfoPalette.rule)
            upgradeEffectRow("훈련 성장", before: "+\(before.growthPercent)%", after: "+\(after.growthPercent)%")
            upgradeEffectRow("선수 컨디션 관리", before: "\(before.conditionCare)점", after: "\(after.conditionCare)점")
            upgradeEffectRow("코치 단독 추가 회복", before: "+\(min(12, before.conditionCare) / 4)점",
                             after: "+\(min(12, after.conditionCare) / 4)점")
            Divider().overlay(ManagerInfoPalette.rule)
            caption("적용 중인 프리셋의 담당 선수에게 다음 날짜 정산 때 반영됩니다.")
                .accessibilityIdentifier("managerCoachGrowthNotice")
            caption("실제 회복은 코치 합산 상한과 선수에게 남은 피로에 따라 달라집니다.")
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(ManagerInfoPalette.panel, in: ManagementStepFrame())
    }

    private func upgradeEffectRow(_ label: String, before: String, after: String) -> some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 3))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
        return layout {
            caption(label).frame(maxWidth: .infinity, alignment: .leading)
            if before != after {
                Text(before).managementFont(.helper).foregroundStyle(ManagerInfoPalette.muted).monospacedDigit()
                Image(systemName: "arrow.right").font(.caption).foregroundStyle(ManagerInfoPalette.muted)
                    .accessibilityHidden(true)
            }
            Text(after).managementFont(.label).monospacedDigit()
                .foregroundStyle(before == after ? ManagerInfoPalette.ink : accent)
        }.accessibilityElement(children: .ignore).accessibilityLabel(label)
            .accessibilityValue(before == after ? after : "\(before)에서 \(after)")
    }

    private func upgradeHistory(for card: ManagerCoachCard) -> some View {
        let receipts = (world.coachStaff?.presetCommands ?? []).reversed().filter {
            if case let .upgrade(result) = $0.action { return result.quote.coachID == card.id }
            return false
        }
        return VStack(alignment: .leading, spacing: 0) {
            Button {
                showUpgradeHistory.toggle()
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "list.bullet.rectangle").foregroundStyle(ManagerInfoPalette.muted)
                    Text("강화 내역").managementFont(.label).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Text("\(receipts.count)건").managementFont(.helper).monospacedDigit()
                        .foregroundStyle(ManagerInfoPalette.muted)
                    Image(systemName: showUpgradeHistory ? "chevron.up" : "chevron.down")
                        .font(.caption).foregroundStyle(ManagerInfoPalette.muted)
                }.padding(.horizontal, 12).frame(minHeight: 48).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel("강화 내역")
                .accessibilityValue("\(receipts.count)건, " + (showUpgradeHistory ? "펼쳐짐" : "접힘"))
                .accessibilityIdentifier("managerCoachUpgradeHistory")
            if showUpgradeHistory {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if receipts.isEmpty { caption("저장된 강화 내역이 없습니다.").padding(.vertical, 8) }
                    ForEach(receipts) { command in
                        if case let .upgrade(result) = command.action {
                            Divider().overlay(ManagerInfoPalette.rule)
                            upgradeHistoryRow(result, date: command.expectedGameDate)
                        }
                    }
                }.padding(.horizontal, 12).padding(.bottom, 4)
            }
        }.background(ManagerInfoPalette.panel, in: ManagementStepFrame())
    }

    private func upgradeHistoryRow(_ result: ManagerCoachUpgradeResult, date: String) -> some View {
        let tone: UpgradeCardTone = result.succeeded ? .success : .failure
        let status = result.succeeded ? "성공" : "실패"
        let level = result.succeeded ? "Lv.\(result.quote.fromLevel) → Lv.\(result.levelAfter)" : "Lv.\(result.levelAfter) 유지"
        let metadata = date + (result.quote.usesProtection ? " · 보호 적용" : "")
        let cost = "−" + coachWon(result.quote.costWon)
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 10))
        return layout {
            Label(status, systemImage: result.succeeded ? "checkmark.circle" : "xmark.circle")
                .managementFont(.label).foregroundStyle(tone.ink)
                .padding(.horizontal, 7).padding(.vertical, 4)
                .background(tone.ink.opacity(0.12), in: ManagementStepFrame())
            VStack(alignment: .leading, spacing: 2) {
                Text(level).managementFont(.label)
                caption(metadata)
            }.frame(maxWidth: .infinity, alignment: .leading)
            Text(cost).managementFont(.label).monospacedDigit()
        }.padding(.vertical, 8)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(status), \(level), \(metadata), \(cost)")
            .accessibilityIdentifier("managerCoachUpgradeHistoryRow")
    }

    private func performUpgrade(_ card: ManagerCoachCard) {
        let request = upgradeIntent ?? .init(id: UUID(), expectedRevision: world.revision,
                                             expectedGameDate: world.gameDate, coachID: card.id)
        upgradeIntent = request
        do {
            let saved = try store.upgradeCoach(request, for: career)
            acceptUpgrade(saved.world, result: saved.result)
        } catch {
            if let saved = try? store.savedCoachUpgrade(request, for: career) {
                acceptUpgrade(saved.world, result: saved.result)
            } else if let failure = error as? ManagerCoachUpgradeError,
                      let latest = try? store.load(for: career) {
                world = latest; onSave(latest)
                upgradeIntent = nil
                upgradeError = failure.localizedDescription
            } else {
                upgradeError = "강화 결과의 저장을 확인하지 못했습니다. 강화 실패가 아닙니다. 같은 요청의 결과를 확인해 주세요."
            }
        }
    }

    private func checkAndCloseUpgrade() {
        guard let request = upgradeIntent else { return }
        do {
            if let saved = try store.savedCoachUpgrade(request, for: career) {
                acceptUpgrade(saved.world, result: saved.result)
            } else if let latest = try store.load(for: career) {
                world = latest; onSave(latest); upgradeIntent = nil; selectedCard = nil
            }
        } catch {
            upgradeError = "아직 저장 상태를 확인하지 못했습니다. 같은 요청을 다시 확인해 주세요."
        }
    }

    private func acceptUpgrade(_ saved: ManagerWorld, result: ManagerCoachUpgradeResult) {
        world = saved; onSave(saved)
        upgradeResult = result; upgradeIntent = nil; upgradeError = nil
    }

    private func dismissalImpact(_ card: ManagerCoachCard) -> String {
        if (staff?.quantities[card.id] ?? 0) > 1 { return "같은 카드가 남아 있어 현재 배치와 프리셋은 유지됩니다." }
        let slots = ManagerCoachPresetSlot.allCases.filter { staff?.presets[$0]?.contains(card.id) == true || drafts[$0]?.contains(card.id) == true }
        let labels = slots.map(\.label) + (staff?.activeIDs.contains(card.id) == true ? ["현재 적용 배치"] : [])
        return labels.isEmpty ? "영향받는 프리셋 없음" : "영향받는 배치 · " + labels.joined(separator: ", ")
    }

    private func open(_ card: ManagerCoachCard, panel: CardPanel = .actions) {
        cardPanel = panel; selectedCard = card
    }

    private func updateDraft(_ ids: [String]) {
        let ordered = ManagerCoachSpecialty.allCases.flatMap { specialty in
            ids.filter { id in available.contains { $0.id == id && $0.specialty == specialty } }
        }
        drafts[slot] = Set(ordered) == Set(base(for: slot)) && ordered.count == base(for: slot).count ? nil : ordered
    }

    private func actionTitle(_ card: ManagerCoachCard) -> String {
        if currentDraft.contains(card.id) { return "배치 해제" }
        return staff?.cards(for: currentDraft).contains { $0.specialty == card.specialty } == true ? "교체" : "등록"
    }

    private func perform(_ action: ManagerCoachPresetAction) {
        let command = pending ?? ManagerCoachPresetCommand(id: UUID(), expectedRevision: world.revision,
                                                            expectedGameDate: world.gameDate, action: action)
        pending = command
        do {
            let saved = try store.saveCoachPreset(command, for: career)
            world = saved; onSave(saved); pending = nil; saveFailed = false
            switch command.action {
            case let .save(slot, _):
                drafts.removeValue(forKey: slot); notice = slot.label + " 저장 완료"
            case let .activate(slot):
                notice = slot.label + " 적용 완료"
            case let .dismiss(id):
                if staff?.quantities[id] == nil {
                    for slot in Array(drafts.keys) {
                        let remaining = (drafts[slot] ?? []).filter { $0 != id }
                        drafts[slot] = Set(base(for: slot)) == Set(remaining) ? nil : remaining
                    }
                    notice = "해고한 코치를 보유 목록과 프리셋에서 제거했습니다."
                } else {
                    notice = "보유 카드에서 1장을 제거했습니다. 배치는 그대로입니다."
                }
                selectedCard = nil
            case let .recruit(result):
                notice = "코치 카드 \(result.size.rawValue)장 영입 완료"
            case .attendance, .upgrade: break
            }
        } catch {
            notice = "저장을 확인하지 못했습니다. 다시 시도해 주세요."
            saveFailed = true
        }
    }

    private func cardContent(_ card: ManagerCoachCard, placed: Bool) -> some View {
        HStack(spacing: 8) {
            ManagerCoachPortrait(position: card.specialty, size: 56)
            VStack(alignment: .leading, spacing: 4) {
                Text(card.specialty.coachName).managementFont(.label)
                Text(card.specialty.label + (placed ? " · 배치 중" : " · 미배치"))
                    .managementFont(.helper).foregroundStyle(ManagerInfoPalette.muted)
                HStack(spacing: 6) {
                    gradeBadge(card.grade)
                    Text("Lv.\(staff?.upgradeProgress(card.id).level ?? 1)").managementFont(.helper)
                        .foregroundStyle(ManagerInfoPalette.muted)
                    if let quantity = staff?.quantities[card.id], quantity > 1 {
                        Text("\(quantity)장").managementFont(.helper).foregroundStyle(ManagerInfoPalette.muted)
                    }
                }
            }.fixedSize(horizontal: false, vertical: true)
        }.padding(8).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .background(ManagerInfoPalette.panel).contentShape(Rectangle())
    }

    private func gradeBadge(_ grade: ManagerCoachGrade) -> some View {
        Text(grade.rawValue).managementFont(.helper).foregroundStyle(grade == .A || grade == .S || grade == .SS || grade == .SSS ? accent : Color(hex: 0xbcc998))
            .padding(.horizontal, 6).overlay(Rectangle().strokeBorder(ManagerInfoPalette.rule))
            .accessibilityLabel(grade.rawValue + " 등급")
    }

    private func choiceButton(_ title: String, selected: Bool, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).managementFont(.helper).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                .foregroundStyle(selected ? ManagerInfoPalette.canvas : ManagerInfoPalette.ink)
                .padding(.horizontal, 5).frame(maxWidth: .infinity, minHeight: 44)
                .background(selected ? accent : ManagerInfoPalette.panel).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? [.isSelected] : []).accessibilityIdentifier(id)
    }

    private func caption(_ value: String) -> some View {
        Text(value).managementFont(.helper).foregroundStyle(ManagerInfoPalette.muted).fixedSize(horizontal: false, vertical: true)
    }
}

private extension View {
    @ViewBuilder func ifCoachFooterVisible(_ visible: Bool) -> some View {
        if visible { self.padding(12).frame(maxWidth: .infinity, alignment: .leading).background(ManagerInfoPalette.panel) }
    }
}

private extension ManagerCoachSpecialty {
    var icon: String {
        switch self {
        case .hitting: "figure.baseball"
        case .pitching: "baseball"
        case .outfield: "shield.lefthalf.filled"
        case .baserunning: "shoe"
        }
    }
}

@MainActor struct ManagerCoachPortrait: View {
    let position: ManagerCoachSpecialty
    let size: CGFloat
    private static let portraits: [UIImage] = {
        guard let sheet = UIImage(named: "ManagerCoachPortraits")?.cgImage else { return [] }
        let w = sheet.width / 2, h = sheet.height / 2
        return (0..<4).compactMap { index in
            sheet.cropping(to: CGRect(x: index % 2 * w, y: index / 2 * h, width: w, height: h))
                .map { UIImage(cgImage: $0) }
        }
    }()

    var body: some View {
        let index = ManagerCoachSpecialty.allCases.firstIndex(of: position) ?? 0
        Group {
            if Self.portraits.indices.contains(index) {
                Image(uiImage: Self.portraits[index]).resizable().interpolation(.none).scaledToFit()
            } else { Image(systemName: "person.crop.rectangle") }
        }.frame(width: size, height: size).accessibilityHidden(true)
    }
}
