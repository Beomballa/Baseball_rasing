import SwiftUI
import UIKit

@MainActor struct ManagerCoachManagementView: View {
    private enum Page: String, CaseIterable { case board = "프리셋 배치", library = "코치 관리" }
    private enum CardPanel { case actions, growth, dismissal }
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
    private var editable: Bool { staff != nil && !locked && pending == nil }
    private var accent: Color { ManagerInfoPalette.gold }
    private var danger: Color { Color(hex: 0xf0a099) }
    private func base(for slot: ManagerCoachPresetSlot) -> [String] {
        if let saved = staff?.presets[slot] { return saved }
        return slot == .one && staff?.active == nil ? (staff?.legacyIDs ?? []) : []
    }

    var body: some View {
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
                        if page == .board { board(viewport.size.width) }
                        else { library(viewport.size.width) }
                    }.padding(16).frame(maxWidth: 1080).frame(maxWidth: .infinity, alignment: .top)
                }.accessibilityIdentifier("managerCoachScroll")
                footer
            }.background(ManagerInfoPalette.canvas)
        }.background(ManagerInfoPalette.canvas.ignoresSafeArea())
            .foregroundStyle(ManagerInfoPalette.ink).tint(accent).preferredColorScheme(.dark)
            .sheet(item: $selectedCard, onDismiss: { cardPanel = .actions }) { card in actionSheet(card) }
            .managementAlert("저장하지 않은 프리셋을 닫을까요?", isPresented: $closingDrafts, kind: .confirmation,
                             identifier: "managerCoachDiscardDialog") {
                Button("초안 버리기", role: .destructive) { dismiss() }
                    .accessibilityIdentifier("managerCoachDiscard")
                Button("계속 편집", role: .cancel) { }
            } message: { Text("이미 저장된 배치와 보유 코치는 그대로 남습니다.") }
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
                choiceButton(item.rawValue, selected: page == item, id: item == .board ? "managerCoachBoardTab" : "managerCoachLibraryTab") { page = item }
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
                            if let coach { gradeBadge(coach.grade) }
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
            Text("보유 \(available.count)명 · " + slot.label).managementFont(.sectionTitle)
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

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let notice {
                Text(notice).managementFont(.helper).foregroundStyle(saveFailed ? danger : accent)
                    .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("managerCoachNotice")
            }
            if let pending {
                Button("저장 재시도") { perform(pending.action) }.buttonStyle(ManagementButtonStyle(compact: true))
                    .accessibilityIdentifier("managerCoachRetry")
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
        }.ifCoachFooterVisible(notice != nil || pending != nil || (page == .board && staff != nil))
    }

    private func actionSheet(_ card: ManagerCoachCard) -> some View {
        let current = staff?.cards(for: currentDraft).first { $0.specialty == card.specialty }
        return ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text(cardPanel == .growth ? "코치 성장" : cardPanel == .dismissal ? "해고 확인" : slot.label)
                        .managementFont(.sectionTitle).accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button("닫기") { selectedCard = nil }.buttonStyle(ManagementButtonStyle(variant: .secondary, compact: true))
                        .fixedSize().accessibilityIdentifier("managerCoachCardClose")
                }
                cardContent(card, placed: current?.id == card.id)
                if cardPanel == .dismissal {
                    caption(dismissalImpact(card))
                    caption("보유 목록에서 제거하며, 포함된 모든 프리셋에서도 빠집니다. 되돌릴 수 없습니다.")
                    Button("해고 확정", role: .destructive) { perform(.dismiss(coachID: card.id)) }
                        .buttonStyle(ManagementButtonStyle(variant: .secondary, compact: true))
                        .foregroundStyle(danger).disabled(!editable).accessibilityIdentifier("managerCoachConfirmDismiss")
                } else if cardPanel == .growth {
                    caption("현재 등급 " + card.grade.rawValue + " · 담당 " + card.specialty.target)
                    caption("코치 성장과 훈련 보너스는 영입 단계에서 연결됩니다.")
                        .accessibilityIdentifier("managerCoachGrowthNotice")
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

    private func dismissalImpact(_ card: ManagerCoachCard) -> String {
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
                for slot in Array(drafts.keys) {
                    let remaining = (drafts[slot] ?? []).filter { $0 != id }
                    drafts[slot] = Set(base(for: slot)) == Set(remaining) ? nil : remaining
                }
                selectedCard = nil; notice = "해고한 코치를 보유 목록과 프리셋에서 제거했습니다."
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
                gradeBadge(card.grade)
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

@MainActor private struct ManagerCoachPortrait: View {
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
